import Foundation
import SwiftUI
import UIKit

// MARK: - Annotated Image Update Payload

struct AIAnnotatedImageUpdate: Equatable {
    let targetID: UUID
    let replacement: AIAttachmentImage
}

// MARK: - 1. Image Annotator Sheet (Freehand / Oval / Rectangle)

struct AIImageAnnotatorSheet: View {
    private enum Tool: String, CaseIterable, Identifiable, Sendable {
        case freehand
        case circle
        case rectangle

        var id: String { rawValue }

        var iconName: String {
            switch self {
            case .freehand: return "pencil.tip"
            case .circle: return "circle"
            case .rectangle: return "rectangle"
            }
        }

        func accessibilityTitle(isVietnamese: Bool) -> String {
            switch self {
            case .freehand: return isVietnamese ? "Bút vẽ tự do" : "Freehand Pen"
            case .circle: return isVietnamese ? "Vòng tròn đánh dấu" : "Oval Highlight"
            case .rectangle: return isVietnamese ? "Khung chữ nhật" : "Rectangle Box"
            }
        }
    }

    private enum SwatchColor: String, CaseIterable, Identifiable, Sendable {
        case red
        case amber
        case cyan

        var id: String { rawValue }

        var hex: String {
            switch self {
            case .red: return "#FF3B30"
            case .amber: return "#FF9F0A"
            case .cyan: return "#38BDF8"
            }
        }

        var swiftUIColor: Color {
            Color(hex: hex)
        }

        var uiColor: UIColor {
            switch self {
            case .red:
                return UIColor(red: 1.0, green: 59.0 / 255.0, blue: 48.0 / 255.0, alpha: 1.0)
            case .amber:
                return UIColor(red: 1.0, green: 159.0 / 255.0, blue: 10.0 / 255.0, alpha: 1.0)
            case .cyan:
                return UIColor(red: 56.0 / 255.0, green: 189.0 / 255.0, blue: 248.0 / 255.0, alpha: 1.0)
            }
        }

        func accessibilityTitle(isVietnamese: Bool) -> String {
            switch self {
            case .red: return isVietnamese ? "Màu đỏ" : "Red"
            case .amber: return isVietnamese ? "Màu hổ phách" : "Amber"
            case .cyan: return isVietnamese ? "Màu xanh lam" : "Cyan"
            }
        }
    }

    private struct Stroke: Identifiable, Sendable {
        let id = UUID()
        let tool: Tool
        let color: SwatchColor
        let normalizedLineWidth: CGFloat
        var points: [CGPoint]
    }

    let attachment: AIAttachmentImage
    let isVietnamese: Bool
    let onSave: (AIAttachmentImage) -> Void
    let onCancel: () -> Void

    private let baseImage: UIImage?
    private let theme = StudioAIChatTheme.obsidian

    @State private var selectedTool: Tool = .freehand
    @State private var selectedColor: SwatchColor = .red
    @State private var strokes: [Stroke] = []
    @State private var activeStroke: Stroke? = nil
    @GestureState private var isDragging: Bool = false
    @State private var isSaving: Bool = false

    init(
        attachment: AIAttachmentImage,
        isVietnamese: Bool,
        onSave: @escaping (AIAttachmentImage) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.attachment = attachment
        self.isVietnamese = isVietnamese
        self.onSave = onSave
        self.onCancel = onCancel
        self.baseImage = AIChatImageCache.image(for: attachment) ?? UIImage(data: attachment.jpegData)
    }

    private var naturalPixelSize: CGSize {
        if let baseImage {
            let w = baseImage.size.width * baseImage.scale
            let h = baseImage.size.height * baseImage.scale
            if w > 0 && h > 0 {
                return CGSize(width: w, height: h)
            }
        }
        return CGSize(width: max(1, CGFloat(attachment.width)), height: max(1, CGFloat(attachment.height)))
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            Rectangle()
                .fill(theme.border)
                .frame(height: 0.5)

            ZStack {
                theme.canvas

                if let baseImage {
                    GeometryReader { geo in
                        let imageRect = Self.aspectFitRect(
                            imageSize: naturalPixelSize,
                            in: CGSize(
                                width: max(1, geo.size.width - 24),
                                height: max(1, geo.size.height - 24)
                            )
                        )
                        .offsetBy(dx: 12, dy: 12)

                        ZStack {
                            Image(uiImage: baseImage)
                                .resizable()
                                .scaledToFit()
                                .frame(width: imageRect.width, height: imageRect.height)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(theme.borderStrong, lineWidth: 0.5)
                                )
                                .position(x: imageRect.midX, y: imageRect.midY)

                            Canvas { context, _ in
                                for stroke in strokes {
                                    Self.draw(stroke: stroke, in: &context, imageRect: imageRect)
                                }
                                if let activeStroke {
                                    Self.draw(stroke: activeStroke, in: &context, imageRect: imageRect)
                                }
                            }
                            .allowsHitTesting(false)
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .updating($isDragging) { _, state, _ in
                                    state = true
                                }
                                .onChanged { value in
                                    guard !isSaving else { return }
                                    let normalized = Self.normalize(point: value.location, in: imageRect)
                                    if var current = activeStroke {
                                        if current.tool == .freehand {
                                            if let last = current.points.last {
                                                let dx = normalized.x - last.x
                                                let dy = normalized.y - last.y
                                                if (dx * dx + dy * dy) >= 0.000012 {
                                                    current.points.append(normalized)
                                                    activeStroke = current
                                                }
                                            }
                                        } else {
                                            if let start = current.points.first {
                                                current.points = [start, normalized]
                                                activeStroke = current
                                            }
                                        }
                                    } else {
                                        activeStroke = Stroke(
                                            tool: selectedTool,
                                            color: selectedColor,
                                            normalizedLineWidth: 0.0085,
                                            points: [normalized]
                                        )
                                    }
                                }
                                .onEnded { value in
                                    guard var finished = activeStroke else { return }
                                    let normalized = Self.normalize(point: value.location, in: imageRect)
                                    if finished.tool == .freehand {
                                        finished.points.append(normalized)
                                    } else if let start = finished.points.first {
                                        finished.points = [start, normalized]
                                    }
                                    strokes.append(finished)
                                    activeStroke = nil
                                }
                        )
                        .onChange(of: isDragging) { dragging in
                            if !dragging {
                                commitActiveStrokeIfNeeded()
                            }
                        }
                    }
                } else {
                    Text(isVietnamese ? "Không thể tải hình ảnh để chú thích." : "Unable to load image for annotation.")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                }
            }
            .overlay(
                Group {
                    if strokes.isEmpty && activeStroke == nil && baseImage != nil {
                        Text(
                            isVietnamese
                                ? "Vẽ hoặc khoanh vùng cần AI tập trung"
                                : "Draw or circle the area you want AI to inspect"
                        )
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(theme.surface.opacity(0.92))
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
                        .padding(.bottom, 12)
                        .allowsHitTesting(false)
                    }
                },
                alignment: .bottom
            )

