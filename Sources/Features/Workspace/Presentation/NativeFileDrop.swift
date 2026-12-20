import SwiftUI
import UniformTypeIdentifiers
import UIKit

// Start requesting file representations while the drop session is still active.
// Provider URLs may be deleted when the completion handler returns.
final class DropCopy: @unchecked Sendable {
    let directory: URL
    let name: String
    let skipped: Int
    init(url: URL, suggested: String?, folderOnly:Bool = false) throws {
        guard url.isFileURL else { throw CocoaError(.fileReadNoPermission) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let folder = try ProjectFileCatalog.entry(url,path:url.lastPathComponent).folder
        guard !folderOnly || folder else { throw CocoaError(.fileReadUnknown) }
        var candidate = url.lastPathComponent
        if let suggested, !suggested.isEmpty,
           folder || !(suggested as NSString).pathExtension.isEmpty { candidate = suggested }
        if !folder && BinaryPage.hasPatchHeader(url) && !candidate.lowercased().hasSuffix(".3105") {
            candidate = ((suggested ?? candidate) as NSString).deletingPathExtension + ".3105"
        }
        guard WorkspaceDropImportPolicy.sanitizedImportFileName(candidate) == candidate else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        name = candidate
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard !base.resolvingSymlinksInPath().path.hasPrefix(url.resolvingSymlinksInPath().path + "/") else {
            throw CocoaError(.fileReadNoPermission)
        }
        try FileManager.default.createDirectory(at:base,withIntermediateDirectories:false)
        do {
            var remaining:Int64 = 512 * 1024 * 1024
            var count = 20_000
            var protectedCount = 0
            try ProjectImport.copyTree(url,to:base.appendingPathComponent(candidate),path:candidate,remaining:&remaining,entries:&count, onProtected: { protectedCount += 1 })
            skipped = protectedCount
            directory = base
        } catch {
            try? FileManager.default.removeItem(at:base)
            throw error
        }
    }
    deinit {
        let base = directory
        DispatchQueue.global(qos:.utility).async { try? FileManager.default.removeItem(at:base) }
    }
}

struct DropOffer {
    let provider: NSItemProvider
    let copies: AsyncStream<DropCopy>
    let folderOnly: Bool

    static func directoryType(_ provider:NSItemProvider) -> String? {
        let ids = provider.registeredTypeIdentifiers
        return ids.first { $0 == UTType.folder.identifier }
            ?? ids.first { UTType($0)?.conforms(to:.directory) == true }
            ?? (provider.hasItemConformingToTypeIdentifier(UTType.folder.identifier) ? UTType.folder.identifier : nil)
    }

    // Keep access alive through enumeration. A directory must never be imported as its thumbnail.
    private static func folderCopy(_ source:URL, name:String?) throws -> DropCopy {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var issue: NSError?
        var result: Result<DropCopy,Error>?
        NSFileCoordinator().coordinate(readingItemAt:source,options:.withoutChanges,error:&issue) { readable in
            result = Result { try DropCopy(url:readable,suggested:name ?? source.lastPathComponent,folderOnly:true) }
        }
        if let result { return try result.get() }
        if let issue { throw issue }
        throw CocoaError(.fileReadNoPermission)
    }

    init(_ item: NSItemProvider) {
        provider = item
        let folderType = Self.directoryType(item)
        folderOnly = folderType != nil
        let name = item.suggestedName
        let kinds = item.registeredTypeIdentifiers.filter { id in
            guard let type = UTType(id) else { return true }
            return !type.conforms(to:.url)
        }
        let chosen = kinds.first(where: { $0 != UTType.item.identifier && $0 != UTType.data.identifier }) ?? kinds.first
        copies = AsyncStream { output in
            // Providers can vanish when the source app or iCloud transfer is interrupted.
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+90) { output.finish() }
            if let folderType {
                let progress = item.loadInPlaceFileRepresentation(forTypeIdentifier:folderType) { url,_,error in
                    if error == nil, let url, url.isFileURL, let copy = try? Self.folderCopy(url,name:name) {
                        output.yield(copy)
                        output.finish()
                        return
                    }
                    // Files may deny in-place access but supply a readable temporary directory.
                    item.loadFileRepresentation(forTypeIdentifier:folderType) { temporary, failure in
                        defer { output.finish() }
                        guard failure == nil, let temporary,
                              let copy = try? DropCopy(url:temporary,suggested:name,folderOnly:true) else { return }
                        output.yield(copy)
                    }
                }
                output.onTermination = { reason in
                    if case .cancelled = reason { progress.cancel() }
                }
                return
            }
            let finish: @Sendable (URL?,Error?) -> Void = { url,error in
                defer { output.finish() }
                if let url, error == nil, let copy = try? DropCopy(url:url,suggested:name) {
                    output.yield(copy)
                }
            }
            if let chosen, chosen != UTType.item.identifier, !item.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                let progress = item.loadFileRepresentation(forTypeIdentifier:chosen,completionHandler:finish)
                output.onTermination = { reason in
                    if case .cancelled = reason { progress.cancel() }
                }
            } else if item.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                item.loadItem(forTypeIdentifier:UTType.fileURL.identifier, options:nil) { value,error in
                    if let data = value as? Data { finish(URL(dataRepresentation:data,relativeTo:nil),error) }
                    else if let string = value as? String { finish(URL(string:string),error) }
                    else { finish(value as? URL,error) }
                }
            } else if let chosen {
                let progress = item.loadFileRepresentation(forTypeIdentifier:chosen,completionHandler:finish)
                output.onTermination = { reason in
                    if case .cancelled = reason { progress.cancel() }
                }
            } else {
                output.finish()
            }
        }
    }
}

