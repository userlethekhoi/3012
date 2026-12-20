import SwiftUI

extension ProjectFilesView {
    func unpackPanel(_ item:ProjectEntry) -> some View {
        ProjectArchiveForm(item:item,copy:copy) { name,password in
            modal = nil
            perform {
                let base = root, parent = directory
                _ = try ProjectFileCatalog.destination(name,in:parent,root:base)
                let job = ArchiveWork()
                transfer.archiveJob = job
                defer { transfer.archiveJob = nil }
                let stage:URL
                do {
                    stage = try await Task.detached(priority:.userInitiated) {
                        try ProjectUnpack.stage(item,root:base,password:password,work:job)
                    }.value
                } catch let reason as ProjectProtectedArchive.Failure {
                    guard current else { return }
                    switch reason {
                    case .invalid: failure = copy("Archive invalid")
                    case .unsupported: failure = copy("Unsupported archive")
                    case .missingPart: failure = copy("Missing volume")
                    case .invalidPart: failure = copy("Invalid volume")
                    }
                    return
                }
                defer { Task.detached { try? FileManager.default.removeItem(at:stage) } }
                guard current, !workspace.isApplyingAgentCheckpoint else { throw CocoaError(.userCancelled) }
                let target = try ProjectFileCatalog.destination(name,in:parent,root:base)
                try job.beginCommit()
                try TextFileTransaction.moveWithoutReplacing(from:stage,to:target)
                workspace.onFileSavedOrChanged?()
            }
        }
    }

    func sqlPanel(_ item:ProjectEntry) -> some View {
        ProjectSQLPanel(root:root,item:item,copy:copy) { url,name in
            guard current, !workspace.isApplyingAgentCheckpoint else { throw CocoaError(.userCancelled) }
            let parent = (item.path as NSString).deletingLastPathComponent
            let target = try ProjectFileCatalog.destination(name,in:parent,root:root)
            try TextFileTransaction.moveWithoutReplacing(from:url,to:target)
            workspace.onFileSavedOrChanged?()
            workspace.reloadTree()
            transfer.generation &+= 1
            modal = nil
        }
    }
}

private struct ProjectArchiveForm: View {
    let item:ProjectEntry
    let copy:(String)->String
    let extract:(String,String)->Void
    @Environment(\.dismiss) var dismiss
    @State private var password = ""
    @State private var name = ""
    @State private var initialized = false
    var body:some View {
        CompatibleNavigationContainer {
            Form {
                if item.isRAR {
                    Section {
                        Label(item.name,systemImage:"doc.zipper").font(.subheadline).textSelection(.enabled)
                        Text(copy("RAR volumes")).foregroundColor(.secondary).font(.footnote)
                        Text(".part01.rar   .part02.rar   …\n.rar   .r00   .r01   …").font(.caption.monospaced()).foregroundColor(.secondary)
                    }
                }
                Section(item.isRAR ? copy("New folder") : item.name) {
                    TextField(copy("New folder"),text:$name).autocorrectionDisabled().textInputAutocapitalization(.never)
                    SecureField(copy("Password (optional)"),text:$password)
                }
                Section {
                    Button(copy("Extract")) {
                        extract(name.trimmingCharacters(in:.whitespacesAndNewlines),password)
                        password = ""
                    }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || name.contains("/") || name.contains("\\"))
                } footer: { Text("ZIP · RAR · 7z  /  8 GiB") }
            }.navigationTitle(copy("Extract"))
                .onAppear {
                    guard !initialized else { return }
                    initialized = true
                    name = item.unpackName
                }
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button(copy("Cancel")) { dismiss() } } }
        }
    }
}

private struct ProjectSQLPanel:View {
    let root:URL
    let item:ProjectEntry
    let copy:(String)->String
    let save:(URL,String)throws -> Void
    @Environment(\.dismiss) var dismiss
    @State private var database:URL?
    @State private var sql = "SELECT name, sql FROM sqlite_master WHERE type='table'"
    @State private var output:ProjectSQL.Result?
    @State private var errorText:String?
    @State private var busy = false
    @State private var confirm = false
    @State private var filename = ""
    @State private var dirty = false
    @State private var discard = false

