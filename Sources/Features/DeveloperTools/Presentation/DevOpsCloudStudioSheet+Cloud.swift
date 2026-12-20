import Darwin
import Foundation
import Network
import SwiftUI
import UIKit

extension DevOpsCloudStudioSheet {
    // MARK: - TAB 3: Cloud Deploy Connectors (#28)

    var cloudDeployTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker(L10n.tr("Nhà cung cấp đám mây", "Cloud Provider"), selection: $cloudProvider) {
                        ForEach(CloudDeployProvider.allCases) { provider in
                            Text(provider == .cloudflarePages ? "Cloudflare" : provider.displayName).tag(provider)
                        }
                    }
                    .pickerStyle(.menu)

                    Text("HTTPS API: \(cloudProvider.allowedAPIHost)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(.secondary)

                    TextField(
                        cloudProvider == .render ? "Service ID (srv-...)" : "Project ID / Name",
                        text: $cloudProjectID
                    )
                    .font(.system(size: 12.5, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .textFieldStyle(.roundedBorder)

                    if cloudProvider == .cloudflarePages || cloudProvider == .vercel {
                        TextField(
                            cloudProvider.requiresAccountID ? "Account ID (Required)" : "Team ID (Optional)",
                            text: $cloudAccountID
                        )
                        .font(.system(size: 12.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)
                    }

                    SecureField(
                        L10n.tr("API Token (chỉ lưu Keychain)", "API Token (Keychain only)"),
                        text: $cloudTokenInput
                    )
                    .font(.system(size: 12.5, design: .monospaced))
                    .textFieldStyle(.roundedBorder)

                    SecureField(
                        L10n.tr("Deploy Hook URL https://... (tùy chọn, Keychain)", "Deploy Hook URL https://... (optional, Keychain)"),
                        text: $cloudHookURLInput
                    )
                    .font(.system(size: 12.5, design: .monospaced))
                    .textFieldStyle(.roundedBorder)

                    HStack(spacing: 8) {
                        Button {
                            saveCloudSecretsToKeychain()
                        } label: {
                            Label(L10n.tr("Lưu Keychain", "Save Secrets"), systemImage: "key.fill")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)

                        if cloudHasStoredSecret {
                            Button(role: .destructive) {
                                clearCloudSecretsFromKeychain()
                            } label: {
                                Label(L10n.tr("Xóa Secret", "Clear Secret"), systemImage: "trash")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    HStack(spacing: 10) {
                        Button {
                            fetchCloudDeployments()
                        } label: {
                            HStack(spacing: 5) {
                                if isRunningCloud {
                                    ProgressView().scaleEffect(0.75)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text(L10n.tr("Tải Deployments", "Fetch Deployments"))
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isRunningCloud)

                        Button {
                            let token = cloudTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            let project = cloudProjectID.trimmingCharacters(in: .whitespacesAndNewlines)
                            let account = cloudAccountID.trimmingCharacters(in: .whitespacesAndNewlines)
                            let hook = cloudHookURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            let provider = cloudProvider
                            guard let spec = CloudDeployCore.buildTriggerDeployRequest(
                                provider: provider,
                                token: token,
                                projectID: project,
                                accountID: account.isEmpty ? nil : account,
                                deployHookURL: hook.isEmpty ? nil : hook
                            ) else {
                                errorNotice = L10n.tr(
                                    "Thiếu hoặc sai định dạng Token/Project ID hoặc Deploy Hook HTTPS.",
                                    "Missing or invalid Token/Project ID or public HTTPS Deploy Hook URL."
                                )
                                return
                            }
                            let expectedHost = spec.url.host?.lowercased() ?? provider.allowedAPIHost
                            requestConfirmation(.cloudTriggerDeploy(provider: provider, spec: spec, expectedHost: expectedHost))
                        } label: {
                            Label(L10n.tr("Trigger Deploy", "Trigger Deploy"), systemImage: "icloud.and.arrow.up")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRunningCloud)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // Deployment Records
                if cloudDeployments.isEmpty {
                    Text(L10n.tr(
                        "Nhập Project ID và API Token để xem lịch sử triển khai hoặc kích hoạt bản build mới qua HTTPS.",
                        "Enter your Project ID and API Token to inspect deployment history or trigger a new deploy over HTTPS."
                    ))
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .cornerRadius(12)
                } else {
                    VStack(spacing: 10) {
                        ForEach(cloudDeployments) { record in
                            cloudDeploymentRow(record)
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    private func cloudDeploymentRow(_ record: CloudDeploymentRecord) -> some View {
        let lowerStatus = record.status.lowercased()
        let statusColor: Color = (lowerStatus.contains("success") || lowerStatus == "ready" || lowerStatus == "live")
            ? .green
            : ((lowerStatus.contains("fail") || lowerStatus.contains("error") || lowerStatus.contains("cancel")) ? .red : .orange)

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(record.status.uppercased())
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .foregroundColor(statusColor)
                    .background(statusColor.opacity(0.16))
                    .cornerRadius(5)

                Text(record.environment)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)

                Spacer()

                Text(record.createdAtText)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            if let msg = record.commitMessage, !msg.isEmpty {
                Text(msg)
                    .font(.system(size: 12.5))
                    .lineLimit(2)
            }

            HStack {
                Text(String(record.id.prefix(20)))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                Spacer()
                if let urlStr = record.previewURL,
                   CloudDeployCore.isSafePublicHTTPSURL(urlStr),
                   let previewURL = URL(string: urlStr) {
                    Button {
                        guard !appInteractions.isLocked() else { return }
                        UIApplication.shared.open(previewURL)
                    } label: {
                        Label(L10n.tr("Mở Preview", "Open Preview"), systemImage: "safari")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .disabled(vault.isLocked)
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground))
        .cornerRadius(12)
    }

    func loadCloudSecretsFromKeychain(for provider: CloudDeployProvider) {
        let token = KeychainVault.loadString(forKey: DevOpsCloudStudioSheet.cloudTokenKeychainKey(for: provider)) ?? ""
        let hook = KeychainVault.loadString(forKey: DevOpsCloudStudioSheet.cloudHookKeychainKey(for: provider)) ?? ""
        cloudTokenInput = token
        cloudHookURLInput = hook
        cloudHasStoredSecret = !token.isEmpty || !hook.isEmpty
    }

    private func saveCloudSecretsToKeychain() {
        let token = cloudTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let hook = cloudHookURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokenKey = DevOpsCloudStudioSheet.cloudTokenKeychainKey(for: cloudProvider)
        let hookKey = DevOpsCloudStudioSheet.cloudHookKeychainKey(for: cloudProvider)

        if !hook.isEmpty && !CloudDeployCore.isSafePublicHTTPSURL(hook) {
            errorNotice = L10n.tr(
                "Deploy Hook URL phải là HTTPS công khai hợp lệ (từ chối HTTP/localhost/mạng nội bộ).",
                "Deploy Hook URL must be a valid public HTTPS URL (HTTP/localhost/private hosts rejected)."
            )
            return
        }

        if token.isEmpty {
            KeychainVault.delete(forKey: tokenKey)
        } else {
            KeychainVault.saveString(token, forKey: tokenKey)
        }
        if hook.isEmpty {
            KeychainVault.delete(forKey: hookKey)
        } else {
            KeychainVault.saveString(hook, forKey: hookKey)
        }
        cloudHasStoredSecret = !token.isEmpty || !hook.isEmpty
        errorNotice = nil
        actionNotice = L10n.tr(
            "Đã lưu thông tin bảo mật \(cloudProvider.displayName) trong Keychain.",
            "Saved {0} secrets in Keychain.", values: ["\(cloudProvider.displayName)"])
    }

    private func clearCloudSecretsFromKeychain() {
        KeychainVault.delete(forKey: DevOpsCloudStudioSheet.cloudTokenKeychainKey(for: cloudProvider))
        KeychainVault.delete(forKey: DevOpsCloudStudioSheet.cloudHookKeychainKey(for: cloudProvider))
        cloudTokenInput = ""
        cloudHookURLInput = ""
        cloudHasStoredSecret = false
        actionNotice = L10n.tr(
            "Đã xóa API Token & Deploy Hook khỏi Keychain.",
            "Cleared API Token & Deploy Hook from Keychain."
        )
    }

    private func performCloudAPIRequest(_ spec: CloudAPIRequestSpec, expectedHost: String) async throws -> (Int, Data) {
        guard CloudDeployCore.isSafePublicHTTPSURL(spec.url.absoluteString),
              let initialHost = spec.url.host,
              !initialHost.isEmpty else {
            throw NSError(
                domain: "DevOpsCloudStudioSheet",
                code: 403,
                userInfo: [
                    NSLocalizedDescriptionKey: L10n.tr(
                        "URL API không hợp lệ hoặc bị chặn bởi SSRF Guard.",
                        "API URL is invalid or blocked by SSRF Guard."
                    )
                ]
            )
        }
        let initialPort = spec.url.port ?? 443
        let resolvedPublic = await Task.detached(priority: .userInitiated) {
            CloudAPIRedirectSanitizer.resolveAndValidatePublicHost(initialHost, port: initialPort)
        }.value
        try Task.checkCancellation()
        guard resolvedPublic else {
            throw NSError(
                domain: "DevOpsCloudStudioSheet",
                code: 403,
                userInfo: [
                    NSLocalizedDescriptionKey: L10n.tr(
                        "Tên miền '\(initialHost)' phân giải về IP không công khai (bị chặn bởi SSRF DNS Guard).",
                        "Host '{0}' resolved to a non-public IP address (blocked by SSRF DNS Guard).", values: ["\(initialHost)"])
                ]
            )
        }

        let maxResponseBytes = 2 * 1024 * 1024
        let sanitizer = CloudAPIRedirectSanitizer(allowedHost: expectedHost)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 25
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: config, delegate: sanitizer, delegateQueue: nil)
        var completedNormally = false
        defer {
            if completedNormally {
                session.finishTasksAndInvalidate()
            } else {
                session.invalidateAndCancel()
            }
        }

        var request = URLRequest(url: spec.url)
        request.httpMethod = spec.method
        request.httpBody = spec.body
        for (headerKey, headerVal) in spec.headers {
            request.setValue(headerVal, forHTTPHeaderField: headerKey)
        }

        let (asyncBytes, response) = try await session.bytes(for: request)
        if let finalURL = response.url?.absoluteString,
           !CloudDeployCore.isSafePublicHTTPSURL(finalURL) {
            asyncBytes.task.cancel()
            throw NSError(
                domain: "DevOpsCloudStudioSheet",
                code: 403,
                userInfo: [
                    NSLocalizedDescriptionKey: L10n.tr(
                        "Chuyển hướng tới URL không hợp lệ (bị chặn bởi SSRF Guard).",
                        "Redirected to an unsafe URL (blocked by SSRF Guard)."
                    )
                ]
            )
        }
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        if response.expectedContentLength > Int64(maxResponseBytes) {
            asyncBytes.task.cancel()
            throw NSError(
                domain: "DevOpsCloudStudioSheet",
                code: 413,
                userInfo: [NSLocalizedDescriptionKey: "Response exceeds 2 MiB limit"]
            )
        }

        var data = Data()
        data.reserveCapacity(min(maxResponseBytes, 65_536))
        for try await byte in asyncBytes {
            try Task.checkCancellation()
            if data.count >= maxResponseBytes {
                asyncBytes.task.cancel()
                throw NSError(
                    domain: "DevOpsCloudStudioSheet",
                    code: 413,
                    userInfo: [NSLocalizedDescriptionKey: "Response exceeds 2 MiB limit"]
                )
            }
            data.append(byte)
        }

        try Task.checkCancellation()
        let metricsVerified = await sanitizer.waitForMetricsIfNeeded()
        if !metricsVerified || sanitizer.didConnectToNonPublicIP {
            let blockedTarget = sanitizer.blockedPeerIP ?? initialHost
            throw NSError(
                domain: "DevOpsCloudStudioSheet",
                code: 403,
                userInfo: [
                    NSLocalizedDescriptionKey: L10n.tr(
                        "Đã chặn kết nối tới địa chỉ IP không công khai hoặc chưa xác minh (\(blockedTarget)).",
                        "Blocked connection to non-public or unverified peer IP ({0}).", values: ["\(blockedTarget)"])
                ]
            )
        }

        completedNormally = true
        return (statusCode, data)
    }

    private func fetchCloudDeployments() {
        let token = cloudTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let project = cloudProjectID.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = cloudAccountID.trimmingCharacters(in: .whitespacesAndNewlines)
        let provider = cloudProvider

        guard let spec = CloudDeployCore.buildListDeploymentsRequest(
            provider: provider,
            token: token,
            projectID: project,
            accountID: account.isEmpty ? nil : account
        ) else {
            errorNotice = L10n.tr(
                "Thiếu hoặc sai định dạng Token / Project ID\(provider.requiresAccountID ? " / Account ID" : "").",
                "Missing or invalid Token / Project ID{0}.", values: ["\(provider.requiresAccountID ? " / Account ID" : "")"])
            return
        }

        cloudTask?.cancel()
        cloudTask = nil
        cloudRunID &+= 1
        let runID = cloudRunID
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isRunningCloud = true
        errorNotice = nil

        cloudTask = Task {
            do {
                let (status, data) = try await performCloudAPIRequest(spec, expectedHost: provider.allowedAPIHost)
                guard !Task.isCancelled, runID == cloudRunID, capturedRoot == workspace.rootURL.standardizedFileURL else { return }
                cloudTask = nil
                isRunningCloud = false
                guard (200...299).contains(status) else {
                    errorNotice = "HTTP \(status) — \(provider.displayName)"
                    return
                }
                let records = CloudDeployCore.parseDeployments(data, provider: provider)
                cloudDeployments = records
                actionNotice = L10n.tr(
                    "Đã tải \(records.count) bản deploy từ \(provider.displayName).",
                    "Loaded {0} deployment(s) from {1}.", values: ["\(records.count)", "\(provider.displayName)"])
            } catch {
                guard !Task.isCancelled, runID == cloudRunID, capturedRoot == workspace.rootURL.standardizedFileURL else { return }
                cloudTask = nil
                isRunningCloud = false
                errorNotice = error.localizedDescription
            }
        }
    }

    func executeCloudTriggerDeploy(
        provider: CloudDeployProvider,
        spec: CloudAPIRequestSpec,
        expectedHost: String
    ) {
        cloudTask?.cancel()
        cloudTask = nil
        cloudRunID &+= 1
        let runID = cloudRunID
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isRunningCloud = true
        errorNotice = nil

        cloudTask = Task {
            do {
                let (status, _) = try await performCloudAPIRequest(spec, expectedHost: expectedHost)
                guard !Task.isCancelled, runID == cloudRunID, capturedRoot == workspace.rootURL.standardizedFileURL else { return }
                cloudTask = nil
                isRunningCloud = false
                if (200...299).contains(status) {
                    actionNotice = L10n.tr(
                        "Đã kích hoạt deploy \(provider.displayName) (HTTP \(status)).",
                        "Triggered {0} deploy (HTTP {1}).", values: ["\(provider.displayName)", "\(status)"])
                } else {
                    errorNotice = "Deploy trigger failed: HTTP \(status)"
                }
            } catch {
                guard !Task.isCancelled, runID == cloudRunID, capturedRoot == workspace.rootURL.standardizedFileURL else { return }
                cloudTask = nil
                isRunningCloud = false
                errorNotice = error.localizedDescription
            }
        }
    }
}
