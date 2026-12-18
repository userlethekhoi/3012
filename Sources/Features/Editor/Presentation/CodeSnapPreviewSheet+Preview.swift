import Photos
import SwiftUI
import UIKit

extension CodeSnapPreviewSheet {
    // MARK: - 100% WYSIWYG Live SwiftUI Preview Canvas
    @ViewBuilder
    func livePreviewCanvas(layout: CodeSnapResolvedLayout, palette: IDEColorPalette) -> some View {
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
    func themeChip(id: String, title: String, palette: IDEColorPalette) -> some View {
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
    func scopeChip(title: String, systemImage: String, isActive: Bool, action: @escaping () -> Void) -> some View {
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

    var checkerboardPattern: some View {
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
}
