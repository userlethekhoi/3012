import XCTest
import WorkspaceKit

final class DocumentSaveTests: XCTestCase {
    func testSaveOrderAndFailureBoundary() {
        for succeeds in [false, true] {
            var steps: [String] = []
            let saved = DocumentSave.perform(
                flush: { steps.append("flush") },
                format: { steps.append("format") },
                persist: { steps.append("write"); return succeeds }
            )
            XCTAssertEqual(saved, succeeds)
            XCTAssertEqual(steps, succeeds ? ["flush", "format", "write", "flush"] : ["flush", "format", "write"])
        }
    }
}
