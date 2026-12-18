import Combine
import Darwin
import Foundation
import SwiftUI
import CryptoKit
import ZIPFoundation

extension TheosBuildService {
    // MARK: - Mode 1: Community Remote Build Server (CAS Delta + Incremental .theos + Zip Fallback)
    func buildViaCommunityServer(
        workspaceRoot: URL,
        runner: CodeRunnerService,
        workspace: WorkspaceManager?,
        onWorkspaceChanged: @escaping () -> Void
    ) async {
        guard isTheosWorkspace(workspaceRoot) else {
            let msg = "[3012] Chưa tìm thấy Makefile / control của Theos trong thư mục dự án. Hãy bấm 'Tạo Mẫu Tweak / Mod Menu' trước.\n"
            appendLog(msg, runner: runner)
            buildStatusText = "Thiếu Makefile Theos"
            return
        }
        guard let primaryBase = normalizedBaseURL() else {
            appendLog("[3012] URL Build Server không hợp lệ.\n", runner: runner)
            buildStatusText = "Sai URL máy chủ"
            return
        }

        guard workspace?.saveAllTabs() != false else {
            buildStatusText = L10n.tr("Chưa lưu được mã nguồn", "Source files were not saved")
            return
        }
        onBeforeRemoteMake?()

        buildStatusText = "Đang quét mã băm SHA-256 dự án..."
        let scan = await Task.detached(priority: .userInitiated) {
            Self.scanWorkspaceForCAS(workspaceRoot: workspaceRoot)
        }.value

        if let errMsg = scan.truncatedReason {
            appendLog("[3012] \(errMsg)\n", runner: runner)
            buildStatusText = "Vượt giới hạn dự án"
            return
        }
        if scan.files.isEmpty {
            appendLog("[3012] Không tìm thấy file nguồn hợp lệ trong dự án.\n", runner: runner)
            buildStatusText = "Dự án trống"
            return
        }

        let totalProjStr = Self.formatByteCount(scan.totalBytes)
        appendLog("[3012] Dự án \(scan.projectName): \(scan.files.count) file (\(totalProjStr), tái dùng cache hash \(scan.cacheHits) file).\n", runner: runner)

        do {
            let checkBody = try JSONEncoder().encode(["hashes": scan.orderedUniqueHashes])
            buildStatusText = "Đang đối chiếu với máy chủ..."
            let checkResult = try await performTheosRequest(
                primaryBaseURL: primaryBase,
                escapedPath: "v1/cas/check",
                method: "POST",
                headers: [
                    "Content-Type": "application/json",
                    "X-Device-ID": deviceID
                ],
                body: checkBody,
                requestTimeout: 30,
                resourceTimeout: 45,
                maxAttempts: 3,
                onRetry: { [weak self] attempt, nextHost in
                    self?.appendLog("[3012] Kết nối gián đoạn khi kiểm tra cache, đang thử lại (lần \(attempt + 1)/3 -> \(nextHost))...\n", runner: runner)
                }
            )

            let checkCode = checkResult.response.statusCode
            if checkCode == 404 {
                if scan.totalBytes <= Int64(Self.maxCommunityUploadBytes) {
                    appendLog("[3012] Máy chủ đang dùng API cũ — tự động dùng luồng gửi .zip...\n", runner: runner)
                    await buildViaCommunityServerLegacyZip(
                        workspaceRoot: workspaceRoot,
                        primaryBase: primaryBase,
                        runner: runner,
                        onWorkspaceChanged: onWorkspaceChanged
                    )
                } else {
                    appendLog("[3012] Máy chủ cần cập nhật BuildServer v2.0 để hỗ trợ dự án lớn > 20 MB (\(totalProjStr)).\n", runner: runner)
                    buildStatusText = "Server chưa hỗ trợ > 20 MB"
                }
                return
            }

            if !(200...299).contains(checkCode) {
                let apiErr = try? JSONDecoder().decode(TheosServerErrorResponse.self, from: checkResult.data)
                let msg = apiErr?.message ?? "HTTP \(checkCode)"
                appendLog("[3012] Máy chủ từ chối kiểm tra cache: \(msg)\n", runner: runner)
                buildStatusText = msg
                return
            }

            let checkResp = try JSONDecoder().decode(TheosCASCheckResponse.self, from: checkResult.data)
            if let serverMaxProjMB = checkResp.maxProjectMB,
               scan.totalBytes > Int64(serverMaxProjMB) * 1024 * 1024 {
                appendLog("[3012] Dự án (\(totalProjStr)) vượt giới hạn \(serverMaxProjMB) MB trên máy chủ.\n", runner: runner)
                buildStatusText = "Vượt giới hạn \(serverMaxProjMB) MB"
                return
            }

            let effectiveBase = checkResult.usedBaseURL
            activeBuildBaseURL = effectiveBase

            if !checkResp.missing.isEmpty {
                let uploaded = try await uploadMissingCASChunks(
                    hashes: checkResp.missing,
                    chunksByHash: scan.chunksByHash,
                    baseURL: effectiveBase,
                    totalProjectBytes: scan.totalBytes,
                    batchLimitBytes: min(Self.casMaxBatchBytes, max(1024 * 1024, (checkResp.batchMaxBytes ?? Self.casMaxBatchBytes) - 65536)),
                    runner: runner
                )
                if !uploaded { return }
            } else {
                appendLog("[3012] 100% file đã có trên cache máy chủ — gửi 0 KB dữ liệu!\n", runner: runner)
            }

            buildStatusText = "Đang khởi chạy build trên máy chủ..."
            let wasCleanRequested = cleanBuildOnServer
            let manifestObj = CASManifestSubmission(
                projectName: scan.projectName,
                scheme: packageScheme.rawValue,
                clean: wasCleanRequested,
                files: scan.files
            )
            let manifestData = try JSONEncoder().encode(manifestObj)
            var casSubmitHeaders: [String: String] = [
                "Content-Type": "application/json",
                "X-Device-ID": deviceID,
                "X-Package-Scheme": packageScheme.rawValue,
                "X-Clean-Build": wasCleanRequested ? "1" : "0"
            ]
            if CloudAccountCore.isOfficialProBuildHost(effectiveBase),
               let proToken = await CloudAccountService.shared.validBuildServerProToken() {
                casSubmitHeaders["X-3012-Pro-Token"] = proToken
                appendLog("[3012] Đã yêu cầu ưu tiên BuildServer Pro.\n", runner: runner)
            }

            var submitResult = try await performTheosRequest(
                primaryBaseURL: effectiveBase,
                escapedPath: "v1/builds/cas",
                method: "POST",
                headers: casSubmitHeaders,
                body: manifestData,
                requestTimeout: 60,
                resourceTimeout: 90,
                maxAttempts: 3,
                onRetry: { [weak self] attempt, nextHost in
                    self?.appendLog("[3012] Đang thử gửi lại manifest build (lần \(attempt + 1)/3 -> \(nextHost))...\n", runner: runner)
                }
            )

            if submitResult.response.statusCode == 409,
               let missingResp = try? JSONDecoder().decode(TheosMissingBlobsResponse.self, from: submitResult.data),
               let retryHashes = missingResp.missing, !retryHashes.isEmpty {
                appendLog("[3012] Máy chủ yêu cầu gửi bổ sung \(retryHashes.count) khối vừa hết hạn...\n", runner: runner)
                let reuploaded = try await uploadMissingCASChunks(
                    hashes: retryHashes,
                    chunksByHash: scan.chunksByHash,
                    baseURL: effectiveBase,
                    totalProjectBytes: scan.totalBytes,
                    batchLimitBytes: Self.casMaxBatchBytes,
                    runner: runner
                )
                if !reuploaded { return }
                submitResult = try await performTheosRequest(
                    primaryBaseURL: effectiveBase,
                    escapedPath: "v1/builds/cas",
                    method: "POST",
                    headers: casSubmitHeaders,
                    body: manifestData,
                    requestTimeout: 60,
                    resourceTimeout: 90,
                    maxAttempts: 2
                )
            }

            if !(200...299).contains(submitResult.response.statusCode) {
                let apiErr = try? JSONDecoder().decode(TheosServerErrorResponse.self, from: submitResult.data)
                let msg = apiErr?.message ?? "HTTP \(submitResult.response.statusCode)"
                appendLog("[3012] Máy chủ từ chối build: \(msg)\n", runner: runner)
                buildStatusText = msg
                return
            }

            if wasCleanRequested {
                cleanBuildOnServer = false
            }

            let initialJob = try JSONDecoder().decode(TheosBuildJobResponse.self, from: submitResult.data)
            await pollAndDownloadCommunityJob(
                initialJob: initialJob,
                primaryBase: submitResult.usedBaseURL,
                workspaceRoot: workspaceRoot,
                runner: runner,
                onWorkspaceChanged: onWorkspaceChanged
            )
        } catch {
            if !Task.isCancelled {
                appendLog("\n[3012] Lỗi kết nối build server: \(error.localizedDescription)\n", runner: runner)
                buildStatusText = "Lỗi mạng"
            }
        }
    }

