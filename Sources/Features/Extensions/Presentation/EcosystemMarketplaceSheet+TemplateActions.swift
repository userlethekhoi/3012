import Darwin
import Foundation
import Photos
import SwiftUI
import UIKit

extension EcosystemMarketplaceSheet {
    // MARK: - Actions: Tab 1 Cloud Linux Sandbox (#40)

    private func resolveSandboxToken() -> String {
        let draft = sandboxTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !draft.isEmpty {
            return draft
        }
        return (KeychainVault.loadString(forKey: Self.sandboxKeychainKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func saveSandboxTokenAndConfig() {
        persistSandboxNonSecretConfig()
        let draft = sandboxTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else {
            errorNotice = L10n.tr("Nhập Broker Bearer Token trước khi lưu.", "Enter a Broker Bearer Token before saving.")
            return
        }
        guard !ecosystemContainsControlOrNewline(draft), draft.count <= 4096 else {
            errorNotice = L10n.tr("Token chứa ký tự điều khiển không hợp lệ.", "Token contains invalid control characters.")
            return
        }
        KeychainVault.saveString(draft, forKey: Self.sandboxKeychainKey)
        sandboxTokenDraft = ""
        hasStoredSandboxToken = true
        errorNotice = nil
        actionNotice = L10n.tr("Đã lưu Sandbox Token vào iOS Keychain.", "Saved Sandbox Token to iOS Keychain.")
    }

    func clearSandboxToken() {
        KeychainVault.delete(forKey: Self.sandboxKeychainKey)
        sandboxTokenDraft = ""
        hasStoredSandboxToken = false
        errorNotice = nil
        actionNotice = L10n.tr("Đã xóa Sandbox Token khỏi Keychain.", "Cleared Sandbox Token from Keychain.")
    }

    func validateSandboxRequestInputs(
        requireRegion: Bool,
        brokerURLOverride: String? = nil,
        regionOverride: String? = nil
    ) -> Bool {
        let brokerURL = brokerURLOverride ?? sandboxBrokerURL
        guard CloudSandboxConnectorCore.buildEndpointURL(baseURL: brokerURL, pathSuffix: "/v1/sandboxes") != nil else {
            errorNotice = L10n.tr("Broker URL phải là HTTPS công khai hợp lệ.", "Broker URL must be a valid public HTTPS URL.")
            return false
        }
        let token = resolveSandboxToken()
        guard !token.isEmpty, !ecosystemContainsControlOrNewline(token), token.count <= 4096 else {
            errorNotice = L10n.tr("Cần Bearer Token hợp lệ (lưu trong Keychain).", "A valid Bearer Token is required.")
            return false
        }
        if requireRegion {
            let cleanRegion = (regionOverride ?? sandboxRegion).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard CloudSandboxConnectorCore.isValidRegion(cleanRegion) else {
                errorNotice = L10n.tr("Region không hợp lệ (ví dụ: us-east, eu-west, sg-1).", "Invalid region format (e.g. us-east, eu-west, sg-1).")
                return false
            }
        }
        return true
    }

    func listSandboxes() {
        persistSandboxNonSecretConfig()
        let boundBroker = sandboxBrokerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validateSandboxRequestInputs(requireRegion: false, brokerURLOverride: boundBroker),
              let urlString = CloudSandboxConnectorCore.buildEndpointURL(baseURL: boundBroker, pathSuffix: "/v1/sandboxes") else {
            return
        }
        let token = resolveSandboxToken()

        sandboxOpTask?.cancel()
        sandboxOpRunID &+= 1
        let runID = sandboxOpRunID
        isRunningSandboxOp = true
        errorNotice = nil
        actionNotice = nil

        sandboxOpTask = Task { @MainActor in
            defer {
                if sandboxOpRunID == runID {
                    isRunningSandboxOp = false
                    sandboxOpTask = nil
                }
            }
            do {
                let (_, data) = try await EcosystemHTTPClient.sendRequest(
                    urlString: urlString,
                    method: "GET",
                    headers: [
                        "Authorization": "Bearer \(token)",
                        "Accept": "application/json"
                    ]
                )
                guard !Task.isCancelled, sandboxOpRunID == runID else { return }
                guard let sessions = CloudSandboxConnectorCore.parseSandboxListStrict(data) else {
                    errorNotice = L10n.tr(
                        "Phản hồi danh sách Sandbox không phải JSON hợp lệ (có thể bị captive portal chặn). Đã giữ nguyên danh sách hiện tại.",
                        "Sandbox list response was not valid broker JSON (possible captive portal). Existing sessions preserved."
                    )
                    return
                }
                sessionsBrokerURL = boundBroker
                sandboxSessions = sessions
                if selectedSandboxID == nil || !sessions.contains(where: { $0.id == selectedSandboxID }) {
                    selectedSandboxID = sessions.first?.id
                }
                actionNotice = L10n.tr("Đã tải \(sessions.count) phiên Cloud Sandbox.", "Loaded {0} active Cloud Sandbox session(s).", values: ["\(sessions.count)"])
            } catch {
                if !Task.isCancelled && sandboxOpRunID == runID {
                    errorNotice = error.localizedDescription
                }
            }
        }
    }

    func provisionSandbox(_ request: PendingSandboxProvision) {
        guard validateSandboxRequestInputs(
            requireRegion: true,
            brokerURLOverride: request.brokerURL,
            regionOverride: request.region
        ),
              let urlString = CloudSandboxConnectorCore.buildEndpointURL(baseURL: request.brokerURL, pathSuffix: "/v1/sandboxes"),
              let body = CloudSandboxConnectorCore.buildProvisionPayload(
                template: request.template,
                region: request.region,
                ttlMinutes: request.ttlMinutes
              ) else {
            return
        }
        let token = resolveSandboxToken()

        sandboxOpTask?.cancel()
        sandboxOpRunID &+= 1
        let runID = sandboxOpRunID
        isRunningSandboxOp = true
        errorNotice = nil
        actionNotice = nil

        sandboxOpTask = Task { @MainActor in
            defer {
                if sandboxOpRunID == runID {
                    isRunningSandboxOp = false
                    sandboxOpTask = nil
                }
            }
            do {
                let (_, data) = try await EcosystemHTTPClient.sendRequest(
                    urlString: urlString,
                    method: "POST",
                    headers: [
                        "Authorization": "Bearer \(token)",
                        "Accept": "application/json",
                        "Content-Type": "application/json"
                    ],
                    body: body
                )
                guard !Task.isCancelled, sandboxOpRunID == runID else { return }
                if let created = CloudSandboxConnectorCore.parseSandboxSession(data) {
                    if !sessionsBrokerURL.isEmpty && sessionsBrokerURL != request.brokerURL {
                        sandboxSessions = []
                    }
                    sessionsBrokerURL = request.brokerURL
                    sandboxSessions.removeAll { $0.id == created.id }
                    sandboxSessions.insert(created, at: 0)
                    selectedSandboxID = created.id
                    actionNotice = L10n.tr("Đã khởi tạo Sandbox \(created.id)!", "Provisioned Sandbox {0}!", values: ["\(created.id)"])
                } else {
                    errorNotice = L10n.tr("Broker trả dữ liệu phiên Sandbox không hợp lệ.", "Broker returned an invalid sandbox payload.")
                }
            } catch {
                if !Task.isCancelled && sandboxOpRunID == runID {
                    errorNotice = error.localizedDescription
                }
            }
        }
    }

    func execInSandbox(sandboxID: String) {
        let boundBroker = sessionsBrokerURL.isEmpty
            ? sandboxBrokerURL.trimmingCharacters(in: .whitespacesAndNewlines)
            : sessionsBrokerURL
        guard validateSandboxRequestInputs(requireRegion: false, brokerURLOverride: boundBroker) else {
            return
        }
        guard CloudSandboxConnectorCore.isValidSandboxID(sandboxID),
              let urlString = CloudSandboxConnectorCore.buildEndpointURL(
                baseURL: boundBroker,
                pathSuffix: "/v1/sandboxes/\(sandboxID)/exec"
              ) else {
            errorNotice = L10n.tr("Sandbox ID hoặc Broker URL không hợp lệ.", "Invalid Sandbox ID or Broker URL.")
            return
        }
        guard let body = CloudSandboxConnectorCore.buildExecPayload(
            command: sandboxCommand,
            timeoutSeconds: sandboxExecTimeout
        ) else {
            errorNotice = L10n.tr("Lệnh không hợp lệ (rỗng, quá 8 KB hoặc chứa NUL).", "Invalid command (empty, exceeds 8 KB, or contains NUL).")
            return
        }
        let token = resolveSandboxToken()
        let reqTimeout = TimeInterval(sandboxExecTimeout + 15)
        let resTimeout = TimeInterval(sandboxExecTimeout + 30)

        sandboxOpTask?.cancel()
        sandboxOpRunID &+= 1
        let runID = sandboxOpRunID
        isRunningSandboxOp = true
        errorNotice = nil
        actionNotice = nil

        sandboxOpTask = Task { @MainActor in
            defer {
                if sandboxOpRunID == runID {
                    isRunningSandboxOp = false
                    sandboxOpTask = nil
                }
            }
            do {
                let (_, data) = try await EcosystemHTTPClient.sendRequest(
                    urlString: urlString,
                    method: "POST",
                    headers: [
                        "Authorization": "Bearer \(token)",
                        "Accept": "application/json",
                        "Content-Type": "application/json"
                    ],
                    body: body,
                    requestTimeout: reqTimeout,
                    resourceTimeout: resTimeout
                )
                guard !Task.isCancelled, sandboxOpRunID == runID else { return }
                if let parsed = CloudSandboxConnectorCore.parseExecResult(data) {
                    lastExecResult = parsed
                    actionNotice = L10n.tr("Lệnh hoàn tất (exit \(parsed.exitCode), \(parsed.durationMs)ms).", "Command finished (exit {0}, {1}ms).", values: ["\(parsed.exitCode)", "\(parsed.durationMs)"])
                } else {
                    errorNotice = L10n.tr("Không đọc được kết quả /exec từ broker.", "Could not parse /exec response payload.")
                }
            } catch {
                if !Task.isCancelled && sandboxOpRunID == runID {
                    errorNotice = error.localizedDescription
                }
            }
        }
    }

    func destroySandbox(_ request: PendingSandboxDestroy) {
        let session = request.session
        guard CloudSandboxConnectorCore.isValidSandboxID(session.id),
              validateSandboxRequestInputs(requireRegion: false, brokerURLOverride: request.brokerURL),
              let urlString = CloudSandboxConnectorCore.buildEndpointURL(
                baseURL: request.brokerURL,
                pathSuffix: "/v1/sandboxes/\(session.id)"
              ) else {
            return
        }
        let token = resolveSandboxToken()

        sandboxOpTask?.cancel()
        sandboxOpRunID &+= 1
        let runID = sandboxOpRunID
        isRunningSandboxOp = true
        errorNotice = nil
        actionNotice = nil

        sandboxOpTask = Task { @MainActor in
            defer {
                if sandboxOpRunID == runID {
                    isRunningSandboxOp = false
                    sandboxOpTask = nil
                }
            }
            do {
                _ = try await EcosystemHTTPClient.sendRequest(
                    urlString: urlString,
                    method: "DELETE",
                    headers: [
                        "Authorization": "Bearer \(token)",
                        "Accept": "application/json"
                    ]
                )
                guard !Task.isCancelled, sandboxOpRunID == runID else { return }
                sandboxSessions.removeAll { $0.id == session.id }
                if selectedSandboxID == session.id {
                    selectedSandboxID = sandboxSessions.first?.id
                }
                actionNotice = L10n.tr("Đã hủy phiên Sandbox \(session.id).", "Destroyed Sandbox {0}.", values: ["\(session.id)"])
            } catch {
                if !Task.isCancelled && sandboxOpRunID == runID {
                    errorNotice = error.localizedDescription
                }
            }
        }
    }
}
