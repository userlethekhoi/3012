import Photos
import SwiftUI
import UIKit

/// Preset width options for resizing the SnapCode window card.
enum CodeSnapWidthPreset: String, Identifiable, CaseIterable, Equatable, Sendable {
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
struct CodeSnapConfig: Equatable, Sendable {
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
struct CodeSnapRenderPalette: Equatable, Sendable {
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
struct CodeSnapResolvedLine {
    let number: Int
    let tokens: [CodeSnapToken]
    let attributed: NSAttributedString
    let height: CGFloat
    let isHighlighted: Bool
    let diffKind: CodeSnapDiffLineKind
}

/// Deterministic layout shared 1:1 between Live Preview and CoreGraphics PNG rendering.
struct CodeSnapResolvedLayout {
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

enum CodeSnapLayoutEngine {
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
