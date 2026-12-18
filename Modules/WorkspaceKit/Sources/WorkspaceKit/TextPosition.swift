/// UIKit reports offsets in UTF-16 code units. Only LF advances the line number.
public struct TextPosition: Equatable, Sendable {
    public let lineCount: Int
    public let cursorLine: Int
    public let cursorColumn: Int

    public init(text: String, location: Int) {
        var lines = 1
        var row = 1
        var column = 1
        for (offset, unit) in text.utf16.enumerated() {
            if unit == 10 { lines += 1 }
            if offset < location {
                if unit == 10 {
                    row += 1
                    column = 1
                } else {
                    column += 1
                }
            }
        }
        lineCount = lines
        cursorLine = row
        cursorColumn = column
    }
}
