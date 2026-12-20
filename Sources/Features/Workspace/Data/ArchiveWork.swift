import Foundation

/// One operation. Worker threads publish numbers, the UI samples at a fixed rate.
public final class ArchiveWork: @unchecked Sendable {
    static let limit:Int64 = 8 * 1024 * 1024 * 1024
    static let reserve:Int64 = 256 * 1024 * 1024
    struct Snapshot:Sendable {
        var fraction = 0.0
        var bytes:Int64 = 0
        var name = ""
        var preparing = true
        var cancelled = false
        var committing = false
    }

    private let lock = NSLock()
    private var state = Snapshot()
    private var interrupt:(@Sendable () -> Void)?
    private var lastSpaceCheck:Int64 = -1
    private var startFraction = 0.0

    var snapshot:Snapshot {
        lock.lock(); defer { lock.unlock() }
        return state
    }

    func cancel() {
        lock.lock()
        guard !state.committing, !state.cancelled else { lock.unlock(); return }
        state.cancelled = true
        let action = interrupt
        lock.unlock()
        action?()
    }

    func onCancel(_ handler:(@Sendable () -> Void)?) {
        lock.lock()
        interrupt = handler
        let stopped = state.cancelled
        lock.unlock()
        if stopped { handler?() }
    }

    func check() throws {
        if Task.isCancelled || snapshot.cancelled { throw CancellationError() }
    }

    func beginCommit() throws {
        lock.lock(); defer { lock.unlock() }
        guard !state.cancelled, !Task.isCancelled else { throw CancellationError() }
        state.committing = true
        state.fraction = 1
    }

    func ensureSpace(_ required:Int64,at directory:URL = FileManager.default.temporaryDirectory) throws {
        try check()
        guard (0...Self.limit).contains(required) else { throw CocoaError(.fileReadTooLarge) }
        let attrs = try FileManager.default.attributesOfFileSystem(forPath:directory.path)
        guard let available = (attrs[.systemFreeSize] as? NSNumber)?.int64Value,
              available >= required + Self.reserve else { throw CocoaError(.fileWriteOutOfSpace) }
    }

    func progress(_ value:Double,bytes:Int64,name:String? = nil,preparing:Bool = false) {
        lock.lock(); defer { lock.unlock() }
        guard !state.cancelled, !state.committing else { return }
        if let name { state.name = name }
        if preparing { startFraction = 0.15 }
        if value.isFinite {
            let scaled = preparing ? value * 0.15 : startFraction + (1-startFraction)*value
            state.fraction = max(state.fraction,min(0.995,scaled))
        }
        state.preparing = preparing
        state.bytes = bytes
    }

    // Called only by the serial streaming worker.
    func written(_ total:Int64,fraction:Double) throws {
        try check()
        guard total >= 0, total <= Self.limit else { throw CocoaError(.fileReadTooLarge) }
        if lastSpaceCheck < 0 || total-lastSpaceCheck >= 16*1024*1024 {
            try ensureSpace(0)
            lastSpaceCheck = total
        }
        progress(fraction,bytes:total)
    }

    func copy(_ source:URL,to target:URL,size:Int64,offset:Int64,total:Int64) throws {
        try check()
        guard size >= 0, offset >= 0, total <= Self.limit, size <= total-offset else { throw CocoaError(.fileReadTooLarge) }
        let input = try FileHandle(forReadingFrom:source)
        defer { try? input.close() }
        try Data().write(to:target,options:.withoutOverwriting)
        let out = try FileHandle(forWritingTo:target)
        defer { try? out.close() }
        var copied:Int64 = 0
        progress(Double(offset)/Double(max(total,1)),bytes:offset,name:source.lastPathComponent,preparing:true)
        while copied < size {
            try check()
            let length = Int(min(256*1024,size-copied))
            guard let chunk = try input.read(upToCount:length), !chunk.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            try out.write(contentsOf:chunk)
            copied += Int64(chunk.count)
            progress(Double(offset+copied)/Double(max(total,1)),bytes:offset+copied,preparing:true)
        }
        guard (try input.read(upToCount:1) ?? Data()).isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        try out.close()
    }
}
