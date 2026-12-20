import SwiftUI
import UniformTypeIdentifiers

extension ProjectFilesView {
    var libraryMenu: some View {
        Group {
            Button { pickerDestination = directory; importingDirectory = true } label: {
                Label(L10n.tr("Nhập thư mục","Import folder"),systemImage:"folder.badge.plus")
            }
            Button { importing = true } label: { Label(copy("Import"),systemImage:"square.and.arrow.down") }
            Button { openTab(directory) } label: { Label(copy("New tab"),systemImage:"plus.square.on.square") }
            Button { address = directory; modal = .address } label: { Label(copy("Go to folder"),systemImage:"arrow.turn.down.right") }
            Button { modal = .trash } label: { Label(copy("Trash"),systemImage:"trash") }
        }
    }

    var navigationStrip: some View {
        HStack(spacing:0) {
            Button {
                if let previous = back.popLast() { forward.append(directory); visit(previous) }
            } label: { Image(systemName:"chevron.left").frame(width:44,height:44) }
                .disabled(back.isEmpty).accessibilityLabel(copy("Back"))
            Button {
                if let next = forward.popLast() { back.append(directory); visit(next) }
            } label: { Image(systemName:"chevron.right").frame(width:44,height:44) }
                .disabled(forward.isEmpty).accessibilityLabel(copy("Forward"))
            crumbs
            Menu {
                Picker(copy("Filter"),selection:$filter) {
                    ForEach(ProjectFileCatalog.Filter.allCases.filter { !storage || $0 != .folders },id:\.self) { choice in
                        Text(copy(choice.rawValue)).tag(choice)
                    }
                }
                Toggle(copy("Reverse order"),isOn:$reverse).disabled(storage)
            } label: {
                Image(systemName:filter == .any ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    .frame(width:44,height:44)
            }.accessibilityLabel(copy("Filter"))
        }.padding(.horizontal,6)
    }

    @ViewBuilder var tabStrip: some View {
        if tabs.count > 1 {
            ScrollViewReader { proxy in
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:8) {
                        ForEach(tabs.indices,id:\.self) { index in
                            let path = tabs[index]
                            HStack(spacing:0) {
                                Button {
                                    activeTab = index
                                    back = []; forward = []
                                    visit(path)
                                } label: {
                                    Text(path.isEmpty ? workspace.workspaceDisplayName : (path as NSString).lastPathComponent)
                                        .font(.subheadline).lineLimit(1).frame(maxWidth:160,minHeight:44).padding(.leading,12)
                                }.accessibilityLabel(path.isEmpty ? workspace.workspaceDisplayName : path)
                                Button {
                                    guard tabs.indices.contains(index), tabs.count > 1 else { return }
                                    tabs.remove(at:index)
                                    if activeTab > index { activeTab -= 1 }
                                    else if activeTab == index {
                                        activeTab = min(index,tabs.count-1)
                                        back = []; forward = []
                                        visit(tabs[activeTab])
                                    }
                                } label: { Image(systemName:"xmark").font(.caption).frame(width:44,height:44) }
                                .accessibilityLabel(copy("Close"))
                            }
                            .foregroundColor(activeTab == index ? Color.accentColor : .secondary)
                            .background(activeTab == index ? Color.accentColor.opacity(0.1) : Color.clear,in:RoundedRectangle(cornerRadius:10))
                            .id(index)
                        }
                    }.padding(.horizontal,14)
                }.onChange(of:activeTab) { proxy.scrollTo($0,anchor:.center) }
                 .onAppear { proxy.scrollTo(activeTab,anchor:.center) }
            }
        }
        if filter != .any {
            Button { filter = .any; refresh() } label: {
                Label(copy(filter.rawValue),systemImage:"xmark.circle").font(.subheadline).padding(.vertical,6)
            }
        }
    }

    func openTab(_ path:String) {
        tabs.append(path)
        activeTab = tabs.count-1
        back = []; forward = []
        visit(path)
    }

    var addressForm: some View {
        CompatibleNavigationContainer {
            Form {
                Section(workspace.workspaceDisplayName) {
                    TextField("src/docs",text:$address).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(copy("Open")) {
                        let path = address.trimmingCharacters(in:CharacterSet(charactersIn:"/"))
                        afterInspector {
                            do {
                                if !path.isEmpty {
                                    let url = try ProjectFileCatalog.resolve(path,root:root)
                                    guard try ProjectFileCatalog.entry(url,path:path).folder else { throw CocoaError(.fileReadUnknown) }
                                }
                                navigate(path)
                            } catch { failure = error.localizedDescription }
                        }
                    }
                }
            }.navigationTitle(copy("Go to folder")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button(copy("Cancel")) { modal = nil } } }
        }
    }

    func importFiles(_ result:Result<[URL],Error>, destination:String? = nil) {
        perform {
            let urls = try result.get()
            let base = destination ?? directory, project = root
            let targets = try urls.map { url in
                try ProjectFileCatalog.resolve(ProjectImport.availablePath(url.lastPathComponent,parent:base,root:project,folder:url.hasDirectoryPath),root:project)
            }
            guard Set(targets.map { $0.path.lowercased() }).count == urls.count else { throw CocoaError(.fileWriteFileExists) }
            let staged = try await Task.detached(priority:.userInitiated) {
                try ProjectImport.stage(urls)
            }.value
            defer { Task.detached { try? FileManager.default.removeItem(at:staged) } }
            guard current, !workspace.isApplyingAgentCheckpoint else { throw CocoaError(.userCancelled) }
            for (url,target) in zip(urls,targets) {
                guard try ProjectFileCatalog.destination(target.lastPathComponent,in:base,root:project) == target else { throw CocoaError(.fileWriteUnknown) }
                try TextFileTransaction.moveWithoutReplacing(from:staged.appendingPathComponent(url.lastPathComponent),to:target)
            }
            workspace.onFileSavedOrChanged?()
        }
    }

    var trashPanel: some View {
        ProjectTrashPanel(scope:workspace.editorSessionKey,copy:copy) { record, here in
            afterInspector {
                perform {
                    let trash = try ProjectTrash(scope:workspace.editorSessionKey)
                    try trash.restore(record,root:root,into:here ? directory : nil)
                    workspace.onFileSavedOrChanged?()
                }
            }
        }
    }
}