// The interaction belongs to the visible hosting view. A transparent overlay
// would otherwise steal taps, scrolling and context menus from the file list.
struct NativeFileDrop: UIViewRepresentable {
    let enabled: Bool
    let directory: String
    let hover: (String?) -> Void
    let accept: ([NSItemProvider],String) -> Bool

    func makeUIView(context: Context) -> Anchor { Anchor(self) }
    func updateUIView(_ view: Anchor,context: Context) { view.config = self }
    static func dismantleUIView(_ view: Anchor,coordinator: ()) { view.detach() }

    final class Anchor: UIView, UIDropInteractionDelegate {
        var config: NativeFileDrop
        private lazy var drop = UIDropInteraction(delegate:self)
        private var highlight: String?
        init(_ config:NativeFileDrop) {
            self.config = config
            super.init(frame:.zero)
            isUserInteractionEnabled = false
        }
        required init?(coder:NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard window != nil else { return }
            var view = superview
            while let v = view {
                if v.next is UIViewController { v.addInteraction(drop); return }
                view = v.superview
            }
            superview?.addInteraction(drop)
        }
        func detach() { drop.view?.removeInteraction(drop) }
        private func destination(_ session:UIDropSession) -> String? {
            guard config.enabled, window != nil, bounds.contains(session.location(in:self)) else { return nil }
            for marker in FolderAnchor.visible.allObjects where marker.window === window {
                if marker.bounds.contains(session.location(in:marker)), marker.isDescendant(of:drop.view ?? self) {
                    return marker.path
                }
            }
            return config.directory
        }
        private func show(_ path:String?) {
            if highlight != path { highlight = path; config.hover(path) }
        }
        func dropInteraction(_ interaction:UIDropInteraction,canHandle session:UIDropSession) -> Bool {
            config.enabled && !session.items.isEmpty && session.items.allSatisfy { item in
                let p = item.itemProvider
                if session.localDragSession != nil && p.suggestedName == nil {
                    return p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                        || DropOffer.directoryType(p) != nil
                }
                return p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                    || DropOffer.directoryType(p) != nil
                    || p.hasItemConformingToTypeIdentifier(UTType.data.identifier)
                    || p.registeredTypeIdentifiers.contains { $0.hasPrefix("dyn.") || $0 == UTType.item.identifier }
                    || (p.suggestedName != nil && !p.registeredTypeIdentifiers.isEmpty)
            }
        }
        func dropInteraction(_ interaction:UIDropInteraction,sessionDidEnter session:UIDropSession) {
            show(destination(session))
        }
        func dropInteraction(_ interaction:UIDropInteraction,sessionDidUpdate session:UIDropSession) -> UIDropProposal {
            let path = destination(session)
            show(path)
            return UIDropProposal(operation:path == nil ? .cancel : .copy)
        }
        func dropInteraction(_ interaction:UIDropInteraction,performDrop session:UIDropSession) {
            defer { show(nil) }
            guard let path = destination(session) else { return }
            _ = config.accept(session.items.map(\.itemProvider),path)
        }
        func dropInteraction(_ interaction:UIDropInteraction,sessionDidExit session:UIDropSession) { show(nil) }
        func dropInteraction(_ interaction:UIDropInteraction,sessionDidEnd session:UIDropSession) { show(nil) }
    }
}

final class FolderAnchor: UIView {
    static let visible = NSHashTable<FolderAnchor>.weakObjects()
    var path = ""
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { Self.visible.add(self) } else { Self.visible.remove(self) }
    }
}

struct FolderDropMarker: UIViewRepresentable {
    let path: String
    func makeUIView(context:Context) -> FolderAnchor {
        let v = FolderAnchor()
        v.isUserInteractionEnabled = false
        return v
    }
    func updateUIView(_ view:FolderAnchor,context:Context) { view.path = path }
}

struct ProjectDropCurtain: View {
    let project: String
    let path: String
    var body: some View {
        if !path.isEmpty {
            HStack(spacing:10) {
                Image(systemName:"folder.badge.plus")
                Text(verbatim:project + "/" + path).font(.callout.weight(.medium))
                    .lineLimit(2).truncationMode(.middle)
            }
            .foregroundColor(.primary).padding(14)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:16))
            .padding(16).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottom)
            .allowsHitTesting(false)
        } else {
            ZStack {
            Rectangle().fill(.ultraThinMaterial).opacity(0.76).ignoresSafeArea()
            RoundedRectangle(cornerRadius:22,style:.continuous)
                .strokeBorder(Color.accentColor,style:StrokeStyle(lineWidth:2,dash:[8,6]))
                .padding(12)
            VStack(spacing:10) {
                Image(systemName:"square.and.arrow.down").font(.system(size:32,weight:.medium)).foregroundColor(.accentColor)
                Text(L10n.tr("Thả để thêm vào dự án","Drop to add to project")).font(.headline)
                Label(path.isEmpty ? project : project + "/" + path,systemImage:"folder")
                    .font(.callout).foregroundColor(.secondary).lineLimit(3).truncationMode(.middle)
            }
            .multilineTextAlignment(.center).foregroundColor(.primary)
            .padding(.horizontal,22).padding(.vertical,18)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:18,style:.continuous))
            .padding(24)
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .allowsHitTesting(false)
        .transition(.opacity)
        }
    }
}
