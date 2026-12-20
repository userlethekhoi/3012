import Photos
import SwiftUI
import UIKit

// MARK: - SnapCode Interactive Studio Sheet

/// Interactive VS Code CodeSnap / Ray.so-style Code Preview & Retina PNG Export Studio.
public struct CodeSnapPreviewSheet: View {
    @Environment(\.appInteractions) var appInteractions
    enum ExportActionKind {
        case copy
        case savePhotos
        case share
    }

    struct ExportPNGResult: Sendable {
        let pngData: Data?
        let pixelWidth: Int
        let pixelHeight: Int
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject var preferences: EditorPreferences

    let fileName: String
    let fullCode: String
    let selectedRange: NSRange?
    let language: CodeLanguage

    @State var config = CodeSnapConfig()
    @State var selectedThemeID: String = "__active__"
    @State private var useSelectionOnly: Bool = false
    @State private var fromLine: Int = 1
    @State private var toLine: Int = 40
    @State private var activeFunctionScope: Bool = false

    // Cached excerpt & tokenized lines (never re-tokenized on slider drags!)
    @State private var cachedExcerpt: CodeSnapExcerpt = CodeSnapExcerpt(
        code: "",
        lines: [""],
        startLineNumber: 1,
        endLineNumber: 1,
        totalFileLines: 1,
        fromSelection: false
    )
    @State var cachedTokenizedLines: [[CodeSnapToken]] = [[]]
    @State private var cachedTotalFileLines: Int
    @State var excerptRevision: Int = 0
    @State private var layoutRevision: Int = 0
    @State private var cachedLayout: CodeSnapResolvedLayout? = nil
    @State private var didInitialize: Bool = false

    // Interactive stage zoom / height / fullscreen state
    @State private var stageHeight: CGFloat = 310
    @State private var dragStartStageHeight: CGFloat? = nil
    @State var zoomPercent: Int = 100
    @State var isAtFitScale: Bool = true
    @State var fitTrigger: Int = 0
    @State var zoomCommand: ZoomStageCommand? = nil
    @State private var zoomCommandCounter: Int = 0
    @State var showFullscreenPreview: Bool = false
    @State var fullscreenZoomPercent: Int = 100
    @State var fullscreenIsAtFit: Bool = true
    @State var fullscreenFitTrigger: Int = 0
    @State var fullscreenZoomCommand: ZoomStageCommand? = nil

    // Export status
    @State var exportNotice: String? = nil
    @State var exportIsError: Bool = false
    @State var isExporting: Bool = false
    @State var activeExportAction: ExportActionKind? = nil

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
        self._cachedTotalFileLines = State(initialValue: max(1, CodeSnapCore.allLines(of: fullCode).count))
    }

    private var hasSelection: Bool {
        (selectedRange?.length ?? 0) > 0
    }

    private var totalFileLines: Int {
        cachedTotalFileLines
    }

    private var cursorLineNumber: Int {
        guard let loc = selectedRange?.location, loc >= 0 else { return fromLine }
        let ns = fullCode as NSString
        let safeLoc = max(0, min(loc, ns.length))
        let prefix = CodeSnapCore.normalizeNewlines(ns.substring(to: safeLoc))
        return prefix.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
    }

    private var activeThemePalette: IDEColorPalette {
        if selectedThemeID == "__active__" {
            return preferences.activePalette
        }
        return preferences.allThemes.first(where: { $0.id == selectedThemeID }) ?? preferences.activePalette
    }

