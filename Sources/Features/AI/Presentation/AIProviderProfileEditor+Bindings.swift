import Foundation
import SwiftUI
import UIKit

extension AIProviderProfileEditor {
    @ViewBuilder
    func localManagedAccountEditor(_ p: Binding<AIProviderProfile>) -> some View {
        let profile = p.wrappedValue
        Section(L10n.tr("Tài khoản AI trên iPhone", "On-Device AI Account")) {
            TextField(L10n.tr("Tên hiển thị", "Display name"), text: p.name)
            HStack {
                Text(L10n.tr("Giao thức", "Protocol"))
                Spacer()
                Text(profile.format.displayName)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if profile.format == .chatgptLocalOAuth {
                let wsTitle = profile.localWorkspaceName ?? L10n.tr("Mặc định", "Default")
                let isBiz = profile.localWorkspaceKind == WorkspaceClassification.business.rawValue
                let isEdu = profile.localWorkspaceKind == WorkspaceClassification.edu.rawValue
                HStack {
                    Text(L10n.tr("Không gian làm việc", "Workspace"))
                    Spacer()
                    Text(wsTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(isBiz ? .blue : (isEdu ? .purple : .green))
                        .lineLimit(1)
                }
                Text(L10n.tr(
                    "Cấu hình này bị khoá cứng vào Workspace trên để bảo vệ cách ly Personal ↔ Business. Để đổi Workspace, dùng mục Tài khoản AI trên iPhone ở màn hình trước.",
                    "This profile is pinned to the workspace above for strict Personal ↔ Business isolation. Use the On-Device AI Accounts section to switch workspaces."
                ))
                .font(.caption)
                .foregroundColor(.secondary)
            }
        }

        modelManagementSections(p, profile: profile)
        accountProfileActionSection
    }

    func formatBinding(_ p: Binding<AIProviderProfile>) -> Binding<AIAPIFormat> {
        Binding(
            get: { p.wrappedValue.format },
            set: { newFormat in
                var updated = p.wrappedValue
                updated.format = newFormat
                if newFormat == .customPost {
                    if updated.customPostConfig == nil {
                        updated.customPostConfig = AICustomPostConfig(endpointURL: updated.baseURL)
                    }
                    if updated.fixedModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        updated.selectionMode = .fixed
                    }
                }
                p.wrappedValue = updated
            }
        )
    }

    func customPostConfigBinding(_ p: Binding<AIProviderProfile>) -> Binding<AICustomPostConfig> {
        Binding(
            get: { p.wrappedValue.customPostConfig ?? AICustomPostConfig(endpointURL: p.wrappedValue.baseURL) },
            set: { newCfg in
                var updated = p.wrappedValue
                updated.customPostConfig = newCfg
                let cleanURL = newCfg.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanURL.isEmpty {
                    updated.baseURL = cleanURL
                }
                p.wrappedValue = updated
            }
        )
    }

    func headerStringBinding(
        _ cfg: Binding<AICustomPostConfig>,
        id: UUID,
        keyPath: WritableKeyPath<AICustomHeaderItem, String>
    ) -> Binding<String> {
        Binding(
            get: { cfg.wrappedValue.headers.first(where: { $0.id == id })?[keyPath: keyPath] ?? "" },
            set: { newValue in
                var copy = cfg.wrappedValue
                if let idx = copy.headers.firstIndex(where: { $0.id == id }) {
                    copy.headers[idx][keyPath: keyPath] = newValue
                    if !copy.headers[idx].isSecret && AICustomHeaderItem.looksSensitive(headerName: copy.headers[idx].key, value: copy.headers[idx].value) {
                        copy.headers[idx].isSecret = true
                    }
                    cfg.wrappedValue = copy
                }
            }
        )
    }

    func headerBoolBinding(
        _ cfg: Binding<AICustomPostConfig>,
        id: UUID,
        keyPath: WritableKeyPath<AICustomHeaderItem, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { cfg.wrappedValue.headers.first(where: { $0.id == id })?[keyPath: keyPath] ?? false },
            set: { newValue in
                var copy = cfg.wrappedValue
                if let idx = copy.headers.firstIndex(where: { $0.id == id }) {
                    copy.headers[idx][keyPath: keyPath] = newValue
                    cfg.wrappedValue = copy
                }
            }
        )
    }
}
