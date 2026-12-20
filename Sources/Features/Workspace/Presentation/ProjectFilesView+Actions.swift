import SwiftUI
import UniformTypeIdentifiers

extension ProjectFilesView {
    var footer: some View {
        ScrollView(.horizontal, showsIndicators:false) {
            HStack(spacing:14) {
                if selecting {
                    Button(copy("All")) {
                        selection = selection.count == page.entries.count ? [] : Set(page.entries.map(\.path))
                    }
                    Text("\(selection.count)").monospacedDigit().accessibilityLabel(copy("Select") + " · \(selection.count)")
                    Menu {
                        Button(copy("Copy")) { collect(selected,move:false) }
                        Button(copy("Move")) { collect(selected,move:true) }
                        Button(copy("Rename")) { prompt = .batch(selected) }
                        Button("ZIP") { prompt = .archive(selected) }
                        Button(role:.destructive) { deleting = selected } label: { Text(copy("Delete")) }
                    } label: {
                        Label(copy("Actions"),systemImage:"ellipsis.circle").frame(minHeight:44)
                    }.disabled(selection.isEmpty)
                } else if !clipboard.isEmpty {
                    Button { paste() } label: {
                        Label(copy(moving ? "Move here" : "Paste") + " (\(clipboard.count))",systemImage:"doc.on.clipboard")
                    }
                    Button(copy("Cancel")) { clipboard.removeAll() }
                } else {
                    Button { navigate((directory as NSString).deletingLastPathComponent) } label: {
                        Label(copy("Up"),systemImage:"arrow.up")
                    }.disabled(directory.isEmpty)
                    Text("\(page.entries.count) · " + ByteCountFormatter.string(fromByteCount:page.bytes,countStyle:.file))
                        .foregroundColor(.secondary)
                    Button { prompt = .folder } label: { Image(systemName:"folder.badge.plus").frame(width:44,height:44) }.accessibilityLabel(copy("New folder"))
                    Button { prompt = .file } label: { Image(systemName:"doc.badge.plus").frame(width:44,height:44) }.accessibilityLabel(copy("New file"))
                }
            }.padding(.horizontal,16).font(.subheadline).frame(minHeight:54)
        }
    }

    func toggle(_ item:ProjectEntry) {
        if !selection.insert(item.path).inserted { selection.remove(item.path) }
    }
    func pin(_ path:String) {
        if pins.contains(path) { pins.removeAll { $0 == path } } else { pins.append(path) }
        UserDefaults.standard.set(pins,forKey:pinKey)
    }
    func collect(_ items:[ProjectEntry],move:Bool) {
        clipboard = items
        moving = move
        selecting = false
        selection.removeAll()
    }

    @MainActor func readPage() async {
        let path = directory, term = query, rootURL = root
        let rule = filter, descending = reverse
        let show = hidden, analysis = storage, sort = order, generation = revision
        loading = true
        selection.removeAll()
        focus = nil
        defer { if revision == generation { loading = false } }
        do {
            if !term.isEmpty { try await Task.sleep(nanoseconds:220_000_000) }
            let job = Task.detached(priority:.userInitiated) {
                try ProjectFileCatalog.list(root:rootURL,directory:path,query:term,hidden:show,storage:analysis,order:sort,filter:rule,reverse:descending)
            }
            let next = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
            guard current, generation == revision, !Task.isCancelled else { return }
            page = next
        } catch {
            guard current, generation == revision, !Task.isCancelled else { return }
            page = .init()
            if !path.isEmpty && !FileManager.default.fileExists(atPath:rootURL.appendingPathComponent(path).path) {
                visit("")
                return
            }
            failure = error.localizedDescription
        }
    }

    func perform(_ operation:@escaping @MainActor () async throws -> Void) {
        guard current, !busy else { return }
        busy = true
        Task { @MainActor in
            defer {
                busy = false
                if current {
                    selecting = false
                    workspace.reloadTree()
                    transfer.generation &+= 1
                }
            }
            guard await workspace.awaitBaseline(epoch), current else { return }
            do { try await operation() }
            catch is CancellationError { return }
            catch { if current { failure = error.localizedDescription } }
        }
    }

    func updatePins(_ item: ProjectEntry, to target: String?) {
        guard item.folder else { return }
        func updated(_ path:String) -> String? {
            if path == item.path || path.hasPrefix(item.path + "/") {
                return target.map { $0 + String(path.dropFirst(item.path.count)) }
            }
            return path
        }
        tabs = tabs.map { updated($0) ?? "" }
        back = back.compactMap(updated)
        forward = forward.compactMap(updated)
        pins = pins.compactMap { path in
            guard path == item.path || path.hasPrefix(item.path + "/") else { return path }
            return target.map { $0 + String(path.dropFirst(item.path.count)) }
        }
        UserDefaults.standard.set(pins,forKey:pinKey)
    }