private struct ProjectTrashPanel: View {
    let scope:String
    let copy:(String)->String
    let restore:(ProjectTrash.Record,Bool)->Void
    @Environment(\.dismiss) var dismiss
    @State private var records:[ProjectTrash.Record] = []
    @State private var pending:[ProjectTrash.Record] = []
    @State private var failure:String?
    @State private var busy = true

    var body:some View {
        CompatibleNavigationContainer {
            List {
                if busy { ProgressView() }
                if let failure { Text(failure).foregroundColor(.red) }
                if records.isEmpty && !busy { Text(copy("Empty folder")).foregroundColor(.secondary) }
                ForEach(records) { row in
                    Menu {
                        Button(copy("Restore")) { restore(row,false) }
                        Button(copy("Restore here")) { restore(row,true) }
                        Button(copy("Delete permanently"),role:.destructive) { pending = [row] }
                    } label: {
                        HStack {
                            VStack(alignment:.leading,spacing:6) {
                                Text(row.path).foregroundColor(.primary)
                                Text(row.date.formatted()).font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            Image(systemName:"ellipsis.circle")
                        }
                    }
                }
                if !records.isEmpty { Button(copy("Empty trash"),role:.destructive) { pending = records } }
            }.disabled(busy).navigationTitle(copy("Trash"))
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button(copy("Done")) { dismiss() } } }
                .task { await load([]) }
                .confirmationDialog(copy("Delete permanently")+" (\(pending.count))",isPresented:Binding(
                    get:{ !pending.isEmpty },set:{ if !$0 { pending = [] } }
                ),titleVisibility:.visible,presenting:pending) { chosen in
                    Button(copy("Delete"),role:.destructive) { Task { await load(chosen) } }
                }
        }
    }

    @MainActor func load(_ deleting:[ProjectTrash.Record]) async {
        busy = true
        failure = nil
        let key = scope
        do {
            records = try await Task.detached {
                let trash = try ProjectTrash(scope:key)
                for record in deleting { try trash.purge(record) }
                return try trash.list()
            }.value
        } catch { failure = error.localizedDescription }
        busy = false
    }
}
