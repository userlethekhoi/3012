import Combine
import Foundation
import WorkspaceKit

@MainActor
final class EditorMetricsViewModel: ObservableObject {
    typealias Metrics = (lineCount: Int, cursorLine: Int, cursorColumn: Int, hasConflicts: Bool)
    @Published private(set) var value: Metrics = (1, 1, 1, false)
    private var editorMetricsUpdateTask: Task<Void, Never>?
    private var editorMetricsRunID: UInt64 = 0

    func cancel() {
        editorMetricsRunID &+= 1
        editorMetricsUpdateTask?.cancel()
        editorMetricsUpdateTask = nil
    }

    private func publish(_ next: Metrics) {
        if value != next { value = next }
    }

    nonisolated private static func computeActiveTabMetrics(
        content: String,
        cursorLocation: Int,
        isReadOnlyLargeFile: Bool
    ) -> (lineCount: Int, cursorLine: Int, cursorColumn: Int, hasConflicts: Bool) {
        let position = TextPosition(text: content, location: cursorLocation)
        let hasConflicts = !isReadOnlyLargeFile && GitMergeConflictCore.hasConflictMarkers(content)
        return (position.lineCount, position.cursorLine, position.cursorColumn, hasConflicts)
    }

    func update(
        workspace: WorkspaceManager,
        vaultService: BiometricVaultService,
        immediate: Bool,
        textOverride: String? = nil,
        cursorOverride: Int? = nil
    ) {
        cancel()
        let runID = editorMetricsRunID
        guard !vaultService.isLocked, let active = workspace.activeTab else {
            publish((1, 1, 1, false))
            return
        }
        let tabID = active.id
        let content = textOverride ?? active.content
        let cursorLocation = cursorOverride ?? active.selectedRangeLocation
        let isReadOnlyLarge = active.isReadOnlyLargeFile

        if immediate && content.utf8.count <= 64 * 1024 {
            let computed = Self.computeActiveTabMetrics(
                content: content,
                cursorLocation: cursorLocation,
                isReadOnlyLargeFile: isReadOnlyLarge
            )
            publish(computed)
            return
        }

        editorMetricsUpdateTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if editorMetricsRunID == runID {
                    editorMetricsUpdateTask = nil
                }
            }
            if !immediate {
                try? await Task.sleep(nanoseconds: 75_000_000)
                guard !Task.isCancelled, editorMetricsRunID == runID, !vaultService.isLocked else { return }
            }
            let worker = Task.detached(priority: .utility) { () -> (lineCount: Int, cursorLine: Int, cursorColumn: Int, hasConflicts: Bool) in
                Self.computeActiveTabMetrics(
                    content: content,
                    cursorLocation: cursorLocation,
                    isReadOnlyLargeFile: isReadOnlyLarge
                )
            }
            let computed = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled,
                  editorMetricsRunID == runID,
                  !vaultService.isLocked,
                  workspace.activeTabID == tabID else { return }
            publish(computed)
        }
    }
}
