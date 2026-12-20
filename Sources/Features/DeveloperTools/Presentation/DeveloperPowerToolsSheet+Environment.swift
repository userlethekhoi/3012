import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit

extension DeveloperPowerToolsSheet {
    // MARK: - 3. Visual .env Secret Editor
    var envEditorView: some View {
        Form {
            Section {
                HStack {
                    TextField("KEY_NAME", text: $newEnvKey)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField(L10n.tr("giá trị", "value"), text: $newEnvValue)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    IDEPillButton(prominence: .prominent, tint: .accentColor) {
                        let k = newEnvKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard Self.isValidEnvKey(k) else {
                            envSaveIsError = true
                            envSaveNotice = preferences.tr(
                                "Tên biến không hợp lệ (chỉ dùng A-Z, a-z, 0-9, _ và không bắt đầu bằng số).",
                                "Invalid key name (must match ^[A-Za-z_][A-Za-z0-9_]*$)."
                            )
                            return
                        }
                        envPairs.append((id: UUID(), key: k, value: newEnvValue, hidden: true))
                        newEnvKey = ""
                        newEnvValue = ""
                        saveEnvPairs()
                    } label: {
                        Text("+")
                            .font(.system(size: 13, weight: .bold))
                    }
                }
            } header: {
                Text(preferences.tr("Thêm biến môi trường (.env)", "Add Variable to .env"))
            }

            Section(preferences.tr("Biến đang có trong .env", "Workspace .env Variables")) {
                if envPairs.isEmpty {
                    Text(preferences.tr("Chưa có biến nào trong .env", "No variables yet in .env"))
                        .foregroundColor(.secondary)
                } else {
                    ForEach(envPairs, id: \.id) { pair in
                        HStack(spacing: 8) {
                            Text(pair.key)
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .frame(minWidth: 90, alignment: .leading)
                            if pair.hidden {
                                SecureField(L10n.tr("giá trị", "value"), text: bindingForEnvValue(id: pair.id))
                                    .font(.system(size: 12, design: .monospaced))
                            } else {
                                TextField(L10n.tr("giá trị", "value"), text: bindingForEnvValue(id: pair.id))
                                    .font(.system(size: 12, design: .monospaced))
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                            }
                            Button {
                                if let curIdx = envPairs.firstIndex(where: { $0.id == pair.id }) {
                                    envPairs[curIdx].hidden.toggle()
                                }
                            } label: {
                                Image(systemName: pair.hidden ? "eye" : "eye.slash")
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.borderless)
                            Button(role: .destructive) {
                                envPairs.removeAll { $0.id == pair.id }
                                saveEnvPairs()
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundColor(.red)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }

                Button {
                    saveEnvPairs()
                } label: {
                    Label(preferences.tr("Lưu file .env ngay (tự đồng bộ PC)", "Save .env Now (Auto-Syncs to PC)"), systemImage: "checkmark.circle.fill")
                }

                if let envSaveNotice {
                    Text(envSaveNotice)
                        .font(.caption)
                        .foregroundColor(envSaveIsError ? .red : .green)
                }
            }
        }
    }

    private func bindingForEnvValue(id: UUID) -> Binding<String> {
        Binding(
            get: { envPairs.first(where: { $0.id == id })?.value ?? "" },
            set: { newValue in
                if let idx = envPairs.firstIndex(where: { $0.id == id }) {
                    envPairs[idx].value = newValue
                    envHasUnsavedEdits = true
                }
            }
        )
    }

    private static func isValidEnvKey(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first?.value else { return false }
        let isFirstValid = (0x41...0x5A).contains(first)
            || (0x61...0x7A).contains(first)
            || first == 0x5F
        guard isFirstValid else { return false }
        for scalar in key.unicodeScalars.dropFirst() {
            let v = scalar.value
            let isValid = (0x41...0x5A).contains(v)
                || (0x61...0x7A).contains(v)
                || (0x30...0x39).contains(v)
                || v == 0x5F
            if !isValid {
                return false
            }
        }
        return true
    }

    private func unescapeDoubleQuotedEnvValue(_ inner: String) -> String {
        var result = ""
        result.reserveCapacity(inner.count)
        var idx = inner.startIndex
        while idx < inner.endIndex {
            let ch = inner[idx]
            if ch == "\\" {
                let next = inner.index(after: idx)
                if next < inner.endIndex {
                    let escaped = inner[next]
                    switch escaped {
                    case "n":
                        result.append("\n")
                        idx = inner.index(after: next)
                        continue
                    case "r":
                        result.append("\r")
                        idx = inner.index(after: next)
                        continue
                    case "t":
                        result.append("\t")
                        idx = inner.index(after: next)
                        continue
                    case "\"", "\\":
                        result.append(escaped)
                        idx = inner.index(after: next)
                        continue
                    default:
                        break
                    }
                }
            }
            result.append(ch)
            idx = inner.index(after: idx)
        }
        return result
    }

    private func parseEnvKeyValueLine(_ rawLine: String) -> (key: String, value: String)? {
        var trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
        if trimmed.hasPrefix("export ") {
            trimmed = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        }
        guard let eqIdx = trimmed.firstIndex(of: "=") else { return nil }
        let key = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        var value = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
        if value.count >= 2 && value.hasPrefix("\"") && value.hasSuffix("\"") {
            let inner = String(value.dropFirst().dropLast())
            value = unescapeDoubleQuotedEnvValue(inner)
        } else if value.count >= 2 && value.hasPrefix("'") && value.hasSuffix("'") {
            value = String(value.dropFirst().dropLast())
        }
        return (key, value)
    }

    func loadEnvPairs() {
        let rootURL = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        let envURL = rootURL.appendingPathComponent(".env")
        guard !isSymbolicLinkPath(envURL.path),
              isCanonicalPathInsideRoot(envURL, rootCanon: rootCanon) else {
            envPairs = []
            loadedEnvWorkspaceCanon = ""
            envHasUnsavedEdits = false
            envSaveIsError = true
            envSaveNotice = preferences.tr(
                "Từ chối đọc .env: tệp là symlink hoặc nằm ngoài workspace.",
                "Blocked reading .env: file is a symbolic link or resolves outside the workspace."
            )
            return
        }

        switch DeveloperPowerToolsFileHelper.readRegularUTF8FileAtomically(
            at: envURL,
            maxBytes: DeveloperPowerToolsFileHelper.maxDotEnvBytes
        ) {
        case .missing:
            envPairs = []
            loadedEnvWorkspaceCanon = rootCanon
            envHasUnsavedEdits = false
            envSaveIsError = false
            envSaveNotice = nil
        case .success(let text):
            var loaded: [(id: UUID, key: String, value: String, hidden: Bool)] = []
            for rawLine in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
                guard let parsed = parseEnvKeyValueLine(rawLine) else { continue }
                loaded.append((id: UUID(), key: parsed.key, value: parsed.value, hidden: true))
            }
            envPairs = loaded
            loadedEnvWorkspaceCanon = rootCanon
            envHasUnsavedEdits = false
            envSaveIsError = false
            envSaveNotice = nil
        case .symlinkOrUnsafe:
            envPairs = []
            loadedEnvWorkspaceCanon = ""
            envHasUnsavedEdits = false
            envSaveIsError = true
            envSaveNotice = preferences.tr(
                "Từ chối đọc .env: tệp là symlink hoặc không an toàn.",
                "Blocked reading .env: file is a symbolic link or unsafe."
            )
        case .notRegularFile:
            envPairs = []
            loadedEnvWorkspaceCanon = ""
            envHasUnsavedEdits = false
            envSaveIsError = true
            envSaveNotice = preferences.tr(
                "Từ chối đọc .env: đường dẫn không phải tệp thường.",
                "Blocked reading .env: path is not a regular file."
            )
        case .tooLarge:
            envPairs = []
            loadedEnvWorkspaceCanon = ""
            envHasUnsavedEdits = false
            envSaveIsError = true
            envSaveNotice = preferences.tr(
                "Từ chối đọc .env: kích thước vượt quá giới hạn 512 KB.",
                "Blocked reading .env: file exceeds the 512 KiB safety limit."
            )
        case .unreadable:
            envPairs = []
            loadedEnvWorkspaceCanon = ""
            envHasUnsavedEdits = false
            envSaveIsError = true
            envSaveNotice = preferences.tr(
                "Không thể đọc nội dung UTF-8 của .env.",
                "Could not read UTF-8 content from .env."
            )
        }
    }

    private func sanitizeEnvField(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
    }

    private func formatEnvLine(key: String, value: String) -> String {
        let k = sanitizeEnvField(key).trimmingCharacters(in: .whitespacesAndNewlines)
        let hasControlEscape = value.unicodeScalars.contains { scalar in
            scalar == "\n"
                || scalar == "\r"
                || scalar == "\t"
                || scalar.value == 0x85
                || scalar.value == 0x2028
                || scalar.value == 0x2029
        }
        let needsQuotes = hasControlEscape
            || value.contains("\"")
            || value.contains("'")
            || value.contains("\\")
            || value.contains("#")
            || value.contains("$")
            || value.contains(where: { $0.isWhitespace || $0.isNewline })
        if needsQuotes {
            var escaped = ""
            escaped.reserveCapacity(value.count + 8)
            for scalar in value.unicodeScalars {
                switch scalar {
                case "\\":
                    escaped.append("\\\\")
                case "\"":
                    escaped.append("\\\"")
                case "\n":
                    escaped.append("\\n")
                case "\r":
                    escaped.append("\\r")
                case "\t":
                    escaped.append("\\t")
                default:
                    if scalar.value == 0x85 || scalar.value == 0x2028 || scalar.value == 0x2029 {
                        escaped.append("\\n")
                    } else {
                        escaped.unicodeScalars.append(scalar)
                    }
                }
            }
            return "\(k)=\"\(escaped)\""
        }
        return "\(k)=\(value)"
    }

    func saveEnvPairs() {
        let rootURL = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        guard !loadedEnvWorkspaceCanon.isEmpty, rootCanon == loadedEnvWorkspaceCanon else {
            envHasUnsavedEdits = false
            envSaveIsError = true
            envSaveNotice = preferences.tr(
                "Đã hủy lưu .env vì workspace đã thay đổi hoặc chưa nạp an toàn.",
                "Blocked saving .env because the active workspace changed or .env was not safely loaded."
            )
            return
        }
        let envURL = rootURL.appendingPathComponent(".env")
        guard !isSymbolicLinkPath(envURL.path),
              isCanonicalPathInsideRoot(envURL, rootCanon: rootCanon) else {
            envHasUnsavedEdits = true
            envSaveIsError = true
            envSaveNotice = preferences.tr(
                "Từ chối lưu .env: tệp là symlink hoặc nằm ngoài workspace.",
                "Blocked saving .env: file is a symbolic link or resolves outside the workspace."
            )
            return
        }

        let existingText: String?
        switch DeveloperPowerToolsFileHelper.readRegularUTF8FileAtomically(
            at: envURL,
            maxBytes: DeveloperPowerToolsFileHelper.maxDotEnvBytes
        ) {
        case .missing:
            existingText = nil
        case .success(let text):
            existingText = text
        case .symlinkOrUnsafe:
            envHasUnsavedEdits = true
            envSaveIsError = true
            envSaveNotice = preferences.tr(
                "Từ chối lưu .env: tệp là symlink hoặc nằm ngoài workspace.",
                "Blocked saving .env: file is a symbolic link or resolves outside the workspace."
            )
            return
        case .notRegularFile:
            envHasUnsavedEdits = true
            envSaveIsError = true
            envSaveNotice = preferences.tr(
                "Từ chối lưu .env: đường dẫn không phải tệp thường.",
                "Blocked saving .env: path is not a regular file."
            )
            return
        case .tooLarge:
            envHasUnsavedEdits = true
            envSaveIsError = true
            envSaveNotice = preferences.tr(
                "Từ chối lưu .env: tệp hiện có vượt quá giới hạn 512 KB.",
                "Blocked saving .env: existing file exceeds the 512 KiB safety limit."
            )
            return
        case .unreadable:
            envHasUnsavedEdits = true
            envSaveIsError = true
            envSaveNotice = preferences.tr(
                "Từ chối lưu .env: không thể đọc tệp hiện có để bảo toàn nội dung.",
                "Blocked saving .env: could not safely read existing .env."
            )
            return
        }

        let sanitizedPairs = envPairs.compactMap { item -> (key: String, value: String)? in
            let k = sanitizeEnvField(item.key).trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.isValidEnvKey(k) else { return nil }
            return (key: k, value: item.value)
        }

        var outputLines: [String] = []
        var consumedIndices = Set<Int>()

        if let existingText {
            let existingLines = existingText.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            for (lineIndex, rawLine) in existingLines.enumerated() {
                if lineIndex == existingLines.count - 1 && rawLine.isEmpty {
                    continue
                }
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") {
                    outputLines.append(rawLine)
                } else if let parsed = parseEnvKeyValueLine(rawLine) {
                    if let matchIdx = sanitizedPairs.indices.first(where: { !consumedIndices.contains($0) && sanitizedPairs[$0].key == parsed.key }) {
                        consumedIndices.insert(matchIdx)
                        let pair = sanitizedPairs[matchIdx]
                        outputLines.append(formatEnvLine(key: pair.key, value: pair.value))
                    }
                    // Deleted keys are omitted
                } else {
                    outputLines.append(rawLine)
                }
            }
        }

        for (idx, pair) in sanitizedPairs.enumerated() where !consumedIndices.contains(idx) {
            outputLines.append(formatEnvLine(key: pair.key, value: pair.value))
        }

        let text = outputLines.isEmpty ? "" : outputLines.joined(separator: "\n") + "\n"
        let root = workspace.rootURL
        let keyCount = sanitizedPairs.count
        workspace.afterBaseline {
            guard workspace.rootURL == root else { return }
            let saved = workspace.saveUserDotEnvFile(newContent: text)
            if saved {
                envHasUnsavedEdits = false
                envSaveIsError = false
                envSaveNotice = preferences.tr("Đã lưu .env (\(keyCount) biến).", "Saved .env ({0} keys).", values: ["\(keyCount)"])
            } else {
                envHasUnsavedEdits = true
                envSaveIsError = true
                envSaveNotice = preferences.tr(
                    "Không thể lưu .env (vượt giới hạn 512 KB, lỗi kiểm tra an toàn hoặc đang áp dụng Checkpoint).",
                    "Failed to save .env (512 KiB limit, workspace safety check, or active Checkpoint)."
                )
            }
        }
    }
}
