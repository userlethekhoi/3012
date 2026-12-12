import Foundation

/// A requested document is not editable until its matching asynchronous state is visible.
struct EditorDocumentGate {
    private(set) var generation: UInt64 = 0
    private(set) var requestedPath: String?
    private(set) var displayedPath: String?
    mutating func begin(_ path: String) -> UInt64 {
        generation &+= 1
        requestedPath = path
        displayedPath = nil
        return generation
    }
    func isCurrent(_ ticket: UInt64, path: String) -> Bool {
        ticket == generation && requestedPath == path
    }
    mutating func commit(_ ticket: UInt64, path: String) -> Bool {
        guard isCurrent(ticket, path: path) else { return false }
        displayedPath = path
        return true
    }
    func acceptsEdits(for path: String) -> Bool {
        displayedPath == path && requestedPath == path
    }
}

enum SmartRunRouting {
    static func usesTheos(entry: String, projectIsTheos: Bool) -> Bool {
        let ext = (entry as NSString).pathExtension.lowercased()
        if ["x", "xm", "xi", "xmi"].contains(ext) { return true }
        guard projectIsTheos else { return false }
        let file = (entry as NSString).lastPathComponent.lowercased()
        return ["makefile", "gnumakefile", "control"].contains(file)
            || ["m", "mm", "h", "hpp", "c", "cpp", "cc", "cxx", "swift", "s", "asm", "mk", "plist"].contains(ext)
    }
}
