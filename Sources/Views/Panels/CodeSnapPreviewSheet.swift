import Photos
import SwiftUI
import UIKit

/// Preset width options for resizing the SnapCode window card.
private enum CodeSnapWidthPreset: String, Identifiable, CaseIterable, Equatable, Sendable {
    case auto
    case compact340
    case mobile420
    case desktop640
    case wide820

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .auto: return "Auto"
        case .compact340: return "Compact 340"
        case .mobile420: return "Mobile 420"
        case .desktop640: return "Desktop 640"
        case .wide820: return "Wide 820"
        }
    }

    var widthValue: CGFloat? {
        switch self {
        case .auto: return nil
        case .compact340: return 340
        case .mobile420: return 420
        case .desktop640: return 640
        case .wide820: return 820
        }
    }
}

/// Visual style & export configuration for SnapCode (CodeSnap-style code image generator).
private struct CodeSnapConfig: Equatable, Sendable {
    var background: CodeSnapBackgroundPreset = .hyper
    var windowStyle: CodeSnapWindowStyle = .macOSColor
    var aspectRatio: CodeSnapAspectRatio = .auto
    var showLineNumbers: Bool = true
    var showWindowTitle: Bool = true
    var customTitle: String = ""
    var showShadow: Bool = true
    var showWatermark: Bool = true
    var autoDedent: Bool = true
    var wordWrap: Bool = true
    var manualCardWidth: CGFloat? = nil
    var highlightLinesExpr: String = ""
    var diffHighlight: Bool = false
    var padding: CGFloat = 36
    var cornerRadius: CGFloat = 14
    var fontSize: CGFloat = 13.5
}

/// Thread-safe `Sendable` snapshot of `IDEColorPalette` for off-main-thread PNG rendering.
private struct CodeSnapRenderPalette: Equatable, Sendable {
    let isDark: Bool
    let editorBackground: String
    let headerBackground: String
    let foreground: String
    let gutterForeground: String
    let accent: String
    let comment: String
    let keyword: String
    let string: String
    let number: String
    let function: String
    let typeName: String
    let property: String
    let operatorToken: String
    let tag: String

    init(from palette: IDEColorPalette) {
        self.isDark = palette.isDark
        self.editorBackground = palette.editorBackground
        self.headerBackground = palette.headerBackground
        self.foreground = palette.foreground
        self.gutterForeground = palette.gutterForeground
        self.accent = palette.accent
        self.comment = palette.comment
        self.keyword = palette.keyword
        self.string = palette.string
        self.number = palette.number
        self.function = palette.function
        self.typeName = palette.typeName
        self.property = palette.property
        self.operatorToken = palette.operatorToken
        self.tag = palette.tag
    }

    func colorHex(for kind: CodeSnapTokenKind) -> String {
        switch kind {
        case .plain: return foreground
        case .comment: return comment
        case .keyword: return keyword
        case .string: return string
        case .number: return number
        case .function: return function
        case .typeName: return typeName
        case .property: return property
        case .operatorToken: return operatorToken
        case .tag: return tag
        case .attribute: return accent
        }
    }
}

/// Shared line-level layout entry consumed by both Live Preview and CoreGraphics `@3x PNG` export.
private struct CodeSnapResolvedLine {
    let number: Int
    let tokens: [CodeSnapToken]
    let attributed: NSAttributedString
    let height: CGFloat
    let isHighlighted: Bool
    let diffKind: CodeSnapDiffLineKind
}

/// Deterministic layout shared 1:1 between Live Preview and CoreGraphics PNG rendering.
private struct CodeSnapResolvedLayout {
    let font: UIFont
    let gutterFont: UIFont
    let titleFont: UIFont
    let watermarkFont: UIFont
    let lineHeight: CGFloat
    let gutterWidth: CGFloat
    let cardInnerPadX: CGFloat
    let cardInnerPadTop: CGFloat
    let cardInnerPadBottom: CGFloat
    let headerHeight: CGFloat
    let badgeSize: CGSize
    let titleText: String
    let titleX: CGFloat
    let titleWidth: CGFloat
    let titleCentered: Bool
    let codeWidth: CGFloat
    let cardWidth: CGFloat
    let cardHeight: CGFloat
    let watermarkSize: CGSize
    let watermarkGap: CGFloat
    let hasHighlightFocus: Bool
    let highlightedLines: Set<Int>
    let lines: [CodeSnapResolvedLine]
    let metrics: CodeSnapLayoutMetrics
}

private enum CodeSnapLayoutEngine {
    static let minManualCardWidth: CGFloat = 300
    static let maxManualCardWidth: CGFloat = 900
    static let maxAutoWrapCodeWidth: CGFloat = 620
    static let maxUnwrappedCardWidth: CGFloat = 1460

    static func resolve(
        excerpt: CodeSnapExcerpt,
        tokenizedLines: [[CodeSnapToken]],
        languageBadge: String,
        palette: CodeSnapRenderPalette,
        config: CodeSnapConfig
    ) -> CodeSnapResolvedLayout {
        let font = UIFont.monospacedSystemFont(ofSize: config.fontSize, weight: .regular)
        let boldFont = UIFont.monospacedSystemFont(ofSize: config.fontSize, weight: .semibold)
        let gutterFont = UIFont.monospacedSystemFont(ofSize: max(10, config.fontSize - 1.5), weight: .regular)
        let titleFont = UIFont.systemFont(ofSize: 12, weight: .semibold)
        let watermarkFont = UIFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)

        let lineHeight = ceil(font.lineHeight * 1.42)
        let effectiveLines = tokenizedLines.isEmpty ? [[]] : tokenizedLines
        let lastLineNumber = excerpt.startLineNumber + max(0, effectiveLines.count - 1)
        let maxLineDigits = max(2, String(lastLineNumber).count)
        let gutterCharWidth = ("8" as NSString).size(withAttributes: [.font: gutterFont]).width
        let gutterWidth: CGFloat = config.showLineNumbers ? (ceil(CGFloat(maxLineDigits) * gutterCharWidth) + 20) : 0

        let cardInnerPadX: CGFloat = 20
        let cardInnerPadTop: CGFloat = 6
        let cardInnerPadBottom: CGFloat = 18
        let headerHeight: CGFloat = (config.windowStyle == .minimal) ? 14 : 38

        let validRange = excerpt.startLineNumber...max(excerpt.startLineNumber, lastLineNumber)
        let highlightedLines = CodeSnapCore.parseHighlightLines(config.highlightLinesExpr, validRange: validRange)
        let hasHighlightFocus = !highlightedLines.isEmpty

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = config.wordWrap ? .byCharWrapping : .byClipping
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight

        // Build attributed strings once and measure exact attributed widths (including boldFont keywords!)
        var builtAttributes: [NSAttributedString] = []
        builtAttributes.reserveCapacity(effectiveLines.count)
        var maxAttributedWidth: CGFloat = 0

