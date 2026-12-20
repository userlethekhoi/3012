import Darwin
import Foundation
import SwiftUI
import UIKit

extension GitProStudioSheet {
    // MARK: - Tab 1: Inline Git Blame & Timeline Version Compare (#17)

    @ViewBuilder
    func blameAndTimelineTab(palette: IDEColorPalette) -> some View {
        VStack(spacing: 0) {
            Picker(L10n.tr("Chế độ truy tác giả", "Blame Submode"), selection: $blameSubMode) {
                Text(L10n.tr("Truy tác giả Git", "Git Blame")).tag(0)
                Text(preferences.tr("So sánh Timeline", "Timeline Compare")).tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .onChange(of: blameSubMode) { mode in
                if mode == 1 {
                    recomputeTimelineDiffCache()
                }
            }

            Divider()

            if blameSubMode == 0 {
                gitBlameSubView(palette: palette)
            } else {
                timelineCompareSubView(palette: palette)
            }
        }
    }

    @ViewBuilder
    private func gitBlameSubView(palette: IDEColorPalette) -> some View {
        let validatedActive = activeValidatedWorkspaceFile

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .foregroundColor(.blue)
                Text(activeStrictRelativePath ?? preferences.tr("Chưa có tệp hợp lệ trong workspace", "No workspace file open"))
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button {
                    guard let validated = activeValidatedWorkspaceFile else {
                        errorNotice = preferences.tr(
                            "Không thể chạy git blame: tệp nằm ngoài workspace, là symlink hoặc bị SecretGuard chặn.",
                            "Cannot run git blame: file is outside workspace, is a symbolic link, or is blocked by SecretGuard."
                        )
                        return
                    }
                    Task {
                        await collabService.loadBlame(
                            relativePath: validated.relativePath,
                            workspace: workspace,
                            sshService: sshService
                        )
                    }
                } label: {
                    if collabService.isLoadingBlame {
                        ProgressView()
                    } else {
                        Label(preferences.tr("Tải Blame", "Load Blame"), systemImage: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(validatedActive == nil || collabService.isLoadingBlame)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            if let selected = selectedBlameLine {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("\(selected.shortSHA) • \(selected.author)")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(.blue)
                        Spacer()
                        if let ts = selected.timestamp {
                            Text(formatShortDate(ts))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Button {
                            UIPasteboard.general.string = selected.shortSHA
                            actionNotice = preferences.tr("Đã copy \(selected.shortSHA).", "Copied {0}.", values: ["\(selected.shortSHA)"])
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                    }
                    if !selected.summary.isEmpty {
                        Text(selected.summary)
                            .font(.caption)
                            .foregroundColor(.primary)
                            .lineLimit(2)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.blue.opacity(0.08))
            }

            Divider()

            if collabService.blameLines.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "person.fill")
                        .font(.system(size: 30))
                        .foregroundColor(.secondary)
                    Text(isSSHMounted
                         ? preferences.tr("Bấm 'Tải Blame' để xem tác giả & commit từng dòng.", "Tap 'Load Blame' to inspect per-line authorship and commits.")
                         : preferences.tr("Cần mount SSH VPS để chạy git blame. Bạn có thể dùng tab 'So sánh Timeline' offline ngay bên cạnh.", "Mount SSH VPS for live git blame, or use 'Timeline Compare' offline."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Spacer()
                }
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(collabService.blameLines) { line in
                            let isSelected = selectedBlameLine?.lineNumber == line.lineNumber
                            Button {
                                selectedBlameLine = line
                            } label: {
                                HStack(spacing: 8) {
                                    Text("\(line.lineNumber)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(Color(hex: palette.gutterForeground))
                                        .frame(width: 34, alignment: .trailing)

                                    Text(line.shortSHA == "0000000" ? "local  " : line.shortSHA)
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        .foregroundColor(line.shortSHA == "0000000" ? .orange : Color(hex: palette.accent))
                                        .frame(width: 56, alignment: .leading)

                                    Text(line.author)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundColor(.secondary)
                                        .frame(width: 88, alignment: .leading)
                                        .lineLimit(1)

                                    Text(line.codeLine.isEmpty ? " " : line.codeLine)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundColor(Color(hex: palette.foreground))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .background(Color(hex: palette.editorBackground))
            }
        }
    }

    @ViewBuilder
    private func timelineCompareSubView(palette: IDEColorPalette) -> some View {
        let choices = buildTimelineVersionChoices()

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let tab = workspace.activeTab {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tab.title)
                                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                            Text(preferences.tr(
                                "\(timelineService.activeFileSnapshots.count) bản snapshot đã lưu",
                                "{0} local snapshots saved", values: ["\(timelineService.activeFileSnapshots.count)"]))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button {
                            timelineService.recordSnapshot(
                                for: tab.fileURL,
                                content: tab.content,
                                label: preferences.tr("Mốc thủ công", "Manual Snapshot")
                            )
                            syncDefaultTimelineCompareSelection()
                            recomputeTimelineDiffCache()
                            actionNotice = preferences.tr("Đã lưu mốc snapshot mới cho \(tab.title).", "Saved new snapshot for {0}.", values: ["\(tab.title)"])
                        } label: {
                            Label(preferences.tr("Chụp mốc", "Snapshot"), systemImage: "plus.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(10)

                    VStack(spacing: 10) {
                        HStack {
                            Text(preferences.tr("Bản cũ (Base):", "Old Version:"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Picker(L10n.tr("Phiên bản cũ", "Old Version"), selection: $oldVersionID) {
                                ForEach(choices) { choice in
                                    Text(choice.label).tag(choice.id)
                                }
                            }
                            .pickerStyle(.menu)
                        }

                        Divider()

                        HStack {
                            Text(preferences.tr("Bản mới (Target):", "New Version:"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Picker(L10n.tr("Phiên bản mới", "New Version"), selection: $newVersionID) {
                                ForEach(choices) { choice in
                                    Text(choice.label).tag(choice.id)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(10)

                    HStack(spacing: 10) {
                        Text("+\(cachedTimelineAdded)")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(.green)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.15))
                            .clipShape(Capsule())

                        Text("-\(cachedTimelineRemoved)")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(.red)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.red.opacity(0.15))
                            .clipShape(Capsule())

                        Spacer()

                        if cachedTimelineAdded == 0 && cachedTimelineRemoved == 0 {
                            Text(preferences.tr("Hai phiên bản giống hệt nhau", "Versions are identical"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    MonospaceDiffBlockView(lines: cachedTimelineDiffLines, palette: palette)
                } else {
                    Text(preferences.tr("Hãy mở một tệp trong trình soạn thảo để so sánh phiên bản.", "Open a file in the editor to compare timeline versions."))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 40)
                }
            }
            .padding(12)
        }
    }

    private func buildTimelineVersionChoices() -> [TimelineVersionChoice] {
        guard let tab = workspace.activeTab else { return [] }
        var list: [TimelineVersionChoice] = [
            TimelineVersionChoice(
                id: "__current__",
                label: preferences.tr("Đang sửa (Hiện tại)", "Current Editor Buffer"),
                content: tab.content
            ),
            TimelineVersionChoice(
                id: "__saved__",
                label: preferences.tr("Bản đã lưu gần nhất", "Last Saved Buffer"),
                content: tab.savedContent
            )
        ]
        for snap in timelineService.activeFileSnapshots {
            let stamp = formatShortDate(snap.timestamp)
            list.append(TimelineVersionChoice(
                id: snap.id.uuidString,
                label: "\(snap.label) • \(stamp) (\(snap.lineCount)L)",
                content: snap.content
            ))
        }
        return list
    }

    func syncDefaultTimelineCompareSelection() {
        let choices = buildTimelineVersionChoices()
        if !choices.contains(where: { $0.id == newVersionID }) {
            newVersionID = choices.first?.id ?? "__current__"
        }
        if !choices.contains(where: { $0.id == oldVersionID }) {
            if let firstSnap = timelineService.activeFileSnapshots.first {
                oldVersionID = firstSnap.id.uuidString
            } else {
                oldVersionID = "__saved__"
            }
        }
    }

    func recomputeTimelineDiffCache() {
        let choices = buildTimelineVersionChoices()
        guard let oldChoice = choices.first(where: { $0.id == oldVersionID }) ?? choices.last,
              let newChoice = choices.first(where: { $0.id == newVersionID }) ?? choices.first else {
            cachedTimelineDiffLines = []
            cachedTimelineAdded = 0
            cachedTimelineRemoved = 0
            return
        }
        let result = GitBlameCore.compareVersions(
            oldLabel: oldChoice.label,
            oldText: oldChoice.content,
            newLabel: newChoice.label,
            newText: newChoice.content
        )
        cachedTimelineDiffLines = result.lines
        cachedTimelineAdded = result.added
        cachedTimelineRemoved = result.removed
    }
}
