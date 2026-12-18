import Combine
import WorkspaceKit

@MainActor
final class WorkspaceInventoryViewModel: ObservableObject {
    @Published private(set) var annotations: [TodoAnnotationItem] = []
    @Published private(set) var paths: [String] = []
    @Published private(set) var scanning = false
    private let annotationWork = LatestWork<[TodoAnnotationItem]>()
    private let pathWork = LatestWork<[String]>()

    func stop() {
        annotationWork.cancel()
        pathWork.cancel()
        scanning = false
    }

    func reset() {
        stop()
        annotations = []
        paths = []
    }

    func refreshAnnotations(
        load: @escaping @Sendable () -> [TodoAnnotationItem],
        isCurrent: @escaping @MainActor () -> Bool,
        finished: @escaping @MainActor (Int) -> Void
    ) {
        scanning = true
        annotationWork.start(operation: load) { [weak self] items in
            guard let self else { return }
            scanning = false
            guard isCurrent() else { return }
            annotations = items
            finished(items.count)
        }
    }

    func refreshPaths(load: @escaping @Sendable () -> [String], isCurrent: @escaping @MainActor () -> Bool) {
        pathWork.start(operation: load) { [weak self] paths in
            if isCurrent() { self?.paths = paths }
        }
    }
}
