import Foundation

enum TextFileTransaction {
    /// Bound actual reads as well as metadata so a growing file cannot exhaust snapshot RAM.
    static func readSnapshot(at url: URL, maxBytes: Int = 511_999) -> String? {
        guard maxBytes > 0, maxBytes < Int.max,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= maxBytes,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? (handle.read(upToCount: maxBytes + 1) ?? Data()),
              data.count <= maxBytes, !data.contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    enum Failure: LocalizedError {
        case conflict
        var errorDescription: String? {
            "File đã thay đổi sau khi tạo đề xuất. Hãy yêu cầu AI tạo lại diff. / File changed; regenerate the diff."
        }
    }

    /// Check both the editor buffer and disk so external changes cannot be
    /// silently overwritten. nil means the file must not exist.
    static func validate(at url: URL, expected: String?, buffer: String?, savedBuffer: String?) throws {
        let attributes: [FileAttributeKey: Any]?
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch let error as NSError {
            let missingCocoa = error.domain == NSCocoaErrorDomain &&
                (error.code == CocoaError.fileNoSuchFile.rawValue || error.code == CocoaError.fileReadNoSuchFile.rawValue)
            let missingPOSIX = error.domain == NSPOSIXErrorDomain && error.code == 2
            let missingUnderlying = (error.userInfo[NSUnderlyingErrorKey] as? NSError).map {
                $0.domain == NSPOSIXErrorDomain && $0.code == 2
            } ?? false
            guard missingCocoa || missingPOSIX || missingUnderlying else { throw error }
            attributes = nil
        }
        let disk: String?
        if let attributes {
            let type = attributes[.type] as? FileAttributeType
            guard type != .typeSymbolicLink, type == .typeRegular,
                  let snapshot = readSnapshot(at: URL(fileURLWithPath: url.path), maxBytes: 2 * 1024 * 1024) else {
                throw Failure.conflict
            }
            disk = snapshot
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

    static func restoreDeleted(_ content: String, to url: URL) throws {
        guard !FileManager.default.fileExists(atPath: url.path),
              (try? FileManager.default.attributesOfItem(atPath: url.path)[.type]) == nil else {
            throw Failure.conflict
        }
        try write(content, to: url)
    }

    static func moveWithoutReplacing(from source: URL, to destination: URL) throws {
        guard !FileManager.default.fileExists(atPath: destination.path),
              (try? FileManager.default.attributesOfItem(atPath: destination.path)[.type]) == nil else {
            throw Failure.conflict
        }
        try FileManager.default.moveItem(at: source, to: destination)
    }

    /// An archive pull must not overwrite local edits or an untracked/binary collision.
    static func validatePull(existing: Data?, baseline: String?, incoming: Data, path: String) throws {
        if let existing {
            guard existing == incoming || baseline.map({ Data($0.utf8) == existing }) == true else {
                throw ProjectAgentFailure.conflict(path)
            }
        } else if baseline != nil {
            // A tracked file deleted locally is also a local change.
            throw ProjectAgentFailure.conflict(path)
        }
    }
}