        for tokens in effectiveLines {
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
                    let tokColor = UIColor(hexString: palette.colorHex(for: tok.kind))
                    attr.append(NSAttributedString(string: expanded, attributes: [
                        .font: tokFont,
                        .foregroundColor: tokColor,
                        .paragraphStyle: paragraph
                    ]))
                }
            }
            let measuredWidth = ceil(attr.size().width)
            if measuredWidth > maxAttributedWidth {
                maxAttributedWidth = measuredWidth
            }
            builtAttributes.append(attr)
        }

        // +6 pt safety margin prevents `.byCharWrapping` from orphan-wrapping the last 1–2 chars
        let safeNaturalCodeWidth = max(220, maxAttributedWidth + 6)
        let chromeExtraX = cardInnerPadX * 2 + gutterWidth

        let cardWidth: CGFloat
        let codeWidth: CGFloat
        if config.wordWrap {
            if let manual = config.manualCardWidth {
                let clampedManual = ceil(min(max(manual, minManualCardWidth), maxManualCardWidth))
                cardWidth = clampedManual
                codeWidth = max(120, cardWidth - chromeExtraX)
            } else {
                let autoCodeW = min(safeNaturalCodeWidth, maxAutoWrapCodeWidth)
                cardWidth = max(minManualCardWidth, ceil(chromeExtraX + autoCodeW))
                codeWidth = max(120, cardWidth - chromeExtraX)
            }
        } else {
            let floorCardW = config.manualCardWidth.map {
                ceil(min(max($0, minManualCardWidth), maxManualCardWidth))
            } ?? minManualCardWidth
            let neededCardW = ceil(chromeExtraX + safeNaturalCodeWidth)
            cardWidth = min(max(floorCardW, neededCardW), maxUnwrappedCardWidth)
            codeWidth = max(120, cardWidth - chromeExtraX)
        }

        var resolvedLines: [CodeSnapResolvedLine] = []
        resolvedLines.reserveCapacity(effectiveLines.count)
        var totalCodeHeight: CGFloat = 0

        for idx in 0..<effectiveLines.count {
            let lineNumber = excerpt.startLineNumber + idx
            let attr = builtAttributes[idx]
            let rawLine = idx < excerpt.lines.count ? excerpt.lines[idx] : ""
            let diffKind: CodeSnapDiffLineKind = config.diffHighlight
                ? CodeSnapCore.detectDiffLineKind(rawLine)
                : .none
            let h: CGFloat
            if config.wordWrap {
                let bounds = attr.boundingRect(
                    with: CGSize(width: codeWidth, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    context: nil
                )
                h = max(lineHeight, ceil(bounds.height))
            } else {
                h = lineHeight
            }
            resolvedLines.append(CodeSnapResolvedLine(
                number: lineNumber,
                tokens: effectiveLines[idx],
                attributed: attr,
                height: h,
                isHighlighted: highlightedLines.contains(lineNumber),
                diffKind: diffKind
            ))
            totalCodeHeight += h
        }

        // Left chrome bounds & safe title placement
        let leftChromeWidth: CGFloat
        let badgeSize: CGSize
        switch config.windowStyle {
        case .macOSColor, .macOSMono:
            leftChromeWidth = 65
            badgeSize = .zero
        case .terminalPill:
            let badgeAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 10.5, weight: .bold)
            ]
            let measured = (languageBadge as NSString).size(withAttributes: badgeAttrs)
            badgeSize = measured
            leftChromeWidth = ceil(14 + measured.width + 16)
        case .minimal:
            leftChromeWidth = 0
            badgeSize = .zero
        }

        let trimmedTitle = config.customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleMinX = leftChromeWidth + 12
        let titleMaxX = cardWidth - 16
        let availableTitleWidth = max(0, titleMaxX - titleMinX)
        let measuredTitleW = trimmedTitle.isEmpty
            ? 0
            : ceil((trimmedTitle as NSString).size(withAttributes: [.font: titleFont]).width) + 2
        let drawTitleW = min(measuredTitleW, availableTitleWidth)
        let idealCenteredX = (cardWidth - drawTitleW) / 2.0
        let titleCentered = (idealCenteredX >= titleMinX) && ((idealCenteredX + drawTitleW) <= titleMaxX)
        let titleX: CGFloat
        let titleWidth: CGFloat
        if titleCentered {
            titleX = max(titleMinX, floor(idealCenteredX))
            titleWidth = max(0, min(drawTitleW, titleMaxX - titleX))
        } else {
            titleX = titleMinX
            titleWidth = availableTitleWidth
        }

        let cardHeight = ceil(headerHeight + cardInnerPadTop + totalCodeHeight + cardInnerPadBottom)
        let watermarkSize = ("3012 IDE" as NSString).size(withAttributes: [.font: watermarkFont])
        let watermarkHeight: CGFloat = config.showWatermark ? ceil(watermarkSize.height) : 0
        let watermarkGap: CGFloat = config.showWatermark ? 8 : 0

        let metrics = CodeSnapCore.computeCanvasMetrics(
            CodeSnapLayoutSpec(
                cardWidth: Double(cardWidth),
                cardHeight: Double(cardHeight),
                padding: Double(config.padding),
                watermarkHeight: Double(watermarkHeight),
                watermarkGap: Double(watermarkGap),
                aspectRatio: config.aspectRatio,
                maxCanvasWidth: 1600.0,
                maxCanvasHeight: 2600.0
            )
        )

        return CodeSnapResolvedLayout(
            font: font,
            gutterFont: gutterFont,
            titleFont: titleFont,
            watermarkFont: watermarkFont,
            lineHeight: lineHeight,
            gutterWidth: gutterWidth,
            cardInnerPadX: cardInnerPadX,
            cardInnerPadTop: cardInnerPadTop,
            cardInnerPadBottom: cardInnerPadBottom,
            headerHeight: headerHeight,
            badgeSize: badgeSize,
            titleText: trimmedTitle,
            titleX: titleX,
            titleWidth: titleWidth,
            titleCentered: titleCentered,
            codeWidth: codeWidth,
            cardWidth: cardWidth,
            cardHeight: cardHeight,
            watermarkSize: watermarkSize,
            watermarkGap: watermarkGap,
            hasHighlightFocus: hasHighlightFocus,
            highlightedLines: highlightedLines,
            lines: resolvedLines,
            metrics: metrics
        )
    }
}

/// CoreGraphics `@3x` Retina PNG renderer for iOS 15.0+ (no iOS 16 `ImageRenderer` dependency).
private enum CodeSnapImageRenderer {
    static func renderPNGImage(
        excerpt: CodeSnapExcerpt,
        tokenizedLines: [[CodeSnapToken]],
        languageBadge: String,
        palette: CodeSnapRenderPalette,
        config: CodeSnapConfig
    ) -> UIImage {
        let layout = CodeSnapLayoutEngine.resolve(
            excerpt: excerpt,
            tokenizedLines: tokenizedLines,
            languageBadge: languageBadge,
            palette: palette,
            config: config
        )

        let canvasWidth = CGFloat(layout.metrics.canvasWidth)
        let canvasHeight = CGFloat(layout.metrics.canvasHeight)
        let logicalWidth = CGFloat(layout.metrics.logicalCanvasWidth)
        let logicalHeight = CGFloat(layout.metrics.logicalCanvasHeight)
        let scaleFactor = CGFloat(layout.metrics.scaleFactor)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 3.0
        format.opaque = !config.background.isTransparent

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: canvasWidth, height: canvasHeight), format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext

