import SwiftUI
import UIKit

// MARK: - 1. Symbol Outline Sheet (1-Tap Jump to Function / Class / Section)
public struct SymbolOutlineSheet: View {
    public let fileName: String
    public let symbols: [DocumentSymbolItem]
    public let palette: IDEColorPalette
    public var onSelectLine: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query: String = ""

    public init(
        fileName: String,
        symbols: [DocumentSymbolItem],
        palette: IDEColorPalette,
        onSelectLine: @escaping (Int) -> Void
    ) {
        self.fileName = fileName
        self.symbols = symbols
        self.palette = palette
        self.onSelectLine = onSelectLine
    }

    private var filteredSymbols: [DocumentSymbolItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return symbols }
        return symbols.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.detail.localizedCaseInsensitiveContains(q) }
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField(L10n.tr("Tìm hàm, class, struct, heading...", "Find functions, classes and structures…"), text: $query)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                .padding(10)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(9)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)

                if filteredSymbols.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "list.bullet.indent")
                            .font(.system(size: 32))
                            .foregroundColor(.secondary)
                        Text(symbols.isEmpty ? L10n.tr("Chưa tìm thấy hàm hoặc class nào trong \(fileName).", "No functions or classes found in {0}.", values: ["\(fileName)"]) : L10n.tr("Không có kết quả khớp từ khóa.", "No matching results."))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
                } else {
                    List(filteredSymbols) { sym in
                        Button {
                            onSelectLine(sym.line)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: sym.systemIcon)
                                    .symbolRenderingMode(.hierarchical)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(Color(hex: palette.accent))
                                    .frame(width: 24)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(sym.name)
                                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                                        .foregroundColor(.primary)
                                    Text(sym.detail)
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                }

                                Spacer()

                                Text(":\(sym.line)")
                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle(L10n.tr("Cấu trúc — \(fileName)", "Outline — {0}", values: ["\(fileName)"]))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Đóng", "Close")) { dismiss() }
                }
            }
        }
    }
}

// MARK: - 2. Local File Version Timeline Sheet (Offline Snapshot History & 1-Tap Restore)
public struct FileTimelineSheet: View {
    @Environment(\.appInteractions) var appInteractions
    public let fileURL: URL
    public let currentContent: String
    @ObservedObject public var timelineService: FileTimelineAndArchiveService
    public var onRestoreContent: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var vault = BiometricVaultService.shared

    public init(
        fileURL: URL,
        currentContent: String,
        timelineService: FileTimelineAndArchiveService,
        onRestoreContent: @escaping (String) -> Void
    ) {
        self.fileURL = fileURL
        self.currentContent = currentContent
        self.timelineService = timelineService
        self.onRestoreContent = onRestoreContent
    }

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss • dd/MM/yyyy"
        return df
    }()

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                HStack {
                    Text(L10n.tr("Tự động lưu tối đa 20 mốc lịch sử cục bộ cho \(fileURL.lastPathComponent).", "Save up to 20 local versions of {0} automatically.", values: ["\(fileURL.lastPathComponent)"]))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button {
                        guard !appInteractions.isLocked() else { return }
                        timelineService.recordSnapshot(for: fileURL, content: currentContent, label: "Manual Checkpoint")
                    } label: {
                        Label(L10n.tr("Tạo mốc ngay", "Save a version now"), systemImage: "plus.circle.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .disabled(vault.isLocked)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(uiColor: .secondarySystemBackground))

                if timelineService.activeFileSnapshots.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 32))
                            .foregroundColor(.secondary)
                        Text(L10n.tr("Chưa có mốc lịch sử nào cho file này.\nBấm \"Tạo mốc ngay\" hoặc sửa file để tự động lưu.", "No history yet. Save a version to begin."))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
                } else {
                    List(timelineService.activeFileSnapshots) { snap in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label(snap.label, systemImage: "clock")
                                    .font(.system(size: 12.5, weight: .bold))
                                Spacer()
                                Text(Self.dateFormatter.string(from: snap.timestamp))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }

                            Text(L10n.tr("\(snap.lineCount) dòng • \(snap.content.count) ký tự", "{0} lines • {1} characters", values: ["\(snap.lineCount)", "\(snap.content.count)"]))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)

                            Text(String(snap.content.prefix(180)).replacingOccurrences(of: "\n", with: " ↵ "))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.primary.opacity(0.8))
                                .lineLimit(2)
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(uiColor: .secondarySystemBackground))
                                .cornerRadius(6)

                            HStack {
                                Spacer()
                                IDEPillButton(prominence: .prominent, tint: .blue) {
                                    guard !appInteractions.isLocked() else { return }
                                    onRestoreContent(snap.content)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "arrow.counterclockwise")
                                        Text(L10n.tr("Khôi phục bản này", "Restore this version"))
                                    }
                                    .font(.system(size: 12, weight: .semibold))
                                }
                                .disabled(vault.isLocked)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle(L10n.tr("Lịch sử File — \(fileURL.lastPathComponent)", "File history — {0}", values: ["\(fileURL.lastPathComponent)"]))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Đóng", "Close")) { dismiss() }
                }
            }
            .onAppear {
                timelineService.loadSnapshots(for: fileURL)
            }
        }
    }
}

