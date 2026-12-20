import Darwin
import Foundation
import SwiftUI
import UIKit

extension DebugTestOpsSheet {
    // MARK: - Tab 3: CP Auto Stress-Tester (#24)

    @ViewBuilder
    var cpStressTab: some View {
        let allThreeValid = cachedCPFastValid && cachedCPBruteValid && cachedCPGenValid
        let hasSSHMount = boundRemoteDirectory != nil

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Config Card
                VStack(alignment: .leading, spacing: 10) {
                    Label(L10n.tr("So khớp tự động CP Stress-Tester", "CP Auto Stress-Tester"), systemImage: "gauge")
                        .font(.system(size: 13.5, weight: .semibold))

                    Picker(L10n.tr("Ngôn ngữ thi đấu", "CP Language"), selection: $cpLanguage) {
                        ForEach(CPLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }
                    .pickerStyle(.segmented)

                    cpFileFieldRow(
                        label: L10n.tr("Lời giải tối ưu (Fast)", "Fast Solution"),
                        text: $cpFastPath,
                        isValid: cachedCPFastValid
                    )
                    cpFileFieldRow(
                        label: L10n.tr("Lời giải vét cạn (Brute)", "Brute-Force"),
                        text: $cpBrutePath,
                        isValid: cachedCPBruteValid
                    )
                    cpFileFieldRow(
                        label: L10n.tr("Trình sinh test (Generator)", "Random Generator"),
                        text: $cpGenPath,
                        isValid: cachedCPGenValid
                    )

                    Stepper(
                        value: $cpIterations,
                        in: 10...500,
                        step: 10
                    ) {
                        HStack {
                            Text(L10n.tr("Số test ngẫu nhiên", "Random Iterations"))
                                .font(.system(size: 13))
                            Spacer()
                            Text("\(cpIterations)")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundColor(.blue)
                        }
                    }

                    Button {
                        Task { await scaffoldBruteAndGeneratorAtomically() }
                    } label: {
                        HStack(spacing: 6) {
                            if isScaffoldingCP {
                                ProgressView()
                            } else {
                                Image(systemName: "wrench.and.screwdriver.fill")
                            }
                            Text(L10n.tr("Tạo mẫu gen & brute (Checkpoint nguyên tử)", "Scaffold gen & brute (Atomic Checkpoint)"))
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isScaffoldingCP || workspace.isApplyingAgentCheckpoint || !cachedCPBruteValid || !cachedCPGenValid)

                    HStack(spacing: 8) {
                        Button {
                            stressTask?.cancel()
                            stressTask = Task { @MainActor in
                                await runStressTestOnSSH()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if isRunningStress {
                                    ProgressView()
                                } else {
                                    Image(systemName: "play.fill")
                                }
                                Text(L10n.tr("Chạy Stress-Test qua SSH", "Run Auto Stress-Test"))
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRunningStress || !allThreeValid || !hasSSHMount)

                        Button {
                            showStressOfflinePaste.toggle()
                        } label: {
                            Label(L10n.tr("Offline", "Offline"), systemImage: "doc.text")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                    }

                    if !allThreeValid {
                        Text(L10n.tr(
                            "Cả 3 tệp phải nằm trong workspace, không phải symlink và không bị SecretGuard chặn.",
                            "All 3 files must be safe workspace-relative paths (non-symlink, SecretGuard clean)."
                        ))
                        .font(.caption2)
                        .foregroundColor(.orange)
                    } else if !hasSSHMount {
                        Text(L10n.tr(
                            "Mount workspace qua SSH VPS để biên dịch & so khớp trực tiếp, hoặc dán kết quả offline.",
                            "Mount this workspace via SSH VPS to compile & stress-test remotely, or paste output offline."
                        ))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Offline Paste Stress Output
                if showStressOfflinePaste {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.tr("Dán đầu ra Stress-Test để phân tích Counterexample", "Paste Stress-Test Output"))
                            .font(.system(size: 12.5, weight: .semibold))
                        TextEditor(text: $stressOfflinePasteText)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(minHeight: 85, maxHeight: 130)
                            .padding(4)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)

                        Button {
                            stressRawOutput = stressOfflinePasteText
                            stressReport = CPStressTestCore.parseStressTestOutput(
                                stressOfflinePasteText,
                                requestedIterations: cpIterations
                            )
                            errorNotice = nil
                            actionNotice = L10n.tr("Đã phân tích báo cáo Stress-Test offline.", "Parsed offline stress-test report.")
                        } label: {
                            Label(L10n.tr("Phân tích Kết quả", "Parse Output"), systemImage: "magnifyingglass")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(stressOfflinePasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }

                // Report Card
                if let report = stressReport {
                    cpStressReportCard(report)
                } else if !stressRawOutput.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Đầu ra Stress-Test gốc", "Raw Stress-Test Output"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(String(stressRawOutput.prefix(6000)))
                                .font(.system(size: 10.5, design: .monospaced))
                                .padding(8)
                        }
                        .frame(maxHeight: 140)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .cornerRadius(8)
                    }
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func cpFileFieldRow(label: String, text: Binding<String>, isValid: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Image(systemName: isValid ? "checkmark.circle.fill" : "exclamationmark.shield.fill")
                    .font(.system(size: 11))
                    .foregroundColor(isValid ? .green : .orange)
            }

            HStack(spacing: 6) {
                TextField(label, text: text)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)

                if !workspaceCandidateFiles.isEmpty {
                    Menu {
                        ForEach(workspaceCandidateFiles.prefix(40), id: \.self) { rel in
                            Button(rel) {
                                text.wrappedValue = rel
                            }
                        }
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 14))
                            .padding(7)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(7)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func cpStressReportCard(_ report: CPStressTestReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if report.allPassed {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundColor(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr(
                            "ĐẠT TOÀN BỘ \(report.passedIterations)/\(report.requestedIterations) TEST NGẪU NHIÊN!",
                            "ALL {0}/{1} RANDOM TESTS PASSED!", values: ["\(report.passedIterations)", "\(report.requestedIterations)"]))
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(.green)
                        Text(L10n.tr("Không tìm thấy phản ví dụ sai lệch giữa Fast và Brute.", "No counterexample mismatch found between Fast and Brute."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            } else if let compErr = report.compilerError {
                VStack(alignment: .leading, spacing: 6) {
                    Label(L10n.tr("Lỗi biên dịch / thực thi", "Compilation / Execution Error"), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.red)
                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(compErr)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.red)
                            .padding(8)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 160)
                    .background(Color.red.opacity(0.08))
                    .cornerRadius(8)
                }
            } else if let mismatch = report.mismatch {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(
                            L10n.tr("Tìm thấy Counterexample tại Test #\(mismatch.iteration)", "Counterexample Found at Test #{0}", values: ["\(mismatch.iteration)"]),
                            systemImage: "xmark.circle.fill"
                        )
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.red)
                        Spacer()
                        Text("\(report.passedIterations) OK")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(.orange)
                    }

                    // Counterexample Input + Copy Button
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(L10n.tr("Input phản ví dụ", "Counterexample Input"))
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Button {
                                UIPasteboard.general.string = mismatch.input
                                actionNotice = L10n.tr("Đã sao chép Input phản ví dụ.", "Copied counterexample input.")
                            } label: {
                                Label(L10n.tr("Copy Input", "Copy Input"), systemImage: "doc.on.doc")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        }

                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(mismatch.input.isEmpty ? "(empty)" : mismatch.input)
                                .font(.system(size: 11.5, design: .monospaced))
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 130)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                    }

                    // Side-by-side Expected vs Actual Diff Card
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("Expected (Brute)", "Expected (Brute)"))
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.green)
                            ScrollView(.horizontal, showsIndicators: true) {
                                Text(mismatch.expectedOutput.isEmpty ? "(empty)" : mismatch.expectedOutput)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.primary)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(minHeight: 72, maxHeight: 150)
                            .background(Color.green.opacity(0.1))
                            .cornerRadius(8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.green.opacity(0.35), lineWidth: 1)
                            )
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("Actual (Fast)", "Actual (Fast)"))
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.red)
                            ScrollView(.horizontal, showsIndicators: true) {
                                Text(mismatch.actualOutput.isEmpty ? "(empty)" : mismatch.actualOutput)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.primary)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(minHeight: 72, maxHeight: 150)
                            .background(Color.red.opacity(0.1))
                            .cornerRadius(8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.red.opacity(0.35), lineWidth: 1)
                            )
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    private func scaffoldBruteAndGeneratorAtomically() async {
        guard !isScaffoldingCP, !workspace.isApplyingAgentCheckpoint else { return }

        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)

        guard let bruteTarget = validatedRelativeTarget(cpBrutePath),
              let genTarget = validatedRelativeTarget(cpGenPath) else {
            errorNotice = L10n.tr(
                "Từ chối tạo mẫu: đường dẫn brute/gen không hợp lệ, là symlink hoặc bị SecretGuard chặn.",
                "Refused scaffold: brute/gen path is unsafe, a symbolic link, or blocked by SecretGuard."
            )
            refreshValidationCaches()
            return
        }
        guard bruteTarget.relativePath.lowercased() != genTarget.relativePath.lowercased() else {
            errorNotice = L10n.tr("Đường dẫn Brute và Generator phải khác nhau.", "Brute-force and Generator paths must be different.")
            return
        }

        // Refuse if any matching open tab is read-only large or requires disk review
        let targetCanonsLower: Set<String> = [
            bruteTarget.canonicalPath.lowercased(),
            genTarget.canonicalPath.lowercased()
        ]
        if let blockedTab = workspace.openTabs.first(where: {
            targetCanonsLower.contains(WorkspaceManager.canonicalPath($0.fileURL).lowercased())
                && ($0.isReadOnlyLargeFile || $0.requiresDiskReview)
        }) {
            errorNotice = L10n.tr(
                "Tệp \(blockedTab.title) đang chỉ đọc cỡ lớn hoặc chờ duyệt khôi phục.",
                "Open tab {0} is read-only or requires disk review.", values: ["\(blockedTab.title)"])
            return
        }

        // Persist open tabs before capturing disk baseline for atomic checkpoint validation.
        guard await workspace.saveAllTabsAsync() else {
            errorNotice = L10n.tr("Không thể lưu các tab đang mở trước khi tạo Checkpoint.", "Could not save open tabs before creating atomic checkpoint.")
            return
        }

        // Re-verify canonical targets and symlinks immediately before reading disk baselines.
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              let recheckedBrute = validatedRelativeTarget(bruteTarget.relativePath),
              let recheckedGen = validatedRelativeTarget(genTarget.relativePath) else {
            errorNotice = L10n.tr("Workspace đã thay đổi; đã hủy tạo mẫu.", "Workspace changed; aborted scaffold.")
            return
        }

        isScaffoldingCP = true
        errorNotice = nil
        defer { isScaffoldingCP = false }

        let bruteURL = recheckedBrute.url
        let bruteRel = recheckedBrute.relativePath
        let genURL = recheckedGen.url
        let genRel = recheckedGen.relativePath

        let readResult: Result<DebugTestOpsFileHelper.ScaffoldBaselines, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let brute = try DebugTestOpsFileHelper.readExistingUTF8TextAtomically(at: bruteURL, relativePath: bruteRel)
                let gen = try DebugTestOpsFileHelper.readExistingUTF8TextAtomically(at: genURL, relativePath: genRel)
                return .success(DebugTestOpsFileHelper.ScaffoldBaselines(bruteBefore: brute, genBefore: gen))
            } catch {
                return .failure(error)
            }
        }.value

        guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              !workspace.isApplyingAgentCheckpoint else {
            errorNotice = L10n.tr("Workspace đã thay đổi; đã hủy tạo mẫu.", "Workspace changed; aborted scaffold.")
            return
        }

        let bruteBefore: String?
        let genBefore: String?
        switch readResult {
        case .success(let baselines):
            bruteBefore = baselines.bruteBefore
            genBefore = baselines.genBefore
        case .failure(let error):
            errorNotice = error.localizedDescription
            return
        }

        let lang = cpLanguage
        let changes: [ProjectFileChange] = [
            ProjectFileChange(
                path: recheckedBrute.relativePath,
                before: bruteBefore,
                after: CPStressTestCore.starterBruteForceTemplate(for: lang)
            ),
            ProjectFileChange(
                path: recheckedGen.relativePath,
                before: genBefore,
                after: CPStressTestCore.starterGeneratorTemplate(for: lang)
            )
        ]

        do {
            try await projectAgent.applyVPSChanges(
                changes,
                label: "Scaffold CP brute & gen (\(lang.displayName))",
                workspace: workspace
            )
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot else { return }
            refreshWorkspaceCandidateFiles()
            refreshValidationCaches()
            actionNotice = L10n.tr(
                "Đã tạo \(recheckedBrute.relativePath) & \(recheckedGen.relativePath) an toàn với Checkpoint nguyên tử.",
                "Scaffolded {0} & {1} atomically with rollback checkpoint.", values: ["\(recheckedBrute.relativePath)", "\(recheckedGen.relativePath)"])
        } catch {
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot else { return }
            errorNotice = error.localizedDescription
        }
    }

    private func runStressTestOnSSH() async {
        guard let remoteDir = boundRemoteDirectory else {
            errorNotice = L10n.tr("Cần mount workspace qua SSH VPS để chạy Stress-Test.", "Mount this workspace via SSH VPS to run CP stress-test.")
            return
        }
        guard let fastTarget = validatedRelativeTarget(cpFastPath),
              let bruteTarget = validatedRelativeTarget(cpBrutePath),
              let genTarget = validatedRelativeTarget(cpGenPath) else {
            errorNotice = L10n.tr(
                "Đường dẫn Fast/Brute/Gen không hợp lệ, là symlink hoặc bị SecretGuard chặn.",
                "Fast/Brute/Gen path is unsafe, a symbolic link, or blocked by SecretGuard."
            )
            refreshValidationCaches()
            return
        }

        let distinctLower = Set([
            fastTarget.relativePath.lowercased(),
            bruteTarget.relativePath.lowercased(),
            genTarget.relativePath.lowercased()
        ])
        guard distinctLower.count == 3 else {
            errorNotice = L10n.tr(
                "3 tệp Fast, Brute và Generator phải khác nhau.",
                "Fast, Brute-force, and Generator paths must all be distinct."
            )
            return
        }

        let requestedIters = max(1, min(cpIterations, 500))
        guard let cmd = CPStressTestCore.buildStressTestCommand(
            language: cpLanguage,
            fastRelativePath: fastTarget.relativePath,
            bruteRelativePath: bruteTarget.relativePath,
            generatorRelativePath: genTarget.relativePath,
            iterations: requestedIters
        ) else {
            errorNotice = L10n.tr("Không thể tạo lệnh Stress-Test an toàn.", "Could not construct a safe stress-test command.")
            return
        }

        stressRunID &+= 1
        let runID = stressRunID
        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        isRunningStress = true
        errorNotice = nil
        defer {
            if stressRunID == runID {
                isRunningStress = false
                stressTask = nil
            }
        }

        await sshService.flushPendingSFTPWrites()
        guard !Task.isCancelled,
              stressRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch,
              sshService.isConnected else {
            return
        }

        let wrapped = "cd \(SSHWorkspaceService.shellQuote(remoteDir)) && (\(cmd))"
        let output = await sshService.executeCommandOnVPS(wrapped)

        guard !Task.isCancelled,
              stressRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch else {
            return
        }

        if Self.isSSHErrorOutput(output) {
            actionNotice = nil
            errorNotice = output
            return
        }

        stressRawOutput = output
        let report = CPStressTestCore.parseStressTestOutput(output, requestedIterations: requestedIters)
        stressReport = report
        if report.allPassed {
            actionNotice = L10n.tr(
                "Stress-Test ĐẠT \(report.passedIterations)/\(report.requestedIterations) bộ test!",
                "Stress-Test PASSED {0}/{1} cases!", values: ["\(report.passedIterations)", "\(report.requestedIterations)"])
        } else if let mismatch = report.mismatch {
            actionNotice = L10n.tr(
                "Phát hiện Counterexample tại test #\(mismatch.iteration).",
                "Found counterexample on test #{0}.", values: ["\(mismatch.iteration)"])
        }
    }
}