            // 1. Edge-to-edge Gradient Background (skipped if transparent PNG)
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

            // 2. Proportional scaling transform when logical canvas exceeds max GPU bounds
            cg.saveGState()
            if scaleFactor < 1.0 {
                let offsetX = (canvasWidth - logicalWidth * scaleFactor) / 2.0
                let offsetY = (canvasHeight - logicalHeight * scaleFactor) / 2.0
                cg.translateBy(x: offsetX, y: offsetY)
                cg.scaleBy(x: scaleFactor, y: scaleFactor)
            }

            // 3. Centered Editor Card Frame + Optional Drop Shadow (in logical coordinates)
            let cardX = CGFloat(layout.metrics.cardOriginX)
            let cardY = CGFloat(layout.metrics.cardOriginY)
            let cardRect = CGRect(x: cardX, y: cardY, width: layout.cardWidth, height: layout.cardHeight)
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

            // 4. Window Header Chrome + Strictly Bounded Title
            if config.windowStyle != .minimal {
                let headerRect = CGRect(x: cardX, y: cardY, width: layout.cardWidth, height: layout.headerHeight)
                UIColor(hexString: palette.headerBackground).withAlphaComponent(0.65).setFill()
                cg.fill(headerRect)

                let dotY = cardY + (layout.headerHeight - 11) / 2.0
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
                    let pillRect = CGRect(
                        x: cardX + 14,
                        y: cardY + (layout.headerHeight - 20) / 2.0,
                        width: ceil(layout.badgeSize.width) + 16,
                        height: 20
                    )
                    UIColor(hexString: palette.accent).withAlphaComponent(0.18).setFill()
                    UIBezierPath(roundedRect: pillRect, cornerRadius: 10).fill()
                    badgeText.draw(
                        at: CGPoint(x: pillRect.minX + 8, y: pillRect.minY + (20 - layout.badgeSize.height) / 2.0),
                        withAttributes: badgeAttrs
                    )
                case .minimal:
                    break
                }

                if config.showWindowTitle && !layout.titleText.isEmpty && layout.titleWidth > 8 {
                    let titleParagraph = NSMutableParagraphStyle()
                    titleParagraph.lineBreakMode = .byTruncatingTail
                    titleParagraph.alignment = layout.titleCentered ? .center : .left
                    let titleAttrs: [NSAttributedString.Key: Any] = [
                        .font: layout.titleFont,
                        .foregroundColor: UIColor(hexString: palette.gutterForeground),
                        .paragraphStyle: titleParagraph
                    ]
                    let titleH = ceil(layout.titleFont.lineHeight)
                    let titleRect = CGRect(
                        x: cardX + layout.titleX,
                        y: cardY + (layout.headerHeight - titleH) / 2.0,
                        width: layout.titleWidth,
                        height: titleH
                    )
                    (layout.titleText as NSString).draw(
                        with: titleRect,
                        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                        attributes: titleAttrs,
                        context: nil
                    )
                }
            }

            // 5. Syntax-Highlighted Code, Line Numbers, Focus Highlights & Diff Tints
            let gutterParagraph = NSMutableParagraphStyle()
            gutterParagraph.alignment = .right
            let gutterAttrs: [NSAttributedString.Key: Any] = [
                .font: layout.gutterFont,
                .foregroundColor: UIColor(hexString: palette.gutterForeground).withAlphaComponent(0.72),
                .paragraphStyle: gutterParagraph
            ]

            let accentColor = UIColor(hexString: palette.accent)
            let addedTint = UIColor(hexString: "#22C55E").withAlphaComponent(palette.isDark ? 0.18 : 0.14)
            let addedBar = UIColor(hexString: "#22C55E")
            let removedTint = UIColor(hexString: "#EF4444").withAlphaComponent(palette.isDark ? 0.18 : 0.14)
            let removedBar = UIColor(hexString: "#EF4444")
            let focusTint = accentColor.withAlphaComponent(palette.isDark ? 0.16 : 0.11)

            var yCursor = cardY + layout.headerHeight + layout.cardInnerPadTop
            for entry in layout.lines {
                let rowRect = CGRect(x: cardX, y: yCursor, width: layout.cardWidth, height: entry.height)
                let shouldDim = layout.hasHighlightFocus && !entry.isHighlighted

                // Row background tints (Diff & Highlight Focus)
                switch entry.diffKind {
                case .added:
                    addedTint.setFill()
                    cg.fill(rowRect)
                case .removed:
                    removedTint.setFill()
                    cg.fill(rowRect)
                case .none:
                    break
                }

                if layout.hasHighlightFocus && entry.isHighlighted {
                    focusTint.setFill()
                    cg.fill(rowRect)
                }

                // Left 3pt indicator bar (Highlight Focus takes accent priority, else Diff bar)
                if layout.hasHighlightFocus && entry.isHighlighted {
                    accentColor.setFill()
                    cg.fill(CGRect(x: cardX, y: yCursor, width: 3, height: entry.height))
                } else if entry.diffKind == .added {
                    addedBar.setFill()
                    cg.fill(CGRect(x: cardX, y: yCursor, width: 3, height: entry.height))
                } else if entry.diffKind == .removed {
                    removedBar.setFill()
                    cg.fill(CGRect(x: cardX, y: yCursor, width: 3, height: entry.height))
                }

                cg.saveGState()
                if shouldDim {
                    cg.setAlpha(0.38)
                }

                if config.showLineNumbers {
                    let numStr = "\(entry.number)" as NSString
                    let numRect = CGRect(
                        x: cardX + layout.cardInnerPadX,
                        y: yCursor + (layout.lineHeight - layout.gutterFont.lineHeight) / 2.0,
                        width: layout.gutterWidth - 14,
                        height: layout.lineHeight
                    )
                    numStr.draw(in: numRect, withAttributes: gutterAttrs)
                }

                let codeRect = CGRect(
                    x: cardX + layout.cardInnerPadX + layout.gutterWidth,
                    y: yCursor,
                    width: layout.codeWidth,
                    height: entry.height
                )
                entry.attributed.draw(
                    with: codeRect,
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    context: nil
                )
                cg.restoreGState()

                yCursor += entry.height
            }
            cg.restoreGState()

            // 6. Watermark strictly below card (never overlaps code)
            if config.showWatermark {
                let mark = "3012 IDE" as NSString
                let markColor = config.background.isTransparent
                    ? UIColor(hexString: palette.gutterForeground).withAlphaComponent(0.75)
                    : UIColor.white.withAlphaComponent(0.74)
                let markAttrs: [NSAttributedString.Key: Any] = [
                    .font: layout.watermarkFont,
                    .foregroundColor: markColor
                ]
                let mx = cardRect.maxX - layout.watermarkSize.width - 4
                let my = CGFloat(layout.metrics.watermarkY)
                mark.draw(at: CGPoint(x: mx, y: my), withAttributes: markAttrs)
            }

            cg.restoreGState()
        }
    }
}

