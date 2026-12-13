import Photos
import SwiftUI
import UIKit

/// Visual style & export configuration for SnapCode (CodeSnap-style code image generator).
private struct CodeSnapConfig {
    var background: CodeSnapBackgroundPreset = .hyper
    var windowStyle: CodeSnapWindowStyle = .macOSColor
    var aspectRatio: CodeSnapAspectRatio = .auto
    var showLineNumbers: Bool = true
    var showWindowTitle: Bool = true
    var customTitle: String = ""
    var showShadow: Bool = true
    var showWatermark: Bool = true
    var autoDedent: Bool = true
    var padding: CGFloat = 36
    var cornerRadius: CGFloat = 14
    var fontSize: CGFloat = 13.5
}

/// CoreGraphics @3x Retina PNG renderer for iOS 15.0+ (no iOS 16 ImageRenderer dependency).
private enum CodeSnapImageRenderer {
    static func colorHex(for kind: CodeSnapTokenKind, palette: IDEColorPalette) -> String {
        switch kind {
        case .plain: return palette.foreground
        case .comment: return palette.comment
        case .keyword: return palette.keyword
        case .string: return palette.string
        case .number: return palette.number
        case .function: return palette.function
        case .typeName: return palette.typeName
        case .property: return palette.property
        case .operatorToken: return palette.operatorToken
        case .tag: return palette.tag
        case .attribute: return palette.accent
        }
    }

    static func renderPNGImage(
        excerpt: CodeSnapExcerpt,
        languageBadge: String,
        languageHint: String,
        palette: IDEColorPalette,
        config: CodeSnapConfig
    ) -> UIImage {
        let font = UIFont.monospacedSystemFont(ofSize: config.fontSize, weight: .regular)
        let boldFont = UIFont.monospacedSystemFont(ofSize: config.fontSize, weight: .semibold)
        let gutterFont = UIFont.monospacedSystemFont(ofSize: max(10, config.fontSize - 1.5), weight: .regular)
        let titleFont = UIFont.systemFont(ofSize: 12, weight: .semibold)
        let watermarkFont = UIFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)

        let tokenizedLines = CodeSnapCore.tokenize(excerpt.code, languageHint: languageHint)
        let lineHeight = ceil(font.lineHeight * 1.42)
        let maxLineDigits = max(2, String(excerpt.startLineNumber + max(0, tokenizedLines.count - 1)).count)
        let gutterCharWidth = ("8" as NSString).size(withAttributes: [.font: gutterFont]).width
        let gutterWidth: CGFloat = config.showLineNumbers ? (ceil(CGFloat(maxLineDigits) * gutterCharWidth) + 20) : 0

        let cardInnerPadX: CGFloat = 20
        let cardInnerPadBottom: CGFloat = 20
        let headerHeight: CGFloat = (config.windowStyle == .minimal) ? 16 : 38

        // Measure widest line (clamped to sane desktop-card bounds)
        var maxCodeWidth: CGFloat = 280
        for line in excerpt.lines {
            let expanded = line.replacingOccurrences(of: "\t", with: "    ")
            let measured = (expanded as NSString).size(withAttributes: [.font: font]).width
            if measured > maxCodeWidth { maxCodeWidth = measured }
        }
        let clampedCodeWidth = min(max(maxCodeWidth, 280), 860)
        let cardWidth = ceil(cardInnerPadX * 2 + gutterWidth + clampedCodeWidth)

        // Build attributed lines and compute wrapped heights
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight

