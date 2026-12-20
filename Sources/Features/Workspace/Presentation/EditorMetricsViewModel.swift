import Combine
import Foundation
import WorkspaceKit

@MainActor
final class EditorMetricsViewModel: ObservableObject {
    struct Input: Sendable {
        let id: URL
        let content: String
        let cursor: Int
        let readOnly: Bool
    }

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
        input: Input?,
        immediate: Bool,
        onCursorLine: @escaping @MainActor (Int) -> Void,
        isCurrent: @escaping @MainActor (URL) -> Bool
    ) {
        cancel()
        let runID = editorMetricsRunID
        guard let input else {
            publish((1, 1, 1, false))
            return
        }
        let tabID = input.id
        let content = input.content
        let cursorLocation = input.cursor
        let isReadOnlyLarge = input.readOnly

        if immediate && content.utf8.count <= 64 * 1024 {
            let computed = Self.computeActiveTabMetrics(
                content: content,
                cursorLocation: cursorLocation,
                isReadOnlyLargeFile: isReadOnlyLarge
            )
            publish(computed)
            onCursorLine(computed.cursorLine)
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
                guard !Task.isCancelled, editorMetricsRunID == runID, isCurrent(tabID) else { return }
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
                  isCurrent(tabID) else { return }
            publish(computed)
            onCursorLine(computed.cursorLine)
        }
    }
}
