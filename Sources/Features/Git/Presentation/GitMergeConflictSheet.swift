import Foundation
import SwiftUI
import UIKit

/// Visual 3-way Git merge conflict resolver supporting standard 2-way and diff3 (`|||||||`) blocks.
public struct GitMergeConflictSheet: View {
    public let fileName: String
    public let initialContent: String
    public let onApplyResolved: (String) -> Void
    public let onAskAIMerge: ((GitMergeConflictBlock) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var document: GitMergeConflictDocument
    @State private var expandedCustomIDs: Set<String> = []
    @State private var customDrafts: [String: String] = [:]
    @State private var dirtyCustomDraftIDs: Set<String> = []

    public init(
        fileName: String,
        initialContent: String,
        onApplyResolved: @escaping (String) -> Void,
        onAskAIMerge: ((GitMergeConflictBlock) -> Void)? = nil
    ) {
        self.fileName = fileName
        self.initialContent = initialContent
        self.onApplyResolved = onApplyResolved
        self.onAskAIMerge = onAskAIMerge
        _document = State(initialValue: GitMergeConflictCore.parse(initialContent))
    }

    private var totalCount: Int {
        document.conflicts.count
    }

    private var effectiveResolvedCount: Int {
        document.conflicts.reduce(0) { acc, block in
            let hasChoice = block.choice != nil
            let hasDirtyDraft = dirtyCustomDraftIDs.contains(block.id) && customDrafts[block.id] != nil
            return acc + ((hasChoice || hasDirtyDraft) ? 1 : 0)
        }
    }

    private var effectiveUnresolvedCount: Int {
        max(0, document.conflicts.count - effectiveResolvedCount)
    }

    private var isEffectivelyFullyResolved: Bool {
        totalCount > 0 && effectiveResolvedCount == totalCount
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                summaryHeaderBar
                Divider()

                if document.conflicts.isEmpty {
                    emptyConflictsView
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(document.conflicts) { block in
                                conflictCard(for: block)
                            }
                        }
                        .padding(12)
                    }
                    .background(Color(uiColor: .systemGroupedBackground))
                }

