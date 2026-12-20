import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ProductivityAndTourSheet {
    // MARK: - Tab 0: AirPlay Code Walkthrough (#36)

    var walkthroughTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Deck header & controls
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "airplayvideo")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Trình chiếu Code (AirPlay Slides)", "AirPlay Code Walkthrough Slides"))
                                .font(.system(size: 13.5, weight: .bold))
                            Text(CodeWalkthroughCore.deckRelativePath)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text("\(deck.slides.count) / \(CodeWalkthroughCore.maxSlides)")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.14))
                            .foregroundColor(.accentColor)
                            .cornerRadius(6)
                    }

                    TextField(
                        L10n.tr("Tiêu đề bộ Slide", "Deck Title"),
                        text: $deck.title
                    )
                    .font(.system(size: 13, weight: .semibold))
                    .textFieldStyle(.roundedBorder)

                    TextField(
                        L10n.tr("Mô tả ngắn (tuỳ chọn)", "Subtitle (optional)"),
                        text: $deck.subtitle
                    )
                    .font(.system(size: 12))
                    .textFieldStyle(.roundedBorder)

                    IDEActionButton(prominence: .prominent, tint: .accentColor) {
                        presentWalkthrough(startingAt: 0)
                    } label: {
                        Image(systemName: "airplayvideo")
                        Text(L10n.tr("Trình chiếu Toàn Màn Hình (AirPlay)", "Present Full-Screen (AirPlay)"))
                    }
                    .disabled(deck.slides.isEmpty || isLoadingDeck)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            IDEPillButton(prominence: .secondary, tint: .purple) {
                                autoGenerateWalkthroughDeck()
                            } label: {
                                if isLoadingDeck {
                                    ProgressView()
                                        .scaleEffect(0.75)
                                } else {
                                    Image(systemName: "rectangle.stack.badge.plus")
                                }
                                Text(L10n.tr("Tự tạo Deck", "Auto-Generate"))
                            }
                            .disabled(isLoadingDeck || isSavingDeck)

                            IDEPillButton(prominence: .secondary, tint: .blue) {
                                loadWalkthroughDeckFromWorkspace(silentIfMissing: false)
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                Text(L10n.tr("Tải JSON", "Load JSON"))
                            }
                            .disabled(isLoadingDeck || isSavingDeck)

                            IDEPillButton(prominence: .secondary, tint: .green) {
                                saveWalkthroughDeckAtomically()
                            } label: {
                                if isSavingDeck {
                                    ProgressView()
                                        .scaleEffect(0.75)
                                } else {
                                    Image(systemName: "square.and.arrow.down")
                                }
                                Text(L10n.tr("Lưu Deck", "Save Deck"))
                            }
                            .disabled(isSavingDeck || isLoadingDeck || workspace.isApplyingAgentCheckpoint)

                            IDEPillButton(prominence: .secondary, tint: .orange) {
                                beginAddingSlide()
                            } label: {
                                Image(systemName: "plus")
                                Text(L10n.tr("Thêm Slide", "Add Slide"))
                            }
                            .disabled(deck.slides.count >= CodeWalkthroughCore.maxSlides)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                if isEditingSlide {
                    slideEditorCard
                }

                // Slide list
                if deck.slides.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.system(size: 30))
                            .foregroundColor(.secondary)
                        Text(L10n.tr(
                            "Chưa có slide nào. Bấm \"Tự tạo Deck\" để quét mã nguồn dự án hoặc \"Thêm Slide\" thủ công.",
                            "No slides yet. Tap \"Auto-Generate\" to build slides from safe workspace files or add one manually."
                        ))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(22)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                } else {
                    ForEach(Array(deck.slides.enumerated()), id: \.element.id) { index, slide in
                        walkthroughSlideCard(slide: slide, index: index)
                    }
                }
            }
            .padding(12)
        }
    }

    private var slideEditorCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(editingSlideID == nil
                     ? L10n.tr("Thêm Slide mới", "Add New Slide")
                     : L10n.tr("Chỉnh sửa Slide", "Edit Slide"))
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Button(L10n.tr("Hủy", "Cancel")) {
                    isEditingSlide = false
                    editingSlideID = nil
                }
                .font(.system(size: 12, weight: .semibold))
            }

            TextField(L10n.tr("Tiêu đề slide", "Slide Title"), text: $draftSlideTitle)
                .font(.system(size: 12.5))
                .textFieldStyle(.roundedBorder)

            TextField(L10n.tr("Đường dẫn tương đối (vd: Sources/App.swift)", "Relative path (e.g. Sources/App.swift)"), text: $draftSlidePath)
                .font(.system(size: 12, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("Từ dòng", "Start Line"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.secondary)
                    TextField("1", text: $draftSlideStartLine)
                        .keyboardType(.numberPad)
                        .font(.system(size: 12, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("Đến dòng", "End Line"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.secondary)
                    TextField("35", text: $draftSlideEndLine)
                        .keyboardType(.numberPad)
                        .font(.system(size: 12, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr("Ghi chú thuyết trình (Speaker Notes)", "Speaker Notes"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.secondary)
                TextEditor(text: $draftSlideNotes)
                    .font(.system(size: 12))
                    .frame(height: 68)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr("Đoạn code ghi đè (tuỳ chọn — dùng nếu không chọn tệp)", "Code Snippet Override (optional — used if path is empty)"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.secondary)
                TextEditor(text: $draftSlideSnippet)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .frame(height: 76)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
            }

            IDEActionButton(prominence: .prominent, tint: .accentColor, compact: true) {
                commitDraftSlide()
            } label: {
                Image(systemName: "checkmark.circle.fill")
                Text(L10n.tr("Lưu Slide vào Deck", "Apply Slide Changes"))
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.accentColor.opacity(0.35), lineWidth: 1)
        )
        .cornerRadius(12)
    }

    @ViewBuilder
    private func walkthroughSlideCard(slide: CodeWalkthroughSlide, index: Int) -> some View {
        let cachedLines = slideCodeCache[slide.id] ?? []
        let canJump = CodeWalkthroughCore.isAllowedSlideRelativePath(slide.relativePath)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text("\(index + 1)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .frame(width: 24, height: 24)
                    .background(Color.accentColor)
                    .cornerRadius(6)

                VStack(alignment: .leading, spacing: 2) {
                    Text(slide.title)
                        .font(.system(size: 13, weight: .bold))
                        .lineLimit(1)
                    if !slide.relativePath.isEmpty {
                        Text("\(slide.relativePath) • L\(slide.startLine)–\(slide.endLine)")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(L10n.tr("Đoạn mã nhúng trực tiếp", "Embedded code snippet"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                HStack(spacing: 4) {
                    Button {
                        moveSlide(at: index, direction: -1)
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 11, weight: .bold))
                            .padding(6)
                            .background(Color.secondary.opacity(0.14))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                    .disabled(index == 0)

                    Button {
                        moveSlide(at: index, direction: 1)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .bold))
                            .padding(6)
                            .background(Color.secondary.opacity(0.14))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                    .disabled(index + 1 >= deck.slides.count)

                    Button {
                        beginEditingSlide(slide)
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 11, weight: .bold))
                            .padding(6)
                            .background(Color.blue.opacity(0.14))
                            .foregroundColor(.blue)
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)

                    Button {
                        deleteSlide(id: slide.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .bold))
                            .padding(6)
                            .background(Color.red.opacity(0.14))
                            .foregroundColor(.red)
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
            }

            if !slide.speakerNotes.isEmpty {
                Text(slide.speakerNotes)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }

            HStack(spacing: 8) {
                Text(L10n.tr("\(cachedLines.count) dòng đã tải", "{0} lines ready", values: ["\(cachedLines.count)"]))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(cachedLines.isEmpty ? .orange : .green)

                Spacer()

                if canJump {
                    IDEPillButton(prominence: .secondary, tint: .secondary) {
                        _ = safeOpenWorkspaceFile(relativePath: slide.relativePath, line: slide.startLine)
                    } label: {
                        Image(systemName: "arrow.right.circle.fill")
                        Text(L10n.tr("Mở file", "Open"))
                    }
                }

                IDEPillButton(prominence: .secondary, tint: .accentColor) {
                    presentWalkthrough(startingAt: index)
                } label: {
                    Image(systemName: "play.fill")
                    Text(L10n.tr("Chiếu từ đây", "Present"))
                }
                .disabled(isLoadingDeck)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }
}