            Rectangle()
                .fill(theme.border)
                .frame(height: 0.5)

            bottomControlBar
        }
        .background(theme.canvas.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled()
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            StudioMicroPillButton(
                title: isVietnamese ? "Huỷ" : "Cancel",
                tone: .neutral,
                theme: theme,
                height: 28,
                horizontalPadding: 11,
                isDisabled: isSaving
            ) {
                onCancel()
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Image(systemName: "pencil.tip.crop.circle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.accent)
                Text(isVietnamese ? "Chú thích ảnh" : "Annotate Image")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                    .lineLimit(1)
                if !strokes.isEmpty {
                    Text("\(strokes.count)")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundColor(theme.accent)
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(theme.accent.opacity(0.16))
                        .clipShape(Capsule())
                }
            }

            Spacer(minLength: 4)

            StudioMicroPillButton(
                title: isVietnamese ? "Lưu" : "Save",
                icon: "checkmark",
                tone: .solidAccent,
                theme: theme,
                height: 28,
                horizontalPadding: 12,
                isLoading: isSaving,
                isDisabled: baseImage == nil
            ) {
                saveAnnotatedImage()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(theme.surface)
    }

    private var bottomControlBar: some View {
        HStack(spacing: 10) {
            // Drawing Mode Selector
            HStack(spacing: 6) {
                ForEach(Tool.allCases) { tool in
                    let isSelected = selectedTool == tool
                    Button {
                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                        commitActiveStrokeIfNeeded()
                        selectedTool = tool
                    } label: {
                        Image(systemName: tool.iconName)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(isSelected ? .white : theme.textSecondary)
                            .frame(width: 30, height: 30)
                            .background(isSelected ? theme.accent : theme.elevatedChip)
                            .clipShape(Circle())
                            .overlay(
                                Circle()
                                    .stroke(isSelected ? theme.accent.opacity(0.6) : theme.border, lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tool.accessibilityTitle(isVietnamese: isVietnamese))
                }
            }

            Rectangle()
                .fill(theme.borderStrong)
                .frame(width: 0.5, height: 22)

            // Color Swatches
            HStack(spacing: 8) {
                ForEach(SwatchColor.allCases) { swatch in
                    let isSelected = selectedColor == swatch
                    Button {
                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                        commitActiveStrokeIfNeeded()
                        selectedColor = swatch
                    } label: {
                        ZStack {
                            Circle()
                                .fill(swatch.swiftUIColor)
                                .frame(width: 22, height: 22)
                            if isSelected {
                                Circle()
                                    .stroke(Color.white, lineWidth: 2)
                                    .frame(width: 28, height: 28)
                            }
                        }
                        .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(swatch.accessibilityTitle(isVietnamese: isVietnamese))
                }
            }

            Spacer(minLength: 4)

            // Undo & Clear
            HStack(spacing: 6) {
                StudioIconChipButton(
                    systemImage: "arrow.uturn.backward",
                    theme: theme,
                    size: 28,
                    iconSize: 12,
                    tint: theme.textPrimary,
                    fill: theme.elevatedChip,
                    isDisabled: strokes.isEmpty || isSaving,
                    accessibilityLabel: isVietnamese ? "Hoàn tác nét cuối" : "Undo Last Stroke"
                ) {
                    AgentBackgroundCoordinator.shared.triggerLightHaptic()
                    if !strokes.isEmpty {
                        strokes.removeLast()
                    }
                }

                let hasAnyStrokes = !strokes.isEmpty || activeStroke != nil

                StudioIconChipButton(
                    systemImage: "trash",
                    theme: theme,
                    size: 28,
                    iconSize: 12,
                    tint: hasAnyStrokes ? theme.destructive : theme.textSecondary,
                    fill: hasAnyStrokes ? theme.destructive.opacity(0.15) : theme.elevatedChip,
                    borderColor: hasAnyStrokes ? theme.destructive.opacity(0.32) : theme.border,
                    isDisabled: !hasAnyStrokes || isSaving,
                    accessibilityLabel: isVietnamese ? "Xoá tất cả nét vẽ" : "Clear All Strokes"
                ) {
                    AgentBackgroundCoordinator.shared.triggerLightHaptic()
                    strokes.removeAll()
                    activeStroke = nil
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(theme.surface)
    }

    // MARK: - Save & Render Pipeline

    private func commitActiveStrokeIfNeeded() {
        guard let pending = activeStroke else { return }
        activeStroke = nil
        if !pending.points.isEmpty {
            strokes.append(pending)
        }
    }

    private func saveAnnotatedImage() {
        guard let baseImage, !isSaving else { return }
        commitActiveStrokeIfNeeded()
        AgentBackgroundCoordinator.shared.triggerLightHaptic()
        if strokes.isEmpty {
            onSave(attachment)
            return
        }

        let strokesSnapshot = strokes
        let targetSize = naturalPixelSize
        isSaving = true

        Task {
            let resultAttachment: AIAttachmentImage? = await Task.detached(priority: .userInitiated) {
                let rendered = Self.renderAnnotatedImage(
                    baseImage: baseImage,
                    pixelSize: targetSize,
                    strokes: strokesSnapshot
                )
                if let compressed = NativeDocumentPickerPresenter.downscaleAndCompress(rendered) {
                    return AIAttachmentImage(
                        jpegData: compressed.data,
                        width: compressed.width,
                        height: compressed.height
                    )
                }
                if let fallbackData = rendered.jpegData(compressionQuality: 0.85) {
                    return AIAttachmentImage(
                        jpegData: fallbackData,
                        width: Int(targetSize.width),
                        height: Int(targetSize.height)
                    )
                }
                return nil
            }.value

            isSaving = false
            if let resultAttachment {
                onSave(resultAttachment)
            } else {
                onSave(attachment)
            }
        }
    }

    // MARK: - Geometry & Drawing Helpers

    private static func aspectFitRect(imageSize: CGSize, in container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return CGRect(origin: .zero, size: container)
        }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let fittedW = imageSize.width * scale
        let fittedH = imageSize.height * scale
        let originX = (container.width - fittedW) * 0.5
        let originY = (container.height - fittedH) * 0.5
        return CGRect(x: originX, y: originY, width: fittedW, height: fittedH)
    }

    private static func normalize(point: CGPoint, in rect: CGRect) -> CGPoint {
        let nx = min(1.0, max(0.0, (point.x - rect.minX) / max(1.0, rect.width)))
        let ny = min(1.0, max(0.0, (point.y - rect.minY) / max(1.0, rect.height)))
        return CGPoint(x: nx, y: ny)
    }

    private static func denormalize(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(
            x: rect.minX + point.x * rect.width,
            y: rect.minY + point.y * rect.height
        )
    }

    private static func draw(stroke: Stroke, in context: inout GraphicsContext, imageRect: CGRect) {
        guard let firstNorm = stroke.points.first else { return }
        let lineWidth = max(2.5, min(imageRect.width, imageRect.height) * stroke.normalizedLineWidth)
        let strokeColor = stroke.color.swiftUIColor
        let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

        switch stroke.tool {
        case .freehand:
            if stroke.points.count == 1 {
                let p = denormalize(firstNorm, in: imageRect)
                let dotRect = CGRect(
                    x: p.x - lineWidth * 0.5,
                    y: p.y - lineWidth * 0.5,
                    width: lineWidth,
                    height: lineWidth
                )
                context.fill(Path(ellipseIn: dotRect), with: .color(strokeColor))
            } else {
                var path = Path()
                let pts = stroke.points.map { denormalize($0, in: imageRect) }
                path.move(to: pts[0])
                if pts.count == 2 {
                    path.addLine(to: pts[1])
                } else {
                    for i in 1..<pts.count {
                        let prev = pts[i - 1]
                        let cur = pts[i]
                        let mid = CGPoint(x: (prev.x + cur.x) * 0.5, y: (prev.y + cur.y) * 0.5)
                        path.addQuadCurve(to: mid, control: prev)
                    }
                    if let last = pts.last {
                        path.addLine(to: last)
                    }
                }
                context.stroke(path, with: .color(strokeColor), style: style)
            }

        case .circle:
            let p1 = denormalize(firstNorm, in: imageRect)
            let p2 = denormalize(stroke.points.last ?? firstNorm, in: imageRect)
            let rect = CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: max(2, abs(p2.x - p1.x)),
                height: max(2, abs(p2.y - p1.y))
            )
            let oval = Path(ellipseIn: rect)
            context.fill(oval, with: .color(strokeColor.opacity(0.08)))
            context.stroke(oval, with: .color(strokeColor), style: style)

        case .rectangle:
            let p1 = denormalize(firstNorm, in: imageRect)
            let p2 = denormalize(stroke.points.last ?? firstNorm, in: imageRect)
            let rect = CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: max(2, abs(p2.x - p1.x)),
                height: max(2, abs(p2.y - p1.y))
            )
            let box = Path(roundedRect: rect, cornerRadius: max(3, lineWidth * 0.8))
            context.fill(box, with: .color(strokeColor.opacity(0.06)))
            context.stroke(box, with: .color(strokeColor), style: style)
        }
    }

    private nonisolated static func renderAnnotatedImage(
        baseImage: UIImage,
        pixelSize: CGSize,
        strokes: [Stroke]
    ) -> UIImage {
        let renderRect = CGRect(origin: .zero, size: pixelSize)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: pixelSize, format: format)

        return renderer.image { rendererCtx in
            let cg = rendererCtx.cgContext
            UIColor.black.setFill()
            cg.fill(renderRect)
            baseImage.draw(in: renderRect)

            let minSide = min(pixelSize.width, pixelSize.height)
            for stroke in strokes {
                guard let firstNorm = stroke.points.first else { continue }
                let lineWidth = max(3.0, minSide * stroke.normalizedLineWidth)
                let uiColor = stroke.color.uiColor

                cg.saveGState()
                cg.setStrokeColor(uiColor.cgColor)
                cg.setLineWidth(lineWidth)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)

                switch stroke.tool {
                case .freehand:
                    if stroke.points.count == 1 {
                        let p = CGPoint(x: firstNorm.x * pixelSize.width, y: firstNorm.y * pixelSize.height)
                        cg.setFillColor(uiColor.cgColor)
                        cg.fillEllipse(in: CGRect(
                            x: p.x - lineWidth * 0.5,
                            y: p.y - lineWidth * 0.5,
                            width: lineWidth,
                            height: lineWidth
                        ))
                    } else {
                        let pts = stroke.points.map {
                            CGPoint(x: $0.x * pixelSize.width, y: $0.y * pixelSize.height)
                        }
                        let path = UIBezierPath()
                        path.lineWidth = lineWidth
                        path.lineCapStyle = .round
                        path.lineJoinStyle = .round
                        path.move(to: pts[0])
                        if pts.count == 2 {
                            path.addLine(to: pts[1])
                        } else {
                            for i in 1..<pts.count {
                                let prev = pts[i - 1]
                                let cur = pts[i]
                                let mid = CGPoint(x: (prev.x + cur.x) * 0.5, y: (prev.y + cur.y) * 0.5)
                                path.addQuadCurve(to: mid, controlPoint: prev)
                            }
                            if let last = pts.last {
                                path.addLine(to: last)
                            }
                        }
                        uiColor.setStroke()
                        path.stroke()
                    }

                case .circle:
                    let p1 = CGPoint(x: firstNorm.x * pixelSize.width, y: firstNorm.y * pixelSize.height)
                    let lastNorm = stroke.points.last ?? firstNorm
                    let p2 = CGPoint(x: lastNorm.x * pixelSize.width, y: lastNorm.y * pixelSize.height)
                    let rect = CGRect(
                        x: min(p1.x, p2.x),
                        y: min(p1.y, p2.y),
                        width: max(2, abs(p2.x - p1.x)),
                        height: max(2, abs(p2.y - p1.y))
                    )
                    cg.setFillColor(uiColor.withAlphaComponent(0.08).cgColor)
                    cg.fillEllipse(in: rect)
                    cg.strokeEllipse(in: rect)

                case .rectangle:
                    let p1 = CGPoint(x: firstNorm.x * pixelSize.width, y: firstNorm.y * pixelSize.height)
                    let lastNorm = stroke.points.last ?? firstNorm
                    let p2 = CGPoint(x: lastNorm.x * pixelSize.width, y: lastNorm.y * pixelSize.height)
                    let rect = CGRect(
                        x: min(p1.x, p2.x),
                        y: min(p1.y, p2.y),
                        width: max(2, abs(p2.x - p1.x)),
                        height: max(2, abs(p2.y - p1.y))
                    )
                    let box = UIBezierPath(roundedRect: rect, cornerRadius: max(3, lineWidth * 0.8))
                    box.lineWidth = lineWidth
                    uiColor.withAlphaComponent(0.06).setFill()
                    box.fill()
                    uiColor.setStroke()
                    box.stroke()
                }

                cg.restoreGState()
            }
        }
    }
}

// MARK: - 2. Full-Screen Code Canvas Sheet

struct AICodeCanvasSheet: View {
    let language: String
    let code: String
    let activeFileName: String?
    let palette: IDEColorPalette
    let isVietnamese: Bool
    let onInsertInEditor: ((String) -> Void)?
    let onSmartApply: ((String, String) -> Void)?
    let onRunCode: ((String, String) -> Void)?
    let onDismiss: () -> Void

    @State private var fontSize: CGFloat = 12.5
    @State private var pinchBaseFontSize: CGFloat? = nil
    @State private var wrapLines: Bool = false
    @State private var didCopy: Bool = false
    @State private var didInsert: Bool = false
    @State private var didSmartApply: Bool = false

    private let lines: [String]
    private let lineNumbersColumn: String

    init(
        language: String,
        code: String,
        activeFileName: String?,
        palette: IDEColorPalette,
        isVietnamese: Bool,
        onInsertInEditor: ((String) -> Void)? = nil,
        onSmartApply: ((String, String) -> Void)? = nil,
        onRunCode: ((String, String) -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.language = language
        self.code = code
        self.activeFileName = activeFileName
        self.palette = palette
        self.isVietnamese = isVietnamese
        self.onInsertInEditor = onInsertInEditor
        self.onSmartApply = onSmartApply
        self.onRunCode = onRunCode
        self.onDismiss = onDismiss

        let splitLines = code.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        self.lines = splitLines
        let total = max(1, splitLines.count)
        self.lineNumbersColumn = (1...total).map(String.init).joined(separator: "\n")
    }

    private var theme: StudioAIChatTheme {
        StudioAIChatTheme.resolve(for: palette)
    }

    private static let runnableLanguages: Set<String> = [
        "js", "javascript", "ts", "typescript",
        "py", "python",
        "c", "cpp", "c++",
        "swift", "go", "rs", "rust",
        "sql", "sqlite"
    ]

    private var canRunSnippet: Bool {
        guard onRunCode != nil else { return false }
        let normalized = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Self.runnableLanguages.contains(normalized)
    }

    private var gutterDigits: Int {
        max(2, String(max(1, lines.count)).count)
    }

    private var gutterWidth: CGFloat {
        CGFloat(gutterDigits) * (fontSize * 0.64) + 12
    }

    var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                canvasControlStrip

                Rectangle()
                    .fill(theme.border)
                    .frame(height: 0.5)

                codeViewport
                    .simultaneousGesture(
                        MagnificationGesture()
                            .onChanged { value in
                                let base = pinchBaseFontSize ?? fontSize
                                if pinchBaseFontSize == nil {
                                    pinchBaseFontSize = base
                                }
                                let scaled = (base * value * 2.0).rounded() / 2.0
                                fontSize = min(20, max(10, scaled))
                            }
                            .onEnded { _ in
                                pinchBaseFontSize = nil
                            }
                    )

                Rectangle()
                    .fill(theme.border)
                    .frame(height: 0.5)

                bottomActionBar
            }
            .background(theme.codeBody.ignoresSafeArea())
            .navigationTitle(language.isEmpty ? "Code Canvas" : language.uppercased())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(isVietnamese ? "Đóng" : "Done") {
                        onDismiss()
                    }
                    .font(.system(size: 14, weight: .semibold))
                }
            }
        }
    }

    private var canvasControlStrip: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(theme.accent)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(theme.accent.opacity(theme.isDark ? 0.16 : 0.11))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(theme.accent.opacity(0.28), lineWidth: 0.5))

                Text(isVietnamese ? "\(lines.count) dòng" : "\(lines.count) lines")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(theme.textSecondary)
                    .lineLimit(1)

                if let activeFileName, !activeFileName.isEmpty {
                    Text("·")
                        .foregroundColor(theme.textSecondary)
                    Text(activeFileName)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 4)

            StudioMicroPillButton(
                title: isVietnamese ? "Xuống dòng" : "Wrap",
                icon: "text.alignleft",
                tone: wrapLines ? .accent : .neutral,
                theme: theme,
                height: 24,
                horizontalPadding: 8
            ) {
                AgentBackgroundCoordinator.shared.triggerLightHaptic()
                wrapLines.toggle()
            }

            HStack(spacing: 2) {
                Button {
                    fontSize = max(10, fontSize - 1)
                } label: {
                    Text("A-")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(fontSize <= 10 ? theme.textSecondary.opacity(0.45) : theme.textPrimary)
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(fontSize <= 10)
                .accessibilityLabel(isVietnamese ? "Giảm cỡ chữ" : "Decrease Font Size")

                Text("\(Int(fontSize.rounded()))")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(theme.textSecondary)
                    .frame(minWidth: 20)

                Button {
                    fontSize = min(20, fontSize + 1)
                } label: {
                    Text("A+")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(fontSize >= 20 ? theme.textSecondary.opacity(0.45) : theme.textPrimary)
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(fontSize >= 20)
                .accessibilityLabel(isVietnamese ? "Tăng cỡ chữ" : "Increase Font Size")
            }
            .padding(.horizontal, 3)
            .background(theme.elevatedChip)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(theme.codeHeader)
    }

    @ViewBuilder
    private var codeViewport: some View {
        if wrapLines {
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(index + 1)")
                                .font(.system(size: fontSize, design: .monospaced))
                                .foregroundColor(theme.textSecondary.opacity(0.60))
                                .frame(width: gutterWidth, alignment: .trailing)

                            Text(line.isEmpty ? " " : line)
                                .font(.system(size: fontSize, design: .monospaced))
                                .foregroundColor(theme.textPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(.vertical, 12)
                .padding(.trailing, 14)
                .padding(.leading, 4)
            }
            .background(theme.codeBody)
        } else {
            ScrollView([.horizontal, .vertical], showsIndicators: true) {
                HStack(alignment: .top, spacing: 0) {
                    Text(lineNumbersColumn)
                        .font(.system(size: fontSize, design: .monospaced))
                        .foregroundColor(theme.textSecondary.opacity(0.60))
                        .lineSpacing(4)
                        .multilineTextAlignment(.trailing)
                        .padding(.vertical, 12)
                        .padding(.leading, 6)
                        .padding(.trailing, 10)
                        .frame(width: gutterWidth + 8, alignment: .trailing)

                    Rectangle()
                        .fill(theme.border)
                        .frame(width: 0.5)

                    Text(code)
                        .font(.system(size: fontSize, design: .monospaced))
                        .foregroundColor(theme.textPrimary)
                        .lineSpacing(4)
                        .fixedSize(horizontal: true, vertical: true)
                        .textSelection(.enabled)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 12)
                }
                .frame(minWidth: 280, alignment: .leading)
            }
            .background(theme.codeBody)
        }
    }

    private var bottomActionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                StudioMicroPillButton(
                    title: didCopy
                        ? (isVietnamese ? "Đã chép" : "Copied")
                        : (isVietnamese ? "Chép" : "Copy"),
                    icon: didCopy ? "checkmark" : "doc.on.doc",
                    tone: didCopy ? .positive : .neutral,
                    theme: theme,
                    height: 30,
                    horizontalPadding: 11
                ) {
                    AgentBackgroundCoordinator.shared.triggerLightHaptic()
                    UIPasteboard.general.string = code
                    didCopy = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                        didCopy = false
                    }
                }

                if let onInsertInEditor {
                    StudioMicroPillButton(
                        title: didInsert
                            ? (isVietnamese ? "Đã chèn" : "Inserted")
                            : (isVietnamese ? "Chèn" : "Insert"),
                        icon: didInsert ? "checkmark" : "text.insert",
                        tone: didInsert ? .positive : .neutral,
                        theme: theme,
                        height: 30,
                        horizontalPadding: 11
                    ) {
                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                        onInsertInEditor(code)
                        didInsert = true
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_400_000_000)
                            didInsert = false
                        }
                    }
                }

                if let onSmartApply {
                    StudioMicroPillButton(
                        title: didSmartApply
                            ? (isVietnamese ? "Đã gửi áp dụng" : "Applying…")
                            : (isVietnamese ? "Áp dụng vào file" : "Smart Apply"),
                        icon: didSmartApply ? "checkmark" : "doc.badge.gearshape",
                        tone: didSmartApply ? .positive : .solidAccent,
                        theme: theme,
                        height: 30,
                        horizontalPadding: 12
                    ) {
                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                        onSmartApply(language, code)
                        didSmartApply = true
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_400_000_000)
                            didSmartApply = false
                        }
                    }
                }

                if canRunSnippet, let onRunCode {
                    StudioMicroPillButton(
                        title: isVietnamese ? "Chạy thử" : "Run",
                        icon: "play.fill",
                        tone: .positive,
                        theme: theme,
                        height: 30,
                        horizontalPadding: 11
                    ) {
                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                        onRunCode(language, code)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(theme.surface)
    }
}