                Divider()
                bottomApplyBar
            }
            .studioKeyboardDismissToolbar(isVietnamese: AppLanguage.current == .vietnamese)
            .navigationTitle(L10n.tr("Giải quyết Merge Conflict", "Resolve Merge Conflicts"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Đóng", "Close")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !document.conflicts.isEmpty {
                        bulkActionsMenu
                    }
                }
            }
        }
    }

    // MARK: - Top Summary Bar

    private var summaryHeaderBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(fileName)
                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(
                        L10n.tr(
                            "\(totalCount) xung đột • \(effectiveUnresolvedCount) chưa xử lý",
                            "{0} conflicts • {1} remaining", values: ["\(totalCount)", "\(effectiveUnresolvedCount)"])
                    )
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            HStack(spacing: 5) {
                Image(systemName: isEffectivelyFullyResolved ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text("\(effectiveResolvedCount)/\(totalCount)")
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill((isEffectivelyFullyResolved ? Color.green : Color.orange).opacity(0.16))
            )
            .foregroundColor(isEffectivelyFullyResolved ? .green : .orange)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private var bulkActionsMenu: some View {
        Menu {
            Button {
                dirtyCustomDraftIDs.removeAll()
                document = GitMergeConflictCore.resolveAll(in: document, choice: .keepCurrent)
            } label: {
                Label(
                    L10n.tr("Giữ tất cả bản hiện tại", "Keep All Current"),
                    systemImage: "arrow.left.circle"
                )
            }

            Button {
                dirtyCustomDraftIDs.removeAll()
                document = GitMergeConflictCore.resolveAll(in: document, choice: .keepIncoming)
            } label: {
                Label(
                    L10n.tr("Giữ tất cả bản mới", "Keep All Incoming"),
                    systemImage: "arrow.right.circle"
                )
            }

            Button {
                dirtyCustomDraftIDs.removeAll()
                document = GitMergeConflictCore.resolveAll(in: document, choice: .keepBoth)
            } label: {
                Label(
                    L10n.tr("Giữ cả hai cho tất cả", "Keep Both for All"),
                    systemImage: "square.stack.3d.up"
                )
            }

            Divider()

            Button(role: .destructive) {
                dirtyCustomDraftIDs.removeAll()
                customDrafts.removeAll()
                for idx in document.conflicts.indices {
                    document.conflicts[idx].choice = nil
                    document.conflicts[idx].customResolution = nil
                }
            } label: {
                Label(
                    L10n.tr("Đặt lại tất cả lựa chọn", "Reset All Choices"),
                    systemImage: "arrow.uturn.backward"
                )
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 17))
        }
    }

    // MARK: - Empty State

    private var emptyConflictsView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "checkmark.seal")
                .font(.system(size: 38, weight: .regular))
                .foregroundColor(.green)
            Text(L10n.tr("Không tìm thấy dấu hiệu Merge Conflict", "No Merge Conflict Markers Found"))
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.primary)
            Text(
                L10n.tr(
                    "File \(fileName) hiện không còn khối <<<<<<< / ======= / >>>>>>> nào cần xử lý.",
                    "File {0} currently has no <<<<<<< / ======= / >>>>>>> blocks left to resolve.", values: ["\(fileName)"])
            )
            .font(.footnote)
            .foregroundColor(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 28)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    // MARK: - Conflict Card

    @ViewBuilder
    private func conflictCard(for block: GitMergeConflictBlock) -> some View {
        let badge = statusBadgeMeta(for: block.choice)
        let isCustomExpanded = expandedCustomIDs.contains(block.id)

        VStack(alignment: .leading, spacing: 10) {
            // Card Header
            HStack(spacing: 8) {
                Text(L10n.tr("Xung đột số \(block.index + 1) · Dòng \(block.startLine)–\(block.endLine)", "Conflict #{0} · L{1}–{2}", values: ["\(block.index + 1)", "\(block.startLine)", "\(block.endLine)"]))
                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)

                Spacer(minLength: 6)

                Text(badge.label)
                    .font(.system(size: 10.5, weight: .bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule(style: .continuous).fill(badge.color.opacity(0.16)))
                    .foregroundColor(badge.color)
            }

            // Diff Blocks (Current, Optional Base for diff3, Incoming)
            VStack(alignment: .leading, spacing: 8) {
                diffSectionBlock(
                    title: L10n.tr("Hiện tại", "Current"),
                    refLabel: block.currentLabel.isEmpty ? "HEAD" : block.currentLabel,
                    content: block.currentContent,
                    accent: .blue,
                    isSelected: block.choice == .keepCurrent || block.choice == .keepBoth
                )

                if let baseContent = block.baseContent {
                    diffSectionBlock(
                        title: L10n.tr("Bản gốc (Base)", "Base (diff3)"),
                        refLabel: (block.baseLabel?.isEmpty == false ? block.baseLabel : nil) ?? "base",
                        content: baseContent,
                        accent: .secondary,
                        isSelected: false
                    )
                }

                diffSectionBlock(
                    title: L10n.tr("Bản mới", "Incoming"),
                    refLabel: block.incomingLabel.isEmpty ? "incoming" : block.incomingLabel,
                    content: block.incomingContent,
                    accent: .green,
                    isSelected: block.choice == .keepIncoming || block.choice == .keepBoth
                )
            }

            // 2x2 Action Button Grid (375pt-safe)
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    choiceActionButton(
                        title: L10n.tr("Keep Current", "Keep Current"),
                        systemImage: "arrow.left.circle",
                        tint: .blue,
                        isSelected: block.choice == .keepCurrent
                    ) {
                        setChoice(.keepCurrent, for: block.id)
                    }

                    choiceActionButton(
                        title: L10n.tr("Keep Incoming", "Keep Incoming"),
                        systemImage: "arrow.right.circle",
                        tint: .green,
                        isSelected: block.choice == .keepIncoming
                    ) {
                        setChoice(.keepIncoming, for: block.id)
                    }
                }

                HStack(spacing: 8) {
                    choiceActionButton(
                        title: L10n.tr("Keep Both", "Keep Both"),
                        systemImage: "square.stack.3d.up",
                        tint: .indigo,
                        isSelected: block.choice == .keepBoth
                    ) {
                        setChoice(.keepBoth, for: block.id)
                    }

                    choiceActionButton(
                        title: L10n.tr("AI Smart Merge", "AI Smart Merge"),
                        systemImage: "arrow.triangle.merge",
                        tint: .teal,
                        isSelected: onAskAIMerge == nil && block.choice == .custom
                    ) {
                        if let onAskAIMerge {
                            onAskAIMerge(block)
                        } else {
                            openCustomEditor(for: block)
                        }
                    }
                }
            }

            // Expandable Custom Manual Editor
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    toggleCustomEditor(for: block)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "pencil")
                            .font(.system(size: 11, weight: .semibold))
                        Text(
                            isCustomExpanded
                                ? L10n.tr("Ẩn khung sửa thủ công", "Hide Custom Editor")
                                : L10n.tr("Chỉnh sửa thủ công (Custom)", "Manual Custom Edit")
                        )
                        .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Image(systemName: isCustomExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isCustomExpanded {
                    TextEditor(text: customDraftBinding(for: block))
                        .font(.system(size: 12, design: .monospaced))
                        .frame(minHeight: 88, maxHeight: 180)
                        .padding(4)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color.teal.opacity(0.45), lineWidth: 1)
                        )
                        .cornerRadius(8)

                    HStack(spacing: 8) {
                        IDEPillButton(prominence: .prominent, tint: .teal) {
                            applyCustomResolution(for: block.id)
                        } label: {
                            Image(systemName: "checkmark")
                            Text(L10n.tr("Dùng bản sửa tay", "Use Custom Text"))
                        }

                        Spacer()

                        if block.choice == .custom {
                            Text(L10n.tr("Đang dùng bản Custom", "Using Custom"))
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.teal)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    block.choice != nil ? badge.color.opacity(0.35) : Color.secondary.opacity(0.20),
                    lineWidth: block.choice != nil ? 1.25 : 0.75
                )
        )
    }

    @ViewBuilder
    private func diffSectionBlock(
        title: String,
        refLabel: String,
        content: String,
        accent: Color,
        isSelected: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(accent)
                Text(refLabel)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(accent)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(accent.opacity(isSelected ? 0.18 : 0.10))

            ScrollView(.horizontal, showsIndicators: false) {
                if content.isEmpty {
                    Text(L10n.tr("(trống — khối này đã xoá dòng)", "(empty — block removes lines)"))
                        .font(.system(size: 11.5, design: .monospaced).italic())
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                } else {
                    Text(content)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                }
            }
            .background(accent.opacity(isSelected ? 0.08 : 0.04))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(accent.opacity(isSelected ? 0.55 : 0.22), lineWidth: isSelected ? 1.2 : 0.75)
        )
    }

    @ViewBuilder
    private func choiceActionButton(
        title: String,
        systemImage: String,
        tint: Color,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : systemImage)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.vertical, 8.5)
            .foregroundColor(isSelected ? .white : tint)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? tint : tint.opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(tint.opacity(isSelected ? 0.9 : 0.28), lineWidth: 0.85)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Bottom Apply Bar

    private var bottomApplyBar: some View {
        let isEffectivelyFullyResolved = !document.conflicts.isEmpty && effectiveResolvedCount == totalCount
        let effectiveUnresolved = max(0, totalCount - effectiveResolvedCount)

        return VStack(spacing: 8) {
            if !document.conflicts.isEmpty && effectiveUnresolved > 0 {
                Text(
                    L10n.tr(
                        "Còn \(effectiveUnresolved) xung đột chưa chọn — các khối chưa chọn sẽ giữ nguyên marker Git.",
                        "{0} unresolved block(s) remaining — unresolved markers will stay intact.", values: ["\(effectiveUnresolved)"])
                )
                .font(.caption2)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            IDEActionButton(
                prominence: .prominent,
                tint: isEffectivelyFullyResolved ? .green : .accentColor,
                fullWidth: true
            ) {
                var finalDoc = document
                for idx in finalDoc.conflicts.indices {
                    let id = finalDoc.conflicts[idx].id
                    if dirtyCustomDraftIDs.contains(id), let draft = customDrafts[id] {
                        finalDoc.conflicts[idx].customResolution = draft
                        finalDoc.conflicts[idx].choice = .custom
                    } else if finalDoc.conflicts[idx].choice == .custom, let draft = customDrafts[id] {
                        finalDoc.conflicts[idx].customResolution = draft
                    }
                }
                document = finalDoc
                dirtyCustomDraftIDs.removeAll()
                let resolvedText = GitMergeConflictCore.applyResolutions(in: finalDoc)
                onApplyResolved(resolvedText)
                dismiss()
            } label: {
                Image(systemName: "checkmark.circle.fill")
                Text(
                    isEffectivelyFullyResolved || document.conflicts.isEmpty
                        ? L10n.tr("Áp dụng vào file", "Apply Resolved File")
                        : L10n.tr("Áp dụng vào file (\(effectiveResolvedCount)/\(totalCount))", "Apply Resolved File ({0}/{1})", values: ["\(effectiveResolvedCount)", "\(totalCount)"])
                )
            }
            .disabled(document.conflicts.isEmpty || effectiveResolvedCount == 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    // MARK: - State Helpers

    private func statusBadgeMeta(for choice: MergeConflictChoice?) -> (label: String, color: Color) {
        switch choice {
        case .none:
            return (L10n.tr("Chưa xử lý", "Unresolved"), .orange)
        case .keepCurrent:
            return ("Current", .blue)
        case .keepIncoming:
            return ("Incoming", .green)
        case .keepBoth:
            return ("Both", .indigo)
        case .custom:
            return ("Custom", .teal)
        }
    }

    private func setChoice(_ choice: MergeConflictChoice, for blockID: String) {
        guard let idx = document.conflicts.firstIndex(where: { $0.id == blockID }) else { return }
        dirtyCustomDraftIDs.remove(blockID)
        document.conflicts[idx].choice = choice
    }

    private func seedDraftIfNeeded(for block: GitMergeConflictBlock) {
        if customDrafts[block.id] == nil {
            if let existing = block.customResolution {
                customDrafts[block.id] = existing
            } else if let resolved = block.resolvedText {
                customDrafts[block.id] = resolved
            } else if block.currentContent.isEmpty {
                customDrafts[block.id] = block.incomingContent
            } else if block.incomingContent.isEmpty {
                customDrafts[block.id] = block.currentContent
            } else {
                customDrafts[block.id] = block.currentContent + "\n" + block.incomingContent
            }
        }
    }

    private func openCustomEditor(for block: GitMergeConflictBlock) {
        seedDraftIfNeeded(for: block)
        expandedCustomIDs.insert(block.id)
    }

    private func toggleCustomEditor(for block: GitMergeConflictBlock) {
        if expandedCustomIDs.contains(block.id) {
            expandedCustomIDs.remove(block.id)
        } else {
            openCustomEditor(for: block)
        }
    }

    private func customDraftBinding(for block: GitMergeConflictBlock) -> Binding<String> {
        Binding(
            get: {
                if let cached = customDrafts[block.id] {
                    return cached
                }
                return block.customResolution ?? block.resolvedText ?? block.currentContent
            },
            set: { newValue in
                customDrafts[block.id] = newValue
                dirtyCustomDraftIDs.insert(block.id)
            }
        )
    }

    private func applyCustomResolution(for blockID: String) {
        guard let idx = document.conflicts.firstIndex(where: { $0.id == blockID }) else { return }
        let draft = customDrafts[blockID] ?? document.conflicts[idx].resolvedText ?? ""
        document.conflicts[idx].customResolution = draft
        document.conflicts[idx].choice = .custom
        dirtyCustomDraftIDs.remove(blockID)
    }
}