    var body:some View {
        CompatibleNavigationContainer {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    Label(copy("Working copy"),systemImage:"doc.on.doc").font(.subheadline)
                    Text(item.name).font(.caption).foregroundColor(.secondary)
                    if dirty {
                        TextField(copy("Name"),text:$filename).textFieldStyle(.roundedBorder).autocorrectionDisabled()
                        Button(copy("Save a copy")) { publish() }.buttonStyle(.borderedProminent)
                            .disabled(database == nil || busy || filename.isEmpty)
                    }
                    TextEditor(text:$sql).disabled(busy).font(.system(.footnote,design:.monospaced))
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .frame(minHeight:140).padding(6).overlay(RoundedRectangle(cornerRadius:10).stroke(Color.secondary.opacity(0.35)))
                    ScrollView(.horizontal,showsIndicators:false) {
                        HStack {
                            Button("SELECT") { run(false) }.buttonStyle(.borderedProminent)
                            Button("INSERT / UPDATE / DELETE") { confirm = true }.buttonStyle(.bordered)
                        }.disabled(database == nil || busy)
                    }
                    if busy { ProgressView() }
                    if let errorText { Text(errorText).font(.caption).foregroundColor(.red) }
                    if let result = output {
                        Text("\(result.rows.count)\(result.more ? "+" : "") / 250  ·  Δ \(result.changes)").font(.caption)
                        ScrollView(.horizontal) {
                            LazyVStack(alignment:.leading,spacing:8) {
                                cells(result.columns).font(.caption.bold())
                                ForEach(result.rows.indices,id:\.self) { i in cells(result.rows[i]) }
                            }
                        }.font(.caption.monospaced()).textSelection(.enabled)
                    }
                }.padding()
            }.navigationTitle("SQLite").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) {
                    Button(copy("Close")) { if dirty { discard = true } else { dismiss() } }.disabled(busy)
                } }
                .confirmationDialog(copy("Working copy"),isPresented:$confirm,titleVisibility:.visible) {
                    Button(copy("Apply")) { run(true) }
                } message: { Text(sql) }
                .alert(copy("Discard changes"),isPresented:$discard) {
                    Button(copy("Discard changes"),role:.destructive) { dismiss() }
                    Button(copy("Cancel"),role:.cancel) {}
                }
                .task {
                    filename = (item.name as NSString).deletingPathExtension + " 2." + item.ext
                    let entry = item, base = root
                    busy = true
                    do {
                        let url = try await Task.detached {
                            try ProjectSQL.snapshot(ProjectFileCatalog.checked(entry,root:base))
                        }.value
                        if Task.isCancelled { try? FileManager.default.removeItem(at:url); return }
                        database = url
                        run(false)
                    } catch { busy = false; errorText = error.localizedDescription }
                }
                .onDisappear { if let database { try? FileManager.default.removeItem(at:database) } }
        }.interactiveDismissDisabled(dirty || busy)
    }

    func publish() {
        guard let database else { return }
        do {
            let filename = self.filename.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !filename.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
            let ext = (filename as NSString).pathExtension.lowercased()
            let name = ["db","sqlite","sqlite3"].contains(ext) ? filename : filename + "." + item.ext
            try save(database,name)
            self.database = nil
        } catch { errorText = error.localizedDescription }
    }

    func cells(_ fields:[String]) -> some View {
        HStack(alignment:.top) {
            ForEach(fields.indices,id:\.self) { i in Text(fields[i]).frame(width:155,alignment:.leading) }
        }
    }

    func run(_ edit:Bool) {
        guard let url = database else { return }
        let query = sql
        busy = true; errorText = nil; output = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                output = try await Task.detached { try ProjectSQL.run(url,sql:query,edit:edit) }.value
                if edit { dirty = true }
            } catch { errorText = error.localizedDescription }
        }
    }
}