// MARK: - Native UIKit UIScrollView Pinch-to-Zoom & 2D Pan Stage (iOS 15.0+)

private enum ZoomStageCommandKind: Equatable {
    case fit
    case zoomIn
    case zoomOut
}

private struct ZoomStageCommand: Equatable {
    let token: Int
    let kind: ZoomStageCommandKind
}

private final class CenteredZoomScrollView: UIScrollView {
    var onBoundsSizeChanged: ((CGSize) -> Void)?
    private var lastReportedSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastReportedSize && bounds.width > 1 && bounds.height > 1 {
            lastReportedSize = bounds.size
            onBoundsSizeChanged?(bounds.size)
        }
    }
}

private struct CodeSnapLayoutSignature: Equatable {
    let excerptRevision: Int
    let palette: CodeSnapRenderPalette
    let config: CodeSnapConfig
    let languageBadge: String
}

private struct ZoomableSnapStageView<Content: View, ContentKey: Equatable>: UIViewRepresentable {
    let contentKey: ContentKey
    let contentSize: CGSize
    let fitTrigger: Int
    let zoomCommand: ZoomStageCommand?
    @Binding var zoomPercent: Int
    @Binding var isAtFitScale: Bool
    let content: Content

    init(
        contentKey: ContentKey,
        contentSize: CGSize,
        fitTrigger: Int,
        zoomCommand: ZoomStageCommand?,
        zoomPercent: Binding<Int>,
        isAtFitScale: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) {
        self.contentKey = contentKey
        self.contentSize = contentSize
        self.fitTrigger = fitTrigger
        self.zoomCommand = zoomCommand
        self._zoomPercent = zoomPercent
        self._isAtFitScale = isAtFitScale
        self.content = content()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> CenteredZoomScrollView {
        let scrollView = CenteredZoomScrollView()
        scrollView.delegate = context.coordinator
        scrollView.backgroundColor = .clear
        scrollView.clipsToBounds = true
        scrollView.bouncesZoom = true
        scrollView.alwaysBounceVertical = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.showsVerticalScrollIndicator = true
        scrollView.showsHorizontalScrollIndicator = true
        scrollView.decelerationRate = .normal
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.minimumZoomScale = 0.35
        scrollView.maximumZoomScale = 3.0

        let container = UIView()
        container.backgroundColor = .clear
        container.frame = CGRect(origin: .zero, size: safeContentSize(contentSize))
        scrollView.addSubview(container)

        let host = UIHostingController(rootView: AnyView(content.ignoresSafeArea()))
        host.view.backgroundColor = .clear
        host.additionalSafeAreaInsets = .zero
        host.view.frame = container.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(host.view)

        context.coordinator.scrollView = scrollView
        context.coordinator.contentContainerView = container
        context.coordinator.hostingController = host
        context.coordinator.lastContentKey = contentKey
        context.coordinator.lastContentSize = safeContentSize(contentSize)
        context.coordinator.lastFitTrigger = fitTrigger
        context.coordinator.lastCommandToken = zoomCommand?.token ?? 0
        scrollView.contentSize = context.coordinator.lastContentSize

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        context.coordinator.doubleTapGesture = doubleTap

        let coordinator = context.coordinator
        scrollView.onBoundsSizeChanged = { [weak coordinator] newBoundsSize in
            coordinator?.handleScrollViewBoundsChanged(newBoundsSize)
        }

        return scrollView
    }

    func updateUIView(_ scrollView: CenteredZoomScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        let contentChanged = coordinator.lastContentKey != contentKey
        let targetSize = safeContentSize(contentSize)
        let sizeChanged = abs(targetSize.width - coordinator.lastContentSize.width) > 0.5
            || abs(targetSize.height - coordinator.lastContentSize.height) > 0.5

        if contentChanged || sizeChanged {
            coordinator.lastContentKey = contentKey
            coordinator.hostingController?.rootView = AnyView(content.ignoresSafeArea())
        }

        let fitRequested = fitTrigger != coordinator.lastFitTrigger

        if sizeChanged && !scrollView.isZooming {
            coordinator.updateContentSize(targetSize, forceFit: fitRequested || coordinator.wasAtFit || !coordinator.hasPerformedInitialFit)
            coordinator.lastFitTrigger = fitTrigger
        } else if fitRequested && !scrollView.isZooming {
            coordinator.lastFitTrigger = fitTrigger
            coordinator.applyFit(animated: true)
        }

        if let cmd = zoomCommand, cmd.token != coordinator.lastCommandToken {
            coordinator.lastCommandToken = cmd.token
            coordinator.perform(command: cmd.kind)
        }
    }

    static func dismantleUIView(_ scrollView: CenteredZoomScrollView, coordinator: Coordinator) {
        scrollView.delegate = nil
        scrollView.onBoundsSizeChanged = nil
        if let doubleTap = coordinator.doubleTapGesture {
            scrollView.removeGestureRecognizer(doubleTap)
        }
        coordinator.doubleTapGesture = nil
        coordinator.hostingController?.view.removeFromSuperview()
        coordinator.hostingController = nil
        coordinator.contentContainerView?.removeFromSuperview()
        coordinator.contentContainerView = nil
        coordinator.scrollView = nil
    }

    private func safeContentSize(_ size: CGSize) -> CGSize {
        CGSize(width: max(1, size.width), height: max(1, size.height))
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ZoomableSnapStageView
        weak var scrollView: CenteredZoomScrollView?
        var contentContainerView: UIView?
        var hostingController: UIHostingController<AnyView>?
        weak var doubleTapGesture: UITapGestureRecognizer?

        var lastContentKey: ContentKey?
        var lastContentSize: CGSize = CGSize(width: 1, height: 1)
        var lastFitTrigger: Int = 0
        var lastCommandToken: Int = 0
        var hasPerformedInitialFit: Bool = false
        var wasAtFit: Bool = true
        private var lastReportedPercent: Int = 100
        private var lastReportedAtFit: Bool = true
        private var isSuppressingZoomDelegate: Bool = false

        init(parent: ZoomableSnapStageView) {
            self.parent = parent
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            contentContainerView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            guard !isSuppressingZoomDelegate else { return }
            centerContent(in: scrollView)
            syncZoomState(from: scrollView)
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            centerContent(in: scrollView)
            syncZoomState(from: scrollView)
        }

        func handleScrollViewBoundsChanged(_ boundsSize: CGSize) {
            guard let scrollView = scrollView else { return }
            updateMinMaxScales(for: boundsSize, contentSize: lastContentSize, in: scrollView)
            if !hasPerformedInitialFit {
                hasPerformedInitialFit = true
                applyFit(animated: false)
            } else if wasAtFit && !scrollView.isZooming {
                applyFit(animated: false)
            } else {
                centerContent(in: scrollView)
                syncZoomState(from: scrollView)
            }
        }

        func updateContentSize(_ newSize: CGSize, forceFit: Bool) {
            guard let scrollView = scrollView, let container = contentContainerView else { return }
            let previousScale = scrollView.zoomScale
            lastContentSize = newSize

            let wasSuppressing = isSuppressingZoomDelegate
            isSuppressingZoomDelegate = true
            defer { isSuppressingZoomDelegate = wasSuppressing }

            // Always reset zoomScale to 1.0 before modifying frame (avoids transform/frame corruption)
            scrollView.zoomScale = 1.0
            container.transform = .identity
            container.frame = CGRect(origin: .zero, size: newSize)
            hostingController?.view.frame = container.bounds
            scrollView.contentSize = newSize

            let boundsSize = scrollView.bounds.size
            guard boundsSize.width > 1 && boundsSize.height > 1 else {
                return
            }

            let fitScale = updateMinMaxScales(for: boundsSize, contentSize: newSize, in: scrollView)
            if forceFit {
                hasPerformedInitialFit = true
                scrollView.zoomScale = fitScale
                wasAtFit = true
                centerContent(in: scrollView)
                scrollView.contentOffset = CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top)
            } else {
                let clamped = min(max(previousScale, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
                scrollView.zoomScale = clamped
                wasAtFit = abs(clamped - fitScale) < 0.04
                centerContent(in: scrollView)
            }
            syncZoomState(from: scrollView)
        }

        @discardableResult
        func updateMinMaxScales(for boundsSize: CGSize, contentSize: CGSize, in scrollView: UIScrollView) -> CGFloat {
            let fitScale = computeFitScale(for: boundsSize, contentSize: contentSize)
            // Spec baseline min is 0.35; allow lower min only when wide/tall cards need smaller fitScale to avoid clipping
            scrollView.minimumZoomScale = min(0.35, max(0.12, fitScale * 0.92))
            scrollView.maximumZoomScale = 3.0
            return fitScale
        }

        func computeFitScale(for boundsSize: CGSize, contentSize: CGSize) -> CGFloat {
            guard boundsSize.width > 4, boundsSize.height > 4, contentSize.width > 1, contentSize.height > 1 else {
                return 1.0
            }
            let insetMargin: CGFloat = 20
            let availW = max(24, boundsSize.width - insetMargin)
            let availH = max(24, boundsSize.height - insetMargin)
            let scaleX = availW / contentSize.width
            let scaleY = availH / contentSize.height
            return max(0.12, min(1.0, min(scaleX, scaleY)))
        }

        func applyFit(animated: Bool) {
            guard let scrollView = scrollView else { return }
            let boundsSize = scrollView.bounds.size
            guard boundsSize.width > 1 && boundsSize.height > 1 else { return }
            let fitScale = updateMinMaxScales(for: boundsSize, contentSize: lastContentSize, in: scrollView)
            wasAtFit = true

            let wasSuppressing = isSuppressingZoomDelegate
            isSuppressingZoomDelegate = true
            defer { isSuppressingZoomDelegate = wasSuppressing }

            if animated {
                UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
                    scrollView.zoomScale = fitScale
                    self.centerContent(in: scrollView)
                    scrollView.contentOffset = CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top)
                }
            } else {
                scrollView.zoomScale = fitScale
                centerContent(in: scrollView)
                scrollView.contentOffset = CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top)
            }
            syncZoomState(from: scrollView)
        }

