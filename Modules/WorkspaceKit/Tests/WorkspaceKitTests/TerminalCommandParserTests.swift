import XCTest
import WorkspaceKit

final class TerminalCommandParserTests: XCTestCase {
    func testArguments() {
        XCTAssertEqual(TerminalCommandParser.tokenizeArgs("cat 'tệp mới' \"a b\""), ["cat", "tệp mới", "a b"])
        XCTAssertEqual(TerminalCommandParser.tokenizeArgs("  \t  "), [])
    }

    func testChainingRespectsQuotes() {
        XCTAssertEqual(TerminalCommandParser.splitChainedCommands("echo 'a;b'&&echo \"a&&b\";pwd"),
                       ["echo 'a;b'", "echo \"a&&b\"", "pwd"])
    }

    func testRedirectionAndANSI() {
        let result = TerminalCommandParser.extractRedirection("echo '>' >> \"test file\"")
        XCTAssertEqual(result.cmd, "echo '>'")
        XCTAssertEqual(result.file, "test file")
        XCTAssertTrue(result.append)
        XCTAssertNil(TerminalCommandParser.extractRedirection("echo \">\"").file)
        XCTAssertEqual(TerminalCommandParser.stripANSIEscapes("\u{001B}[31mred\u{001B}[0m"), "red")
    }
}
