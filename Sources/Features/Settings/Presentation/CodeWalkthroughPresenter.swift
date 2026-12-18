import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Full-Screen AirPlay Code Walkthrough Presenter (#36)

struct CodeWalkthroughPresenterView: View {
    @Environment(\.dismiss) private var dismiss

    let deck: CodeWalkthroughDeck
    let slideLines: [String: [(lineNumber: Int, text: String)]]
    let initialSlideIndex: Int

    @State private var currentIndex: Int
    @State private var codeFontSize: CGFloat = 17
    @State private var showSpeakerNotes: Bool = true
    @State private var capturedPreviousIdleTimer: Bool? = nil

    init(
        deck: CodeWalkthroughDeck,
        slideLines: [String: [(lineNumber: Int, text: String)]],
        initialSlideIndex: Int = 0
    ) {
        self.deck = deck
        self.slideLines = slideLines
        self.initialSlideIndex = initialSlideIndex
        let safeIndex = deck.slides.isEmpty ? 0 : max(0, min(initialSlideIndex, deck.slides.count - 1))
        self._currentIndex = State(initialValue: safeIndex)
    }

    private var activeSlide: CodeWalkthroughSlide? {
        guard currentIndex >= 0, currentIndex < deck.slides.count else { return nil }
        return deck.slides[currentIndex]
    }

    private var progressFraction: Double {
        guard !deck.slides.isEmpty else { return 0 }
        return Double(currentIndex + 1) / Double(deck.slides.count)
    }

    var body: some View {
        ZStack {
            Color(red: 0.04, green: 0.06, blue: 0.12)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                presenterTopBar

                // Slide Progress Bar
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color.white.opacity(0.12))
                        Rectangle()
                            .fill(Color(red: 0.22, green: 0.74, blue: 0.97))
                            .frame(width: max(0, geo.size.width * progressFraction))
                    }
                }
                .frame(height: 3)

                if let slide = activeSlide {
                    presenterSlideStage(slide)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "airplayvideo")
                            .font(.system(size: 40))
                            .foregroundColor(Color.white.opacity(0.5))
                        Text(L10n.tr("Không có slide nào để trình chiếu.", "No slides in this walkthrough deck."))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                presenterBottomControls
            }
        }
        .onAppear {
            if capturedPreviousIdleTimer == nil {
                capturedPreviousIdleTimer = UIApplication.shared.isIdleTimerDisabled
            }
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            if let original = capturedPreviousIdleTimer {
                UIApplication.shared.isIdleTimerDisabled = original
                capturedPreviousIdleTimer = nil
            }
        }
    }

    private var presenterTopBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "airplayvideo")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color(red: 0.22, green: 0.74, blue: 0.97))
                    Text(deck.title)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                if let slide = activeSlide {
                    HStack(spacing: 6) {
                        Text(slide.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color(red: 0.56, green: 0.84, blue: 1.0))
                            .lineLimit(1)
                        if !slide.relativePath.isEmpty {
                            Text("• \(slide.relativePath) (L\(slide.startLine)–\(slide.endLine))")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(Color.white.opacity(0.65))
                                .lineLimit(1)
                        }
                    }
                }
            }

            Spacer()

            HStack(spacing: 6) {
                Button {
                    codeFontSize = max(12, codeFontSize - 2)
                } label: {
                    Text("A-")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.12))
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)

                Button {
                    codeFontSize = min(30, codeFontSize + 2)
                } label: {
                    Text("A+")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.12))
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)

                Button {
                    showSpeakerNotes.toggle()
                } label: {
                    Image(systemName: "note.text")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(showSpeakerNotes ? Color(red: 0.22, green: 0.74, blue: 0.97) : .white)
                        .padding(7)
                        .background(Color.white.opacity(showSpeakerNotes ? 0.2 : 0.1))
                        .cornerRadius(7)
                }
                .buttonStyle(.plain)

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .padding(7)
                        .background(Color.red.opacity(0.72))
                        .cornerRadius(7)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(red: 0.06, green: 0.09, blue: 0.17))
    }

    @ViewBuilder
    private func presenterSlideStage(_ slide: CodeWalkthroughSlide) -> some View {
        let lines = slideLines[slide.id] ?? []

        VStack(spacing: 0) {
            if lines.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "doc.text.fill")
                        .font(.system(size: 32))
                        .foregroundColor(Color.white.opacity(0.4))
                    Text(L10n.tr(
                        "Không tìm thấy nội dung code cho slide này (tệp bị thiếu, là symlink hoặc vượt giới hạn).",
                        "No code lines available for this slide (missing file, symlink, or snippet empty)."
                    ))
                    .font(.system(size: 13))
                    .foregroundColor(Color.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.vertical, .horizontal], showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(lines, id: \.lineNumber) { row in
                            HStack(alignment: .top, spacing: 14) {
                                Text("\(row.lineNumber)")
                                    .font(.system(size: max(11, codeFontSize - 2), weight: .medium, design: .monospaced))
                                    .foregroundColor(Color(red: 0.45, green: 0.54, blue: 0.68))
                                    .frame(minWidth: 38, alignment: .trailing)

                                Text(row.text.isEmpty ? " " : row.text)
                                    .font(.system(size: codeFontSize, weight: .regular, design: .monospaced))
                                    .foregroundColor(Color(red: 0.91, green: 0.95, blue: 0.99))
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                    .padding(.vertical, 16)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if showSpeakerNotes && !slide.speakerNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "note.text")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(Color(red: 0.22, green: 0.74, blue: 0.97))
                        Text(L10n.tr("Ghi chú thuyết trình", "Speaker Notes"))
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(Color(red: 0.22, green: 0.74, blue: 0.97))
                        Spacer()
                    }
                    ScrollView {
                        Text(slide.speakerNotes)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundColor(Color.white.opacity(0.9))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 96)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(red: 0.08, green: 0.13, blue: 0.24))
                .overlay(
                    Rectangle()
                        .frame(height: 1)
                        .foregroundColor(Color.white.opacity(0.12)),
                    alignment: .top
                )
            }
        }
    }

    private var presenterBottomControls: some View {
        HStack(spacing: 12) {
            Button {
                if currentIndex > 0 {
                    currentIndex -= 1
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                    Text(L10n.tr("Trước", "Prev"))
                }
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.white.opacity(currentIndex > 0 ? 0.16 : 0.06))
                .cornerRadius(9)
            }
            .buttonStyle(.plain)
            .disabled(currentIndex <= 0)
            .keyboardShortcut(.leftArrow, modifiers: [])

            Spacer()

            Menu {
                ForEach(Array(deck.slides.enumerated()), id: \.element.id) { idx, slide in
                    Button {
                        currentIndex = idx
                    } label: {
                        Text("\(idx + 1). \(slide.title)")
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "list.number")
                    Text("\(deck.slides.isEmpty ? 0 : currentIndex + 1) / \(deck.slides.count)")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.12))
                .cornerRadius(9)
            }

            Spacer()

            Button {
                if currentIndex + 1 < deck.slides.count {
                    currentIndex += 1
                }
            } label: {
                HStack(spacing: 6) {
                    Text(L10n.tr("Tiếp", "Next"))
                    Image(systemName: "chevron.right")
                }
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(red: 0.12, green: 0.56, blue: 0.92).opacity(currentIndex + 1 < deck.slides.count ? 1.0 : 0.35))
                .cornerRadius(9)
            }
            .buttonStyle(.plain)
            .disabled(currentIndex + 1 >= deck.slides.count)
            .keyboardShortcut(.rightArrow, modifiers: [])
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(red: 0.06, green: 0.09, blue: 0.17))
    }
}