// MARK: - 3. Interactive Theme Studio Sheet (Customize Every Code Color & App Surface)
public struct ThemeStudioEditorSheet: View {
    @ObservedObject public var preferences: EditorPreferences
    @Environment(\.dismiss) private var dismiss

    @State private var draft: IDEColorPalette

    public init(preferences: EditorPreferences) {
        self.preferences = preferences
        var seed = preferences.activePalette
        if !seed.id.hasPrefix("studio-") {
            seed.id = "studio-\(UUID().uuidString.prefix(6))"
            seed.name = "\(seed.name) Custom"
        }
        self._draft = State(initialValue: seed)
    }

    public var body: some View {
        CompatibleNavigationContainer {
            Form {
                Section(L10n.tr("Xem Trước Trực Tiếp Màu Code & Giao Diện", "Live color preview")) {
                    liveCodePreviewCard
                        .listRowInsets(EdgeInsets())
                }

                Section(L10n.tr("Thông Tin Theme", "Theme information")) {
                    TextField(L10n.tr("Tên Theme", "Theme name"), text: $draft.name)
                        .autocorrectionDisabled()
                    Toggle(L10n.tr("Giao diện tối (Dark Mode)", "Dark mode"), isOn: $draft.isDark)
                }

                Section(L10n.tr("Màu Nền & Khung Ứng Dụng (App Surfaces)", "Background and interface colors")) {
                    hexColorRow(L10n.tr("Nền vùng Code (Editor)", "Editor background"), hex: $draft.editorBackground)
                    hexColorRow(L10n.tr("Nền Sidebar & Drawer", "Sidebar background"), hex: $draft.sidebarBackground)
                    hexColorRow(L10n.tr("Nền Thanh Header", "Header background"), hex: $draft.headerBackground)
                    hexColorRow(L10n.tr("Dòng con trỏ hiện tại", "Current line"), hex: $draft.currentLineBackground)
                    hexColorRow(L10n.tr("Vùng bôi đen (Selection)", "Text selection"), hex: $draft.selectionBackground)
                    hexColorRow(L10n.tr("Chữ mặc định (Foreground)", "Foreground"), hex: $draft.foreground)
                    hexColorRow(L10n.tr("Số dòng (Line Numbers)", "Line numbers"), hex: $draft.gutterForeground)
                    hexColorRow(L10n.tr("Màu nhấn chủ đạo (Accent)", "Accent color"), hex: $draft.accent)
                }

                Section(L10n.tr("Màu Cú Pháp Code (Syntax Highlighting)", "Syntax colors")) {
                    hexColorRow(L10n.tr("Từ khóa (Keyword: if, return, struct)", "Keywords"), hex: $draft.keyword)
                    hexColorRow(L10n.tr("Tên hàm (Function / Method)", "Function names"), hex: $draft.function)
                    hexColorRow(L10n.tr("Kiểu dữ liệu (Class / Struct / Type)", "Data types"), hex: $draft.typeName)
                    hexColorRow(L10n.tr("Chuỗi ký tự (String)", "Strings"), hex: $draft.string)
                    hexColorRow(L10n.tr("Số & Hằng số (Number / Constant)", "Numbers and constants"), hex: $draft.number)
                    hexColorRow(L10n.tr("Biến & Tham số (Variable)", "Variables and parameters"), hex: $draft.variable)
                    hexColorRow(L10n.tr("Thuộc tính (Property / Attribute)", "Properties"), hex: $draft.property)
                    hexColorRow("Thẻ HTML / JSX (Tag)", hex: $draft.tag)
                    hexColorRow(L10n.tr("Toán tử (Operator)", "Operators"), hex: $draft.operatorToken)
                    hexColorRow("Chú thích (Comment)", hex: $draft.comment)
                }

                Section {
                    Button {
                        if let json = exportThemeJSON() {
                            UIPasteboard.general.string = json
                        }
                    } label: {
                        Label(L10n.tr("Copy mã JSON của Theme vào Clipboard", "Copy theme JSON"), systemImage: "doc.on.doc")
                    }
                }
            }
            .navigationTitle(L10n.tr("Thiết kế giao diện", "Theme Studio"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Hủy", "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Lưu & Áp dụng", "Save and apply")) {
                        preferences.customAccentHex = ""
                        preferences.upsertCustomTheme(draft)
                        dismiss()
                    }
                    .font(.body.weight(.bold))
                }
            }
        }
    }

    @ViewBuilder
    private var liveCodePreviewCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(Color(hex: draft.accent)).frame(width: 8, height: 8)
                Text(draft.name)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(Color(hex: draft.foreground))
                Spacer()
                Text("main.cpp")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color(hex: draft.gutterForeground))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(hex: draft.headerBackground))

            VStack(alignment: .leading, spacing: 4) {
                codePreviewLine(num: "1", segments: [
                    ("// 3012 Theme Studio Live Preview", draft.comment)
                ], highlighted: false)
                codePreviewLine(num: "2", segments: [
                    ("struct ", draft.keyword),
                    ("Engine ", draft.typeName),
                    ("{", draft.foreground)
                ], highlighted: false)
                codePreviewLine(num: "3", segments: [
                    ("  int ", draft.keyword),
                    ("run", draft.function),
                    ("(", draft.foreground),
                    ("const ", draft.keyword),
                    ("std::string& ", draft.typeName),
                    ("target", draft.variable),
                    (") {", draft.foreground)
                ], highlighted: true)
                codePreviewLine(num: "4", segments: [
                    ("    auto ", draft.keyword),
                    ("port ", draft.property),
                    ("= ", draft.operatorToken),
                    ("5500", draft.number),
                    (";", draft.foreground)
                ], highlighted: false)
                codePreviewLine(num: "5", segments: [
                    ("    return ", draft.keyword),
                    ("\"http://localhost\"", draft.string),
                    (".size();", draft.function)
                ], highlighted: false)
                codePreviewLine(num: "6", segments: [
                    ("  }", draft.foreground)
                ], highlighted: false)
                codePreviewLine(num: "7", segments: [
                    ("};", draft.foreground)
                ], highlighted: false)
            }
            .padding(.vertical, 10)
            .background(Color(hex: draft.editorBackground))
        }
    }

    @ViewBuilder
    private func codePreviewLine(num: String, segments: [(String, String)], highlighted: Bool) -> some View {
        HStack(spacing: 10) {
            Text(num)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(Color(hex: draft.gutterForeground))
                .frame(width: 18, alignment: .trailing)

            HStack(spacing: 0) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                    Text(seg.0)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Color(hex: seg.1))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .background(highlighted ? Color(hex: draft.currentLineBackground) : Color.clear)
    }

    @ViewBuilder
    private func hexColorRow(_ title: String, hex: Binding<String>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13.5))
            Spacer()
            Text(hex.wrappedValue.uppercased())
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.secondary)
            ColorPicker(
                "",
                selection: Binding(
                    get: { Color(hex: hex.wrappedValue) },
                    set: { newColor in hex.wrappedValue = newColor.toHexString() }
                ),
                supportsOpacity: false
            )
            .labelsHidden()
        }
    }

    private func exportThemeJSON() -> String? {
        guard let data = try? JSONEncoder().encode(draft) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - 4. VS Code Select Language Mode Sheet (64 Languages + Auto-Detect)
public struct LanguageModePickerSheet: View {
    public let fileName: String
    public let autoDetectedLanguage: CodeLanguage
    public let currentOverride: CodeLanguage?
    public let palette: IDEColorPalette
    public var onSelectOverride: (CodeLanguage?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query: String = ""

    public init(
        fileName: String,
        autoDetectedLanguage: CodeLanguage,
        currentOverride: CodeLanguage?,
        palette: IDEColorPalette,
        onSelectOverride: @escaping (CodeLanguage?) -> Void
    ) {
        self.fileName = fileName
        self.autoDetectedLanguage = autoDetectedLanguage
        self.currentOverride = currentOverride
        self.palette = palette
        self.onSelectOverride = onSelectOverride
    }

    private var filteredLanguages: [CodeLanguage] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return CodeLanguage.allCases }
        return CodeLanguage.allCases.filter {
            $0.rawValue.localizedCaseInsensitiveContains(q)
                || $0.shortBadgeName.localizedCaseInsensitiveContains(q)
                || $0.defaultExtension.localizedCaseInsensitiveContains(q)
        }
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField(L10n.tr("Tìm ngôn ngữ lập trình (C++, Rust, Python, TSX, SQL...)", "Search programming languages"), text: $query)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                .padding(10)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(9)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)

                List {
                    Section(L10n.tr("Nhận diện thông minh (Auto-Detect)", "Automatic detection")) {
                        Button {
                            onSelectOverride(nil)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                FileLanguageIconView(language: autoDetectedLanguage, size: 14)
                                    .frame(width: 22)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L10n.tr("Tự động nhận diện — \(autoDetectedLanguage.rawValue)", "Automatic detection — {0}", values: ["\(autoDetectedLanguage.rawValue)"]))
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundColor(.primary)
                                    Text(L10n.tr("Quét từ tên file (\(fileName)), đuôi mở rộng & nội dung shebang/cú pháp", "Based on file name ({0}), extension, shebang and syntax", values: ["\(fileName)"]))
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                }

                                Spacer()

                                if currentOverride == nil {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(Color(hex: palette.accent))
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Section(L10n.tr("Tất cả \(CodeLanguage.allCases.count) Ngôn ngữ hỗ trợ (\(filteredLanguages.count))", "All {0} supported languages ({1})", values: ["\(CodeLanguage.allCases.count)", "\(filteredLanguages.count)"])) {
                        ForEach(filteredLanguages) { lang in
                            let isSelected = (currentOverride == lang)
                            Button {
                                onSelectOverride(lang)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    FileLanguageIconView(language: lang, size: 14)
                                        .frame(width: 22)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(lang.rawValue)
                                            .font(.system(size: 13.5, weight: isSelected ? .bold : .medium))
                                            .foregroundColor(.primary)
                                        Text(".\(lang.defaultExtension) • \(lang.treeSitterLanguage != nil ? "Tree-sitter AST" : "Syntax Engine")")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }

                                    Spacer()

                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundColor(Color(hex: palette.accent))
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
            .navigationTitle(L10n.tr("Chọn Ngôn Ngữ — \(fileName)", "Choose language — {0}", values: ["\(fileName)"]))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Đóng", "Close")) { dismiss() }
                }
            }
        }
    }
}