        func perform(command: ZoomStageCommandKind) {
            guard let scrollView = scrollView else { return }
            switch command {
            case .fit:
                applyFit(animated: true)
            case .zoomIn:
                let nextScale = min(scrollView.maximumZoomScale, scrollView.zoomScale * 1.25)
                scrollView.setZoomScale(nextScale, animated: true)
            case .zoomOut:
                let nextScale = max(scrollView.minimumZoomScale, scrollView.zoomScale / 1.25)
                scrollView.setZoomScale(nextScale, animated: true)
            }
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scrollView = scrollView, let container = contentContainerView else { return }
            let fitScale = computeFitScale(for: scrollView.bounds.size, contentSize: lastContentSize)
            let currentlyAtFit = abs(scrollView.zoomScale - fitScale) < 0.05

            if !currentlyAtFit {
                applyFit(animated: true)
            } else {
                // Toggle cleanly to 100% (1.0), or 1.6x if card already fits at 100%
                let targetScale: CGFloat = (fitScale < 0.94) ? 1.0 : 1.6
                let clampedTarget = min(max(targetScale, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
                let tapInContent = recognizer.location(in: container)
                let width = scrollView.bounds.width / clampedTarget
                let height = scrollView.bounds.height / clampedTarget
                let zoomRect = CGRect(
                    x: tapInContent.x - width * 0.5,
                    y: tapInContent.y - height * 0.5,
                    width: width,
                    height: height
                )
                scrollView.zoom(to: zoomRect, animated: true)
            }
        }

        func centerContent(in scrollView: UIScrollView) {
            let boundsSize = scrollView.bounds.size
            guard boundsSize.width > 0 && boundsSize.height > 0, let container = contentContainerView else { return }
            let contentFrame = container.frame
            let insetX = max(0, (boundsSize.width - contentFrame.width) * 0.5)
            let insetY = max(0, (boundsSize.height - contentFrame.height) * 0.5)
            scrollView.contentInset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
        }

        private func syncZoomState(from scrollView: UIScrollView) {
            let fitScale = computeFitScale(for: scrollView.bounds.size, contentSize: lastContentSize)
            let atFit = abs(scrollView.zoomScale - fitScale) < 0.04
            wasAtFit = atFit
            let pct = max(1, Int(round(scrollView.zoomScale * 100.0)))
            if pct != lastReportedPercent || atFit != lastReportedAtFit {
                lastReportedPercent = pct
                lastReportedAtFit = atFit
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.parent.zoomPercent = pct
                    self.parent.isAtFitScale = atFit
                }
            }
        }
    }
}

// MARK: - SnapCode Interactive Studio Sheet

/// Interactive VS Code CodeSnap / Ray.so-style Code Preview & Retina PNG Export Studio.
public struct CodeSnapPreviewSheet: View {
    private enum ExportActionKind {
        case copy
        case savePhotos
        case share
    }

    private struct ExportPNGResult: Sendable {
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

