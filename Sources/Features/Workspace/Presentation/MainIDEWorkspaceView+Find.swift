import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    // MARK: - VS Code Inline Find & Replace Bar (Undo-Safe)
    @ViewBuilder
    func inlineFindReplaceBar(activeTab: OpenTab, palette: IDEColorPalette) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 5) {
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        showReplaceRow.toggle()
                    }
                } label: {
                    Image(systemName: showReplaceRow ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .frame(width: 22, height: 26)
                        .background(Color(hex: palette.currentLineBackground))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)

                HStack(spacing: 4) {
                    TextField(preferences.tr("Tìm trong file...", "Find in file..."), text: $findQuery)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Color(hex: palette.foreground))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { stepFindMatch(forward: true) }
                        .onChange(of: findQuery) { _ in
                            recomputeFindMatches(jumpToFirst: true)
                        }

                    if !findQuery.isEmpty {
                        Button {
                            findQuery = ""
                            findMatchRanges = []
                            currentFindMatchIndex = 0
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundColor(Color(hex: palette.gutterForeground))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color(hex: palette.editorBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10), lineWidth: 0.8)
                )
                .cornerRadius(5)

                Text(findMatchRanges.isEmpty ? (findQuery.isEmpty ? "0/0" : "0/0") : "\(currentFindMatchIndex + 1)/\(findMatchRanges.count)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(findMatchRanges.isEmpty && !findQuery.isEmpty ? .red : Color(hex: palette.gutterForeground))
                    .fixedSize(horizontal: true, vertical: false)

                Button {
                    findCaseSensitive.toggle()
                    recomputeFindMatches(jumpToFirst: true)
                } label: {
                    Text("Aa")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .frame(width: 25, height: 26)
                        .background(findCaseSensitive ? Color(hex: palette.accent).opacity(0.28) : Color(hex: palette.currentLineBackground))
                        .foregroundColor(findCaseSensitive ? Color(hex: palette.accent) : Color(hex: palette.foreground))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)

                Button { stepFindMatch(forward: false) } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 10.5, weight: .bold))
                        .frame(width: 24, height: 26)
                        .background(Color(hex: palette.currentLineBackground))
                        .foregroundColor(Color(hex: palette.foreground))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .disabled(findMatchRanges.isEmpty)

                Button { stepFindMatch(forward: true) } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 10.5, weight: .bold))
                        .frame(width: 24, height: 26)
                        .background(Color(hex: palette.currentLineBackground))
                        .foregroundColor(Color(hex: palette.foreground))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .disabled(findMatchRanges.isEmpty)

                Button {
                    showInlineFindBar = false
                    findMatchRanges = []
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .frame(width: 24, height: 26)
                        .background(Color(hex: palette.currentLineBackground))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
            }

            if showReplaceRow {
                HStack(spacing: 5) {
                    Spacer().frame(width: 22)

                    TextField(preferences.tr("Thay bằng...", "Replace with..."), text: $replaceQuery)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Color(hex: palette.foreground))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color(hex: palette.editorBackground))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10), lineWidth: 0.8)
                        )
                        .cornerRadius(5)

                    Button {
                        replaceCurrentFindMatch()
                    } label: {
                        Text(preferences.tr("Thay", "Replace"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(Color(hex: palette.foreground))
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                    .disabled(findMatchRanges.isEmpty)

                    Button {
                        replaceAllFindMatches()
                    } label: {
                        Text(preferences.tr("Tất cả", "All"))
                            .font(.system(size: 10.5, weight: .bold))
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(Color(hex: palette.accent).opacity(0.22))
                            .foregroundColor(Color(hex: palette.accent))
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                    .disabled(findMatchRanges.isEmpty)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(hex: palette.sidebarBackground))
        .overlay(alignment: .bottom) {
            Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))
        }
    }

    func diagnosticPillBackground(palette: IDEColorPalette) -> Color {
        if !preferences.enableLiveDiagnostics { return Color(hex: palette.currentLineBackground) }
        if intelligence.errorCount > 0 { return Color.red.opacity(0.18) }
        if intelligence.warningCount > 0 { return Color.orange.opacity(0.18) }
        return Color.green.opacity(0.14)
    }

    func diagnosticPillForeground(palette: IDEColorPalette) -> Color {
        if !preferences.enableLiveDiagnostics { return Color(hex: palette.gutterForeground) }
        if intelligence.errorCount > 0 { return .red }
        if intelligence.warningCount > 0 { return .orange }
        return .green
    }
}