        var lineEntries: [(number: Int, attr: NSAttributedString, height: CGFloat)] = []
        var totalCodeHeight: CGFloat = 0
        for (idx, tokens) in tokenizedLines.enumerated() {
            let attr = NSMutableAttributedString()
            if tokens.isEmpty {
                attr.append(NSAttributedString(string: " ", attributes: [
                    .font: font,
                    .foregroundColor: UIColor(hexString: palette.foreground),
                    .paragraphStyle: paragraph
                ]))
            } else {
                for tok in tokens {
                    let expanded = tok.text.replacingOccurrences(of: "\t", with: "    ")
                    let tokFont = (tok.kind == .keyword) ? boldFont : font
                    let tokColor = UIColor(hexString: colorHex(for: tok.kind, palette: palette))
                    attr.append(NSAttributedString(string: expanded, attributes: [
                        .font: tokFont,
                        .foregroundColor: tokColor,
                        .paragraphStyle: paragraph
                    ]))
                }
            }
            let bounds = attr.boundingRect(
                with: CGSize(width: clampedCodeWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )
            let h = max(lineHeight, ceil(bounds.height))
            lineEntries.append((excerpt.startLineNumber + idx, attr, h))
            totalCodeHeight += h
        }

        let cardHeight = ceil(headerHeight + totalCodeHeight + cardInnerPadBottom)
        let pad = config.padding
        var canvasWidth = cardWidth + pad * 2
        var canvasHeight = cardHeight + pad * 2 + (config.showWatermark ? 14 : 0)

        if let ratio = config.aspectRatio.ratioValue {
            let currentRatio = canvasWidth / max(1, canvasHeight)
            if currentRatio < ratio {
                canvasWidth = ceil(canvasHeight * CGFloat(ratio))
            } else if currentRatio > ratio {
                canvasHeight = ceil(canvasWidth / CGFloat(ratio))
            }
        }

        // Keep maximum canvas dimensions safe for iOS GPU/RAM (< 1600pt @3x = 4800px)
        canvasWidth = min(canvasWidth, 1600)
        canvasHeight = min(canvasHeight, 2600)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 3.0
        format.opaque = !config.background.isTransparent

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: canvasWidth, height: canvasHeight), format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext

            // 1. Gradient Background (skipped if transparent PNG)
            if !config.background.isTransparent {
                let colors = config.background.gradientHexes.map { UIColor(hexString: $0).cgColor } as CFArray
                let space = CGColorSpaceCreateDeviceRGB()
                if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: nil) {
                    cg.drawLinearGradient(
                        gradient,
                        start: CGPoint(x: 0, y: 0),
                        end: CGPoint(x: canvasWidth, y: canvasHeight),
                        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                    )
                }
            }

            // 2. Centered Editor Card Frame + Optional Drop Shadow
            let cardX = max(pad * 0.5, floor((canvasWidth - cardWidth) / 2.0))
            let cardY = max(pad * 0.5, floor((canvasHeight - cardHeight) / 2.0))
            let cardRect = CGRect(x: cardX, y: cardY, width: cardWidth, height: cardHeight)
            let cardPath = UIBezierPath(roundedRect: cardRect, cornerRadius: config.cornerRadius)

            cg.saveGState()
            if config.showShadow {
                cg.setShadow(
                    offset: CGSize(width: 0, height: 18),
                    blur: 36,
                    color: UIColor.black.withAlphaComponent(0.45).cgColor
                )
            }
            UIColor(hexString: palette.editorBackground).setFill()
            cardPath.fill()
            cg.restoreGState()

            // Subtle inner glass rim
            let borderColor = palette.isDark
                ? UIColor.white.withAlphaComponent(0.14)
                : UIColor.black.withAlphaComponent(0.10)
            borderColor.setStroke()
            cardPath.lineWidth = 1.0
            cardPath.stroke()

            // Clip inner content to card rounded rect
            cg.saveGState()
            cardPath.addClip()

            // 3. Window Header Chrome
            if config.windowStyle != .minimal {
                let headerRect = CGRect(x: cardX, y: cardY, width: cardWidth, height: headerHeight)
                UIColor(hexString: palette.headerBackground).withAlphaComponent(0.65).setFill()
                cg.fill(headerRect)

                let dotY = cardY + (headerHeight - 11) / 2.0
                switch config.windowStyle {
                case .macOSColor:
                    let dotHexes = ["#FF5F56", "#FFBD2E", "#27C93F"]
                    for (idx, hex) in dotHexes.enumerated() {
                        let dotRect = CGRect(x: cardX + 16 + CGFloat(idx) * 19, y: dotY, width: 11, height: 11)
                        UIColor(hexString: hex).setFill()
                        UIBezierPath(ovalIn: dotRect).fill()
                    }
                case .macOSMono:
                    let dotColor = UIColor(hexString: palette.gutterForeground).withAlphaComponent(0.55)
                    for idx in 0..<3 {
                        let dotRect = CGRect(x: cardX + 16 + CGFloat(idx) * 19, y: dotY, width: 11, height: 11)
                        dotColor.setFill()
                        UIBezierPath(ovalIn: dotRect).fill()
                    }
                case .terminalPill:
                    let badgeText = languageBadge as NSString
                    let badgeAttrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.monospacedSystemFont(ofSize: 10.5, weight: .bold),
                        .foregroundColor: UIColor(hexString: palette.accent)
                    ]
                    let badgeSize = badgeText.size(withAttributes: badgeAttrs)
                    let pillRect = CGRect(x: cardX + 14, y: cardY + (headerHeight - 20) / 2.0, width: badgeSize.width + 16, height: 20)
                    UIColor(hexString: palette.accent).withAlphaComponent(0.18).setFill()
                    UIBezierPath(roundedRect: pillRect, cornerRadius: 10).fill()
                    badgeText.draw(at: CGPoint(x: pillRect.minX + 8, y: pillRect.minY + (20 - badgeSize.height) / 2.0), withAttributes: badgeAttrs)
                case .minimal:
                    break
                }

                if config.showWindowTitle {
                    let titleStr = config.customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !titleStr.isEmpty {
                        let titleAttrs: [NSAttributedString.Key: Any] = [
                            .font: titleFont,
                            .foregroundColor: UIColor(hexString: palette.gutterForeground)
                        ]
                        let titleSize = (titleStr as NSString).size(withAttributes: titleAttrs)
                        let tx = cardX + (cardWidth - titleSize.width) / 2.0
                        let ty = cardY + (headerHeight - titleSize.height) / 2.0
                        (titleStr as NSString).draw(at: CGPoint(x: max(cardX + 84, tx), y: ty), withAttributes: titleAttrs)
                    }
                }
            }

            // 4. Syntax-Highlighted Code & Line Numbers
            let gutterParagraph = NSMutableParagraphStyle()
            gutterParagraph.alignment = .right
            let gutterAttrs: [NSAttributedString.Key: Any] = [
                .font: gutterFont,
                .foregroundColor: UIColor(hexString: palette.gutterForeground).withAlphaComponent(0.72),
                .paragraphStyle: gutterParagraph
            ]

            var yCursor = cardY + headerHeight + 4
            for entry in lineEntries {
                if config.showLineNumbers {
                    let numStr = "\(entry.number)" as NSString
                    let numRect = CGRect(
                        x: cardX + cardInnerPadX,
                        y: yCursor + (lineHeight - gutterFont.lineHeight) / 2.0,
                        width: gutterWidth - 14,
                        height: lineHeight
                    )
                    numStr.draw(in: numRect, withAttributes: gutterAttrs)
                }
                let codeRect = CGRect(
                    x: cardX + cardInnerPadX + gutterWidth,
                    y: yCursor,
                    width: clampedCodeWidth,
                    height: entry.height
                )
                entry.attr.draw(with: codeRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                yCursor += entry.height
            }
            cg.restoreGState()

            // 5. Optional Subtle Watermark
            if config.showWatermark {
                let mark = "3012 IDE" as NSString
                let markColor = config.background.isTransparent
                    ? UIColor(hexString: palette.gutterForeground).withAlphaComponent(0.75)
                    : UIColor.white.withAlphaComponent(0.72)
                let markAttrs: [NSAttributedString.Key: Any] = [
                    .font: watermarkFont,
                    .foregroundColor: markColor
                ]
                let mSize = mark.size(withAttributes: markAttrs)
                let mx = cardRect.maxX - mSize.width - 4
                let my = min(canvasHeight - mSize.height - 6, cardRect.maxY + 8)
                mark.draw(at: CGPoint(x: mx, y: my), withAttributes: markAttrs)
            }
        }
    }
}

