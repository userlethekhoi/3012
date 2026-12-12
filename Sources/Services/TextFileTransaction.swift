import Foundation

enum TextFileTransaction {
    enum Failure: LocalizedError {
        case conflict
        var errorDescription: String? {
            "File đã thay đổi sau khi tạo đề xuất. Hãy yêu cầu AI tạo lại diff. / File changed; regenerate the diff."
        }
    }

    /// Check both the editor buffer and disk so external changes cannot be
    /// silently overwritten. nil means the file must not exist.
    static func validate(at url: URL, expected: String?, buffer: String?, savedBuffer: String?) throws {
        let disk: String?
        if FileManager.default.fileExists(atPath: url.path) {
            disk = try String(contentsOf: url, encoding: .utf8)
        } else {
            disk = nil
        }
        if let buffer {
            guard buffer == expected, disk == savedBuffer else { throw Failure.conflict }
        } else {
            guard disk == expected else { throw Failure.conflict }
        }
    }

    static func write(_ content: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }
}