// MARK: - 3. Persistent Global & Project AI Memory Manager Sheet

struct AIMemoryManagerSheet: View {
    let workspaceRoot: URL?
    let palette: IDEColorPalette
    let isVietnamese: Bool
    let onBeforeRulesSync: (() -> String?)?
    let onDidSyncRulesFile: (() -> Void)?
    let onDismiss: () -> Void

    @ObservedObject private var memoryService = AIMemoryService.shared

    @State private var selectedScope: AIMemoryScope
    @State private var newMemoryScope: AIMemoryScope
    @State private var newMemoryText: String = ""
    @State private var validationError: String? = nil

    @State private var editingItemID: UUID? = nil
    @State private var editingText: String = ""
    @State private var editValidationError: String? = nil

    @State private var syncBanner: (isError: Bool, message: String)? = nil

    init(
        workspaceRoot: URL?,
        palette: IDEColorPalette,
        isVietnamese: Bool,
        onBeforeRulesSync: (() -> String?)? = nil,
        onDidSyncRulesFile: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.workspaceRoot = workspaceRoot
        self.palette = palette
        self.isVietnamese = isVietnamese
        self.onBeforeRulesSync = onBeforeRulesSync
        self.onDidSyncRulesFile = onDidSyncRulesFile
        self.onDismiss = onDismiss
        let defaultScope: AIMemoryScope = (workspaceRoot != nil) ? .project : .global
        self._selectedScope = State(initialValue: defaultScope)
        self._newMemoryScope = State(initialValue: defaultScope)
    }