    @State private var config = CodeSnapConfig()
    @State private var selectedThemeID: String = "__active__"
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
    @State private var cachedTokenizedLines: [[CodeSnapToken]] = [[]]
    @State private var cachedTotalFileLines: Int
    @State private var excerptRevision: Int = 0
    @State private var layoutRevision: Int = 0
    @State private var cachedLayout: CodeSnapResolvedLayout? = nil
    @State private var didInitialize: Bool = false

    // Interactive stage zoom / height / fullscreen state
    @State private var stageHeight: CGFloat = 310
    @State private var dragStartStageHeight: CGFloat? = nil
    @State private var zoomPercent: Int = 100
    @State private var isAtFitScale: Bool = true
    @State private var fitTrigger: Int = 0
    @State private var zoomCommand: ZoomStageCommand? = nil
    @State private var zoomCommandCounter: Int = 0
    @State private var showFullscreenPreview: Bool = false
    @State private var fullscreenZoomPercent: Int = 100
    @State private var fullscreenIsAtFit: Bool = true
    @State private var fullscreenFitTrigger: Int = 0
    @State private var fullscreenZoomCommand: ZoomStageCommand? = nil

    // Export status
    @State private var exportNotice: String? = nil
    @State private var exportIsError: Bool = false
    @State private var isExporting: Bool = false
    @State private var activeExportAction: ExportActionKind? = nil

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

    private func sendStageZoom(_ kind: ZoomStageCommandKind, fullscreen: Bool = false) {
        zoomCommandCounter += 1
        let cmd = ZoomStageCommand(token: zoomCommandCounter, kind: kind)
        if fullscreen {
            fullscreenZoomCommand = cmd
        } else {
            zoomCommand = cmd
        }
    }

    private func adjustCardWidth(delta: CGFloat, currentResolvedWidth: CGFloat) {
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
                                Text("Wrap")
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
                            .pickerStyle(.segmented)

                            Picker(preferences.tr("Tỉ lệ khung hình", "Aspect Ratio"), selection: $config.aspectRatio) {
                                ForEach(CodeSnapAspectRatio.allCases) { ratio in
                                    Text(ratio.title).tag(ratio)
                                }
                            }
                            .pickerStyle(.segmented)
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
                                        Text("Auto (\(Int(layout.cardWidth)) pt)")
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
                                    preferences.tr("Từ dòng: \(fromLine)", "From Line: \(fromLine)"),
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
                                    preferences.tr("Đến dòng: \(toLine) / \(totalFileLines)", "To Line: \(toLine) / \(totalFileLines)"),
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
                                        "Focusing \(layout.highlightedLines.count) line(s) (other lines dimmed to 38%)."
                                    )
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
            .navigationTitle("SnapCode Preview")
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

    // MARK: - Fullscreen Interactive Preview Modal
    @ViewBuilder
    private func fullscreenPreviewModal(
        layout: CodeSnapResolvedLayout,
        contentRevision: Int,
        excerpt: CodeSnapExcerpt,
        palette: IDEColorPalette
    ) -> some View {
        let stageContentSize = CGSize(
            width: CGFloat(layout.metrics.logicalCanvasWidth),
            height: CGFloat(layout.metrics.logicalCanvasHeight)
        )

        ZStack {
            Color(uiColor: .systemBackground)
                .ignoresSafeArea()
            if config.background.isTransparent {
                checkerboardPattern
                    .opacity(0.24)
                    .ignoresSafeArea()
            }

            ZoomableSnapStageView(
                contentKey: contentRevision,
                contentSize: stageContentSize,
                fitTrigger: fullscreenFitTrigger,
                zoomCommand: fullscreenZoomCommand,
                zoomPercent: $fullscreenZoomPercent,
                isAtFitScale: $fullscreenIsAtFit
            ) {
                livePreviewCanvas(layout: layout, palette: palette)
            }
            .ignoresSafeArea(edges: .horizontal)

            VStack {
                // Top Bar
                HStack(spacing: 8) {
                    Text("L\(excerpt.startLineNumber)–\(excerpt.endLineNumber) • \(Int(layout.cardWidth))pt • \(config.aspectRatio.title) • @3x")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())

                    Spacer()

                    Button {
                        copySnapshotToClipboard(excerpt: excerpt, palette: palette)
                    } label: {
                        HStack(spacing: 4) {
                            if isExporting && activeExportAction == .copy {
                                ProgressView()
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "doc.on.clipboard")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            Text(preferences.tr("Sao chép", "Copy"))
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isExporting)

                    Button {
                        showFullscreenPreview = false
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                            Text(preferences.tr("Đóng", "Done"))
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)

                if let notice = exportNotice, !notice.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: exportIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(exportIsError ? .orange : .green)
                        Text(notice)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(exportIsError ? .orange : .primary)
                            .lineLimit(2)
                        Button {
                            exportNotice = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                    .shadow(color: Color.black.opacity(0.14), radius: 6, y: 2)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }

                Spacer()

                // Bottom Floating Toolbar
                HStack(spacing: 8) {
                    // Width nudge
                    HStack(spacing: 3) {
                        Button {
                            adjustCardWidth(delta: -40, currentResolvedWidth: layout.cardWidth)
                        } label: {
                            Text("−40")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 5)
                        }
                        .buttonStyle(.plain)

                        Button {
                            config.manualCardWidth = nil
                            fullscreenFitTrigger += 1
                        } label: {
                            Text(config.manualCardWidth == nil ? "Auto" : "\(Int(layout.cardWidth))pt")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundColor(config.manualCardWidth == nil ? .secondary : .accentColor)
                        }
                        .buttonStyle(.plain)

                        Button {
                            adjustCardWidth(delta: 40, currentResolvedWidth: layout.cardWidth)
                        } label: {
                            Text("+40")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 5)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())

                    // Zoom & Wrap controls
                    HStack(spacing: 2) {
                        Button {
                            sendStageZoom(.zoomOut, fullscreen: true)
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 12, weight: .bold))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)

                        Button {
                            sendStageZoom(.fit, fullscreen: true)
                        } label: {
                            Text(fullscreenIsAtFit ? "Fit" : "\(fullscreenZoomPercent)%")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .frame(minWidth: 38, minHeight: 28)
                        }
                        .buttonStyle(.plain)

                        Button {
                            sendStageZoom(.zoomIn, fullscreen: true)
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .bold))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)

                        Rectangle()
                            .fill(Color.secondary.opacity(0.3))
                            .frame(width: 1, height: 16)
                            .padding(.horizontal, 2)

                        Button {
                            config.wordWrap.toggle()
                            fullscreenFitTrigger += 1
                        } label: {
                            Text("Wrap")
                                .font(.system(size: 11, weight: .bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(config.wordWrap ? Color.accentColor.opacity(0.22) : Color.clear)
                                .foregroundColor(config.wordWrap ? .accentColor : .secondary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                }
                .padding(.bottom, 16)
            }
        }
    }

    // MARK: - 100% WYSIWYG Live SwiftUI Preview Canvas
    @ViewBuilder
    private func livePreviewCanvas(layout: CodeSnapResolvedLayout, palette: IDEColorPalette) -> some View {
        let renderPalette = CodeSnapRenderPalette(from: palette)
        let extraLineSpacing = max(0, layout.lineHeight - layout.font.lineHeight)
        let logicalWidth = CGFloat(layout.metrics.logicalCanvasWidth)
        let logicalHeight = CGFloat(layout.metrics.logicalCanvasHeight)

        ZStack {
            livePreviewBackground(palette: palette)

            VStack(alignment: .trailing, spacing: layout.watermarkGap) {
                livePreviewCardView(
                    layout: layout,
                    palette: palette,
                    renderPalette: renderPalette,
                    extraLineSpacing: extraLineSpacing
                )
                if config.showWatermark {
                    Text("3012 IDE")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(
                            config.background.isTransparent
                                ? Color(hex: palette.gutterForeground).opacity(0.75)
                                : Color.white.opacity(0.74)
                        )
                        .padding(.trailing, 4)
                }
            }
        }
        .frame(width: logicalWidth, height: logicalHeight)
        .clipped()
        .overlay(
            Rectangle()
                .stroke(
                    config.background.isTransparent ? Color.secondary.opacity(0.35) : Color.clear,
                    style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                )
        )
    }

    @ViewBuilder
    private func livePreviewBackground(palette: IDEColorPalette) -> some View {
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

    @ViewBuilder
    private func livePreviewCardView(
        layout: CodeSnapResolvedLayout,
        palette: IDEColorPalette,
        renderPalette: CodeSnapRenderPalette,
        extraLineSpacing: CGFloat
    ) -> some View {
        let strokeColor = palette.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.10)
        VStack(alignment: .leading, spacing: 0) {
            livePreviewCardHeader(layout: layout, palette: palette)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(layout.lines.enumerated()), id: \.offset) { _, entry in
                    livePreviewCodeLineRow(
                        entry: entry,
                        layout: layout,
                        palette: palette,
                        renderPalette: renderPalette,
                        extraLineSpacing: extraLineSpacing
                    )
                }
            }
            .padding(.top, layout.cardInnerPadTop)
            .padding(.bottom, layout.cardInnerPadBottom)
        }
        .frame(width: layout.cardWidth, alignment: .topLeading)
        .frame(minHeight: layout.cardHeight, alignment: .topLeading)
        .background(Color(hex: palette.editorBackground))
        .clipShape(RoundedRectangle(cornerRadius: config.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: config.cornerRadius, style: .continuous)
                .stroke(strokeColor, lineWidth: 1)
        )
        .shadow(
            color: config.showShadow ? Color.black.opacity(0.45) : .clear,
            radius: config.showShadow ? 24 : 0,
            x: 0,
            y: config.showShadow ? 14 : 0
        )
    }

