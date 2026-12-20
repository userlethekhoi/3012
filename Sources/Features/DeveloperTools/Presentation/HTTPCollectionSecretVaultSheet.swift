import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit

// MARK: - Keychain Secret Vault Sheet for .http Collections

struct HTTPCollectionSecretVaultSheet: View {
    let referencedKeys: [String]
    @ObservedObject var preferences: EditorPreferences
    let onUpdated: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var extraKeys: [String] = []
    @State private var newKeyName: String = ""
    @State private var newKeyValue: String = ""
    @State private var draftValues: [String: String] = [:]
    @State private var savedKeys: Set<String> = []
    @State private var statusBanner: String? = nil

    private var allKeys: [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for k in referencedKeys + extraKeys where !k.isEmpty && seen.insert(k).inserted {
            result.append(k)
        }
        return result
    }

    var body: some View {
        CompatibleNavigationContainer {
            Form {
                Section {
                    TextField("API_TOKEN", text: $newKeyName)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField(preferences.tr("Giá trị bí mật (lưu trong Keychain)", "Secret value (stored in Keychain)"), text: $newKeyValue)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    IDEActionButton(prominence: .prominent, tint: .accentColor, fullWidth: true, compact: true) {
                        let cleanKey = newKeyName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanVal = newKeyValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleanKey.isEmpty, !cleanVal.isEmpty else { return }
                        KeychainVault.saveString(cleanVal, forKey: "3012.http.secret.\(cleanKey)")
                        if !extraKeys.contains(cleanKey) {
                            extraKeys.append(cleanKey)
                        }
                        savedKeys.insert(cleanKey)
                        newKeyName = ""
                        newKeyValue = ""
                        statusBanner = preferences.tr("Đã lưu secret '\(cleanKey)' vào Keychain.", "Saved secret '{0}' to Keychain.", values: ["\(cleanKey)"])
                        onUpdated()
                    } label: {
                        Image(systemName: "lock.shield")
                        Text(preferences.tr("Lưu Secret vào Keychain", "Save Secret to Keychain"))
                    }
                    .disabled(
                        newKeyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || newKeyValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                } header: {
                    Text(preferences.tr("Thêm Secret cho {{secret:KEY}}", "Add Secret for {{secret:KEY}}"))
                } footer: {
                    Text(
                        preferences.tr(
                            "Secret được mã hoá trong iOS Keychain và không bao giờ ghi vào file .http hoặc sao chép khi xuất cURL/fetch/Swift.",
                            "Secrets are encrypted in iOS Keychain and are never written into .http files or included in redacted exports."
                        )
                    )
                }

                Section(preferences.tr("Các khóa {{secret:...}} trong Collection", "Collection {{secret:...}} Keys")) {
                    if allKeys.isEmpty {
                        Text(preferences.tr("Chưa có biến {{secret:KEY}} nào trong tài liệu .http hiện tại.", "No {{secret:KEY}} placeholders found in the current .http document."))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(allKeys, id: \.self) { key in
                            let isSaved = savedKeys.contains(key)
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(key)
                                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                    Spacer()
                                    Text(isSaved ? preferences.tr("Đã lưu", "Saved") : preferences.tr("Chưa có", "Missing"))
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background((isSaved ? Color.green : Color.orange).opacity(0.16))
                                        .foregroundColor(isSaved ? .green : .orange)
                                        .clipShape(Capsule())
                                }

                                HStack(spacing: 8) {
                                    SecureField(
                                        isSaved
                                            ? preferences.tr("Nhập giá trị mới để cập nhật...", "Enter new value to update...")
                                            : preferences.tr("Nhập giá trị secret...", "Enter secret value..."),
                                        text: Binding(
                                            get: { draftValues[key] ?? "" },
                                            set: { draftValues[key] = $0 }
                                        )
                                    )
                                    .font(.system(size: 12, design: .monospaced))
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)

                                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                                        let val = (draftValues[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                        guard !val.isEmpty else { return }
                                        KeychainVault.saveString(val, forKey: "3012.http.secret.\(key)")
                                        draftValues[key] = ""
                                        savedKeys.insert(key)
                                        statusBanner = preferences.tr("Đã cập nhật '\(key)' trong Keychain.", "Updated '{0}' in Keychain.", values: ["\(key)"])
                                        onUpdated()
                                    } label: {
                                        Text(preferences.tr("Lưu", "Save"))
                                    }
                                    .disabled((draftValues[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                    if isSaved {
                                        Button(role: .destructive) {
                                            KeychainVault.delete(forKey: "3012.http.secret.\(key)")
                                            savedKeys.remove(key)
                                            statusBanner = preferences.tr("Đã xoá '\(key)' khỏi Keychain.", "Deleted '{0}' from Keychain.", values: ["\(key)"])
                                            onUpdated()
                                        } label: {
                                            Image(systemName: "trash")
                                                .foregroundColor(.red)
                                        }
                                        .buttonStyle(.borderless)
                                    }
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }

                    if let statusBanner {
                        Text(statusBanner)
                            .font(.caption)
                            .foregroundColor(.green)
                    }
                }
            }
            .navigationTitle(preferences.tr("Kho Secret (.http Keychain)", ".http Secret Vault"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Xong", "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                refreshSavedFlags()
            }
        }
    }

    private func refreshSavedFlags() {
        var present: Set<String> = []
        for key in allKeys {
            if let val = KeychainVault.loadString(forKey: "3012.http.secret.\(key)"), !val.isEmpty {
                present.insert(key)
            }
        }
        savedKeys = present
    }
}
