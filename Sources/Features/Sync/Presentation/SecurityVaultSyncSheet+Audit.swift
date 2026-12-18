import Darwin
import Foundation
import SwiftUI
import UIKit

extension SecurityVaultSyncSheet {
    // MARK: - Actions: Tab 2 OSV.dev CVE Auditor (#33)

    func discoverWorkspaceManifests() {
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        manifestDiscoverTask?.cancel()
        manifestDiscoverRunID &+= 1
        let runID = manifestDiscoverRunID
        isDiscoveringManifests = true
        errorNotice = nil
        actionNotice = nil

        manifestDiscoverTask = Task {
            let detached = Task.detached(priority: .userInitiated) {
                SecurityVaultScannerHelper.discoverManifests(root: capturedRoot, rootCanon: capturedRootCanon)
            }
            let outcome = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  manifestDiscoverRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }

            isDiscoveringManifests = false
            manifestDiscoverTask = nil
            discoveredManifestPaths = outcome.manifestPaths
            parsedDependencies = outcome.dependencies
            dependenciesAreFromWorkspace = true
            cveVulnerabilities = []
            hasRunCVEAudit = false

            if outcome.manifestPaths.isEmpty {
                actionNotice = L10n.tr(
                    "Không tìm thấy tệp manifest (package.json, requirements.txt, Cargo.toml, Package.resolved, go.mod).",
                    "No supported dependency manifests found in this workspace."
                )
            } else {
                actionNotice = L10n.tr(
                    "Đã phân tích \(outcome.dependencies.count) thư viện từ \(outcome.manifestPaths.count) manifest.",
                    "Parsed \(outcome.dependencies.count) dependencies from \(outcome.manifestPaths.count) manifest(s)."
                )
            }
        }
    }

    func parseOfflinePastedManifest() {
        let raw = offlineManifestText
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let kind = offlineManifestKind
        let specs = DependencyAuditCore.parseManifest(
            filename: kind.rawValue,
            content: raw,
            sourceFile: "pasted/\(kind.rawValue)"
        )
        discoveredManifestPaths = specs.isEmpty ? [] : ["pasted/\(kind.rawValue)"]
        parsedDependencies = specs
        dependenciesAreFromWorkspace = false
        cveVulnerabilities = []
        hasRunCVEAudit = false
        errorNotice = nil
        actionNotice = L10n.tr(
            "Đã phân tích offline \(specs.count) thư viện từ \(kind.rawValue).",
            "Parsed \(specs.count) dependencies offline from \(kind.rawValue)."
        )
    }

    func runOSVCVEAudit() {
        let deps = Array(parsedDependencies.prefix(250))
        guard !deps.isEmpty,
              let body = DependencyAuditCore.buildOSVQueryBatchBody(dependencies: deps, maxBatchSize: 250),
              let url = URL(string: DependencyAuditCore.osvQueryBatchURLString),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == DependencyAuditCore.osvAllowedHost else {
            errorNotice = L10n.tr("Không có thư viện hợp lệ để kiểm tra OSV.dev.", "No valid dependencies to audit.")
            return
        }

        let capturedRootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let isFromWorkspace = dependenciesAreFromWorkspace
        cveAuditTask?.cancel()
        cveAuditRunID &+= 1
        let runID = cveAuditRunID
        isAuditingCVEs = true
        errorNotice = nil
        actionNotice = nil

        cveAuditTask = Task {
            do {
                let outcome = try await SecurityVaultScannerHelper.auditOSVBatchWithHydration(
                    url: url,
                    body: body,
                    dependencies: deps
                )
                guard !Task.isCancelled, cveAuditRunID == runID else { return }
                if isFromWorkspace && WorkspaceManager.canonicalPath(workspace.rootURL) != capturedRootCanon {
                    return
                }
                isAuditingCVEs = false
                cveAuditTask = nil

                switch outcome {
                case .httpError(let statusCode):
                    errorNotice = L10n.tr(
                        "OSV.dev trả về lỗi HTTP \(statusCode).",
                        "OSV.dev returned HTTP \(statusCode)."
                    )
                case .invalidPayload:
                    errorNotice = L10n.tr(
                        "Phản hồi từ OSV.dev không hợp lệ (có thể mạng đang bị chặn hoặc captive portal).",
                        "Invalid OSV.dev JSON response (possible proxy or captive portal)."
                    )
                case .responseTooLarge(let limitBytes):
                    errorNotice = L10n.tr(
                        "Phản hồi từ OSV.dev vượt giới hạn an toàn (\(limitBytes / 1024) KiB).",
                        "OSV.dev response exceeded safe size ceiling (\(limitBytes / 1024) KiB)."
                    )
                case .success(let vulns):
                    cveVulnerabilities = vulns
                    hasRunCVEAudit = true
                    if vulns.isEmpty {
                        actionNotice = L10n.tr(
                            "Kiểm toán OSV.dev hoàn tất — 0 CVE cho \(deps.count) thư viện.",
                            "OSV.dev audit complete — 0 vulnerabilities across \(deps.count) dependencies."
                        )
                    } else {
                        errorNotice = L10n.tr(
                            "OSV.dev phát hiện \(vulns.count) lỗ hổng bảo mật!",
                            "OSV.dev reported \(vulns.count) vulnerability advisories!"
                        )
                    }
                }
            } catch {
                guard !Task.isCancelled, cveAuditRunID == runID else { return }
                isAuditingCVEs = false
                cveAuditTask = nil
                errorNotice = L10n.tr(
                    "Lỗi kết nối OSV.dev: \(error.localizedDescription)",
                    "OSV.dev request failed: \(error.localizedDescription)"
                )
            }
        }
    }
}