    private func uploadMissingCASChunks(
        hashes: [String],
        chunksByHash: [String: CASChunkLoc],
        baseURL: URL,
        totalProjectBytes: Int64,
        batchLimitBytes: Int,
        runner: CodeRunnerService
    ) async throws -> Bool {
        var missingLocs: [CASChunkLoc] = []
        var missingTotalBytes: Int64 = 0
        for sha in hashes {
            let low = sha.lowercased()
            if let loc = chunksByHash[low] {
                missingLocs.append(loc)
                missingTotalBytes += Int64(loc.length)
            }
        }
        guard !missingLocs.isEmpty else { return true }

        var batches: [[CASChunkLoc]] = []
        var currentBatch: [CASChunkLoc] = []
        var currentBytes = 12
        for loc in missingLocs {
            let entrySize = 36 + loc.length
            if !currentBatch.isEmpty && (currentBytes + entrySize > batchLimitBytes || currentBatch.count >= 2000) {
                batches.append(currentBatch)
                currentBatch = []
                currentBytes = 12
            }
            currentBatch.append(loc)
            currentBytes += entrySize
        }
        if !currentBatch.isEmpty {
            batches.append(currentBatch)
        }

        let uploadStr = Self.formatByteCount(missingTotalBytes)
        let projStr = Self.formatByteCount(totalProjectBytes)
        if totalProjectBytes > 0 {
            let savedPct = max(0.0, (1.0 - Double(missingTotalBytes) / Double(totalProjectBytes)) * 100.0)
            let savedStr = String(format: "%.1f%%", savedPct)
            appendLog("[3012] Chỉ gửi \(missingLocs.count) phần thay đổi (\(uploadStr) / \(projStr) — tiết kiệm \(savedStr)) trong \(batches.count) gói...\n", runner: runner)
        } else {
            appendLog("[3012] Đang tải lên \(uploadStr) qua \(batches.count) gói...\n", runner: runner)
        }

        var sentBytes: Int64 = 0
        for (idx, batch) in batches.enumerated() {
            try Task.checkCancellation()
            let batchBytes = batch.reduce(Int64(0)) { $0 + Int64($1.length) }
            let batchLabel = "\(idx + 1)/\(batches.count)"
            let progStr = "\(Self.formatByteCount(sentBytes))/\(uploadStr)"
            buildStatusText = "Đang tải gói \(batchLabel) (\(progStr))..."

            guard let batchFileURL = await Task.detached(priority: .userInitiated, operation: { () -> URL? in
                Self.writeCASBatchTempFile(batch: batch)
            }).value else {
                appendLog("[3012] Không tạo được gói dữ liệu tạm để tải lên.\n", runner: runner)
                buildStatusText = "Lỗi đọc file"
                return false
            }
            defer { try? FileManager.default.removeItem(at: batchFileURL) }

            let upResult = try await performTheosRequest(
                primaryBaseURL: baseURL,
                escapedPath: "v1/cas/upload",
                method: "POST",
                headers: [
                    "Content-Type": "application/octet-stream",
                    "X-Device-ID": deviceID
                ],
                bodyFileURL: batchFileURL,
                requestTimeout: 150,
                resourceTimeout: 240,
                maxAttempts: 4,
                onRetry: { [weak self] attempt, nextHost in
                    self?.appendLog("[3012] Kết nối gián đoạn ở gói \(batchLabel), đang thử lại (lần \(attempt + 1)/4 -> \(nextHost))...\n", runner: runner)
                    self?.buildStatusText = "Đang thử lại gói \(batchLabel) (\(attempt + 1)/4)..."
                }
            )
            if !(200...299).contains(upResult.response.statusCode) {
                let apiErr = try? JSONDecoder().decode(TheosServerErrorResponse.self, from: upResult.data)
                let msg = apiErr?.message ?? "HTTP \(upResult.response.statusCode)"
                appendLog("[3012] Lỗi tải lên gói \(batchLabel): \(msg)\n", runner: runner)
                buildStatusText = msg
                return false
            }
            sentBytes += batchBytes
        }
        return true
    }

