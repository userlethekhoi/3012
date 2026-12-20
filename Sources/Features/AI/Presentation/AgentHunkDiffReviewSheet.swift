import Foundation
import SwiftUI

public struct AgentPartialHunkSelection: Equatable, Sendable {
    public let originalEditID: UUID
    public let resolvedEdit: AgentProposedEdit
    public let remainingPendingEdit: AgentProposedEdit?
    public let acceptedHunkCount: Int
    public let totalHunkCount: Int

    public init(
        originalEditID: UUID,
        resolvedEdit: AgentProposedEdit,
        remainingPendingEdit: AgentProposedEdit?,
        acceptedHunkCount: Int,
        totalHunkCount: Int
    ) {
        self.originalEditID = originalEditID
        self.resolvedEdit = resolvedEdit
        self.remainingPendingEdit = remainingPendingEdit
        self.acceptedHunkCount = acceptedHunkCount
        self.totalHunkCount = totalHunkCount
    }
}

public struct AgentHunkDiffReviewSheet: View {
    public let edits: [AgentProposedEdit]
    public let palette: IDEColorPalette
    public let isVietnamese: Bool
    public let isApplyingDisabled: Bool
    public let onApplyPartialEdits: ([AgentPartialHunkSelection]) -> Void
    public let onRejectAll: (() -> Void)?
    public let onDismiss: () -> Void

    @State private var selectedEditID: UUID?
    @State private var hunksByEditID: [UUID: [DiffHunk]]

    public init(
        edits: [AgentProposedEdit],
        palette: IDEColorPalette,
        isVietnamese: Bool,
        isApplyingDisabled: Bool = false,
        onApplyPartialEdits: @escaping ([AgentPartialHunkSelection]) -> Void,
        onRejectAll: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        let pendingEdits = edits.filter { $0.state == .pending }
        self.edits = pendingEdits
        self.palette = palette
        self.isVietnamese = isVietnamese
        self.isApplyingDisabled = isApplyingDisabled
        self.onApplyPartialEdits = onApplyPartialEdits
        self.onRejectAll = onRejectAll
        self.onDismiss = onDismiss

        var initialHunks: [UUID: [DiffHunk]] = [:]
        for edit in pendingEdits {
            initialHunks[edit.id] = HunkDiffEngine.computeHunks(
                oldText: edit.previousContent ?? "",
                newText: edit.newContent
            )
        }
        _hunksByEditID = State(initialValue: initialHunks)
        _selectedEditID = State(initialValue: pendingEdits.first?.id)
    }

    private func tr(_ vi: String, _ en: String) -> String {
        L10n.tr(vi, en)
    }

    private var activeEdit: AgentProposedEdit? {
        if let selectedEditID, let found = edits.first(where: { $0.id == selectedEditID }) {
            return found
        }
        return edits.first
    }

    private var totalHunkCount: Int {
        edits.reduce(0) { $0 + (hunksByEditID[$1.id]?.count ?? 0) }
    }

    private var totalAcceptedHunkCount: Int {
        edits.reduce(0) { sum, edit in
            let list = hunksByEditID[edit.id] ?? []
            return sum + list.filter { $0.decision == .accepted }.count
        }
    }

    private var filesWithAcceptedHunksCount: Int {
        edits.filter { edit in
            (hunksByEditID[edit.id] ?? []).contains(where: { $0.decision == .accepted })
        }.count
    }

    private var subtleHairlineColor: Color {
        palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10)
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                if edits.count > 1 {
                    fileTabsStrip
                    Divider().overlay(subtleHairlineColor)
                }

