import Photos
import SwiftUI
import UIKit

enum CodeSnapImageRenderer {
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
