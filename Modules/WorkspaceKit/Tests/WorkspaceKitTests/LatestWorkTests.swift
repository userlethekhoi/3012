import XCTest
import WorkspaceKit

final class LatestWorkTests: XCTestCase {
    @MainActor
    func testReplacementAndCancellation() async {
        let work = LatestWork<Int>()
        var received: [Int] = []
        let stale = work.start(operation: { 1 }) { received.append($0) }
        let current = work.start(operation: { 2 }) { received.append($0) }
        await stale.value
        await current.value
        let cancelled = work.start(operation: { 3 }) { received.append($0) }
        work.cancel()
        await cancelled.value
        XCTAssertEqual(received, [2])
    }
}
