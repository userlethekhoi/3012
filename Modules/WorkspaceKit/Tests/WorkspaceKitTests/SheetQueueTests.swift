import XCTest
import WorkspaceKit

final class SheetQueueTests: XCTestCase {
    func testLastRequestWinsAndStaleTimersAreIgnored() throws {
        var queue = SheetQueue<String>()
        XCTAssertNil(queue.present("A", locked: false))
        queue.appeared()
        XCTAssertNil(queue.present("A", locked: false))
        let first = try XCTUnwrap(queue.present("B", locked: false))
        let last = try XCTUnwrap(queue.present("C", locked: false))
        queue.disappeared("A")
        queue.finish(locked: false, watchdog: first)
        XCTAssertNil(queue.active)
        XCTAssertEqual(queue.pending, "C")
        queue.finish(locked: false, watchdog: last)
        XCTAssertEqual(queue.active, "C")
        queue.appeared()
        queue.finish(locked: false)
        XCTAssertTrue(queue.isPresented)
        XCTAssertEqual(queue.active, "C")
    }

    func testVaultLockCancelsPendingAndInvalidatesTimer() throws {
        var queue = SheetQueue<Int>()
        XCTAssertNil(queue.present(1, locked: true))
        XCTAssertNil(queue.active)
        XCTAssertNil(queue.present(1, locked: false))
        queue.appeared()
        let token = try XCTUnwrap(queue.present(2, locked: false))
        queue.reset()
        queue.finish(locked: false, watchdog: token)
        XCTAssertNil(queue.active)
        XCTAssertNil(queue.pending)
        XCTAssertFalse(queue.isDismissing)
        XCTAssertFalse(queue.isPresented)
    }

    func testDismissBeforeAndAfterAppearance() throws {
        var queue = SheetQueue<Int>()
        XCTAssertNil(queue.present(1, locked: false))
        XCTAssertNil(queue.present(2, locked: false))
        XCTAssertEqual(queue.active, 2)
        XCTAssertNil(queue.dismiss())
        XCTAssertNil(queue.active)
        XCTAssertNil(queue.present(3, locked: false))
        queue.appeared()
        _ = try XCTUnwrap(queue.dismiss())
        _ = try XCTUnwrap(queue.present(4, locked: false))
        queue.finish(locked: true)
        XCTAssertNil(queue.active)
        XCTAssertNil(queue.pending)
    }
}