    private var theme: StudioAIChatTheme {
        StudioAIChatTheme.resolve(for: palette)
    }

    private var allVisibleItems: [AIMemoryItem] {
        memoryService.items(for: workspaceRoot)
    }

    private var globalItems: [AIMemoryItem] {
        allVisibleItems.filter { $0.scope == .global }
    }

    private var projectItems: [AIMemoryItem] {
        allVisibleItems.filter { $0.scope == .project }
    }

    private var currentScopeItems: [AIMemoryItem] {
        selectedScope == .global ? globalItems : projectItems
    }

    var body: some View {
        CompatibleNavigationContainer {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let workspaceRoot {
                        rulesSyncCard(workspaceRoot: workspaceRoot)
                    }

                    if let banner = syncBanner {
                        statusBanner(isError: banner.isError, message: banner.message) {
                            syncBanner = nil
                        }
                    }

                    addMemoryCard

                    scopeSegmentedBar

                    if selectedScope == .project && workspaceRoot == nil {
                        emptyStateCard(
                            icon: "folder",
                            title: isVietnamese ? "Chưa mở thư mục dự án" : "No Project Folder Open",
                            detail: isVietnamese
                                ? "Mở một thư mục dự án để lưu quy tắc riêng theo từng repo và đồng bộ với .3012rules."
                                : "Open a workspace folder to store per-project memories and sync with .3012rules."
                        )
                    } else if currentScopeItems.isEmpty {
                        emptyStateCard(
                            icon: "bookmark",
                            title: selectedScope == .global
                                ? (isVietnamese ? "Chưa có bộ nhớ Toàn cục" : "No Global Memories Yet")
                                : (isVietnamese ? "Chưa có bộ nhớ Dự án" : "No Project Memories Yet"),
                            detail: selectedScope == .global
                                ? (isVietnamese
                                    ? "Thêm phong cách code, ngôn ngữ phản hồi hoặc quy tắc ưu tiên áp dụng cho mọi dự án."
                                    : "Add coding conventions, preferred reply style, or rules applied across all workspaces.")
                                : (isVietnamese
                                    ? "Thêm kiến trúc, lệnh build hoặc lưu ý riêng cho dự án hiện tại. Có thể đồng bộ 2 chiều với .3012rules."
                                    : "Add architecture notes, build commands, or conventions for this repo. Two-way sync with .3012rules is supported.")
                        )
                    } else {
                        LazyVStack(spacing: 8) {
                            ForEach(currentScopeItems) { item in
                                memoryRowCard(item: item)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .studioTapToDismissKeyboard()
            .studioKeyboardDismissToolbar(isVietnamese: isVietnamese)
            .background(theme.canvas.ignoresSafeArea())
            .navigationTitle(isVietnamese ? "Bộ nhớ AI" : "AI Memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(isVietnamese ? "Đóng" : "Done") {
                        StudioKeyboardDismiss.dismiss()
                        onDismiss()
                    }
                    .font(.system(size: 14, weight: .semibold))
                }
            }
        }
    }

    // MARK: - Sync .3012rules Card

    private func rulesSyncCard(workspaceRoot: URL) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(theme.accent)
                .frame(width: 30, height: 30)
                .background(theme.accent.opacity(theme.isDark ? 0.16 : 0.11))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(workspaceRoot.lastPathComponent)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                    .lineLimit(1)
                Text(isVietnamese ? "Đồng bộ 2 chiều với tệp .3012rules" : "Two-way sync with .3012rules")
                    .font(.system(size: 11))
                    .foregroundColor(theme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            StudioMicroPillButton(
                title: isVietnamese ? "Đồng bộ" : "Sync",
                icon: "arrow.triangle.2.circlepath",
                tone: .accent,
                theme: theme,
                height: 28,
                horizontalPadding: 10
            ) {
                AgentBackgroundCoordinator.shared.triggerLightHaptic()
                StudioKeyboardDismiss.dismiss()
                if let preflightError = onBeforeRulesSync?() {
                    syncBanner = (true, preflightError)
                    return
                }
                let result = memoryService.syncProjectMemoriesWithRulesFile(workspaceRoot: workspaceRoot)
                if let error = result.error {
                    syncBanner = (true, localizedMemoryError(error))
                } else {
                    onDidSyncRulesFile?()
                    let msg = isVietnamese
                        ? "Đã đồng bộ .3012rules: nhập \(result.imported) mục mới, xuất \(result.exported) quy tắc đang bật."
                        : "Synced .3012rules: imported \(result.imported) new, exported \(result.exported) active rules."
                    syncBanner = (false, msg)
                    selectedScope = .project
                }
            }
            .accessibilityLabel(isVietnamese ? "Đồng bộ .3012rules" : "Sync .3012rules")
        }
        .padding(11)
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5)
        )
    }

    // MARK: - Add New Memory Card

    private var addMemoryCard: some View {
        let trimmedCount = newMemoryText.trimmingCharacters(in: .whitespacesAndNewlines).count
        let isOverLimit = trimmedCount > AIMemoryCore.maxContentLength

        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "bookmark")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(theme.accent)
                Text(isVietnamese ? "Thêm ghi nhớ mới" : "Add New Memory")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                Spacer()
                Text("\(trimmedCount)/\(AIMemoryCore.maxContentLength)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(isOverLimit ? theme.destructive : theme.textSecondary)
            }

            Group {
                if #available(iOS 16.0, *) {
                    TextField(
                        isVietnamese
                            ? "Ví dụ: Luôn dùng Swift 5.10, tương thích iOS 15+, không thêm phụ thuộc mới…"
                            : "e.g., Prefer Swift 5.10, iOS 15+ compatibility, no extra third-party deps…",
                        text: $newMemoryText,
                        axis: .vertical
                    )
                    .lineLimit(1...4)
                } else {
                    TextField(
                        isVietnamese
                            ? "Ví dụ: Luôn dùng Swift 5.10, tương thích iOS 15+…"
                            : "e.g., Prefer Swift 5.10, iOS 15+ compatibility…",
                        text: $newMemoryText
                    )
                }
            }
            .font(.system(size: 13.5))
            .foregroundColor(theme.textPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(theme.codeBody)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(validationError != nil ? theme.destructive.opacity(0.6) : theme.border, lineWidth: 0.5)
            )
            .onChange(of: newMemoryText) { _ in
                if validationError != nil {
                    validationError = nil
                }
            }

            if let validationError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(theme.destructive)
                    Text(validationError)
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.destructive)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            HStack(spacing: 6) {
                StudioMicroPillButton(
                    title: isVietnamese ? "Toàn cục" : "Global",
                    icon: "globe",
                    tone: newMemoryScope == .global ? .accent : .neutral,
                    theme: theme,
                    height: 26,
                    horizontalPadding: 9
                ) {
                    newMemoryScope = .global
                }

                StudioMicroPillButton(
                    title: isVietnamese ? "Dự án" : "Project",
                    icon: "folder",
                    tone: newMemoryScope == .project ? .accent : .neutral,
                    theme: theme,
                    height: 26,
                    horizontalPadding: 9,
                    isDisabled: workspaceRoot == nil
                ) {
                    newMemoryScope = .project
                }

                Spacer(minLength: 4)

                StudioMicroPillButton(
                    title: isVietnamese ? "Lưu" : "Save",
                    icon: "plus",
                    tone: .solidAccent,
                    theme: theme,
                    height: 28,
                    horizontalPadding: 12,
                    isDisabled: trimmedCount == 0
                ) {
                    saveNewMemory()
                }
            }
        }
        .padding(12)
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5)
        )
    }

    // MARK: - Segmented Scope Switcher

    private var scopeSegmentedBar: some View {
        HStack(spacing: 6) {
            scopeSegmentButton(
                scope: .global,
                title: isVietnamese ? "Toàn cục" : "Global",
                icon: "globe",
                count: globalItems.count
            )
            scopeSegmentButton(
                scope: .project,
                title: isVietnamese ? "Dự án" : "Project",
                icon: "folder",
                count: projectItems.count
            )
        }
        .padding(4)
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5)
        )
    }

    private func scopeSegmentButton(
        scope: AIMemoryScope,
        title: String,
        icon: String,
        count: Int
    ) -> some View {
        let isSelected = selectedScope == scope
        return Button {
            AgentBackgroundCoordinator.shared.triggerLightHaptic()
            selectedScope = scope
            if scope == .global || workspaceRoot != nil {
                newMemoryScope = scope
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 5)
                    .frame(height: 17)
                    .background(
                        isSelected
                            ? theme.accent.opacity(theme.isDark ? 0.24 : 0.16)
                            : theme.elevatedChip
                    )
                    .clipShape(Capsule())
            }
            .foregroundColor(isSelected ? theme.accent : theme.textSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(isSelected ? theme.elevatedChip : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isSelected ? theme.accent.opacity(0.32) : Color.clear, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Memory Item Row (Toggle + Inline Edit + Delete)

    private func memoryRowCard(item: AIMemoryItem) -> some View {
        let isEditing = (editingItemID == item.id)

        return VStack(alignment: .leading, spacing: 8) {
            if isEditing {
                Group {
                    if #available(iOS 16.0, *) {
                        TextField(
                            isVietnamese ? "Nội dung ghi nhớ…" : "Memory content…",
                            text: $editingText,
                            axis: .vertical
                        )
                        .lineLimit(1...5)
                    } else {
                        TextField(
                            isVietnamese ? "Nội dung ghi nhớ…" : "Memory content…",
                            text: $editingText
                        )
                    }
                }
                .font(.system(size: 13.5))
                .foregroundColor(theme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(theme.codeBody)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(theme.accent.opacity(0.5), lineWidth: 0.8)
                )

                if let editValidationError {
                    Text(editValidationError)
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.destructive)
                }

                HStack(spacing: 8) {
                    Spacer()

                    StudioMicroPillButton(
                        title: isVietnamese ? "Huỷ" : "Cancel",
                        tone: .neutral,
                        theme: theme,
                        height: 26,
                        horizontalPadding: 10
                    ) {
                        editingItemID = nil
                        editValidationError = nil
                        StudioKeyboardDismiss.dismiss()
                    }

                    StudioMicroPillButton(
                        title: isVietnamese ? "Lưu thay đổi" : "Save Changes",
                        icon: "checkmark",
                        tone: .solidAccent,
                        theme: theme,
                        height: 26,
                        horizontalPadding: 10
                    ) {
                        if let error = memoryService.updateMemory(
                            id: item.id,
                            content: editingText,
                            isEnabled: item.isEnabled
                        ) {
                            editValidationError = localizedMemoryError(error)
                        } else {
                            AgentBackgroundCoordinator.shared.triggerLightHaptic()
                            editingItemID = nil
                            editValidationError = nil
                            StudioKeyboardDismiss.dismiss()
                        }
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.content)
                            .font(.system(size: 13.5))
                            .foregroundColor(item.isEnabled ? theme.textPrimary : theme.textSecondary)
                            .opacity(item.isEnabled ? 1.0 : 0.65)
                            .lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)

                        HStack(spacing: 6) {
                            Text(item.scope == .global
                                 ? (isVietnamese ? "Toàn cục" : "Global")
                                 : (isVietnamese ? "Dự án" : "Project"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(theme.textSecondary)
                                .padding(.horizontal, 6)
                                .frame(height: 18)
                                .background(theme.elevatedChip)
                                .clipShape(Capsule())

                            if !item.isEnabled {
                                Text(isVietnamese ? "Đang tắt" : "Paused")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(theme.warning)
                            }
                        }
                    }

                    Toggle(
                        "",
                        isOn: Binding(
                            get: { item.isEnabled },
                            set: { _ in
                                AgentBackgroundCoordinator.shared.triggerLightHaptic()
                                memoryService.toggleMemory(id: item.id)
                            }
                        )
                    )
                    .labelsHidden()
                    .tint(theme.accent)
                    .accessibilityLabel(isVietnamese ? "Bật hoặc tắt ghi nhớ" : "Toggle Memory")
                }

                HStack(spacing: 6) {
                    Spacer()

                    StudioMicroPillButton(
                        title: isVietnamese ? "Sửa" : "Edit",
                        icon: "pencil",
                        tone: .neutral,
                        theme: theme,
                        height: 24,
                        horizontalPadding: 8
                    ) {
                        editingItemID = item.id
                        editingText = item.content
                        editValidationError = nil
                    }

                    StudioMicroPillButton(
                        title: isVietnamese ? "Xoá" : "Delete",
                        icon: "trash",
                        tone: .destructive,
                        theme: theme,
                        height: 24,
                        horizontalPadding: 8
                    ) {
                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                        memoryService.deleteMemory(id: item.id)
                    }
                }
            }
        }
        .padding(11)
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(isEditing ? theme.accent.opacity(0.42) : theme.border, lineWidth: 0.5)
        )
        .contextMenu {
            Button {
                editingItemID = item.id
                editingText = item.content
                editValidationError = nil
            } label: {
                Label(isVietnamese ? "Chỉnh sửa" : "Edit", systemImage: "pencil")
            }

            Button {
                memoryService.toggleMemory(id: item.id)
            } label: {
                Label(
                    item.isEnabled
                        ? (isVietnamese ? "Tạm tắt" : "Pause")
                        : (isVietnamese ? "Bật lại" : "Enable"),
                    systemImage: item.isEnabled ? "pause.circle" : "checkmark.circle"
                )
            }

            Button {
                UIPasteboard.general.string = item.content
            } label: {
                Label(isVietnamese ? "Sao chép" : "Copy", systemImage: "doc.on.doc")
            }

            Divider()

            Button(role: .destructive) {
                memoryService.deleteMemory(id: item.id)
            } label: {
                Label(isVietnamese ? "Xoá ghi nhớ" : "Delete Memory", systemImage: "trash")
            }
        }
    }

    // MARK: - Helpers

    private func saveNewMemory() {
        let targetScope: AIMemoryScope = (newMemoryScope == .project && workspaceRoot == nil)
            ? .global
            : newMemoryScope

        if let error = memoryService.addMemory(
            content: newMemoryText,
            scope: targetScope,
            workspaceRoot: workspaceRoot
        ) {
            validationError = localizedMemoryError(error)
        } else {
            AgentBackgroundCoordinator.shared.triggerLightHaptic()
            newMemoryText = ""
            validationError = nil
            selectedScope = targetScope
            StudioKeyboardDismiss.dismiss()
        }
    }

    private func statusBanner(
        isError: Bool,
        message: String,
        onClear: @escaping () -> Void
    ) -> some View {
        let tint = isError ? theme.destructive : theme.positive
        return HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(tint)

            Text(message)
                .font(.system(size: 12))
                .foregroundColor(tint)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onClear) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(tint)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(tint.opacity(theme.isDark ? 0.14 : 0.10))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(tint.opacity(0.32), lineWidth: 0.5)
        )
    }

    private func emptyStateCard(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundColor(theme.textSecondary)
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(theme.textPrimary)
            Text(detail)
                .font(.system(size: 12))
                .foregroundColor(theme.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 18)
        .padding(.vertical, 24)
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5)
        )
    }

    private func localizedMemoryError(_ raw: String) -> String {
        guard isVietnamese else { return raw }
        let lower = raw.lowercased()
        if lower.contains("empty") {
            return "Nội dung ghi nhớ không được để trống."
        }
        if lower.contains("exceeds") {
            return "Nội dung ghi nhớ vượt quá giới hạn \(AIMemoryCore.maxContentLength) ký tự."
        }
        if lower.contains("secret") || lower.contains("credential") {
            return "Đã từ chối lưu vì nội dung chứa khóa bí mật hoặc token nhạy cảm."
        }
        if lower.contains("workspace") {
            return "Chưa có thư mục dự án đang mở cho bộ nhớ Dự án."
        }
        if lower.contains("symlink") {
            return "Từ chối đồng bộ tệp .3012rules dạng liên kết tượng trưng (symlink)."
        }
        return raw
    }
}