    @MainActor func prepareMutation(_ items: [ProjectEntry]) async throws {
        guard await workspace.saveAllTabsAsync(allowed:{ current }), current else { throw CocoaError(.fileWriteUnknown) }
        let base = root
        try await Task.detached(priority:.userInitiated) {
            try ProjectFileCatalog.validateMutation(items, root:base)
        }.value
        guard current, !workspace.isApplyingAgentCheckpoint else { throw CocoaError(.userCancelled) }
    }

    func remove(_ items:[ProjectEntry]) {
        perform {
            try await prepareMutation(items)
            let trash = try ProjectTrash(scope:workspace.editorSessionKey)
            for item in items {
                let url = try ProjectFileCatalog.checked(item,root:root)
                guard workspace.deleteItem(at:url,trash:trash) else { throw CocoaError(.fileWriteUnknown) }
                updatePins(item,to:nil)
            }
        }
    }

    func paste() {
        let items = clipboard
        let transfer = moving
        perform {
            if transfer {
                guard Set(items.map { $0.name.lowercased() }).count == items.count,
                      !items.contains(where: { $0.folder && (directory == $0.path || directory.hasPrefix($0.path + "/")) })
                else { throw CocoaError(.fileWriteFileExists) }
                try await prepareMutation(items)
                for item in items {
                    _ = try ProjectFileCatalog.checked(item,root:root)
                    _ = try ProjectFileCatalog.destination(item.name,in:directory,root:root)
                }
                let parent = directory.isEmpty ? root : try ProjectFileCatalog.resolve(directory,root:root)
                for item in items {
                    let source = try ProjectFileCatalog.checked(item,root:root)
                    guard workspace.renameItem(at:source,to:item.name, destinationFolder:parent) else { throw CocoaError(.fileWriteUnknown) }
                    updatePins(item,to:try ProjectFileCatalog.child(item.name,in:directory))
                }
            } else {
                try await transferCopies(items,archive:nil,duplicate:nil)
            }
            clipboard.removeAll()
        }
    }

    @MainActor func transferCopies(_ items:[ProjectEntry], archive:String?, duplicate:String?) async throws {
        let rootURL = root
        guard await workspace.saveAllTabsAsync(allowed:{ current }), current else { throw CocoaError(.fileWriteUnknown) }
        let base = directory
        let names = archive.map { [$0] } ?? items.map { duplicate ?? $0.name }
        guard Set(names.map { $0.lowercased() }).count == names.count else { throw CocoaError(.fileWriteFileExists) }
        let targets = try names.map { try ProjectFileCatalog.destination($0,in:base,root:rootURL) }
        let staged = try await Task.detached(priority:.userInitiated) {
            try ProjectFileCatalog.stage(items,root:rootURL,archive:archive != nil)
        }.value
        defer { Task.detached(priority:.utility) { try? FileManager.default.removeItem(at:staged) } }
        guard current, !workspace.isApplyingAgentCheckpoint else { throw CocoaError(.userCancelled) }
        for (i,target) in targets.enumerated() {
            let source = archive != nil ? staged.appendingPathComponent("packed.zip") :
                staged.appendingPathComponent("payload").appendingPathComponent(items[i].name)
            guard try ProjectFileCatalog.destination(names[i],in:base,root:rootURL) == target else { throw CocoaError(.fileWriteUnknown) }
            try TextFileTransaction.moveWithoutReplacing(from:source,to:target)
        }
        workspace.onFileSavedOrChanged?()
    }

    func namePrompt(_ request: Prompt) -> some View {
        let initial: String
        switch request {
        case .rename(let item): initial = item.name
        case .duplicate(let item):
            let stem = (item.name as NSString).deletingPathExtension
            initial = stem + " 2" + (item.ext.isEmpty ? "" : "." + (item.name as NSString).pathExtension)
        case .archive: initial = folderName + ".zip"
        default: initial = ""
        }
        return ProjectNameForm(title:copy("Name"),cancel:copy("Cancel"),done:copy("Done"),value:initial) { raw in
            prompt = nil
            perform {
                let name = raw.trimmingCharacters(in:.whitespacesAndNewlines)
                let parent = directory.isEmpty ? root : try ProjectFileCatalog.resolve(directory,root:root)
                _ = try ProjectFileCatalog.resolve(ProjectFileCatalog.child(name,in:directory),root:root)
                switch request {
                case .batch: return
                case .file, .folder:
                    let url = try ProjectFileCatalog.destination(name,in:directory,root:root)
                    if case .file = request {
                        guard workspace.createFile(named:name,in:parent) != nil else { throw CocoaError(.fileWriteUnknown) }
                    } else {
                        workspace.createFolder(named:name,in:parent)
                        guard FileManager.default.fileExists(atPath:url.path) else { throw CocoaError(.fileWriteUnknown) }
                    }
                case .rename(let item):
                    try await prepareMutation([item])
                    let newPath = try ProjectFileCatalog.child(name,in:(item.path as NSString).deletingLastPathComponent)
                    _ = try ProjectFileCatalog.resolve(newPath,root:root)
                    let url = try ProjectFileCatalog.checked(item,root:root)
                    guard workspace.renameItem(at:url,to:name) else { throw CocoaError(.fileWriteUnknown) }
                    updatePins(item,to:newPath)
                case .archive(let items):
                    try await transferCopies(items,archive:name.lowercased().hasSuffix(".zip") ? name : name+".zip",duplicate:nil)
                case .duplicate(let item):
                    try await transferCopies([item],archive:nil,duplicate:name)
                }
            }
        }
    }