                if let edit = activeEdit {
                    let hunks = hunksByEditID[edit.id] ?? []
                    ScrollView {
                        VStack(spacing: 0) {
                            fileHeaderBar(edit: edit, hunks: hunks)
                            Divider().overlay(subtleHairlineColor)
                            bulkActionBar(edit: edit, hunks: hunks)
                            Divider().overlay(subtleHairlineColor)
                            if hunks.isEmpty {
                                emptyHunksView(edit: edit).padding(.vertical, 24)
                            } else {
                                LazyVStack(alignment: .leading, spacing: 10) {
                                    ForEach(hunks) { hunk in
                                        hunkCard(hunk: hunk, editID: edit.id)
                                    }
                                }
                                .padding(10)
                            }
                        }
                    }
                    .id(edit.id)
                } else {
                    Spacer()
                    Text(tr("Không có thay đổi để duyệt.", "No proposed edits to review."))
                        .font(.system(size: 13))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                    Spacer()
                }

                Divider().overlay(subtleHairlineColor)
                bottomApplyBar
            }
            .background(Color(hex: palette.sidebarBackground))
            .navigationTitle(tr("Duyệt Hunk Diff", "Hunk Diff Review"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("Đóng", "Close")) {
                        onDismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if edits.count > 1 {
                        Menu {
                            Button {
                                setDecisionForAllFiles(.accepted)
                            } label: {
                                Label(
                                    tr("Duyệt tất cả Hunk (mọi file)", "Accept All Hunks (All Files)"),
                                    systemImage: "checkmark.circle.fill"
                                )
                            }
                            Button(role: .destructive) {
                                setDecisionForAllFiles(.rejected)
                            } label: {
                                Label(
                                    tr("Từ chối tất cả Hunk (mọi file)", "Reject All Hunks (All Files)"),
                                    systemImage: "xmark.circle.fill"
                                )
                            }
                            if let onRejectAll {
                                Divider()
                                Button(role: .destructive) {
                                    onRejectAll()
                                    onDismiss()
                                } label: {
                                    Label(
                                        tr("Bỏ qua toàn bộ đề xuất", "Reject All Proposals"),
                                        systemImage: "trash"
                                    )
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    } else if let onRejectAll {
                        Button(role: .destructive) {
                            onRejectAll()
                            onDismiss()
                        } label: {
                            Text(tr("Bỏ qua", "Reject"))
                                .foregroundColor(.red)
                        }
                    }
                }
            }
        }
    }

    // MARK: - File Selector Strip (Multi-File)

    private var fileTabsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(edits) { edit in
                    let isSelected = (activeEdit?.id == edit.id)
                    let fileHunks = hunksByEditID[edit.id] ?? []
                    let acceptedCount = fileHunks.filter { $0.decision == .accepted }.count
                    let fileName = (edit.relativePath as NSString).lastPathComponent

                    Button {
                        selectedEditID = edit.id
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: edit.existedBeforeEdit ? "doc.text.fill" : "doc.badge.plus")
                                .font(.system(size: 12, weight: .semibold))
                            Text(fileName)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .lineLimit(1)
                            Text("\(acceptedCount)/\(fileHunks.count)")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    acceptedCount > 0
                                        ? Color.green.opacity(0.24)
                                        : subtleHairlineColor
                                )
                                .foregroundColor(acceptedCount > 0 ? .green : Color(hex: palette.gutterForeground))
                                .cornerRadius(4)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(
                            isSelected
                                ? Color(hex: palette.accent).opacity(0.22)
                                : Color(hex: palette.editorBackground)
                        )
                        .foregroundColor(isSelected ? Color(hex: palette.accent) : Color(hex: palette.foreground))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(
                                    isSelected ? Color(hex: palette.accent).opacity(0.65) : subtleHairlineColor,
                                    lineWidth: 1
                                )
                        )
                        .cornerRadius(7)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
        }
        .background(Color(hex: palette.headerBackground))
    }

    // MARK: - File Header & Bulk Actions

    private func fileHeaderBar(edit: AgentProposedEdit, hunks: [DiffHunk]) -> some View {
        let accepted = hunks.filter { $0.decision == .accepted }.count
        let rejected = hunks.filter { $0.decision == .rejected }.count

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: edit.existedBeforeEdit ? "doc.text.fill" : "doc.badge.plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(hex: palette.accent))
                Text(edit.relativePath)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(Color(hex: palette.foreground))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if !edit.existedBeforeEdit {
                    Text(tr("File mới", "New"))
                        .font(.system(size: 12, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.2))
                        .foregroundColor(.green)
                        .cornerRadius(4)
                }
            }

            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Text("+\(edit.addedCount)")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(.green)
                    Text("-\(edit.removedCount)")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(.red)
                }
                Text("•")
                    .foregroundColor(Color(hex: palette.gutterForeground))
                Text("\(hunks.count) \(tr("hunk", hunks.count == 1 ? "hunk" : "hunks"))")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Color(hex: palette.gutterForeground))

                if accepted > 0 {
                    Text("✓ \(accepted)")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(.green)
                }
                if rejected > 0 {
                    Text("✕ \(rejected)")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(.red)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(hex: palette.headerBackground).opacity(0.85))
    }

    private func bulkActionBar(edit: AgentProposedEdit, hunks: [DiffHunk]) -> some View {
        HStack(spacing: 8) {
            Button {
                setDecisionForEdit(edit.id, decision: .accepted)
            } label: {
                Label(
                    tr("Duyệt tất cả Hunk", "Accept All Hunks"),
                    systemImage: "checkmark.circle.fill"
                )
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(5)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color.green.opacity(0.20))
                .foregroundColor(.green)
                .cornerRadius(7)
            }
            .buttonStyle(.plain)
            .disabled(hunks.isEmpty)

            Button {
                setDecisionForEdit(edit.id, decision: .rejected)
            } label: {
                Label(
                    tr("Từ chối tất cả Hunk", "Reject All Hunks"),
                    systemImage: "xmark.circle.fill"
                )
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(5)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color.red.opacity(0.18))
                .foregroundColor(.red)
                .cornerRadius(7)
            }
            .buttonStyle(.plain)
            .disabled(hunks.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(hex: palette.sidebarBackground))
    }

    // MARK: - Individual DiffHunk Card

    private struct NumberedDiffLine: Identifiable {
        let id: Int
        let oldNumber: Int?
        let newNumber: Int?
        let prefix: Character
        let body: String
    }

    private func numberedLines(for hunk: DiffHunk) -> [NumberedDiffLine] {
        var result: [NumberedDiffLine] = []
        result.reserveCapacity(hunk.lines.count)
        var oldLine = hunk.oldStart
        var newLine = hunk.newStart

        for (idx, rawLine) in hunk.lines.enumerated() {
            if rawLine.hasPrefix("+") {
                result.append(NumberedDiffLine(
                    id: idx,
                    oldNumber: nil,
                    newNumber: newLine,
                    prefix: "+",
                    body: String(rawLine.dropFirst())
                ))
                newLine += 1
            } else if rawLine.hasPrefix("-") {
                result.append(NumberedDiffLine(
                    id: idx,
                    oldNumber: oldLine,
                    newNumber: nil,
                    prefix: "-",
                    body: String(rawLine.dropFirst())
                ))
                oldLine += 1
            } else {
                let text = rawLine.isEmpty ? "" : String(rawLine.dropFirst())
                result.append(NumberedDiffLine(
                    id: idx,
                    oldNumber: oldLine,
                    newNumber: newLine,
                    prefix: " ",
                    body: text
                ))
                oldLine += 1
                newLine += 1
            }
        }
        return result
    }

    private func hunkBorderColor(_ decision: DiffHunk.Decision) -> Color {
        switch decision {
        case .accepted: return Color.green.opacity(0.65)
        case .rejected: return Color.red.opacity(0.45)
        case .pending: return subtleHairlineColor
        }
    }

    private func hunkCard(hunk: DiffHunk, editID: UUID) -> some View {
        let lines = numberedLines(for: hunk)
        let isAccepted = (hunk.decision == .accepted)
        let isRejected = (hunk.decision == .rejected)

        return VStack(alignment: .leading, spacing: 0) {
            // Hunk Header Row
            HStack(spacing: 6) {
                Text("#\(hunk.index + 1)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color(hex: palette.accent).opacity(0.20))
                    .foregroundColor(Color(hex: palette.accent))
                    .cornerRadius(4)

                Text(hunk.header)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Text("+\(hunk.addedCount)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(.green)
                Text("-\(hunk.removedCount)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(.red)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(hex: palette.headerBackground))

            // Hunk Code Lines
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lines) { line in
                        HStack(spacing: 0) {
                            Text(line.oldNumber.map(String.init) ?? "")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(Color(hex: palette.gutterForeground).opacity(0.75))
                                .frame(minWidth: 38, alignment: .trailing)
                                .padding(.trailing, 4)

                            Text(line.newNumber.map(String.init) ?? "")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(Color(hex: palette.gutterForeground).opacity(0.75))
                                .frame(minWidth: 38, alignment: .trailing)
                                .padding(.trailing, 6)

                            Text(String(line.prefix))
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundColor(lineTextColor(prefix: line.prefix))
                                .frame(width: 14, alignment: .center)

                            Text(line.body.isEmpty ? " " : line.body)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(lineTextColor(prefix: line.prefix))
                                .textSelection(.enabled)

                            Spacer(minLength: 8)
                        }
                        .padding(.vertical, 1.5)
                        .padding(.horizontal, 4)
                        .background(lineBackgroundColor(prefix: line.prefix))
                    }
                }
                .padding(.vertical, 4)
                .frame(minWidth: 320, alignment: .leading)
            }
            .background(Color(hex: palette.editorBackground))
            .opacity(isRejected ? 0.55 : 1.0)

            Divider().overlay(subtleHairlineColor)

            // Independent Per-Hunk Accept / Reject Controls
            HStack(spacing: 8) {
                Button {
                    toggleHunkDecision(editID: editID, hunkID: hunk.id, target: .accepted)
                } label: {
                    Label(
                        tr("Duyệt Hunk", "Accept Hunk"),
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .padding(5)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(isAccepted ? Color.green : Color.green.opacity(0.16))
                    .foregroundColor(isAccepted ? .white : .green)
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isAccepted ? .isSelected : [])

                Button {
                    toggleHunkDecision(editID: editID, hunkID: hunk.id, target: .rejected)
                } label: {
                    Label(
                        tr("Từ chối Hunk", "Reject Hunk"),
                        systemImage: "xmark.circle.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .padding(5)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(isRejected ? Color.red : Color.red.opacity(0.16))
                    .foregroundColor(isRejected ? .white : .red)
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isRejected ? .isSelected : [])
            }
            .padding(8)
            .background(Color(hex: palette.currentLineBackground).opacity(0.65))
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(hunkBorderColor(hunk.decision), lineWidth: isAccepted ? 1.5 : 1)
        )
    }

    private func lineTextColor(prefix: Character) -> Color {
        switch prefix {
        case "+": return .green
        case "-": return .red
        default: return Color(hex: palette.foreground).opacity(0.85)
        }
    }

    private func lineBackgroundColor(prefix: Character) -> Color {
        switch prefix {
        case "+": return Color.green.opacity(0.14)
        case "-": return Color.red.opacity(0.14)
        default: return .clear
        }
    }

    private func emptyHunksView(edit: AgentProposedEdit) -> some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 28))
                .foregroundColor(Color(hex: palette.gutterForeground))
            Text(tr("Không có thay đổi theo dòng", "No line changes") + " · \(edit.relativePath)")
            .font(.system(size: 12.5))
            .foregroundColor(Color(hex: palette.gutterForeground))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Bottom Apply Selected Hunks Bar

    private var bottomApplyBar: some View {
        VStack(spacing: 6) {
            HStack {
                Text(tr("Đã chọn", "Selected") + " \(totalAcceptedHunkCount)/\(totalHunkCount) · " + tr("Tệp", "Files") + " \(filesWithAcceptedHunksCount)")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(totalAcceptedHunkCount > 0 ? .green : Color(hex: palette.gutterForeground))
                Spacer()
                Text(tr("Lưu kèm Checkpoint", "Checkpointed Apply"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Color(hex: palette.gutterForeground))
            }

            let canApply = totalAcceptedHunkCount > 0 && !isApplyingDisabled
            Button {
                applySelectedHunks()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 13, weight: .bold))
                    Text(tr("Áp dụng phần đã chọn", "Apply Selected Hunks") + " (\(totalAcceptedHunkCount))")
                    .font(.system(size: 13, weight: .bold))
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(canApply ? Color(hex: palette.accent) : Color.secondary.opacity(0.22))
                .foregroundColor(canApply ? .white : .secondary)
                .cornerRadius(9)
            }
            .buttonStyle(.plain)
            .disabled(!canApply)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(hex: palette.headerBackground))
    }

    // MARK: - State Mutations & Hunk Application

    private func toggleHunkDecision(editID: UUID, hunkID: UUID, target: DiffHunk.Decision) {
        guard var list = hunksByEditID[editID],
              let idx = list.firstIndex(where: { $0.id == hunkID }) else { return }
        list[idx].decision = (list[idx].decision == target) ? .pending : target
        hunksByEditID[editID] = list
    }

    private func setDecisionForEdit(_ editID: UUID, decision: DiffHunk.Decision) {
        guard var list = hunksByEditID[editID] else { return }
        for idx in list.indices {
            list[idx].decision = decision
        }
        hunksByEditID[editID] = list
    }

    private func setDecisionForAllFiles(_ decision: DiffHunk.Decision) {
        for edit in edits {
            setDecisionForEdit(edit.id, decision: decision)
        }
    }

    private func applySelectedHunks() {
        guard !isApplyingDisabled else { return }
        var selections: [AgentPartialHunkSelection] = []
        for edit in edits where edit.state == .pending {
            guard let hunks = hunksByEditID[edit.id], !hunks.isEmpty else {
                continue
            }
            let acceptedCount = hunks.filter { $0.decision == .accepted }.count
            guard acceptedCount > 0 else {
                continue
            }
            let partialContent = HunkDiffEngine.apply(
                hunks: hunks,
                to: edit.previousContent ?? "",
                targetHadTrailingNewline: edit.newContent.hasSuffix("\n")
            )
            var partialEdit = AgentProposedEdit(
                relativePath: edit.relativePath,
                oldContent: edit.previousContent,
                newContent: partialContent,
                checkpointID: edit.checkpointID
            )
            partialEdit.workspacePath = edit.workspacePath

            var remainingEdit: AgentProposedEdit? = nil
            if hunks.contains(where: { $0.decision == .pending }) {
                let hunksWithPendingAccepted = hunks.map { hunk -> DiffHunk in
                    var copy = hunk
                    if copy.decision == .pending {
                        copy.decision = .accepted
                    }
                    return copy
                }
                let remainingTarget = HunkDiffEngine.apply(
                    hunks: hunksWithPendingAccepted,
                    to: edit.previousContent ?? "",
                    targetHadTrailingNewline: edit.newContent.hasSuffix("\n")
                )
                if remainingTarget != partialContent {
                    var pendingCopy = AgentProposedEdit(
                        relativePath: edit.relativePath,
                        oldContent: partialContent,
                        newContent: remainingTarget,
                        checkpointID: nil
                    )
                    pendingCopy.workspacePath = edit.workspacePath
                    remainingEdit = pendingCopy
                }
            }

            selections.append(AgentPartialHunkSelection(
                originalEditID: edit.id,
                resolvedEdit: partialEdit,
                remainingPendingEdit: remainingEdit,
                acceptedHunkCount: acceptedCount,
                totalHunkCount: hunks.count
            ))
        }
        guard !selections.isEmpty else { return }
        onApplyPartialEdits(selections)
        onDismiss()
    }
}
