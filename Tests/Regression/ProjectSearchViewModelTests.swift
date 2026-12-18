#if canImport(Combine)
import Foundation

extension CoreRegressionTests {
    @MainActor
    static func testProjectSearchViewModel() {
        let model = ProjectSearchViewModel()
        model.searchQuery = "cũ"
        model.replaceQuery = "mới"
        let files = (0..<105).map { (path: "file\($0).swift", content: "cũ 🙂") }
        model.update(root: "/first", files: files + [(".env", "cũ")], preview: true)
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
        model.update(root: "/second", files: files, preview: false)
        precondition(model.searchMatches.count == 105 && model.replacePreviews.isEmpty)
        precondition(model.capturedWorkspaceRoot == "/second")
    }
}
#endif
