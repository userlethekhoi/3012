import Darwin
import Foundation
import SwiftUI
import UIKit

extension EditorProToolsSheet {
    // MARK: - Tab 2: Fold, Inline Colors, Image Refs & Vim (#8, #9, #15)

    @ViewBuilder
    func foldColorsAndVimTab(palette: IDEColorPalette) -> some View {
        let activeTab = workspace.activeTab
        let isActiveSensitive = activeTab.map { isSensitiveTab($0) } ?? false

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let tab = activeTab, !isActiveSensitive {
                    // #8 Sticky Scroll & Fold Navigator
                    foldAndStickySection(
                        currentLine: cachedCurrentLine,
                        stickyChain: cachedStickyChain,
                        regions: cachedFoldRegions,
                        palette: palette
                    )

                    // #9 Rainbow Brackets, Inline Color Swatches & Local Image Refs
                    visualDecorationsSection(
                        tab: tab,
                        brackets: cachedBrackets,
                        inlineColors: cachedInlineColors,
                        imageRefs: cachedImageRefs
                    )

                    // #15 Interactive Vim Modal Pad
                    vimInteractivePadSection(tab: tab, palette: palette)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 28))
                            .foregroundColor(.secondary)
                        Text(isActiveSensitive
                             ? preferences.tr("File đang mở được bảo vệ bởi Secret Guard.", "Active file is protected by Secret Guard.")
                             : preferences.tr("Hãy mở 1 file code để dùng Code Folding, Color Picker và Vim Pad.", "Open a code file to use Code Folding, Inline Colors & Vim Pad."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(20)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }

                // Persisted Pro Editor Toggles (#8, #15)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .foregroundColor(.accentColor)
                        Text(preferences.tr("Tùy chọn Editor Pro & Cử chỉ", "Editor Pro & Touch Gesture Settings"))
                            .font(.system(size: 13, weight: .bold))
                    }

