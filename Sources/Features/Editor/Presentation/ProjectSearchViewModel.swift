import Combine
import Foundation

@MainActor
final class ProjectSearchViewModel: ObservableObject {
    struct CachedReplaceDiff: Sendable {
        let lines: [String]
        let addedCount: Int
        let removedCount: Int
    }

    @Published var searchQuery: String = ""
    @Published var replaceQuery: String = ""
    @Published var globPattern: String = ""
    @Published var isRegexSearch: Bool = false
    @Published var isCaseSensitive: Bool = false
    @Published private(set) var searchMatches: [ProjectSearchMatch] = []
    @Published private(set) var replacePreviews: [ProjectReplacePreview] = []
    @Published private(set) var cachedReplaceDiffs: [String: CachedReplaceDiff] = [:]
    @Published var selectedReplacePaths: Set<String> = []
    @Published var expandedPreviewPaths: Set<String> = []
    @Published private(set) var capturedWorkspaceRoot: String = ""

    func clearResults() {
        searchMatches = []
        replacePreviews = []
        cachedReplaceDiffs = [:]
        selectedReplacePaths.removeAll()
    }

    func resetWorkspace() {
        cancel()
        clearResults()
        expandedPreviewPaths.removeAll()
        capturedWorkspaceRoot = ""
    }

    @Published private(set) var isSearching = false
    private var pending: Task<Void, Never>?
    private var generation: UInt64 = 0

    func cancel() {
        generation &+= 1
        pending?.cancel()
        pending = nil
        isSearching = false
    }

    @discardableResult
    func start(
        root: String,
        preview: Bool,
        load: @escaping @Sendable () -> [(path: String, content: String)],
        isCurrent: @escaping @MainActor () -> Bool,
        completion: @escaping @MainActor () -> Void = {}
    ) -> Task<Void, Never> {
        cancel()
        clearResults()
        let ticket = generation
        let request = Request(searchQuery: searchQuery, replaceQuery: replaceQuery,
                              globPattern: globPattern, isRegexSearch: isRegexSearch,
                              isCaseSensitive: isCaseSensitive, preview: preview)
        isSearching = true
        let task = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) {
                request.evaluate(files: load())
            }
            let output = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, generation == ticket else { return }
            pending = nil
            isSearching = false
            guard !Task.isCancelled, let output, isCurrent(),
                  searchQuery == request.searchQuery, replaceQuery == request.replaceQuery,
                  globPattern == request.globPattern, isRegexSearch == request.isRegexSearch,
                  isCaseSensitive == request.isCaseSensitive else { return }
            capturedWorkspaceRoot = root
            searchMatches = output.matches
            replacePreviews = output.previews
            cachedReplaceDiffs = output.diffs
            selectedReplacePaths = Set(output.previews.prefix(100).map(\.filePath))
            completion()
        }
        pending = task
        return task
    }

    private struct Output: Sendable {
        let matches: [ProjectSearchMatch]
        let previews: [ProjectReplacePreview]
        let diffs: [String: CachedReplaceDiff]
    }

    private struct Request: Sendable {
        let searchQuery: String
        let replaceQuery: String
        let globPattern: String
        let isRegexSearch: Bool
        let isCaseSensitive: Bool
        let preview: Bool

        func evaluate(files: [(path: String, content: String)]) -> Output? {
            let matches = ProjectSearchReplaceCore.search(
                files: files,
                query: searchQuery,
                isRegex: isRegexSearch,
                caseSensitive: isCaseSensitive,
                globPattern: globPattern,
                maxMatches: 400
            )
            guard preview else { return Output(matches: matches, previews: [], diffs: [:]) }
            if Task.isCancelled { return nil }
            let previews = ProjectSearchReplaceCore.previewReplace(
                files: files,
                query: searchQuery,
                replacement: replaceQuery,
                isRegex: isRegexSearch,
                caseSensitive: isCaseSensitive,
                globPattern: globPattern
            )
            var diffs: [String: CachedReplaceDiff] = [:]
            diffs.reserveCapacity(previews.count)
            for preview in previews {
                if Task.isCancelled { return nil }
                let computed = BoundedLineDiff.preview(oldText: preview.originalContent, newText: preview.updatedContent)
                diffs[preview.filePath] = CachedReplaceDiff(
                    lines: computed.0,
                    addedCount: computed.1,
                    removedCount: computed.2
                )
            }
            return Output(matches: matches, previews: previews, diffs: diffs)
        }
    }
}