    func afterInspector(_ body:@escaping @MainActor () -> Void) {
        if modal == nil { body(); return }
        modal = nil
        DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { if current { body() } }
    }

    @ViewBuilder func actions(_ item:ProjectEntry) -> some View {
        if item.folder {
            Button { afterInspector { navigate(item.path) } } label: { Label(copy("Open"),systemImage:"folder") }
            Button { afterInspector { openTab(item.path) } } label: { Label(copy("New tab"),systemImage:"plus.square.on.square") }
            Button { afterInspector { modal = .dav(item.path) } } label: { Label("WebDAV",systemImage:"wifi") }
            Button { pin(item.path) } label: { Label(copy(pins.contains(item.path) ? "Unpin":"Pin"),systemImage:"pin") }
        } else {
            fileActions(item)
        }
        Divider()
        Button { afterInspector { collect([item],move:false) } } label: { Label(copy("Copy"),systemImage:"doc.on.doc") }
        Button { afterInspector { collect([item],move:true) } } label: { Label(copy("Move"),systemImage:"folder") }
        Button { afterInspector { prompt = .duplicate(item) } } label: { Label(copy("Duplicate"),systemImage:"plus.square.on.square") }
        Button { afterInspector { prompt = .rename(item) } } label: { Label(copy("Rename"),systemImage:"pencil") }
        Button { afterInspector { prompt = .archive([item]) } } label: { Label(copy("Compress"),systemImage:"doc.zipper") }
        Button { UIPasteboard.general.string = item.path } label: { Label(copy("Copy path"),systemImage:"link") }
        Button(role:.destructive) { afterInspector { deleting = [item] } } label: { Label(copy("Delete"),systemImage:"trash") }
    }

    @ViewBuilder func fileActions(_ item:ProjectEntry) -> some View {
        if let url = try? ProjectFileCatalog.checked(item,root:root) {
            if ["db","sqlite","sqlite3"].contains(item.ext) {
                Button { afterInspector { modal = .sql(item) } } label: { Label("SQLite · SQL",systemImage:"tablecells") }
            }
            if item.isRAR || ["zip","7z"].contains(item.ext) {
                Button { afterInspector { modal = .unpack(item) } } label: { Label(item.ext == "zip" ? copy("Custom extract") : copy("Extract"),systemImage:"lock.open") }
            }
            if item.ext == "zip" {
                Button { afterInspector {
                    perform {
                        let job = ArchiveWork()
                        transfer.archiveJob = job
                        defer { transfer.archiveJob = nil }
                        let source = try ProjectFileCatalog.checked(item,root:root)
                        if await timeline.extractZipInPlaceAsync(from:source,work:job) == nil {
                            try job.check()
                            if current { failure = timeline.archiveStatusMessage }
                        }
                    }
                } } label: { Label(copy("Extract"),systemImage:"archivebox") }
            } else if !item.isRAR && !["7z","db","sqlite","sqlite3","plist","pdf","jpg","jpeg","png","mov","mp4","ipa","dylib","gif","heic","mp3","webp"].contains(item.ext) {
                Button {
                    afterInspector {
                        guard let valid = try? ProjectFileCatalog.checked(item,root:root) else { refresh(); return }
                        workspace.openFile(at:valid)
                        dismiss()
                        openEditor()
                    }
                } label: { Label(copy("Open in editor"),systemImage:"chevron.left.forwardslash.chevron.right") }
            }
            if ProjectPreviewSheet.supports(url) {
                Button { afterInspector { modal = .preview(url) } } label: { Label(copy("Preview"),systemImage:"eye") }
            }
            Button {
                afterInspector {
                    if item.ext == "3105", let source = try? ProjectFileCatalog.checked(item,root:root) {
                        workspace.openFile(at:source)
                        dismiss()
                        openEditor()
                    } else { modal = .hex(item) }
                }
            } label: { Label("Hex Studio",systemImage:"number") }
            Button { afterInspector { modal = .smb(item) } } label: { Label("SMB · " + copy("Upload"),systemImage:"square.and.arrow.up") }
            CompatibleFileShareButton(item:url) { Label(copy("Share"),systemImage:"square.and.arrow.up") }
        }
    }
}

private struct ProjectNameForm: View {
    let title:String
    let cancel:String
    let done:String
    @State var value:String
    let submit:(String)->Void
    @Environment(\.dismiss) var dismiss
    var body:some View {
        CompatibleNavigationContainer {
            Form { TextField(title,text:$value).autocorrectionDisabled().textInputAutocapitalization(.never) }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button(cancel) { dismiss() } }
                    ToolbarItem(placement:.confirmationAction) {
                        Button(done) { submit(value) }.disabled(value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    }
                }
        }
    }
}
