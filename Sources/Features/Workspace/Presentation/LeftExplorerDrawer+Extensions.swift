import SwiftUI
import UIKit

extension LeftExplorerDrawer {
    // MARK: - 5. Open VSX Extensions & Snippets Section (Phase 4)
    @ViewBuilder
    func extensionsMarketplaceSection(palette: IDEColorPalette) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                TextField("Tìm trên Open VSX (vd: dracula, catppuccin, snippets)...", text: $openVSXQuery)
                    .font(.system(size: 12))
                    .foregroundColor(Color(hex: palette.foreground))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit {
                        guard !vaultService.isLocked else { return }
                        Task { await extStore.searchOpenVSX(query: openVSXQuery) }
                    }
                Button {
                    guard !vaultService.isLocked else { return }
                    Task { await extStore.searchOpenVSX(query: openVSXQuery) }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(Color(hex: palette.accent))
                }
            }
            .padding(7)
            .background(Color(hex: palette.editorBackground))
            .cornerRadius(7)
            .padding(.horizontal, 10)
            .padding(.top, 8)

            Text(extStore.storeMessage)
                .font(.system(size: 10.5))
                .foregroundColor(Color(hex: palette.gutterForeground))
                .padding(.horizontal, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    // Quick Snippets Bar
                    Text("CHÈN NHANH CODE SNIPPETS / EMMET")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(extStore.snippets.prefix(16)) { snip in
                                Button {
                                    onInsertSnippet(snip.body)
                                    onCloseDrawer()
                                } label: {
                                    Text(snip.prefix)
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color(hex: palette.currentLineBackground))
                                        .foregroundColor(Color(hex: palette.accent))
                                        .cornerRadius(5)
                                }
                            }
                        }
                    }

                    Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

                    Text("CHỢ EXTENSION OPEN VSX (.VSIX)")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))

                    if extStore.isSearching {
                        HStack {
                            ProgressView().scaleEffect(0.8)
                            Text("Đang tìm trên open-vsx.org...").font(.system(size: 11)).foregroundColor(.secondary)
                        }
                    }

                    ForEach(extStore.searchResults) { ext in
                        let isInstalled = extStore.installedExtensionIDs.contains(ext.id)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(ext.displayName)
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(Color(hex: palette.foreground))
                                        .lineLimit(1)
                                    Text("\(ext.namespace) • v\(ext.version)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(Color(hex: palette.gutterForeground))
                                }
                                Spacer()
                                Button {
                                    guard !vaultService.isLocked else { return }
                                    Task { await extStore.installVSIXExtension(ext, into: preferences) }
                                } label: {
                                    if extStore.installingID == ext.id {
                                        ProgressView().scaleEffect(0.7)
                                    } else {
                                        Text(isInstalled ? "Đã cài" : "Cài .vsix")
                                            .font(.system(size: 10.5, weight: .bold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(isInstalled ? Color.green.opacity(0.25) : Color(hex: palette.accent))
                                            .foregroundColor(isInstalled ? .green : .white)
                                            .cornerRadius(5)
                                    }
                                }
                                .disabled(vaultService.isLocked || extStore.installingID != nil)
                            }
                            if !ext.description.isEmpty {
                                Text(ext.description)
                                    .font(.system(size: 10.5))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(2)
                            }
                        }
                        .padding(8)
                        .background(Color(hex: palette.editorBackground))
                        .cornerRadius(8)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
        }
    }

    @ViewBuilder
    func vpsEditorSheet() -> some View {
        CompatibleNavigationContainer {
            Form {
                Section("Thông tin Máy Chủ VPS (SSH & SFTP)") {
                    TextField("Tên gợi nhớ (vd: Ubuntu VPS)", text: $draftVPS.label)
                    TextField("IP hoặc Domain (vd: 103.x.x.x)", text: $draftVPS.host)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Port SSH", value: $draftVPS.port, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                    TextField("Username (vd: root, ubuntu)", text: $draftVPS.username)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Thư mục mặc định (vd: . hoặc /root)", text: $draftVPS.initialRemotePath)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }

                Section("Phương thức Xác Thực (Lưu trong iOS Keychain)") {
                    Picker("Loại xác thực", selection: $draftVPS.authKind) {
                        ForEach(VPSHostProfile.AuthKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }

                    if draftVPS.authKind == .password {
                        SecureField("Mật khẩu SSH", text: $draftVPSPassword)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Public Key Ed25519 của thiết bị (Dán vào ~/.ssh/authorized_keys trên VPS):")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                            Text(cachedSSHPublicKey.isEmpty ? "Đang tải Public Key Ed25519..." : cachedSSHPublicKey)
                                .font(.system(size: 10, design: .monospaced))
                                .lineLimit(3)
                            Button {
                                if cachedSSHPublicKey.isEmpty {
                                    cachedSSHPublicKey = KeychainVault.generateOrLoadDeviceEd25519Key().publicKeyAuthorizedLine
                                }
                                UIPasteboard.general.string = cachedSSHPublicKey
                            } label: {
                                Label("Copy SSH Public Key", systemImage: "doc.on.doc")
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
            .navigationTitle("Thêm Kết Nối VPS")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { showAddVPSSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu & Kết nối") {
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