    private func buildViaCommunityServerLegacyZip(
        workspaceRoot: URL,
        primaryBase: URL,
        runner: CodeRunnerService,
        onWorkspaceChanged: @escaping () -> Void
    ) async {
        guard let zipData = await Task.detached(priority: .userInitiated, operation: { () -> Data? in
            Self.createCleanTheosZipData(workspaceRoot: workspaceRoot)
        }).value else {
            appendLog("[3012] Không thể nén dự án thành file .zip.\n", runner: runner)
            buildStatusText = "Lỗi nén .zip"
            return
        }

        let zipSize = zipData.count
        if zipSize > Self.maxCommunityUploadBytes {
            let sizeMB = String(format: "%.1f", Double(zipSize) / (1024.0 * 1024.0))
            appendLog(
                "[3012] Dự án sau khi nén (\(sizeMB) MB) vượt giới hạn 20 MB của Máy chủ Cộng đồng.\n" +
                "[3012] Gợi ý: Cập nhật BuildServer v2.0 hoặc chuyển sang chế độ VPS SSH Cá nhân / Ngoại tuyến (.zip + GitHub Actions).\n",
                runner: runner
            )
            buildStatusText = "Vượt giới hạn 20 MB"
            return
        }

        let sizeKB = max(1, zipSize / 1024)
        appendLog("[3012] Đã nén sạch dự án (\(sizeKB) KB). Đang gửi lên \(primaryBase.absoluteString) (scheme: \(packageScheme.rawValue))...\n", runner: runner)
        buildStatusText = "Đang tải lên máy chủ build..."

        do {
            var legacyHeaders: [String: String] = [
                "Content-Type": "application/zip",
                "X-Device-ID": deviceID,
                "X-Package-Scheme": packageScheme.rawValue
            ]
            if CloudAccountCore.isOfficialProBuildHost(primaryBase),
               let proToken = await CloudAccountService.shared.validBuildServerProToken() {
                legacyHeaders["X-3012-Pro-Token"] = proToken
                appendLog("[3012] Đã yêu cầu ưu tiên BuildServer Pro.\n", runner: runner)
            }
            let uploadResult = try await performTheosRequest(
                primaryBaseURL: primaryBase,
                escapedPath: "v1/builds",
                method: "POST",
                headers: legacyHeaders,
                body: zipData,
                requestTimeout: 150,
                resourceTimeout: 240,
                maxAttempts: 4,
                onRetry: { [weak self] attempt, nextHost in
                    self?.appendLog("[3012] Kết nối gián đoạn khi tải lên, đang tự thử lại (lần \(attempt + 1)/4 -> \(nextHost))...\n", runner: runner)
                    self?.buildStatusText = "Đang kết nối lại máy chủ build (\(attempt + 1)/4)..."
                }
            )
            activeBuildBaseURL = uploadResult.usedBaseURL

            let http = uploadResult.response
            if !(200...299).contains(http.statusCode) {
                let apiErr = try? JSONDecoder().decode(TheosServerErrorResponse.self, from: uploadResult.data)
                let msg = apiErr?.message ?? "HTTP \(http.statusCode)"
                appendLog("[3012] Máy chủ từ chối build: \(msg)\n", runner: runner)
                buildStatusText = msg
                return
            }

            let job = try JSONDecoder().decode(TheosBuildJobResponse.self, from: uploadResult.data)
            await pollAndDownloadCommunityJob(
                initialJob: job,
                primaryBase: uploadResult.usedBaseURL,
                workspaceRoot: workspaceRoot,
                runner: runner,
                onWorkspaceChanged: onWorkspaceChanged
            )
        } catch {
            if !Task.isCancelled {
                appendLog("\n[3012] Lỗi kết nối build server: \(error.localizedDescription)\n", runner: runner)
                buildStatusText = "Lỗi mạng"
            }
        }
    }

