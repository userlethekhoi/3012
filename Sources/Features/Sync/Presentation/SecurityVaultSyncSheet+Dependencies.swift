import Darwin
import Foundation
import SwiftUI
import UIKit

extension SecurityVaultSyncSheet {
    // MARK: - Tab 2: OSV.dev CVE Auditor (#33)

    var cveAuditorTab: some View {
        let groupedByEcosystem = Dictionary(grouping: parsedDependencies, by: \.ecosystem)
        let activeEcosystems = DependencyEcosystem.allCases.filter { !(groupedByEcosystem[$0] ?? []).isEmpty }

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "ant.fill")
                            .foregroundColor(.purple)
                        Text(L10n.tr("Kiểm toán CVE Thư viện (OSV.dev)", "Dependency CVE Auditor (OSV.dev)"))
                            .font(.system(size: 13, weight: .bold))
                    }

                    Text(L10n.tr(
                        "Tự động đọc package.json, requirements.txt, Cargo.toml, Package.resolved, go.mod và tra cứu lỗ hổng qua API công khai api.osv.dev (HTTPS).",
                        "Discovers package.json, requirements.txt, Cargo.toml, Package.resolved & go.mod and audits versions via HTTPS api.osv.dev."
                    ))
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)

                    HStack(spacing: 8) {
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            discoverWorkspaceManifests()
                        } label: {
                            if isDiscoveringManifests {
                                ProgressView().scaleEffect(0.75)
                            } else {
                                Image(systemName: "doc.text")
                            }
                            Text(L10n.tr("Quét Manifest", "Find Manifests"))
                        }
                        .disabled(isDiscoveringManifests || isAuditingCVEs)

                        IDEPillButton(prominence: .prominent, tint: .purple) {
                            runOSVCVEAudit()
                        } label: {
                            if isAuditingCVEs {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "checkmark.shield.fill")
                            }
                            Text(L10n.tr("Kiểm tra OSV.dev", "Audit via OSV.dev"))
                        }
                        .disabled(parsedDependencies.isEmpty || isAuditingCVEs)

                        Spacer()
                    }

                    Button {
                        showOfflinePasteArea.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: showOfflinePasteArea ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                            Text(L10n.tr("Dán Manifest thủ công (Offline Parser)", "Paste Manifest Manually (Offline Parser)"))
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundColor(.accentColor)
                    }
                    .buttonStyle(.plain)

                    if showOfflinePasteArea {
                        VStack(alignment: .leading, spacing: 8) {
                            Picker(L10n.tr("Loại tệp kê khai", "Manifest Type"), selection: $offlineManifestKind) {
                                ForEach(OfflineManifestKind.allCases) { kind in
                                    Text(kind.rawValue).tag(kind)
                                }
                            }
                            .pickerStyle(.menu)

                            TextEditor(text: $offlineManifestText)
                                .font(.system(size: 11.5, design: .monospaced))
                                .frame(height: 110)
                                .padding(4)
                                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                .cornerRadius(8)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(Color.secondary.opacity(0.25), lineWidth: 0.75)
                                )

                            HStack {
                                IDEPillButton(prominence: .secondary, tint: .green) {
                                    parseOfflinePastedManifest()
                                } label: {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                    Text(L10n.tr("Phân tích Manifest", "Parse Manifest"))
                                }
                                .disabled(offlineManifestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                Spacer()

                                Button(L10n.tr("Xóa", "Clear")) {
                                    offlineManifestText = ""
                                }
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(.secondary)
                            }
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Discovered Dependencies Card
                if !parsedDependencies.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(L10n.tr(
                                "Thư viện đã phân tích (\(parsedDependencies.count))",
                                "Parsed Dependencies ({0})", values: ["\(parsedDependencies.count)"]))
                            .font(.system(size: 12.5, weight: .bold))
                            Spacer()
                            if !discoveredManifestPaths.isEmpty {
                                Text(L10n.tr("\(discoveredManifestPaths.count) tệp kê khai", "Manifests: {0}", values: ["\(discoveredManifestPaths.count)"]))
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(activeEcosystems, id: \.self) { eco in
                                    let count = groupedByEcosystem[eco]?.count ?? 0
                                    Text("\(eco.displayName): \(count)")
                                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.accentColor.opacity(0.14))
                                        .foregroundColor(.accentColor)
                                        .cornerRadius(6)
                                }
                            }
                        }

                        ForEach(parsedDependencies.prefix(25)) { dep in
                            HStack(spacing: 6) {
                                Text(dep.ecosystem.displayName)
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.15))
                                    .cornerRadius(4)
                                Text(dep.name)
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(dep.version)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                        }

                        if parsedDependencies.count > 25 {
                            Text(L10n.tr(
                                "... và \(parsedDependencies.count - 25) thư viện khác (tối đa 250 gói mỗi batch).",
                                "... and {0} more dependencies (up to 250 queried per batch).", values: ["\(parsedDependencies.count - 25)"]))
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }

                // Audit Results
                if hasRunCVEAudit {
                    if cveVulnerabilities.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 30))
                                .foregroundColor(.green)
                            Text(L10n.tr(
                                "Không tìm thấy CVE nào cho \(min(parsedDependencies.count, 250)) gói đã kiểm tra trên OSV.dev.",
                                "No known vulnerabilities found across {0} audited dependencies on OSV.dev.", values: ["\(min(parsedDependencies.count, 250))"]))
                            .font(.system(size: 12.5, weight: .semibold))
                            .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(18)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .cornerRadius(12)
                    } else {
                        Text(L10n.tr(
                            "Phát hiện \(cveVulnerabilities.count) lỗ hổng bảo mật",
                            "Detected {0} Vulnerability Advisories", values: ["\(cveVulnerabilities.count)"]))
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(.red)

                        ForEach(cveVulnerabilities) { vuln in
                            vulnerabilityCard(vuln)
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func vulnerabilityCard(_ vuln: DependencyVulnerability) -> some View {
        let sevColor = vulnerabilitySeverityColor(vuln.severity)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(vuln.severity.badgeTitle)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(sevColor.opacity(0.18))
                    .foregroundColor(sevColor)
                    .cornerRadius(4)

                Text(vuln.advisoryID)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .lineLimit(1)

                Spacer()

                if let fixed = vuln.fixedVersion, !fixed.isEmpty {
                    Text(L10n.tr("Sửa: \(fixed)", "Fix: {0}", values: ["\(fixed)"]))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.16))
                        .foregroundColor(.green)
                        .cornerRadius(4)
                }
            }

            Text("\(vuln.packageName) @ \(vuln.installedVersion) (\(vuln.ecosystem.displayName) • \(vuln.sourceFile))")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Text(vuln.summary.isEmpty
                 ? L10n.tr(
                     "Tư vấn \(vuln.advisoryID) ảnh hưởng \(vuln.packageName) \(vuln.installedVersion).",
                     "Advisory {0} affects {1} {2}.", values: ["\(vuln.advisoryID)", "\(vuln.packageName)", "\(vuln.installedVersion)"])
                 : vuln.summary)
                .font(.system(size: 12))
                .foregroundColor(.primary)
                .lineLimit(3)

            if let rawURL = vuln.advisoryURL,
               DependencyAuditCore.isSafeHTTPSAdvisoryURL(rawURL),
               let safeURL = URL(string: rawURL),
               safeURL.scheme?.lowercased() == "https" {
                Button {
                    guard !vaultService.isLocked else { return }
                    UIApplication.shared.open(safeURL)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 11))
                        Text(L10n.tr("Xem chi tiết tư vấn bảo mật (HTTPS)", "Open HTTPS Advisory"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(vaultService.isLocked)
            }
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(10)
    }
}
