import XCTest
import WorkspaceKit

final class EditorTextRangeTests: XCTestCase {
    func testInvalidOrOverflowingRange() {
        for range in [NSRange(location: NSNotFound, length: 1),
                      NSRange(location: 1, length: Int.max),
                      NSRange(location: -1, length: 2),
                      NSRange(location: 2, length: -1)] {
            XCTAssertFalse(EditorTextRange.contains(range, in: 8))
        }
        let size = "👋🏽a".utf16.count
        XCTAssertTrue(EditorTextRange.contains(NSRange(location: 0, length: size), in: size))
        XCTAssertTrue(EditorTextRange.contains(NSRange(location: size, length: 0), in: size))
        XCTAssertFalse(EditorTextRange.contains(NSRange(location: size, length: 1), in: size))
    }

    func testCursorSaturatesAtBothEnds() {
        XCTAssertEqual(EditorTextRange.offset(3, by: Int.max, limit: 10), 10)
        XCTAssertEqual(EditorTextRange.offset(-2, by: Int.min, limit: 10), 0)
        XCTAssertEqual(EditorTextRange.offset(7, by: -2, limit: 10), 5)
        XCTAssertEqual(EditorTextRange.offset(1, by: 3, limit: 0), 0)
    }
}