    private func computeCurrentExcerpt() -> CodeSnapExcerpt {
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

    private func refreshExcerptAndTokens() {
        let excerpt = computeCurrentExcerpt()
        cachedExcerpt = excerpt
        cachedTokenizedLines = CodeSnapCore.tokenize(excerpt.code, languageHint: language.rawValue)
        excerptRevision &+= 1
        refreshResolvedLayout()
    }

    private func currentLayoutSignature(for renderPalette: CodeSnapRenderPalette) -> CodeSnapLayoutSignature {
        CodeSnapLayoutSignature(
            excerptRevision: excerptRevision,
            palette: renderPalette,
            config: config,
            languageBadge: language.shortBadgeName
        )
    }

    private func resolveCurrentLayout(renderPalette: CodeSnapRenderPalette) -> CodeSnapResolvedLayout {
        CodeSnapLayoutEngine.resolve(
            excerpt: cachedExcerpt,
            tokenizedLines: cachedTokenizedLines,
            languageBadge: language.shortBadgeName,
            palette: renderPalette,
            config: config
        )
    }

    private func refreshResolvedLayout() {
        let renderPalette = CodeSnapRenderPalette(from: activeThemePalette)
        cachedLayout = resolveCurrentLayout(renderPalette: renderPalette)
        layoutRevision &+= 1
    }

    func sendStageZoom(_ kind: ZoomStageCommandKind, fullscreen: Bool = false) {
        zoomCommandCounter += 1
        let cmd = ZoomStageCommand(token: zoomCommandCounter, kind: kind)
        if fullscreen {
            fullscreenZoomCommand = cmd
        } else {
            zoomCommand = cmd
        }
    }

    func adjustCardWidth(delta: CGFloat, currentResolvedWidth: CGFloat) {
        let base = config.manualCardWidth ?? currentResolvedWidth
        let stepped = ((base + delta) / 10.0).rounded() * 10.0
        config.manualCardWidth = min(
            max(stepped, CodeSnapLayoutEngine.minManualCardWidth),
            CodeSnapLayoutEngine.maxManualCardWidth
        )
    }

    public var body: some View {
        let palette = activeThemePalette
        let renderPalette = CodeSnapRenderPalette(from: palette)
        let layoutSignature = currentLayoutSignature(for: renderPalette)
        let excerpt = cachedExcerpt
        let layout = cachedLayout ?? resolveCurrentLayout(renderPalette: renderPalette)
        let stageContentSize = CGSize(
            width: CGFloat(layout.metrics.logicalCanvasWidth),
            height: CGFloat(layout.metrics.logicalCanvasHeight)
        )

        CompatibleNavigationContainer {
            GeometryReader { rootGeo in
                let maxStageHeight = max(260, rootGeo.size.height * 0.65)
                let clampedStageHeight = min(max(stageHeight, 210), maxStageHeight)

                VStack(spacing: 0) {
                    // 1. Live Zoomable & Pannable Preview Stage (Native UIScrollView)
                    ZStack {
                        Color(uiColor: .secondarySystemGroupedBackground)
                        if config.background.isTransparent {
                            checkerboardPattern
                                .opacity(0.24)
                        }

                        ZoomableSnapStageView(
                            contentKey: layoutRevision,
                            contentSize: stageContentSize,
                            fitTrigger: fitTrigger,
                            zoomCommand: zoomCommand,
                            zoomPercent: $zoomPercent,
                            isAtFitScale: $isAtFitScale
                        ) {
                            livePreviewCanvas(layout: layout, palette: palette)
                        }
                    }
                    .frame(height: clampedStageHeight)
                    .clipped()
                    .overlay(alignment: .top) {
                        HStack(spacing: 6) {
                            Text("L\(excerpt.startLineNumber)–\(excerpt.endLineNumber) • \(config.aspectRatio.title) • @3x")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.ultraThinMaterial)
                                .clipShape(Capsule())

                            Spacer(minLength: 6)

                            // Quick Card Width Resize Pill (-40 / width / +40) — zero gesture conflict with UIScrollView
                            HStack(spacing: 4) {
                                Button {
                                    adjustCardWidth(delta: -40, currentResolvedWidth: layout.cardWidth)
                                } label: {
                                    Text("−40")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 4)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    config.manualCardWidth = nil
                                    fitTrigger += 1
                                } label: {
                                    Text(config.manualCardWidth == nil ? "Auto \(Int(layout.cardWidth))" : "\(Int(layout.cardWidth))pt")
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .foregroundColor(config.manualCardWidth == nil ? .secondary : .accentColor)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 4)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    adjustCardWidth(delta: 40, currentResolvedWidth: layout.cardWidth)
                                } label: {
                                    Text("+40")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 4)
                                }
                                .buttonStyle(.plain)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 4)
                            .background(.ultraThinMaterial)
                            .clipShape(Capsule())
                        }
                        .padding(8)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        // Floating Zoom / Wrap / Fullscreen Control Pill
                        HStack(spacing: 2) {
                            Button {
                                sendStageZoom(.zoomOut)
                            } label: {
                                Image(systemName: "minus")
                                    .font(.system(size: 11, weight: .bold))
                                    .frame(width: 26, height: 24)
                            }
                            .buttonStyle(.plain)

                            Button {
                                sendStageZoom(.fit)
                            } label: {
                                Text(isAtFitScale ? "Fit" : "\(zoomPercent)%")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .frame(minWidth: 34, minHeight: 24)
                            }
                            .buttonStyle(.plain)

                            Button {
                                sendStageZoom(.zoomIn)
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .bold))
                                    .frame(width: 26, height: 24)
                            }
                            .buttonStyle(.plain)

                            Rectangle()
                                .fill(Color.secondary.opacity(0.30))
                                .frame(width: 1, height: 14)
                                .padding(.horizontal, 2)

                            Button {
                                config.wordWrap.toggle()
                                fitTrigger += 1
                            } label: {
                                Text(L10n.tr("Ngắt dòng", "Wrap"))
                                    .font(.system(size: 10, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(config.wordWrap ? Color.accentColor.opacity(0.22) : Color.clear)
                                    .foregroundColor(config.wordWrap ? .accentColor : .secondary)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                fullscreenFitTrigger += 1
                                showFullscreenPreview = true
                            } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .frame(width: 26, height: 24)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())
                        .padding(8)
                    }

                    // 2. Draggable Stage Height Divider
                    ZStack {
                        Color(uiColor: .systemBackground)
                        VStack(spacing: 0) {
                            Divider()
                            Spacer(minLength: 0)
                            Capsule()
                                .fill(dragStartStageHeight != nil ? Color.accentColor : Color.secondary.opacity(0.45))
                                .frame(width: 40, height: 4.5)
                            Spacer(minLength: 0)
                            Divider()
                        }
                    }
                    .frame(height: 20)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .named("SnapCodeRoot"))
                            .onChanged { value in
                                if dragStartStageHeight == nil {
                                    dragStartStageHeight = clampedStageHeight
                                }
                                let base = dragStartStageHeight ?? clampedStageHeight
                                stageHeight = min(max(base + value.translation.height, 210), maxStageHeight)
                            }
                            .onEnded { _ in
                                dragStartStageHeight = nil
                            }
                    )

                    // 3. 1-Tap Export Action Bar (Copy PNG / Save Photos / Share)
                    HStack(spacing: 8) {
                        Button {
                            copySnapshotToClipboard(excerpt: excerpt, palette: palette)
                        } label: {
                            HStack(spacing: 5) {
                                if isExporting && activeExportAction == .copy {
                                    ProgressView()
                                        .tint(.white)
                                        .scaleEffect(0.75)
                                } else {
                                    Image(systemName: "doc.on.clipboard")
                                }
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
                                if isExporting && activeExportAction == .savePhotos {
                                    ProgressView()
                                        .scaleEffect(0.75)
                                } else {
                                    Image(systemName: "square.and.arrow.down")
                                }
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
                                if isExporting && activeExportAction == .share {
                                    ProgressView()
                                        .scaleEffect(0.75)
                                } else {
                                    Image(systemName: "square.and.arrow.up")
                                }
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

                    // 4. Customization Controls Form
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
                            .pickerStyle(.menu)

                            Picker(preferences.tr("Tỉ lệ khung hình", "Aspect Ratio"), selection: $config.aspectRatio) {
                                ForEach(CodeSnapAspectRatio.allCases) { ratio in
                                    Text(ratio.title).tag(ratio)
                                }
                            }
                            .pickerStyle(.menu)
                        }

                        // Code Window Width & Word Wrap
                        Section(preferences.tr("Kích thước Khung Code & Xuống dòng", "Code Window Width & Wrapping")) {
                            Toggle(preferences.tr("Tự xuống dòng (Word Wrap)", "Word Wrap"), isOn: $config.wordWrap)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 7) {
                                    ForEach(CodeSnapWidthPreset.allCases) { preset in
                                        let isSelected: Bool = {
                                            if let w = preset.widthValue {
                                                if let current = config.manualCardWidth {
                                                    return abs(current - w) < 1
                                                }
                                                return false
                                            }
                                            return config.manualCardWidth == nil
                                        }()
                                        Button {
                                            config.manualCardWidth = preset.widthValue
                                            fitTrigger += 1
                                        } label: {
                                            Text(preset.shortLabel)
                                                .font(.system(size: 11, weight: isSelected ? .bold : .medium))
                                                .padding(.horizontal, 9)
                                                .padding(.vertical, 5)
                                                .background(isSelected ? Color.accentColor.opacity(0.20) : Color.secondary.opacity(0.12))
                                                .foregroundColor(isSelected ? .accentColor : .primary)
                                                .cornerRadius(7)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.vertical, 2)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(preferences.tr("Chiều rộng cửa sổ code", "Code Window Width"))
                                    Spacer()
                                    if let manualW = config.manualCardWidth {
                                        Text("\(Int(manualW)) pt")
                                            .font(.caption.monospacedDigit())
                                            .foregroundColor(.accentColor)
                                        Button(preferences.tr("Tự động", "Auto")) {
                                            config.manualCardWidth = nil
                                            fitTrigger += 1
                                        }
                                        .font(.caption)
                                    } else {
                                        Text(L10n.tr("Tự động (\(Int(layout.cardWidth)) pt)", "Auto ({0} pt)", values: ["\(Int(layout.cardWidth))"]))
                                            .font(.caption.monospacedDigit())
                                            .foregroundColor(.secondary)
                                    }
                                }
                                Slider(
                                    value: Binding(
                                        get: {
                                            min(
                                                max(config.manualCardWidth ?? layout.cardWidth, CodeSnapLayoutEngine.minManualCardWidth),
                                                CodeSnapLayoutEngine.maxManualCardWidth
                                            )
                                        },
                                        set: { newVal in
                                            config.manualCardWidth = newVal
                                        }
                                    ),
                                    in: CodeSnapLayoutEngine.minManualCardWidth...CodeSnapLayoutEngine.maxManualCardWidth,
                                    step: 10
                                )
                            }
                        }

                        // Code Theme & Snippet Scope
                        Section(preferences.tr("Theme Code & Phạm vi dòng", "Code Theme & Scope")) {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    themeChip(
                                        id: "__active__",
                                        title: preferences.tr("Theme đang dùng", "Active Theme"),
                                        palette: preferences.activePalette
                                    )
                                    ForEach(preferences.allThemes) { theme in
                                        themeChip(id: theme.id, title: theme.name, palette: theme)
                                    }
                                }
                                .padding(.vertical, 2)
                            }

                            // Quick Scope Chips
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 7) {
                                    if hasSelection {
                                        scopeChip(
                                            title: preferences.tr("Đoạn bôi đen", "Selection"),
                                            systemImage: "selection.pin.in.out",
                                            isActive: useSelectionOnly
                                        ) {
                                            activeFunctionScope = false
                                            useSelectionOnly = true
                                            fitTrigger += 1
                                        }
                                    }
                                    scopeChip(
                                        title: preferences.tr("Hàm hiện tại", "Current Function"),
                                        systemImage: "curlybraces",
                                        isActive: !useSelectionOnly && activeFunctionScope
                                    ) {
                                        let range = CodeSnapCore.extractFunctionBlock(
                                            from: fullCode,
                                            aroundLine: cursorLineNumber,
                                            maxLines: 80
                                        )
                                        useSelectionOnly = false
                                        fromLine = range.lowerBound
                                        toLine = range.upperBound
                                        activeFunctionScope = true
                                        fitTrigger += 1
                                    }
                                    scopeChip(
                                        title: preferences.tr("Toàn file", "Full File"),
                                        systemImage: "doc.plaintext",
                                        isActive: !useSelectionOnly && !activeFunctionScope && fromLine == 1 && toLine == totalFileLines
                                    ) {
                                        activeFunctionScope = false
                                        useSelectionOnly = false
                                        fromLine = 1
                                        toLine = totalFileLines
                                        fitTrigger += 1
                                    }
                                }
                                .padding(.vertical, 2)
                            }

                            if hasSelection {
                                Toggle(preferences.tr("Chỉ chụp đoạn code đang bôi đen", "Use Selected Snippet Only"), isOn: $useSelectionOnly)
                            }

                            if !useSelectionOnly || !hasSelection {
                                Stepper(
                                    preferences.tr("Từ dòng: \(fromLine)", "From Line: {0}", values: ["\(fromLine)"]),
                                    value: Binding(
                                        get: { fromLine },
                                        set: { newVal in
                                            activeFunctionScope = false
                                            fromLine = max(1, min(newVal, totalFileLines))
                                            if toLine < fromLine { toLine = fromLine }
                                        }
                                    ),
                                    in: 1...totalFileLines
                                )
                                Stepper(
                                    preferences.tr("Đến dòng: \(toLine) / \(totalFileLines)", "To Line: {0} / {1}", values: ["\(toLine)", "\(totalFileLines)"]),
                                    value: Binding(
                                        get: { toLine },
                                        set: { newVal in
                                            activeFunctionScope = false
                                            toLine = max(fromLine, min(newVal, totalFileLines))
                                        }
                                    ),
                                    in: fromLine...totalFileLines
                                )
                            }

                            Toggle(preferences.tr("Tự căn lề trái (Auto-Dedent)", "Auto-Dedent Indentation"), isOn: $config.autoDedent)

                            // Focus Highlight Lines & Diff Mode
                            HStack(spacing: 6) {
                                TextField(
                                    preferences.tr("Nhấn mạnh dòng (vd: 5-9, 12)", "Highlight lines (e.g. 5-9, 12)"),
                                    text: $config.highlightLinesExpr
                                )
                                .font(.system(size: 13, design: .monospaced))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)

                                if !config.highlightLinesExpr.isEmpty {
                                    Button {
                                        config.highlightLinesExpr = ""
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundColor(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            if layout.hasHighlightFocus {
                                Text(
                                    preferences.tr(
                                        "Đang làm nổi bật \(layout.highlightedLines.count) dòng (các dòng khác làm mờ 38%).",
                                        "Focusing {0} line(s) (other lines dimmed to 38%).", values: ["\(layout.highlightedLines.count)"])
                                )
                                .font(.caption2)
                                .foregroundColor(.accentColor)
                            }

                            Toggle(preferences.tr("Tô màu Diff (+/-)", "Diff Highlight (+/-)"), isOn: $config.diffHighlight)
                        }

                        // Typography & Details
                        Section(preferences.tr("Hiển thị & Cỡ chữ", "Display & Typography")) {
                            Toggle(preferences.tr("Hiện số dòng", "Show Line Numbers"), isOn: $config.showLineNumbers)
                            Toggle(preferences.tr("Hiện tiêu đề tệp", "Show File Title"), isOn: $config.showWindowTitle)
                            if config.showWindowTitle {
                                TextField(preferences.tr("Tiêu đề cửa sổ...", "Window title..."), text: $config.customTitle)
                                    .font(.system(size: 13, design: .monospaced))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled(true)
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
                .coordinateSpace(name: "SnapCodeRoot")
            }
            .navigationTitle(L10n.tr("Xem trước SnapCode", "SnapCode Preview"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) { dismiss() }
                }
            }
            .onAppear {
                guard !didInitialize else { return }
                didInitialize = true
                if config.customTitle.isEmpty {
                    config.customTitle = fileName
                }
                config.diffHighlight = (language == .diff)
                useSelectionOnly = hasSelection
                fromLine = 1
                toLine = min(totalFileLines, 45)
                refreshExcerptAndTokens()
                fitTrigger += 1
            }
            .onChange(of: useSelectionOnly) { _ in
                refreshExcerptAndTokens()
                fitTrigger += 1
            }
            .onChange(of: fromLine) { _ in
                refreshExcerptAndTokens()
            }
            .onChange(of: toLine) { _ in
                refreshExcerptAndTokens()
            }
            .onChange(of: config.autoDedent) { _ in
                refreshExcerptAndTokens()
            }
            .onChange(of: config.aspectRatio) { _ in
                fitTrigger += 1
            }
            .onChange(of: layoutSignature) { _ in
                refreshResolvedLayout()
            }
            .fullScreenCover(isPresented: $showFullscreenPreview) {
                fullscreenPreviewModal(
                    layout: layout,
                    contentRevision: layoutRevision,
                    excerpt: excerpt,
                    palette: palette
                )
            }
        }
    }
}