    @ViewBuilder
    private func livePreviewCardHeader(layout: CodeSnapResolvedLayout, palette: IDEColorPalette) -> some View {
        if config.windowStyle != .minimal {
            ZStack(alignment: .leading) {
                Color(hex: palette.headerBackground).opacity(0.65)

                switch config.windowStyle {
                case .macOSColor:
                    HStack(spacing: 8) {
                        Circle().fill(Color(hex: "#FF5F56")).frame(width: 11, height: 11)
                        Circle().fill(Color(hex: "#FFBD2E")).frame(width: 11, height: 11)
                        Circle().fill(Color(hex: "#27C93F")).frame(width: 11, height: 11)
                    }
                    .padding(.leading, 16)
                case .macOSMono:
                    HStack(spacing: 8) {
                        ForEach(0..<3, id: \.self) { _ in
                            Circle()
                                .fill(Color(hex: palette.gutterForeground).opacity(0.55))
                                .frame(width: 11, height: 11)
                        }
                    }
                    .padding(.leading, 16)
                case .terminalPill:
                    Text(language.shortBadgeName)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(Color(hex: palette.accent).opacity(0.18))
                        .foregroundColor(Color(hex: palette.accent))
                        .clipShape(Capsule())
                        .padding(.leading, 14)
                case .minimal:
                    EmptyView()
                }

                if config.showWindowTitle && !layout.titleText.isEmpty && layout.titleWidth > 8 {
                    Text(layout.titleText)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(
                            width: layout.titleWidth,
                            alignment: layout.titleCentered ? .center : .leading
                        )
                        .offset(x: layout.titleX)
                }
            }
            .frame(width: layout.cardWidth, height: layout.headerHeight)
        } else {
            Spacer().frame(height: layout.headerHeight)
        }
    }

    @ViewBuilder
    private func livePreviewCodeLineRow(
        entry: CodeSnapResolvedLine,
        layout: CodeSnapResolvedLayout,
        palette: IDEColorPalette,
        renderPalette: CodeSnapRenderPalette,
        extraLineSpacing: CGFloat
    ) -> some View {
        let shouldDim = layout.hasHighlightFocus && !entry.isHighlighted
        let diffBgColor = diffLineBackgroundColor(for: entry.diffKind, isDark: palette.isDark)
        let focusBgColor: Color = (layout.hasHighlightFocus && entry.isHighlighted)
            ? Color(hex: palette.accent).opacity(palette.isDark ? 0.16 : 0.11)
            : Color.clear
        let leftBarColor = lineLeftBarColor(
            hasFocus: layout.hasHighlightFocus,
            isHighlighted: entry.isHighlighted,
            diffKind: entry.diffKind,
            accentHex: palette.accent
        )

        ZStack(alignment: .leading) {
            diffBgColor
            focusBgColor
            if let barColor = leftBarColor {
                barColor.frame(width: 3)
            }

            HStack(alignment: .top, spacing: 0) {
                if config.showLineNumbers {
                    Text("\(entry.number)")
                        .font(.system(size: max(10, config.fontSize - 1.5), design: .monospaced))
                        .foregroundColor(Color(hex: palette.gutterForeground).opacity(0.72))
                        .frame(width: max(12, layout.gutterWidth - 14), alignment: .trailing)
                        .padding(.trailing, 14)
                        .padding(.top, max(0, (layout.lineHeight - layout.gutterFont.lineHeight) * 0.25))
                }

                livePreviewLineText(
                    tokens: entry.tokens,
                    renderPalette: renderPalette,
                    codeWidth: layout.codeWidth,
                    extraLineSpacing: extraLineSpacing
                )
            }
            .padding(.horizontal, layout.cardInnerPadX)
            .opacity(shouldDim ? 0.38 : 1.0)
        }
        .frame(width: layout.cardWidth, alignment: .topLeading)
        .frame(minHeight: entry.height, alignment: .topLeading)
    }

