import Combine
import Foundation

@MainActor
final class ProjectSearchViewModel: ObservableObject {
    struct CachedReplaceDiff {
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
        clearResults()
        expandedPreviewPaths.removeAll()
        capturedWorkspaceRoot = ""
    }

    func update(root: String, files: [(path: String, content: String)], preview: Bool) {
        capturedWorkspaceRoot = root
        searchMatches = ProjectSearchReplaceCore.search(
            files: files,
            query: searchQuery,
            isRegex: isRegexSearch,
            caseSensitive: isCaseSensitive,
            globPattern: globPattern,
            maxMatches: 400
        )
        guard preview else {
            replacePreviews = []
            cachedReplaceDiffs = [:]
            selectedReplacePaths.removeAll()
            return
        }
        let previews = ProjectSearchReplaceCore.previewReplace(
            files: files,
            query: searchQuery,
            replacement: replaceQuery,
            isRegex: isRegexSearch,
            caseSensitive: isCaseSensitive,
            globPattern: globPattern
        )
        replacePreviews = previews
        var diffs: [String: CachedReplaceDiff] = [:]
        diffs.reserveCapacity(previews.count)
        for preview in previews {
            let computed = BoundedLineDiff.preview(oldText: preview.originalContent, newText: preview.updatedContent)
            diffs[preview.filePath] = CachedReplaceDiff(
                lines: computed.0,
                addedCount: computed.1,
                removedCount: computed.2
            )
        }
        cachedReplaceDiffs = diffs
        selectedReplacePaths = Set(previews.prefix(100).map(\.filePath))
    }
}