/// Interactive VS Code CodeSnap / Ray.so-style Code Preview & Retina PNG Export Studio.
public struct CodeSnapPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var preferences: EditorPreferences

    let fileName: String
    let fullCode: String
    let selectedRange: NSRange?
    let language: CodeLanguage

    @State private var config = CodeSnapConfig()
    @State private var selectedThemeID: String = "__active__"
    @State private var useSelectionOnly: Bool = false
    @State private var fromLine: Int = 1
    @State private var toLine: Int = 40
    @State private var exportNotice: String? = nil
    @State private var exportIsError: Bool = false
    @State private var isExporting: Bool = false

    public init(
        fileName: String,
        fullCode: String,
        selectedRange: NSRange?,
        language: CodeLanguage,
        preferences: EditorPreferences
    ) {
        self.fileName = fileName
        self.fullCode = fullCode
        self.selectedRange = selectedRange
        self.language = language
        self.preferences = preferences
    }

    private var hasSelection: Bool {
        (selectedRange?.length ?? 0) > 0
    }

    private var totalFileLines: Int {
        max(1, CodeSnapCore.allLines(of: fullCode).count)
    }

    private var activeThemePalette: IDEColorPalette {
        if selectedThemeID == "__active__" {
            return preferences.activePalette
        }
        return preferences.allThemes.first(where: { $0.id == selectedThemeID }) ?? preferences.activePalette
    }

    private var currentExcerpt: CodeSnapExcerpt {
        if useSelectionOnly && hasSelection {
            return CodeSnapCore.extractExcerpt(
                from: fullCode,
                selectedRange: selectedRange,
                autoDedent: config.autoDedent
            )
        }
        return CodeSnapCore.extractLines(
            from: fullCode,
            fromLine: fromLine,
            toLine: toLine,
            autoDedent: config.autoDedent
        )
    }

    public var body: some View {
        let palette = activeThemePalette
        let excerpt = currentExcerpt

        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                // 1. Live Interactive Preview Stage
                GeometryReader { stageGeo in
                    ScrollView([.vertical, .horizontal], showsIndicators: true) {
                        livePreviewCanvas(excerpt: excerpt, palette: palette)
                            .padding(14)
                            .frame(minWidth: stageGeo.size.width, minHeight: stageGeo.size.height, alignment: .center)
                    }
                }
                .frame(height: 285)
                .background(
                    ZStack {
                        Color(uiColor: .secondarySystemGroupedBackground)
                        if config.background.isTransparent {
                            checkerboardPattern
                                .opacity(0.22)
                        }
                    }
                )
                .overlay(alignment: .bottomLeading) {
                    Text("L\(excerpt.startLineNumber)–\(excerpt.endLineNumber) • \(config.aspectRatio.title) • @3x PNG")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())
                        .padding(8)
                }

                Divider()

                // 2. 1-Tap Export Action Bar (Copy PNG / Save Photos / Share)
                HStack(spacing: 8) {
                    Button {
                        copySnapshotToClipboard(excerpt: excerpt, palette: palette)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.on.clipboard")
                            Text(preferences.tr("Sao chép", "Copy PNG"))
                        }
                        .font(.system(size: 12.5, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.accentColor)
                        .foregroundColor(.white)
                        .cornerRadius(9)
                    }
                    .buttonStyle(.plain)
                    .disabled(isExporting)

                    Button {
                        saveSnapshotToPhotos(excerpt: excerpt, palette: palette)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.arrow.down")
                            Text(preferences.tr("Lưu Ảnh", "Photos"))
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.green.opacity(0.18))
                        .foregroundColor(.green)
                        .cornerRadius(9)
                    }
                    .buttonStyle(.plain)
                    .disabled(isExporting)

                    Button {
                        shareSnapshotPNG(excerpt: excerpt, palette: palette)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.arrow.up")
                            Text(preferences.tr("Chia sẻ", "Share"))
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.secondary.opacity(0.16))
                        .foregroundColor(.primary)
                        .cornerRadius(9)
                    }
                    .buttonStyle(.plain)
                    .disabled(isExporting)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(uiColor: .systemBackground))

                if let notice = exportNotice {
                    HStack(spacing: 6) {
                        Image(systemName: exportIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundColor(exportIsError ? .orange : .green)
                        Text(notice)
                            .font(.caption)
                            .foregroundColor(exportIsError ? .orange : .green)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                    .background(Color(uiColor: .systemBackground))
                }

                Divider()

                // 3. Customization Controls Form
                Form {
                    // Background Gradient Swatches
                    Section(preferences.tr("Nền & Khung Ảnh", "Background & Frame")) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(CodeSnapBackgroundPreset.allCases) { preset in
                                    Button {
                                        config.background = preset
                                    } label: {
                                        VStack(spacing: 4) {
                                            ZStack {
                                                if preset.isTransparent {
                                                    RoundedRectangle(cornerRadius: 10)
                                                        .fill(Color.secondary.opacity(0.18))
                                                        .overlay(
                                                            Image(systemName: "checkerboard.rectangle")
                                                                .font(.system(size: 16))
                                                                .foregroundColor(.secondary)
                                                        )
                                                } else {
                                                    RoundedRectangle(cornerRadius: 10)
                                                        .fill(
                                                            LinearGradient(
                                                                colors: preset.gradientHexes.map { Color(hex: $0) },
                                                                startPoint: .topLeading,
                                                                endPoint: .bottomTrailing
                                                            )
                                                        )
                                                }
                                            }
                                            .frame(width: 44, height: 34)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 10)
                                                    .stroke(config.background == preset ? Color.accentColor : Color.clear, lineWidth: 2.5)
                                            )

                                            Text(preset.title)
                                                .font(.system(size: 10, weight: config.background == preset ? .bold : .regular))
                                                .foregroundColor(config.background == preset ? .accentColor : .secondary)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 4)
                        }

                        Picker(preferences.tr("Kiểu cửa sổ", "Window Style"), selection: $config.windowStyle) {
                            ForEach(CodeSnapWindowStyle.allCases) { style in
                                Text(style.title).tag(style)
                            }
                        }
                        .pickerStyle(.segmented)

                        Picker(preferences.tr("Tỉ lệ khung hình", "Aspect Ratio"), selection: $config.aspectRatio) {
                            ForEach(CodeSnapAspectRatio.allCases) { ratio in
                                Text(ratio.title).tag(ratio)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    // Code Theme & Snippet Scope
                    Section(preferences.tr("Theme Code & Phạm vi dòng", "Code Theme & Scope")) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                themeChip(id: "__active__", title: preferences.tr("Theme đang dùng", "Active Theme"), palette: preferences.activePalette)
                                ForEach(preferences.allThemes.prefix(12)) { theme in
                                    themeChip(id: theme.id, title: theme.name, palette: theme)
                                }
                            }
                            .padding(.vertical, 2)
                        }

                        if hasSelection {
                            Toggle(preferences.tr("Chỉ chụp đoạn code đang bôi đen", "Use Selected Snippet Only"), isOn: $useSelectionOnly)
                        }

                        if !useSelectionOnly || !hasSelection {
                            Stepper(
                                preferences.tr("Từ dòng: \(fromLine)", "From Line: \(fromLine)"),
                                value: Binding(
                                    get: { fromLine },
                                    set: { newVal in
                                        fromLine = max(1, min(newVal, totalFileLines))
                                        if toLine < fromLine { toLine = fromLine }
                                    }
                                ),
                                in: 1...totalFileLines
                            )
                            Stepper(
                                preferences.tr("Đến dòng: \(toLine) / \(totalFileLines)", "To Line: \(toLine) / \(totalFileLines)"),
                                value: Binding(
                                    get: { toLine },
                                    set: { newVal in
                                        toLine = max(fromLine, min(newVal, totalFileLines))
                                    }
                                ),
                                in: fromLine...totalFileLines
                            )
                        }

                        Toggle(preferences.tr("Tự căn lề trái (Auto-Dedent)", "Auto-Dedent Indentation"), isOn: $config.autoDedent)
                    }

                    // Typography & Details
                    Section(preferences.tr("Hiển thị & Cỡ chữ", "Display & Typography")) {
                        Toggle(preferences.tr("Hiện số dòng", "Show Line Numbers"), isOn: $config.showLineNumbers)
                        Toggle(preferences.tr("Hiện tiêu đề tệp", "Show File Title"), isOn: $config.showWindowTitle)
                        if config.showWindowTitle {
                            TextField(preferences.tr("Tiêu đề cửa sổ...", "Window title..."), text: $config.customTitle)
                                .font(.system(size: 13, design: .monospaced))
                        }
                        Toggle(preferences.tr("Đổ bóng cửa sổ", "Drop Shadow"), isOn: $config.showShadow)
                        Toggle(preferences.tr("Watermark '3012 IDE'", "Show '3012 IDE' Watermark"), isOn: $config.showWatermark)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(preferences.tr("Đệm nền (Padding)", "Padding"))
                                Spacer()
                                Text("\(Int(config.padding)) pt")
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                            Slider(value: $config.padding, in: 16...64, step: 4)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(preferences.tr("Cỡ chữ code", "Code Font Size"))
                                Spacer()
                                Text("\(String(format: "%.1f", config.fontSize)) pt")
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                            Slider(value: $config.fontSize, in: 10.5...18, step: 0.5)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(preferences.tr("Bo góc cửa sổ", "Corner Radius"))
                                Spacer()
                                Text("\(Int(config.cornerRadius)) pt")
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                            Slider(value: $config.cornerRadius, in: 6...24, step: 2)
                        }
                    }
                }
            }
            .navigationTitle("SnapCode Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) { dismiss() }
                }
            }
            .onAppear {
                if config.customTitle.isEmpty {
                    config.customTitle = fileName
                }
                useSelectionOnly = hasSelection
                fromLine = 1
                toLine = min(totalFileLines, 45)
            }
        }
    }

    // MARK: - Live SwiftUI Preview Canvas
    @ViewBuilder
    private func livePreviewCanvas(excerpt: CodeSnapExcerpt, palette: IDEColorPalette) -> some View {
        let tokenized = CodeSnapCore.tokenize(excerpt.code, languageHint: language.rawValue)
        let maxDigits = max(2, String(excerpt.startLineNumber + max(0, tokenized.count - 1)).count)

        let cardView = VStack(alignment: .leading, spacing: 0) {
            if config.windowStyle != .minimal {
                ZStack {
                    HStack(spacing: 6) {
                        switch config.windowStyle {
                        case .macOSColor:
                            Circle().fill(Color(hex: "#FF5F56")).frame(width: 10, height: 10)
                            Circle().fill(Color(hex: "#FFBD2E")).frame(width: 10, height: 10)
                            Circle().fill(Color(hex: "#27C93F")).frame(width: 10, height: 10)
                        case .macOSMono:
                            ForEach(0..<3, id: \.self) { _ in
                                Circle()
                                    .fill(Color(hex: palette.gutterForeground).opacity(0.55))
                                    .frame(width: 10, height: 10)
                            }
                        case .terminalPill:
                            Text(language.shortBadgeName)
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color(hex: palette.accent).opacity(0.20))
                                .foregroundColor(Color(hex: palette.accent))
                                .clipShape(Capsule())
                        case .minimal:
                            EmptyView()
                        }
                        Spacer()
                    }
                    if config.showWindowTitle && !config.customTitle.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text(config.customTitle)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                            .lineLimit(1)
                            .padding(.horizontal, 62)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Color(hex: palette.headerBackground).opacity(0.65))
            }

            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(tokenized.enumerated()), id: \.offset) { idx, tokens in
                    HStack(alignment: .top, spacing: 10) {
                        if config.showLineNumbers {
                            Text("\(excerpt.startLineNumber + idx)")
                                .font(.system(size: max(9.5, config.fontSize - 1.5), design: .monospaced))
                                .foregroundColor(Color(hex: palette.gutterForeground).opacity(0.72))
                                .frame(width: CGFloat(maxDigits) * 8.5 + 4, alignment: .trailing)
                        }
                        highlightedLineText(tokens: tokens, palette: palette)
                            .font(.system(size: config.fontSize, design: .monospaced))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .background(Color(hex: palette.editorBackground))
        .clipShape(RoundedRectangle(cornerRadius: config.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: config.cornerRadius, style: .continuous)
                .stroke(palette.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.10), lineWidth: 1)
        )
        .shadow(
            color: config.showShadow ? Color.black.opacity(0.42) : .clear,
            radius: config.showShadow ? 20 : 0,
            x: 0,
            y: config.showShadow ? 12 : 0
        )

        VStack(alignment: .trailing, spacing: 6) {
            cardView
            if config.showWatermark {
                Text("3012 IDE")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(config.background.isTransparent ? Color(hex: palette.gutterForeground) : .white.opacity(0.78))
                    .padding(.trailing, 4)
            }
        }
        .padding(config.padding * 0.65)
        .background(
            Group {
                if config.background.isTransparent {
                    Color.clear
                } else {
                    LinearGradient(
                        colors: config.background.gradientHexes.map { Color(hex: $0) },
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func highlightedLineText(tokens: [CodeSnapToken], palette: IDEColorPalette) -> Text {
        if tokens.isEmpty {
            return Text(" ")
        }
        return tokens.reduce(Text("")) { acc, tok in
            let expanded = tok.text.replacingOccurrences(of: "\t", with: "    ")
            let hex = CodeSnapImageRenderer.colorHex(for: tok.kind, palette: palette)
            let piece = Text(expanded)
                .foregroundColor(Color(hex: hex))
                .fontWeight(tok.kind == .keyword ? .semibold : .regular)
            return acc + piece
        }
    }

    @ViewBuilder
    private func themeChip(id: String, title: String, palette: IDEColorPalette) -> some View {
        let isSelected = (selectedThemeID == id)
        Button {
            selectedThemeID = id
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(Color(hex: palette.editorBackground))
                    .overlay(Circle().stroke(Color(hex: palette.accent), lineWidth: 2))
                    .frame(width: 12, height: 12)
                Text(title)
                    .font(.system(size: 11, weight: isSelected ? .bold : .medium))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(isSelected ? Color.accentColor.opacity(0.20) : Color.secondary.opacity(0.12))
            .foregroundColor(isSelected ? .accentColor : .primary)
            .cornerRadius(7)
        }
        .buttonStyle(.plain)
    }

    private var checkerboardPattern: some View {
        GeometryReader { geo in
            let step: CGFloat = 12
            let cols = Int(ceil(geo.size.width / step))
            let rows = Int(ceil(geo.size.height / step))
            Path { path in
                for r in 0..<rows {
                    for c in 0..<cols where (r + c).isMultiple(of: 2) {
                        path.addRect(CGRect(x: CGFloat(c) * step, y: CGFloat(r) * step, width: step, height: step))
                    }
                }
            }
            .fill(Color.gray.opacity(0.35))
        }
    }

    // MARK: - Export Actions
    private func renderExportImage(excerpt: CodeSnapExcerpt, palette: IDEColorPalette) -> UIImage {
        CodeSnapImageRenderer.renderPNGImage(
            excerpt: excerpt,
            languageBadge: language.shortBadgeName,
            languageHint: language.rawValue,
            palette: palette,
            config: config
        )
    }

    private func copySnapshotToClipboard(excerpt: CodeSnapExcerpt, palette: IDEColorPalette) {
        isExporting = true
        defer { isExporting = false }
        let image = renderExportImage(excerpt: excerpt, palette: palette)
        if let png = image.pngData() {
            UIPasteboard.general.setData(png, forPasteboardType: "public.png")
        } else {
            UIPasteboard.general.image = image
        }
        exportIsError = false
        exportNotice = preferences.tr(
            "Đã sao chép ảnh SnapCode PNG @3x (\(Int(image.size.width * 3))×\(Int(image.size.height * 3))px)!",
            "Copied @3x Retina PNG (\(Int(image.size.width * 3))×\(Int(image.size.height * 3))px) to clipboard!"
        )
    }

    private func saveSnapshotToPhotos(excerpt: CodeSnapExcerpt, palette: IDEColorPalette) {
        isExporting = true
        let image = renderExportImage(excerpt: excerpt, palette: palette)
        guard let pngData = image.pngData() else {
            isExporting = false
            exportIsError = true
            exportNotice = preferences.tr("Không thể mã hóa ảnh PNG.", "Failed to encode PNG image.")
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in
                    isExporting = false
                    exportIsError = true
                    exportNotice = preferences.tr(
                        "Chưa có quyền lưu Ảnh. Hãy cấp quyền trong Cài đặt iOS.",
                        "Photo Library add permission denied in iOS Settings."
                    )
                }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: .photo, data: pngData, options: nil)
            }) { success, error in
                Task { @MainActor in
                    isExporting = false
                    if success {
                        exportIsError = false
                        exportNotice = preferences.tr("Đã lưu ảnh SnapCode vào Thư viện Ảnh!", "Saved SnapCode PNG to Photos!")
                    } else {
                        exportIsError = true
                        exportNotice = preferences.tr("Lỗi lưu Ảnh: ", "Save failed: ") + (error?.localizedDescription ?? "Unknown error")
                    }
                }
            }
        }
    }

    private func shareSnapshotPNG(excerpt: CodeSnapExcerpt, palette: IDEColorPalette) {
        isExporting = true
        defer { isExporting = false }
        let image = renderExportImage(excerpt: excerpt, palette: palette)
        guard let pngData = image.pngData() else {
            exportIsError = true
            exportNotice = preferences.tr("Không thể tạo file PNG.", "Could not encode PNG.")
            return
        }
        let stem = (fileName as NSString).deletingPathExtension
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: " ", with: "_")
        let safeStem = stem.isEmpty ? "code" : stem
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeStem)-snapcode.png")
        do {
            try pngData.write(to: outURL, options: .atomic)
            exportIsError = false
            exportNotice = preferences.tr("Đang mở bảng chia sẻ PNG...", "Opening PNG Share Sheet...")
            NativeDocumentPickerPresenter.shared.presentShareSheet(for: outURL)
        } catch {
            exportIsError = true
            exportNotice = preferences.tr("Lỗi xuất file: ", "Export error: ") + error.localizedDescription
        }
    }
}
