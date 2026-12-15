import Foundation

#if canImport(Darwin)
/// Always called on a utility queue. No uncoordinated write fallback on provider errors.
enum FileProviderSyncIO {
    private static func location(_ file: URL) throws -> (url: URL, suffix: String?) {
        if FileManager.default.fileExists(atPath: file.path) { return (file, nil) }
        let name = file.lastPathComponent
        if !name.isEmpty, name != "/", name != ".", name != ".." {
            let placeholder = file.deletingLastPathComponent().appendingPathComponent(".\(name).icloud")
            if FileManager.default.fileExists(atPath: placeholder.path) {
                return (file, nil)
            }
        }
        if (try? file.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true {
            return (file, nil)
        }
        var ancestor = file.deletingLastPathComponent()
        var names = [file.lastPathComponent]
        while !FileManager.default.fileExists(atPath: ancestor.path) {
            guard ancestor.path != "/" else { throw EditorContinuityFailure.stale }
            names.insert(ancestor.lastPathComponent, at: 0)
            ancestor = ancestor.deletingLastPathComponent()
        }
        guard (try ancestor.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else { throw EditorContinuityFailure.stale }
        return (ancestor, names.joined(separator: "/"))
    }

    private static func child(_ url: URL, suffix: String?) throws -> URL {
        try suffix.map { try ProjectFileAccess.target($0, root: url) } ?? url
    }
    static func textPaths(local: URL, external: URL) throws -> [String] {
        try access { coordinator, deadline in
            var error: NSError?
            var result: Result<[String], Error>?
            coordinator.coordinate(readingItemAt: external, options: [], error: &error) { root in
                result = Result {
                    var paths = Set<String>()
                    let ignored: Set<String> = [".git", ".3012", ".3012meta", "node_modules", ".build", ".theos", "__pycache__", "DerivedData"]
                    for base in [local, root] {
                        let basePath = base.resolvingSymlinksInPath().standardizedFileURL.path
                        let prefix = basePath == "/" ? "/" : basePath + "/"
                        var enumerationError: Error?
                        guard let iterator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey], errorHandler: { _, error in enumerationError = error; return false }) else {
                            throw EditorContinuityFailure.stale
                        }
                        var count = 0
                        for case let file as URL in iterator {
                            count += 1
                            guard count <= 2000, Date() < deadline else { throw EditorContinuityFailure.limit }
                            let values = try file.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
                            if values.isSymbolicLink == true { continue }
                            if ignored.contains(file.lastPathComponent) {
                                if values.isDirectory == true { iterator.skipDescendants() }
                                continue
                            }
                            if values.isRegularFile == true, (values.fileSize ?? Int.max) <= 1_048_576 {
                                let childPath = file.resolvingSymlinksInPath().standardizedFileURL.path
                                guard childPath.hasPrefix(prefix) else { throw EditorContinuityFailure.stale }
                                let relative = String(childPath.dropFirst(prefix.count))
                                if TextFileTransaction.readSnapshot(at: file, maxBytes: 1_048_576) != nil { paths.insert(relative) }
                                guard paths.count <= 400 else { throw EditorContinuityFailure.limit }
                            }
                        }
                        if let enumerationError { throw enumerationError }
                    }
                    return paths.sorted()
                }
            }
            if let error { throw error }
            guard let result else { throw EditorContinuityFailure.stale }
            return try result.get()
        }
    }
    private static func access<T>(_ body: (NSFileCoordinator, Date) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        let deadline = Date().addingTimeInterval(30)
        let cancellation = DispatchWorkItem { coordinator.cancel() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30, execute: cancellation)
        defer { cancellation.cancel() }
        return try body(coordinator, deadline)
    }

    private static func checkProvider(_ url: URL) throws {
        if let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !versions.isEmpty {
            throw EditorContinuityFailure.invalid("iCloud có nhiều phiên bản chưa xử lý. Giải quyết trong Files trước; app giữ nguyên hai bản.")
        }
    }

    static func preview(linkID: UUID, local: URL, external: URL, buffer: String?) throws -> FileProviderPreview {
        try access { coordinator, deadline in
            var coordinationError: NSError?
            var result: Result<FileProviderPreview, Error>?
            let access = try location(external)
            coordinator.coordinate(readingItemAt: access.url, options: [], error: &coordinationError) { coordinated in
                result = Result {
                    guard Date() < deadline else { throw EditorContinuityFailure.stale }
                    let source = try child(coordinated, suffix: access.suffix)
                    try checkProvider(source)
                    return try FileProviderSyncCore.preview(linkID: linkID, local: local, external: source, buffer: buffer)
                }
            }
            if let coordinationError { throw coordinationError }
            guard let result else { throw EditorContinuityFailure.invalid("Files chưa cấp quyền/đang offline; chọn lại nguồn và thử lại.") }
            return try result.get()
        }
    }

    static func apply(_ preview: FileProviderPreview, direction: FileProviderDirection, local: URL, external: URL,
                      buffer: String?, backups: EditorContinuityStore) throws {
        try access { coordinator, deadline in
            var coordinationError: NSError?
            var result: Result<Void, Error>?
            let reading = direction == .send ? local : external
            let writing = direction == .send ? external : local
            let readLocation = try location(reading)
            let writeLocation = try location(writing)
            let deleting = direction == .send ? preview.local.missing : preview.external.missing
            let options: NSFileCoordinator.WritingOptions = writeLocation.suffix != nil ? [] : (deleting ? .forDeleting : .forReplacing)
            coordinator.coordinate(readingItemAt: readLocation.url, options: [], writingItemAt: writeLocation.url,
                                   options: options, error: &coordinationError) { coordinatedRead, coordinatedWrite in
                result = Result {
                    guard Date() < deadline else { throw EditorContinuityFailure.stale }
                    let readURL = try child(coordinatedRead, suffix: readLocation.suffix)
                    let writeURL = try child(coordinatedWrite, suffix: writeLocation.suffix)
                    let localURL = direction == .send ? readURL : writeURL
                    let externalURL = direction == .send ? writeURL : readURL
                    try checkProvider(externalURL)
                    try FileProviderSyncCore.apply(preview, direction: direction, local: localURL,
                        external: externalURL, buffer: buffer, backups: backups) {
                            guard Date() < deadline else { throw EditorContinuityFailure.stale }
                            try checkProvider(externalURL)
                        }
                }
            }
            if let coordinationError { throw coordinationError }
            guard let result else { throw EditorContinuityFailure.invalid("Không ghi được file nguồn; bản nháp và liên kết vẫn được giữ.") }
            try result.get()
        }
    }
}
#endif
