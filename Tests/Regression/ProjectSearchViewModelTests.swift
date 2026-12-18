#if canImport(Combine)
import Foundation

extension CoreRegressionTests {
    @MainActor
    static func testProjectSearchViewModel() async {
        let model = ProjectSearchViewModel()
        model.searchQuery = "cũ"
        model.replaceQuery = "mới"
        let files = (0..<105).map { (path: "file\($0).swift", content: "cũ 🙂") }
        await model.start(root: "/first", preview: true, load: { files + [(".env", "cũ")] }, isCurrent: { true }).value
        precondition(model.replacePreviews.count == 105)
        precondition(model.selectedReplacePaths.count == 100)
        precondition(model.cachedReplaceDiffs.count == 105)
        precondition(model.replacePreviews[0].updatedContent == "mới 🙂")
        precondition(model.capturedWorkspaceRoot == "/first")
        model.expandedPreviewPaths.insert("file0.swift")
        model.resetWorkspace()
        precondition(model.searchMatches.isEmpty && model.replacePreviews.isEmpty)
        precondition(model.expandedPreviewPaths.isEmpty && model.selectedReplacePaths.isEmpty)
        precondition(model.capturedWorkspaceRoot.isEmpty && model.cachedReplaceDiffs.isEmpty)
        precondition(model.searchQuery == "cũ")
        let stale = model.start(root: "/stale", preview: true, load: { files }, isCurrent: { true })
        model.resetWorkspace()
        await stale.value
        precondition(model.capturedWorkspaceRoot.isEmpty && !model.isSearching)
        await model.start(root: "/locked", preview: true, load: { files }, isCurrent: { false }).value
        precondition(model.searchMatches.isEmpty && !model.isSearching)
        let prior = model.start(root: "/prior", preview: true, load: { files }, isCurrent: { true })
        await model.start(root: "/second", preview: false, load: { files }, isCurrent: { true }).value
        await prior.value
        precondition(model.searchMatches.count == 105 && model.replacePreviews.isEmpty)
        precondition(model.capturedWorkspaceRoot == "/second")
    }
}
#endif