    private func pollAndDownloadCommunityJob(
        initialJob: TheosBuildJobResponse,
        primaryBase: URL,
        workspaceRoot: URL,
        runner: CodeRunnerService,
        onWorkspaceChanged: @escaping () -> Void
    ) async {
        do {
            if initialJob.priorityBuild == true {
                appendLog("[3012] Máy chủ đã xác nhận ưu tiên BuildServer Pro.\n", runner: runner)
            }
            var job = initialJob
            guard Self.isValidJobID(job.id) else {
                appendLog("\n[3012] Máy chủ trả về mã phiên build (job.id) không hợp lệ.\n", runner: runner)
                buildStatusText = "Job ID không hợp lệ"
                return
            }
            let validatedJobID = job.id
            activeBuildBaseURL = primaryBase
            activeJobID = validatedJobID
            var logOffset = job.logOffset ?? 0
            if let initialLog = job.log, !initialLog.isEmpty {
                appendLog(initialLog, runner: runner)
            }

            // Poll job logs & status with resilient retry across transient drops
            var consecutivePollFailures = 0
            let maxConsecutivePollFailures = 8
            let pollDeadline = Date().addingTimeInterval(20 * 60)

            while !Task.isCancelled && (job.state == "queued" || job.state == "running") {
                if Date() >= pollDeadline {
                    appendLog("\n[3012] Quá thời gian chờ build tối đa trên máy chủ (20 phút).\n", runner: runner)
                    buildStatusText = "Build quá thời gian (20 phút)"
                    return
                }
                if consecutivePollFailures == 0 {
                    if job.state == "queued" {
                        let pos = job.position ?? 1
                        buildStatusText = "Đang xếp hàng vị trí #\(pos)..."
                    } else {
                        buildStatusText = "Đang biên dịch Theos (.deb / .dylib)..."
                    }
                }

                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                if Date() >= pollDeadline {
                    appendLog("\n[3012] Quá thời gian chờ build tối đa trên máy chủ (20 phút).\n", runner: runner)
                    buildStatusText = "Build quá thời gian (20 phút)"
                    return
                }

                let pollBase = activeBuildBaseURL ?? primaryBase
                do {
                    let pollResult = try await performTheosRequest(
                        primaryBaseURL: pollBase,
                        escapedPath: "v1/builds/\(validatedJobID)",
                        queryItems: [URLQueryItem(name: "since", value: "\(logOffset)")],
                        method: "GET",
                        headers: ["X-Device-ID": deviceID],
                        requestTimeout: 20,
                        resourceTimeout: 35,
                        maxAttempts: 2
                    )
                    activeBuildBaseURL = pollResult.usedBaseURL

                    let pHttp = pollResult.response
                    if !(200...299).contains(pHttp.statusCode) {
                        if Self.isTransientGatewayStatus(pHttp.statusCode)
                            && consecutivePollFailures < maxConsecutivePollFailures
                            && Date() < pollDeadline {
                            consecutivePollFailures += 1
                            buildStatusText = "Mạng chập chờn — đang giữ phiên build (\(consecutivePollFailures)/\(maxConsecutivePollFailures))..."
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            continue
                        }
                        if pHttp.statusCode == 404 {
                            appendLog("\n[3012] Phiên build đã hết hạn trên máy chủ.\n", runner: runner)
                            buildStatusText = "Build hết hạn"
                        } else {
                            let apiErr = try? JSONDecoder().decode(TheosServerErrorResponse.self, from: pollResult.data)
                            let msg = apiErr?.message ?? "HTTP \(pHttp.statusCode)"
                            appendLog("\n[3012] Lỗi máy chủ khi theo dõi build: \(msg)\n", runner: runner)
                            buildStatusText = msg
                        }
                        return
                    }

                    job = try JSONDecoder().decode(TheosBuildJobResponse.self, from: pollResult.data)
                    guard Self.isValidJobID(job.id), job.id == validatedJobID else {
                        appendLog("\n[3012] Máy chủ trả về job.id không khớp phiên build hiện tại.\n", runner: runner)
                        buildStatusText = "Job ID không hợp lệ"
                        return
                    }
                    if consecutivePollFailures > 0 {
                        appendLog("\n[3012] Đã khôi phục kết nối theo dõi build.\n", runner: runner)
                    }
                    consecutivePollFailures = 0
                    if let nextOff = job.logOffset {
                        logOffset = nextOff
                    }
                    if let chunk = job.log, !chunk.isEmpty {
                        appendLog(chunk, runner: runner)
                    }
                } catch {
                    if Task.isCancelled { return }
                    if Self.isTransientNetworkError(error)
                        && consecutivePollFailures < maxConsecutivePollFailures
                        && Date() < pollDeadline {
                        consecutivePollFailures += 1
                        if consecutivePollFailures == 1 {
                            appendLog("\n[3012] Mạng tạm gián đoạn, đang giữ phiên build và kết nối lại...\n", runner: runner)
                        }
                        buildStatusText = "Mạng chập chờn — đang giữ phiên build (\(consecutivePollFailures)/\(maxConsecutivePollFailures))..."
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        continue
                    }
                    throw error
                }
            }

            if Task.isCancelled { return }

            if job.state == "succeeded", let files = job.files, !files.isEmpty {
                buildStatusText = "Đang tải \(files.count) file kết quả về máy..."

                var savedNames: [String] = []
                for f in files {
                    if Task.isCancelled { return }
                    let dlBase = activeBuildBaseURL ?? primaryBase
                    guard let outURL = Self.prepareSafeWorkspaceWriteTarget(
                        workspaceRoot: workspaceRoot,
                        relativeDirectories: ["packages"],
                        fileName: f.name
                    ) else {
                        appendLog("\n[3012] Từ chối ghi \(f.name): đường dẫn packages/ chứa symlink hoặc không hợp lệ.\n", runner: runner)
                        continue
                    }
                    let ok = try await downloadTheosArtifactToFile(
                        baseURL: dlBase,
                        jobID: validatedJobID,
                        fileName: f.name,
                        destinationURL: outURL,
                        workspaceRoot: workspaceRoot,
                        runner: runner
                    )
                    if ok {
                        savedNames.append(f.name)
                    }
                }

                if savedNames.isEmpty {
                    buildStatusText = "Build xong nhưng không tải được file."
                } else {
                    let listText = savedNames.joined(separator: ", ")
                    appendLog("\n[3012] Đã tải về packages/: \(listText)\n", runner: runner)
                    buildStatusText = "Thành công: \(listText)"
                    onWorkspaceChanged()
                }
            } else {
                let errCode = job.error ?? job.state
                buildStatusText = "Build thất bại (\(errCode))"
            }
        } catch {
            if !Task.isCancelled {
                appendLog("\n[3012] Lỗi kết nối build server: \(error.localizedDescription)\n", runner: runner)
                buildStatusText = "Lỗi mạng"
            }
        }
    }
}