    @ViewBuilder
    private func livePreviewLineText(
        tokens: [CodeSnapToken],
        renderPalette: CodeSnapRenderPalette,
        codeWidth: CGFloat,
        extraLineSpacing: CGFloat
    ) -> some View {
        if config.wordWrap {
            highlightedLineText(tokens: tokens, palette: renderPalette)
                .font(.system(size: config.fontSize, design: .monospaced))
                .lineSpacing(extraLineSpacing)
                .frame(width: codeWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            highlightedLineText(tokens: tokens, palette: renderPalette)
                .font(.system(size: config.fontSize, design: .monospaced))
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: codeWidth, alignment: .leading)
                .clipped()
        }
    }

    private func diffLineBackgroundColor(for kind: CodeSnapDiffLineKind, isDark: Bool) -> Color {
        switch kind {
        case .added:
            return Color(hex: "#22C55E").opacity(isDark ? 0.18 : 0.14)
        case .removed:
            return Color(hex: "#EF4444").opacity(isDark ? 0.18 : 0.14)
        case .none:
            return Color.clear
        }
    }

    private func lineLeftBarColor(
        hasFocus: Bool,
        isHighlighted: Bool,
        diffKind: CodeSnapDiffLineKind,
        accentHex: String
    ) -> Color? {
        if hasFocus && isHighlighted {
            return Color(hex: accentHex)
        }
        switch diffKind {
        case .added: return Color(hex: "#22C55E")
        case .removed: return Color(hex: "#EF4444")
        case .none: return nil
        }
    }

    private func highlightedLineText(tokens: [CodeSnapToken], palette: CodeSnapRenderPalette) -> Text {
        if tokens.isEmpty {
            return Text(" ")
        }
        return tokens.reduce(Text("")) { acc, tok in
            let expanded = tok.text.replacingOccurrences(of: "\t", with: "    ")
            let hex = palette.colorHex(for: tok.kind)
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

    @ViewBuilder
    private func scopeChip(title: String, systemImage: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: isActive ? .bold : .medium))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(isActive ? Color.accentColor.opacity(0.20) : Color.secondary.opacity(0.12))
            .foregroundColor(isActive ? .accentColor : .primary)
            .cornerRadius(7)
        }
        .buttonStyle(.plain)
    }

    private var checkerboardPattern: some View {
        GeometryReader { geo in
            let step: CGFloat = 12
            Path { path in
                guard step > 0,
                      geo.size.width.isFinite,
                      geo.size.height.isFinite,
                      geo.size.width > 0,
                      geo.size.height > 0 else {
                    return
                }
                let rawCols = ceil(geo.size.width / step)
                let rawRows = ceil(geo.size.height / step)
                guard rawCols.isFinite, rawRows.isFinite else { return }
                let cols = Int(min(max(rawCols, 0), 256))
                let rows = Int(min(max(rawRows, 0), 256))
                for r in 0..<rows {
                    for c in 0..<cols where (r + c).isMultiple(of: 2) {
                        path.addRect(CGRect(x: CGFloat(c) * step, y: CGFloat(r) * step, width: step, height: step))
                    }
                }
            }
            .fill(Color.gray.opacity(0.35))
        }
    }

    // MARK: - Off-Main-Thread `@3x PNG` Export Actions

    private func renderExportPNGAsync(
        excerpt: CodeSnapExcerpt,
        palette: IDEColorPalette,
        tokenizedLines: [[CodeSnapToken]]
    ) async -> ExportPNGResult {
        let renderPalette = CodeSnapRenderPalette(from: palette)
        let snapshotConfig = config
        let badge = language.shortBadgeName
        return await Task.detached(priority: .userInitiated) { () -> ExportPNGResult in
            let image = CodeSnapImageRenderer.renderPNGImage(
                excerpt: excerpt,
                tokenizedLines: tokenizedLines,
                languageBadge: badge,
                palette: renderPalette,
                config: snapshotConfig
            )
            let png = image.pngData()
            let pw = Int(round(image.size.width * image.scale))
            let ph = Int(round(image.size.height * image.scale))
            return ExportPNGResult(pngData: png, pixelWidth: pw, pixelHeight: ph)
        }.value
    }

    private func copySnapshotToClipboard(excerpt: CodeSnapExcerpt, palette: IDEColorPalette) {
        guard !isExporting else { return }
        isExporting = true
        activeExportAction = .copy
        let tokens = cachedTokenizedLines

        Task { @MainActor in
            let result = await renderExportPNGAsync(excerpt: excerpt, palette: palette, tokenizedLines: tokens)
            isExporting = false
            activeExportAction = nil
            if let png = result.pngData {
                UIPasteboard.general.setData(png, forPasteboardType: "public.png")
                exportIsError = false
                exportNotice = preferences.tr(
                    "Đã sao chép ảnh SnapCode PNG @3x (\(result.pixelWidth)×\(result.pixelHeight)px)!",
                    "Copied @3x Retina PNG (\(result.pixelWidth)×\(result.pixelHeight)px) to clipboard!"
                )
            } else {
                exportIsError = true
                exportNotice = preferences.tr("Không thể mã hóa ảnh PNG.", "Failed to encode PNG image.")
            }
        }
    }

    private func saveSnapshotToPhotos(excerpt: CodeSnapExcerpt, palette: IDEColorPalette) {
        guard !isExporting else { return }
        isExporting = true
        activeExportAction = .savePhotos
        let tokens = cachedTokenizedLines

        Task { @MainActor in
            let result = await renderExportPNGAsync(excerpt: excerpt, palette: palette, tokenizedLines: tokens)
            guard let pngData = result.pngData else {
                isExporting = false
                activeExportAction = nil
                exportIsError = true
                exportNotice = preferences.tr("Không thể mã hóa ảnh PNG.", "Failed to encode PNG image.")
                return
            }

            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                guard status == .authorized || status == .limited else {
                    Task { @MainActor in
                        isExporting = false
                        activeExportAction = nil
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
                        activeExportAction = nil
                        if success {
                            exportIsError = false
                            exportNotice = preferences.tr(
                                "Đã lưu ảnh SnapCode (\(result.pixelWidth)×\(result.pixelHeight)px) vào Thư viện Ảnh!",
                                "Saved SnapCode PNG (\(result.pixelWidth)×\(result.pixelHeight)px) to Photos!"
                            )
                        } else {
                            exportIsError = true
                            exportNotice = preferences.tr("Lỗi lưu Ảnh: ", "Save failed: ") + (error?.localizedDescription ?? "Unknown error")
                        }
                    }
                }
            }
        }
    }

    private func shareSnapshotPNG(excerpt: CodeSnapExcerpt, palette: IDEColorPalette) {
        guard !isExporting else { return }
        isExporting = true
        activeExportAction = .share
        let tokens = cachedTokenizedLines
        let currentFileName = fileName

        Task { @MainActor in
            let result = await renderExportPNGAsync(excerpt: excerpt, palette: palette, tokenizedLines: tokens)
            isExporting = false
            activeExportAction = nil

            guard let pngData = result.pngData else {
                exportIsError = true
                exportNotice = preferences.tr("Không thể tạo file PNG.", "Could not encode PNG.")
                return
            }

            let stem = (currentFileName as NSString).deletingPathExtension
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
}
