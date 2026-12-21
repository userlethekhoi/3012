#if targetEnvironment(simulator)
import Foundation
import UIKit
import UniformTypeIdentifiers

// Only used by the disposable simulator in Tests/run_ios_smoke.sh.
@MainActor
enum FolderDropSmoke {
    static func run() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = base.appendingPathComponent("Project", isDirectory: true)
        let root = base.appendingPathComponent("Target", isDirectory: true)
        try fm.createDirectory(at: folder.appendingPathComponent("src"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        let data = Data("print(42)".utf8)
        try data.write(to: folder.appendingPathComponent("src/main.py"))
        let value = folder.dataRepresentation
        precondition(DropOffer.folderURL(value)?.path == folder.path)
        precondition(DropOffer.folderURL("https://example.org") == nil)
        for index in 1...2 {
            let provider = NSItemProvider(item: folder as NSURL, typeIdentifier: UTType.fileURL.identifier)
            provider.suggestedName = "Project"
            // A provider may also advertise a folder. Prefer its actual file URL.
            provider.registerDataRepresentation(forTypeIdentifier: UTType.folder.identifier, visibility: .all) { completion in
                completion(nil, CocoaError(.fileReadNoPermission))
                return nil
            }
            let offer = DropOffer(provider)
            precondition(offer.folderOnly)
            var iterator = offer.copies.makeAsyncIterator()
            guard let copy = await iterator.next() else { throw CocoaError(.fileReadUnknown) }
            let result = try await WorkspaceFileDropImporter.importRaw(provider, parent: "", root: root, prepared: copy) { true }
            precondition(result == (index == 1 ? "Project" : "Project (2)"))
            let saved = try Data(contentsOf: root.appendingPathComponent(result + "/src/main.py"))
            precondition(saved == data)
        }
        try Data("ok".utf8).write(to: fm.temporaryDirectory.appendingPathComponent("folder-drop.ok"))
    }
}
#endif