                    Toggle(preferences.tr("Ghim thanh Sticky Scroll Header", "Sticky Scroll Header"), isOn: $enableStickyScroll)
                        .font(.system(size: 12.5))
                    Toggle(preferences.tr("Thanh Vim Quick Bar trên bàn phím", "Vim Quick Bar Accessory"), isOn: $enableVimQuickBar)
                        .font(.system(size: 12.5))
                    Toggle(preferences.tr("Vuốt 3 ngón chuyển Tab nhanh", "3-Finger Tab Swipe Gesture"), isOn: $enableThreeFingerTabSwipe)
                        .font(.system(size: 12.5))
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func foldAndStickySection(
        currentLine: Int,
        stickyChain: [CodeFoldRegion],
        regions: [CodeFoldRegion],
        palette: IDEColorPalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "chevron.right")
                    .foregroundColor(.accentColor)
                Text(preferences.tr("Sticky Scroll & Thu gọn khối", "Sticky Scroll & Code Folding"))
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Text(L10n.tr("Dòng \(currentLine) • \(regions.count) khối", "L{0} • {1} blocks", values: ["\(currentLine)", "\(regions.count)"]))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            // Live Sticky Breadcrumb Bar
            if !stickyChain.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(stickyChain.enumerated()), id: \.element.id) { idx, scope in
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(.secondary)
                            }
                            Button {
                                jumpAndDismiss(line: scope.startLine)
                            } label: {
                                Text("L\(scope.startLine): \(String(scope.headerPreview.prefix(36)))")
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(Color.accentColor.opacity(0.14))
                                    .foregroundColor(.accentColor)
                                    .cornerRadius(6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                Text(preferences.tr("Con trỏ hiện ở cấp ngoài cùng (top-level).", "Cursor is currently at top-level scope."))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            if !regions.isEmpty {
                HStack(spacing: 8) {
                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                        foldedStartLines = Set(regions.map(\.startLine))
                    } label: {
                        Text(preferences.tr("Thu gọn hết", "Fold All"))
                    }

                    IDEPillButton(prominence: .secondary, tint: .secondary) {
                        foldedStartLines.removeAll()
                    } label: {
                        Text(preferences.tr("Mở hết", "Expand All"))
                    }

                    Spacer()
                }

                VStack(spacing: 5) {
                    ForEach(regions.prefix(35)) { region in
                        let isFolded = foldedStartLines.contains(region.startLine)
                        HStack(spacing: 6) {
                            Button {
                                if isFolded {
                                    foldedStartLines.remove(region.startLine)
                                } else {
                                    foldedStartLines.insert(region.startLine)
                                }
                            } label: {
                                Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundColor(isFolded ? .orange : .secondary)
                                    .frame(width: 20, height: 20)
                            }
                            .buttonStyle(.plain)

                            Button {
                                jumpAndDismiss(line: region.startLine)
                            } label: {
                                HStack(spacing: 6) {
                                    Text("L\(region.startLine)–\(region.endLine)")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundColor(.accentColor)
                                    Text(region.headerPreview)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.leading, CGFloat(min(region.depth, 4)) * 12)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(6)
                    }
                }

                if !foldedStartLines.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(preferences.tr("Xem trước mã sau khi thu gọn:", "Collapsed Preview:"))
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.secondary)
                        ScrollView {
                            Text(cachedCollapsedPreview)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(Color(hex: palette.foreground))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 170)
                        .background(Color(hex: palette.editorBackground))
                        .cornerRadius(8)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    @ViewBuilder
    private func visualDecorationsSection(
        tab: OpenTab,
        brackets: [BracketPairSpan],
        inlineColors: [InlineColorLiteral],
        imageRefs: [InlineImageReference]
    ) -> some View {
        let maxDepth = brackets.map(\.depth).max().map { $0 + 1 } ?? 0
        let rainbowHexes = preferences.activePalette.isDark
            ? ["#FFD700", "#DA70D6", "#179FFF", "#50FA7B", "#FF9E64", "#F7768E"]
            : ["#B45309", "#9333EA", "#0284C7", "#15803D", "#C2410C", "#BE123C"]

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "paintpalette")
                    .foregroundColor(.purple)
                Text(preferences.tr("Ngoặc cầu vồng, Mã màu & Ảnh nội tuyến", "Rainbow Brackets, Inline Colors & Images"))
                    .font(.system(size: 13, weight: .bold))
            }

            // Rainbow Brackets Summary
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(preferences.tr("Cặp ngoặc khớp: \(brackets.count)", "Matched Brackets: {0}", values: ["\(brackets.count)"]))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    Spacer()
                    Text(preferences.tr("Độ sâu tối đa: \(maxDepth)", "Max Depth: {0}", values: ["\(maxDepth)"]))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                }

                HStack(spacing: 6) {
                    ForEach(0..<min(max(maxDepth, 3), rainbowHexes.count), id: \.self) { depthIdx in
                        let depthCount = brackets.filter { $0.depth % rainbowHexes.count == depthIdx }.count
                        Text("D\(depthIdx): \(depthCount)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color(hex: rainbowHexes[depthIdx]).opacity(0.22))
                            .foregroundColor(Color(hex: rainbowHexes[depthIdx]))
                            .cornerRadius(5)
                    }
                }
            }
            .padding(8)
            .background(Color(uiColor: .tertiarySystemGroupedBackground))
            .cornerRadius(8)

            // Inline Colors with Live ColorPicker
            VStack(alignment: .leading, spacing: 6) {
                Text(preferences.tr("Bảng màu trong file (\(inlineColors.count))", "Inline Color Swatches ({0})", values: ["\(inlineColors.count)"]))
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(.secondary)

                if inlineColors.isEmpty {
                    Text(preferences.tr("Không phát hiện mã #hex hoặc rgb(...) trong file đang mở.", "No #hex or rgb(...) literals detected in active file."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(inlineColors.prefix(20)) { colorItem in
                        let colorBinding = Binding<Color>(
                            get: { Color(hex: colorItem.hexString) },
                            set: { picked in
                                let newHex = picked.toHexString().uppercased()
                                guard newHex != colorItem.hexString.uppercased() else { return }
                                replaceInlineColor(colorItem, withHex: newHex, in: tab)
                            }
                        )

                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(Color(hex: colorItem.hexString))
                                .frame(width: 22, height: 22)
                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.2), lineWidth: 0.75))

                            Button {
                                jumpAndDismiss(line: colorItem.lineNumber)
                            } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(colorItem.rawText)
                                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                        .foregroundColor(.primary)
                                    Text("L\(colorItem.lineNumber) → \(colorItem.hexString)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            ColorPicker("", selection: colorBinding, supportsOpacity: false)
                                .labelsHidden()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                    }
                }
            }

            // Inline Image References
            VStack(alignment: .leading, spacing: 6) {
                Text(preferences.tr("Ảnh cục bộ tham chiếu (\(imageRefs.count))", "Local Image References ({0})", values: ["\(imageRefs.count)"]))
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(.secondary)

                if imageRefs.isEmpty {
                    Text(preferences.tr("Không có đường dẫn ảnh cục bộ (.png/.jpg/.svg/.webp) trong file.", "No local image paths (.png/.jpg/.svg/.webp) found in file."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(imageRefs.prefix(15)) { ref in
                        let resolved = resolvedInlineImageCache[ref.relativePath]
                        HStack(spacing: 8) {
                            if let resolved, let thumb = thumbnailCache[resolved.relativePath] {
                                Image(uiImage: thumb)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 28, height: 28)
                                    .cornerRadius(5)
                            } else {
                                Image(systemName: "photo")
                                    .font(.system(size: 15))
                                    .foregroundColor(.secondary)
                                    .frame(width: 28, height: 28)
                            }

                            VStack(alignment: .leading, spacing: 1) {
                                Text(ref.relativePath)
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .lineLimit(1)
                                Text("L\(ref.lineNumber)" + (resolved != nil ? " • Found" : " • Not on disk"))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(resolved != nil ? .green : .secondary)
                            }

                            Spacer()

                            if let resolved {
                                IDEPillButton(prominence: .secondary, tint: .accentColor) {
                                    activeViewerSheet = .hexAsset(initialPath: resolved.relativePath)
                                } label: {
                                    Text(preferences.tr("Xem", "Inspect"))
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    @ViewBuilder
    private func vimInteractivePadSection(tab: OpenTab, palette: IDEColorPalette) -> some View {
        let lines = cachedContentLines
        let safeLineIdx = max(0, min(vimLine, max(0, lines.count - 1)))
        let currentLinePreview = lines.indices.contains(safeLineIdx) ? lines[safeLineIdx] : ""

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "terminal")
                    .foregroundColor(.green)
                Text(preferences.tr("Vim Command & Motion Pad", "Vim Command & Motion Pad"))
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Text(vimMode.rawValue.uppercased())
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(vimModeColor(vimMode).opacity(0.2))
                    .foregroundColor(vimModeColor(vimMode))
                    .cornerRadius(5)
            }

            HStack {
                Text(L10n.tr("Dòng \(safeLineIdx + 1), cột \(vimColumn + 1)", "Ln {0}, Col {1}", values: ["\(safeLineIdx + 1)", "\(vimColumn + 1)"]))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.accentColor)
                if !vimPendingOperator.isEmpty {
                    Text("[\(vimPendingOperator)…]")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.orange)
                }
                Spacer()
                Text(vimStatusMessage)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Text("L\(safeLineIdx + 1): \(currentLinePreview)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Color(hex: palette.foreground))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color(hex: palette.editorBackground))
                .cornerRadius(7)

            // Mode & Escape Row
            HStack(spacing: 6) {
                vimKeyButton("Esc", tint: .orange) { sendVimKey("Escape", tab: tab) }
                vimKeyButton("i", tint: .green) { sendVimKey("i", tab: tab) }
                vimKeyButton("a", tint: .green) { sendVimKey("a", tab: tab) }
                vimKeyButton("o", tint: .green) { sendVimKey("o", tab: tab) }
                vimKeyButton("v", tint: .purple) { sendVimKey("v", tab: tab) }
                vimKeyButton(":w", tint: .blue) { sendVimKey(":w", tab: tab) }
            }

            // Motions Row
            HStack(spacing: 6) {
                vimKeyButton("h") { sendVimKey("h", tab: tab) }
                vimKeyButton("j") { sendVimKey("j", tab: tab) }
                vimKeyButton("k") { sendVimKey("k", tab: tab) }
                vimKeyButton("l") { sendVimKey("l", tab: tab) }
                vimKeyButton("0") { sendVimKey("0", tab: tab) }
                vimKeyButton("$") { sendVimKey("$", tab: tab) }
                vimKeyButton("w") { sendVimKey("w", tab: tab) }
                vimKeyButton("b") { sendVimKey("b", tab: tab) }
            }

            // Jumps & Edits Row
            HStack(spacing: 6) {
                vimKeyButton("gg", tint: .accentColor) { sendVimKey("gg", tab: tab) }
                vimKeyButton("G", tint: .accentColor) { sendVimKey("G", tab: tab) }
                vimKeyButton("x", tint: .red) { sendVimKey("x", tab: tab) }
                vimKeyButton("dd", tint: .red) { sendVimKey("dd", tab: tab) }
                vimKeyButton("yy", tint: .teal) { sendVimKey("yy", tab: tab) }
                vimKeyButton("p", tint: .teal) { sendVimKey("p", tab: tab) }
            }

            HStack(spacing: 8) {
                TextField(
                    vimMode == .insert
                        ? preferences.tr("Nhập văn bản chèn (Insert mode)...", "Type text to insert (Insert mode)...")
                        : preferences.tr("Gõ lệnh Vim (vd: :w, gg, dd, yy, p)...", "Type Vim command (e.g. :w, gg, dd, yy, p)..."),
                    text: $vimCommandInput
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit {
                    submitVimCommandInput(tab: tab)
                }

                IDEPillButton(prominence: .prominent, tint: .green) {
                    submitVimCommandInput(tab: tab)
                } label: {
                    Text(preferences.tr("Chạy", "Send"))
                }
                .disabled(vimCommandInput.isEmpty)
            }

            if !vimYankBuffer.isEmpty {
                Text(L10n.tr("Sao chép: \(String(vimYankBuffer.prefix(64)))", "Yank: {0}", values: ["\(String(vimYankBuffer.prefix(64)))"]))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    private func vimKeyButton(_ title: String, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .foregroundColor(tint == .primary ? .primary : tint)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .cornerRadius(6)
        }
        .buttonStyle(.plain)
    }
}
