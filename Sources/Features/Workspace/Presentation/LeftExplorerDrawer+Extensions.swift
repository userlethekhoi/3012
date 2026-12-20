import SwiftUI
import UIKit

extension LeftExplorerDrawer {
    // MARK: - 5. Open VSX Extensions & Snippets Section (Phase 4)
    @ViewBuilder
    func extensionsMarketplaceSection(palette: IDEColorPalette) -> some View {
        let ink = Color(hex: palette.foreground)
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                TextField("Open VSX", text: $openVSXQuery)
                    .font(.body).foregroundColor(ink)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .onSubmit { searchExtensions() }
                if !openVSXQuery.isEmpty {
                    Button { openVSXQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(ink.opacity(0.6))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel(L10n.tr("Xóa", "Clear"))
                }
                Button { searchExtensions() } label: {
                    Image(systemName: "magnifyingglass").foregroundColor(ink)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .disabled(vaultService.isLocked || extStore.isSearching)
                .accessibilityLabel(L10n.tr("Tìm kiếm", "Search"))
            }
            .padding(.leading, 12)
            .background(Color(hex: palette.editorBackground), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 10)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if !extStore.storeMessage.isEmpty {
                        Text(extStore.storeMessage).font(.footnote).foregroundColor(ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !extStore.installedExtensionIDs.isEmpty {
                        DisclosureGroup(L10n.tr("Đã cài", "Installed") + " · \(extStore.installedExtensionIDs.count)") {
                            ForEach(extStore.installedExtensionIDs.sorted(), id: \.self) { identifier in
                                Text(identifier).font(.footnote.monospaced()).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
                            }
                        }.font(.subheadline.weight(.medium)).foregroundColor(ink)
                    }
                    if !extStore.snippets.isEmpty {
                        DisclosureGroup("Snippets · \(extStore.snippets.count)") {
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 8) {
                                    ForEach(extStore.snippets) { snippet in
                                        Button {
                                            guard !vaultService.isLocked else { return }
                                            onInsertSnippet(snippet.body)
                                            onCloseDrawer()
                                        } label: {
                                            Text(snippet.prefix).font(.footnote.monospaced())
                                                .padding(.horizontal, 10).frame(minHeight: 44)
                                                .background(Color(hex: palette.currentLineBackground), in: RoundedRectangle(cornerRadius: 8))
                                        }
                                        .accessibilityLabel(snippet.title)
                                    }
                                }
                            }
                        }.font(.subheadline.weight(.medium)).foregroundColor(ink)
                    }
                    Divider()
                    if extStore.isSearching {
                        ProgressView(L10n.tr("Đang tìm trên open-vsx.org...", "Searching open-vsx.org…"))
                            .frame(maxWidth: .infinity).padding(.vertical)
                    } else if extStore.searchFailed || extStore.searchResults.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: extStore.searchFailed ? "wifi.exclamationmark" : "magnifyingglass").font(.title2)
                            Text(extStore.searchFailed
                                ? L10n.tr("Không tải được danh sách", "Could not load extensions", zh: "无法加载扩展", ja: "拡張機能を読み込めません", ko: "확장 기능 로드 실패", ru: "Не удалось загрузить расширения", es: "No se pudieron cargar las extensiones")
                                : L10n.tr("Không có kết quả", "No results"))
                            Button(L10n.tr("Thử lại", "Retry", zh: "重试", ja: "再試行", ko: "다시 시도", ru: "Повторить", es: "Reintentar")) { searchExtensions() }
                                .frame(minHeight: 44)
                        }.multilineTextAlignment(.center).foregroundColor(ink).frame(maxWidth: .infinity)
                    } else {
                        ForEach(extStore.searchResults) { item in
                            extensionResult(item, palette: palette)
                            Divider()
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
        .padding(.top, 6)
    }

    private func searchExtensions() {
        guard !vaultService.isLocked else { return }
        let query = openVSXQuery
        StudioKeyboardDismiss.dismiss()
        Task { await extStore.searchOpenVSX(query: query) }
    }

    private func extensionResult(_ item: OpenVSXExtensionItem, palette: IDEColorPalette) -> some View {
        let installed = extStore.installedExtensionIDs.contains(item.id)
        let ink = Color(hex: palette.foreground)
        return VStack(alignment: .leading, spacing: 6) {
            Text(item.displayName).font(.headline).foregroundColor(ink)
            Text("\(item.namespace) · v\(item.version)").font(.caption.monospaced()).foregroundColor(ink.opacity(0.75))
            if !item.description.isEmpty {
                Text(item.description).font(.footnote).foregroundColor(ink.opacity(0.82)).lineLimit(3)
            }
            Button {
                guard !vaultService.isLocked else { return }
                Task { await extStore.installVSIXExtension(item, into: preferences) }
            } label: {
                HStack {
                    if extStore.installingID == item.id {
                        ProgressView()
                    } else {
                        Label(installed
                              ? L10n.tr("Cài lại", "Reinstall", zh: "重新安装", ja: "再インストール", ko: "다시 설치", ru: "Переустановить", es: "Reinstalar")
                              : L10n.tr("Cài .vsix", "Install .vsix"), systemImage: installed ? "arrow.clockwise" : "arrow.down.to.line")
                            .font(.subheadline.weight(.medium))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundColor(installed ? ink : Color(hex: palette.editorBackground))
                .background(installed ? Color(hex: palette.currentLineBackground) : ink, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .disabled(vaultService.isLocked || extStore.installingID != nil)
        }
    }

    @ViewBuilder
    func vpsEditorSheet() -> some View {
        CompatibleNavigationContainer {
            Form {
                Section(L10n.tr("Thông tin Máy Chủ VPS (SSH & SFTP)", "VPS connection details")) {
                    TextField(L10n.tr("Tên gợi nhớ (vd: Ubuntu VPS)", "Display name (e.g. Ubuntu)"), text: $draftVPS.label)
                    TextField(L10n.tr("IP hoặc Domain (vd: 103.x.x.x)", "IP address or domain"), text: $draftVPS.host)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField(L10n.tr("Port SSH", "SSH port"), value: $draftVPS.port, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                    TextField(L10n.tr("Username (vd: root, ubuntu)", "Username (e.g. root, ubuntu)"), text: $draftVPS.username)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField(L10n.tr("Thư mục mặc định (vd: . hoặc /root)", "Default directory"), text: $draftVPS.initialRemotePath)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }

                Section(L10n.tr("Phương thức Xác Thực (Lưu trong iOS Keychain)", "Authentication method")) {
                    Picker(L10n.tr("Loại xác thực", "Authentication type"), selection: $draftVPS.authKind) {
                        ForEach(VPSHostProfile.AuthKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }

                    if draftVPS.authKind == .password {
                        SecureField(L10n.tr("Mật khẩu SSH", "SSH password"), text: $draftVPSPassword)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.tr("Public Key Ed25519 của thiết bị (Dán vào ~/.ssh/authorized_keys trên VPS):", "Your Ed25519 public key"))
                                .font(.footnote)
                                .foregroundColor(.secondary)
                            Text(cachedSSHPublicKey.isEmpty ? L10n.tr("Đang tải Public Key Ed25519...", "Loading Ed25519 public key…") : cachedSSHPublicKey)
                                .font(.system(size: 10, design: .monospaced))
                                .lineLimit(3)
                            Button {
                                if cachedSSHPublicKey.isEmpty {
                                    cachedSSHPublicKey = KeychainVault.generateOrLoadDeviceEd25519Key().publicKeyAuthorizedLine
                                }
                                UIPasteboard.general.string = cachedSSHPublicKey
                            } label: {
                                Label(L10n.tr("Copy SSH Public Key", "Copy SSH public key"), systemImage: "doc.on.doc")
                            }
                        }
                        .onAppear {
                            if cachedSSHPublicKey.isEmpty {
                                cachedSSHPublicKey = KeychainVault.generateOrLoadDeviceEd25519Key().publicKeyAuthorizedLine
                            }
                        }
                    }
                }
            }
            .studioTapToDismissKeyboard()
            .studioKeyboardDismissToolbar(isVietnamese: preferences.appLanguage == .vietnamese)
            .navigationTitle(L10n.tr("Thêm Kết Nối VPS", "Add VPS connection"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Hủy", "Cancel")) { showAddVPSSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Lưu & Kết nối", "Save and connect")) {
                        guard !vaultService.isLocked, !sshService.isConnecting else { return }
                        let saved = draftVPS
                        let pwd = draftVPSPassword
                        sshService.saveOrUpdateProfile(saved, password: pwd)
                        showAddVPSSheet = false
                        Task { await sshService.connect(to: saved, passwordOverride: pwd.isEmpty ? nil : pwd) }
                    }
                    .disabled(vaultService.isLocked || sshService.isConnecting)
                }
            }
        }
    }
}
