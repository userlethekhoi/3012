import XCTest
import WorkspaceKit

final class TextPositionTests: XCTestCase {
    func testOffsetsMatchUIKitIncludingSurrogatePairsAndCRLF() {
        for text in ["", "a\r\nb\n", "👋🏽e\u{301}\nViệt", "\r", "abc\n\n"] {
            let units = Array(text.utf16)
            for location in -1...(units.count + 2) {
                let prefix = units.prefix(max(0, location))
                let value = TextPosition(text: text, location: location)
                XCTAssertEqual(value.lineCount, 1 + text.utf8.filter { $0 == 10 }.count)
                XCTAssertEqual(value.cursorLine, 1 + prefix.filter { $0 == 10 }.count)
                XCTAssertEqual(value.cursorColumn, 1 + prefix.reversed().prefix { $0 != 10 }.count)
            }
        }
    }

    func testLargeDocument() {
        let text = String(repeating: "a😀\n", count: 100_000)
        let value = TextPosition(text: text, location: 399_999)
        XCTAssertEqual(value.lineCount, 100_001)
        XCTAssertEqual(value.cursorLine, 100_000)
        XCTAssertEqual(value.cursorColumn, 4)
    }
}
