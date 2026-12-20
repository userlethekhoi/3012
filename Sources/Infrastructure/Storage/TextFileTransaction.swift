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

    /// Never follow a replacement symlink. Compare decoded bytes so canonically
    /// equivalent Unicode strings cannot silently replace different source bytes.
    struct Revision: Equatable, Sendable {
        let device: UInt64
        let inode: UInt64
        let size: Int
        let modified: Date
        let created: Date?

        static func read(_ url: URL) throws -> Self? {
            let attributes: [FileAttributeKey: Any]
            do {
                attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                (error.code == CocoaError.fileNoSuchFile.rawValue || error.code == CocoaError.fileReadNoSuchFile.rawValue) {
                return nil
            }
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let device = attributes[.systemNumber] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber,
                  let size = attributes[.size] as? NSNumber,
                  let modified = attributes[.modificationDate] as? Date else { throw Failure.conflict }
            return Self(device: device.uint64Value, inode: inode.uint64Value, size: size.intValue,
                        modified: modified, created: attributes[.creationDate] as? Date)
        }
    }

    static func checkedRevision(at url: URL, expected: String?, read: (URL) -> String?) throws -> Revision? {
        let before = try Revision.read(url)
        if let expected {
            guard before != nil, let actual = read(url), actual.utf8.elementsEqual(expected.utf8),
                  try Revision.read(url) == before else { throw Failure.conflict }
        } else if before != nil { throw Failure.conflict }
        return before
    }

    /// Stage outside the project. No partially written source is visible to the
    /// file tree, live server or sync clients. A superseded save only discards its own temp file.
    struct PreparedSave {
        let destination: URL
        let revision: Revision?
        private let temporary: URL

        init(_ text: String, to url: URL, expected: String?, read: (URL) -> String?) throws {
            destination = url
            revision = try checkedRevision(at: url, expected: expected, read: read)
            temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data(text.utf8).write(to: temporary, options: .withoutOverwriting)
        }

        func discard() { try? FileManager.default.removeItem(at: temporary) }

        func commit() throws {
            let fm = FileManager.default
            guard try Revision.read(destination) == revision else { throw Failure.conflict }
            if revision == nil {
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: temporary, to: destination)
            } else {
                #if canImport(Darwin)
                _ = try fm.replaceItemAt(destination, withItemAt: temporary)
                #else
                guard rename(temporary.path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
                #endif
            }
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

#if os(Linux) && compiler(<6.0)
// Swift 5.10 corelibs Foundation lacks URL's Sendable declaration.
// PreparedSave stores immutable file URLs and a value-type revision.
extension TextFileTransaction.PreparedSave: @unchecked Sendable {}
#else
extension TextFileTransaction.PreparedSave: Sendable {}
#endif
