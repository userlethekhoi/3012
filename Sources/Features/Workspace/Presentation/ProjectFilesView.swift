import SwiftUI
import UniformTypeIdentifiers

struct ProjectFilesView: View {
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences
    @ObservedObject var vault: BiometricVaultService
    let timeline: FileTimelineAndArchiveService
    let ssh: SSHWorkspaceService
    let root: URL
    let epoch: UInt64
    let openEditor: () -> Void
    let pickFolder: () -> Void
    @Environment(\.dismiss) var dismiss
    @Environment(\.dynamicTypeSize) var typeSize
    @AppStorage("3012.projectFiles.grid") var grid = false
    @AppStorage("3012.projectFiles.hidden") var hidden = false
    @State var tabs = [""]
    @State var activeTab = 0
    @State var back:[String] = []
    @State var forward:[String] = []
    @State var importing = false
    @State var importingDirectory = false
    @State var retryDestination: String?
    @State var pickerDestination: String?
    @State private var dropPath: String?
    @State private var importedName: String?
    @State var address = ""
    @State var filter = ProjectFileCatalog.Filter.any
    @State var reverse = false
    @State var directory = ""
    @State var query = ""
    @State var order = ProjectFileCatalog.Order.name
    @State var storage = false
    @State var page = ProjectFileCatalog.Page()
    @State var selection = Set<String>()
    @State var selecting = false
    @ObservedObject var transfer:ProjectTransfer
    var clipboard:[ProjectEntry] {
        get { transfer.items }
        nonmutating set { transfer.items = newValue }
    }
    var moving:Bool {
        get { transfer.move }
        nonmutating set { transfer.move = newValue }
    }
    @State var pins: [String] = []
    @State var focus: ProjectEntry?
    @State var modal: Modal?
    @State var prompt: Prompt?
    @State var deleting: [ProjectEntry] = []
    @State var failure: String?
    @State var loading = true
    var busy:Bool {
        get { transfer.working }
        nonmutating set { transfer.working = newValue }
    }
    @State var revision = 0

    enum Modal: Identifiable {
        case inspector(ProjectEntry), hex(ProjectEntry), preview(URL), sftp, address, trash, smb(ProjectEntry?), dav(String), sql(ProjectEntry), unpack(ProjectEntry)
        var id: String { String(describing: self) }
    }
    enum Prompt: Identifiable {
        case file, folder, batch([ProjectEntry]), rename(ProjectEntry), archive([ProjectEntry]), duplicate(ProjectEntry)
        var id: String { String(describing: self) }
    }

    var current: Bool { workspace.projectEpoch == epoch && workspace.rootURL == root && !vault.isLocked }
    var pinKey: String { "3012.files.favorites." + workspace.editorSessionKey }
    var folderName: String { directory.isEmpty ? workspace.workspaceDisplayName : (directory as NSString).lastPathComponent }
    var selected: [ProjectEntry] { page.entries.filter { selection.contains($0.path) } }
    func refresh() { revision &+= 1 }
    func navigate(_ path: String) {
        if directory != path {
            back = Array((back + [directory]).suffix(64))
            forward = []
        }
        visit(path)
    }
    func visit(_ path:String) {
        tabs[activeTab] = path
        filter = .any
        directory = path
        query = ""
        storage = false
        refresh()
    }

    var body: some View {
        CompatibleNavigationContainer {
            GeometryReader { geo in
                let wide = geo.size.width >= 760 && !typeSize.isAccessibilitySize
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        search
                        navigationStrip
                        tabStrip
                        if !storage {
                            Button { importing = true } label: {
                                HStack(spacing:8) {
                                    Image(systemName: importedName == nil || dropPath != nil ? "tray.and.arrow.down" : "checkmark.circle")
                                    Text(dropPath == nil ? (importedName ?? L10n.tr("Thả tệp tại đây hoặc chọn từ Tệp", "Drop here or choose from Files")) : copy("Import"))
                                        .lineLimit(2).multilineTextAlignment(.leading)
                                    Spacer(minLength:2)
                                    Text(dropPath.flatMap { $0.isEmpty ? nil : ($0 as NSString).lastPathComponent } ?? folderName)
                                        .lineLimit(1).truncationMode(.middle).foregroundColor(.secondary)
                                }
                                .font(.caption.weight(.medium)).padding(.horizontal,12)
                                .frame(minHeight:44).background(Color.accentColor.opacity(dropPath == nil ? 0.055 : 0.18))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        Divider()
                        if storage { storageHeader }
                        if page.limited { Text(copy("Partial results")).font(.caption).foregroundColor(.orange) }
                        if loading {
                            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if page.entries.isEmpty {
                            VStack(spacing: 12) {
                                Image(systemName: query.isEmpty ? "folder" : "magnifyingglass").font(.largeTitle)
                                Text(query.isEmpty && filter == .any ? copy("Empty folder") : copy("No results"))
                                Button(copy("Refresh")) { refresh() }
                            }.foregroundColor(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else { browser(wide: wide) }
                        Divider()
                        footer
                    }
                    .frame(maxWidth: .infinity)
                    if wide {
                        Divider()
                        ScrollView {
                            if let item = focus { inspector(item) }
                            else {
                                VStack(spacing: 12) {
                                    Image(systemName: "folder").font(.largeTitle)
                                    Text(folderName).font(.headline)
                                    Text(copy("Select an item")).foregroundColor(.secondary)
                                }.padding(.top, 80)
                            }
                        }.frame(width: min(390,geo.size.width * 0.38))
                            .background(Color(uiColor: .secondarySystemBackground))
                    }
                }
            }
            .navigationTitle(storage ? copy("Storage") : folderName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(copy("Close")) { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .primaryAction) {
                    HStack(spacing: 4) {
                        Button { selecting.toggle(); selection.removeAll() } label: {
                            Image(systemName: selecting ? "checkmark.circle.fill" : "checkmark.circle").frame(width:44,height:44)
                        }.accessibilityLabel(copy("Select"))
                        menu
                    }.disabled(busy)
                }
            }
            .disabled(busy || !current)
            .overlay { if busy && transfer.archiveJob == nil { ProgressView().padding(18).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) } }
            .overlay {
                if let dropPath, current, !busy {
                    ProjectDropCurtain(project:root.lastPathComponent,path:dropPath)
                }
            }
            .onAppear { pins = UserDefaults.standard.stringArray(forKey: pinKey) ?? [] }
            .onChange(of: workspace.projectEpoch) { _ in dismiss() }
            .onChange(of: workspace.rootURL) { _ in dismiss() }
            .onChange(of: current) { if !$0 { transfer.archiveJob?.cancel(); modal = nil; prompt = nil; dismiss() } }
            .background(NativeFileDrop(enabled: current && !busy && !storage && modal == nil && prompt == nil,
                                       directory:directory,hover:{ dropPath = $0 },accept:receiveDrop))
            .onChange(of:directory) { _ in importedName = nil; dropPath = nil }
            .background {
                Color.clear.fileImporter(isPresented:$importingDirectory,allowedContentTypes:[.folder],allowsMultipleSelection:false) { result in
                    let destination = pickerDestination
                    pickerDestination = nil
                    importFiles(result, destination:destination)
                }
            }
            .fileImporter(isPresented:$importing,allowedContentTypes:[.data,.folder],allowsMultipleSelection:true,onCompletion:{ importFiles($0) })
            .onChange(of: filter) { _ in refresh() }
            .onChange(of: reverse) { _ in refresh() }
            .onChange(of: transfer.generation) { _ in
                pins = UserDefaults.standard.stringArray(forKey:pinKey) ?? []
                refresh()
            }
            .onChange(of: hidden) { _ in refresh() }
            .onChange(of: order) { _ in refresh() }
            .onChange(of: query) { _ in refresh() }
            .task(id: revision) { await readPage() }
            .sheet(item: $modal) { route in
                switch route {
                case .inspector(let item):
                    CompatibleNavigationContainer {
                        ScrollView { inspector(item) }
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(copy("Done")) { modal = nil } } }
                    }
                case .hex(let item):
                    HexAndAssetStudioSheet(workspace: workspace, preferences: preferences, initialRelativePath: item.path)
                case .smb(let item):
                    ProjectSMBPanel(root:root,folder:directory,upload:item,copy:copy,current:{ current && !workspace.isApplyingAgentCheckpoint }) {
                        workspace.reloadTree()
                        workspace.onFileSavedOrChanged?()
                        transfer.generation &+= 1
                    }
                case .dav(let path):
                    ProjectDAVPanel(root:root,folder:path,copy:copy) {
                        workspace.reloadTree()
                        workspace.onFileSavedOrChanged?()
                        transfer.generation &+= 1
                    }
                case .sql(let item): sqlPanel(item)
                case .unpack(let item): unpackPanel(item)
                case .address: addressForm
                case .trash: trashPanel
                case .sftp: DevOpsCloudStudioSheet(workspace: workspace, sshService: ssh, initialTab: 4)
                case .preview(let url): ProjectPreviewSheet(url: url, close: copy("Close"))
                }
            }
            .sheet(item: $prompt) { request in
                if case .batch(let items) = request {
                    ProjectBatchRename(items:items,copy:copy) { renameBatch(items,names:$0) }
                } else { namePrompt(request) }
            }
            .alert(copy("Files"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                if let destination = retryDestination {
                    Button(L10n.tr("Chọn thư mục","Choose folder")) {
                        failure = nil
                        retryDestination = nil
                        pickerDestination = destination
                        importingDirectory = true
                    }
                }
                Button("OK") { failure = nil; retryDestination = nil }
            } message: { Text(failure ?? "") }
            .confirmationDialog(copy("Move to trash") + " (\(deleting.count))", isPresented: Binding(
                get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }
            ), titleVisibility: .visible, presenting: deleting) { snapshot in
                Button(copy("Move to trash"), role: .destructive) { remove(snapshot) }
                Button(copy("Cancel"), role: .cancel) { deleting = [] }
            } message: { snapshot in Text(snapshot.prefix(5).map(\.name).joined(separator: "\n") + "\n" + copy("Includes folder contents")) }
        }
        .interactiveDismissDisabled(busy)
    }

    var search: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField(copy("Search this folder"), text: $query)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }
                    .accessibilityLabel(copy("Clear"))
            }
        }.padding(.horizontal, 12).frame(minHeight: 42)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 14)
    }

    var crumbs: some View {
        let parts = directory.split(separator: "/").map(String.init)
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    Button { navigate("") } label: { Label(workspace.workspaceDisplayName, systemImage: "house") }
                    ForEach(parts.indices, id: \.self) { i in
                        Image(systemName: "chevron.right").font(.caption2).foregroundColor(.secondary)
                        Button(parts[i]) { navigate(parts.prefix(i+1).joined(separator: "/")) }.id(i)
                    }
                }.font(.subheadline).frame(minHeight: 46).padding(.horizontal, 16)
            }.onChange(of: directory) { _ in if !parts.isEmpty { proxy.scrollTo(parts.count-1, anchor: .trailing) } }
        }
    }

    var menu: some View {
        Menu {
            Button { prompt = .file } label: { Label(copy("New file"), systemImage: "doc.badge.plus") }
            Button { prompt = .folder } label: { Label(copy("New folder"), systemImage: "folder.badge.plus") }
            Button { transfer.split.toggle() } label: {
                Label(copy(transfer.split ? "One pane" : "Two panes"),systemImage:transfer.split ? "rectangle" : "rectangle.split.2x1")
            }
            libraryMenu
            Button { dismiss(); pickFolder() } label: { Label(copy("Open folder"),systemImage: "folder") }
            Menu {
                Button { modal = .sftp } label: { Label("SFTP",systemImage:"server.rack") }
                Button { modal = .smb(nil) } label: { Label("SMB",systemImage:"externaldrive.connected.to.line.below") }
                Button { modal = .dav(directory) } label: { Label("WebDAV",systemImage:"wifi") }.disabled(directory.isEmpty)
            } label: { Label(copy("Network"),systemImage:"network") }
            Divider()
            if !directory.isEmpty {
                Button { pin(directory) } label: { Label(copy(pins.contains(directory) ? "Unpin" : "Pin"), systemImage: "pin") }
            }
            if !pins.isEmpty {
                Menu(copy("Favorites")) {
                    ForEach(pins,id:\.self) { path in
                        Button(path) { navigate(path) }
                    }
                }
            }
            Button { storage.toggle(); if storage && filter == .folders { filter = .any }; refresh() } label: { Label(copy(storage ? "Files" : "Storage"),systemImage:"chart.bar") }
            Button { grid.toggle() } label: { Label(copy(grid ? "List" : "Grid"),systemImage:grid ? "list.bullet" : "square.grid.2x2") }
            Toggle(copy("Show hidden files"),isOn:$hidden)
            Picker(copy("Sort"),selection:$order) {
                Text(copy("Name")).tag(ProjectFileCatalog.Order.name)
                Text(copy("Modified")).tag(ProjectFileCatalog.Order.date)
                Text(copy("Size")).tag(ProjectFileCatalog.Order.size)
                Text(copy("Type")).tag(ProjectFileCatalog.Order.kind)
            }
            Button { refresh() } label: { Label(copy("Refresh"),systemImage:"arrow.clockwise") }
        } label: { Image(systemName:"ellipsis.circle").frame(width:44,height:44).accessibilityLabel(copy("Actions")) }
    }

    var storageHeader: some View {
        VStack(alignment:.leading,spacing:6) {
            Text(ByteCountFormatter.string(fromByteCount: page.bytes,countStyle:.file)).font(.title2.bold())
            Text("\(page.files) · " + copy("Largest files first")).font(.caption).foregroundColor(.secondary)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,16).padding(.vertical,10)
    }

    @ViewBuilder func browser(wide: Bool) -> some View {
        let tiles = grid && !storage && !typeSize.isAccessibilitySize
        ScrollView {
            LazyVGrid(columns:[tiles ? GridItem(.adaptive(minimum:110),spacing:10) : GridItem(.flexible())],spacing:tiles ? 10 : 0) {
                ForEach(page.entries) { item in
                    HStack(spacing: 0) {
                        Button {
                            if selecting { toggle(item) }
                            else if item.folder { navigate(item.path) }
                            else if item.ext == "3105" {
                                guard let source = try? ProjectFileCatalog.checked(item,root:root) else { refresh(); return }
                                workspace.openFile(at:source)
                                dismiss()
                                openEditor()
                            }
                            else if wide { focus = item }
                            else { modal = .inspector(item) }
                        } label: { cell(item,tiles:tiles) }.buttonStyle(.plain)
                        if !tiles && !selecting {
                            Button { if wide { focus = item } else { modal = .inspector(item) } } label: {
                                Image(systemName: "info.circle").frame(width:44,height:44)
                            }.accessibilityLabel(copy("Details"))
                        }
                    }.background(focus == item ? Color.accentColor.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                    .background { if item.folder { FolderDropMarker(path:item.path).frame(maxWidth: .infinity, maxHeight: .infinity) } }
                    .overlay(RoundedRectangle(cornerRadius:10).stroke(item.folder && dropPath == item.path ? Color.accentColor : .clear,lineWidth:2).allowsHitTesting(false))
                    .contextMenu { actions(item) }
                }
            }.padding(.horizontal,12).padding(.vertical,6)
        }.id(directory)
    }

    func cell(_ item: ProjectEntry, tiles: Bool) -> some View {
        let marked = selection.contains(item.path)
        return VStack(spacing: 6) {
            HStack(spacing: 12) {
                if selecting && !tiles { Image(systemName: marked ? "checkmark.circle.fill" : "circle").foregroundColor(.accentColor) }
                if !tiles { icon(item).font(.title2).frame(width:32) }
                VStack(alignment: tiles ? .center : .leading,spacing:5) {
                    if tiles { icon(item).font(.system(size:40)).frame(height:55) }
                    Text(item.name).font(.subheadline.weight(.medium)).lineLimit(typeSize.isAccessibilitySize ? nil : (tiles ? 3 : 2)).truncationMode(.middle).fixedSize(horizontal:false,vertical:true)
                    if !query.isEmpty || storage || filter != .any {
                        Text(item.path).lineLimit(2).truncationMode(.middle).fixedSize(horizontal:false,vertical:true).font(.caption).foregroundColor(.secondary)
                    }
                    HStack(spacing:6) {
                        if !item.folder { Text(item.size) }
                        if !tiles && !typeSize.isAccessibilitySize { Text(item.modified,style:.date) }
                    }.foregroundColor(.secondary).font(.caption).lineLimit(1)
                    if storage {
                        ProgressView(value:Double(item.bytes),total:Double(max(1,page.bytes)))
                    }
                }.frame(maxWidth:.infinity,alignment:tiles ? .center : .leading)
            }.padding(.vertical,10).padding(.horizontal,6)
            if !tiles { Divider() }
        }.contentShape(Rectangle())
        .overlay(alignment:.topTrailing) {
            if tiles && selecting { Image(systemName: marked ? "checkmark.circle.fill" : "circle").foregroundColor(.accentColor) }
        }
    }

    func icon(_ item:ProjectEntry) -> some View {
        let type = UTType(filenameExtension:item.ext)
        let symbol = item.folder ? "folder.fill" : (item.isRAR || ["zip","7z","tar","gz","ipa"].contains(item.ext)) ? "doc.zipper" :
            type?.conforms(to:.image) == true ? "photo" : type?.conforms(to:.sourceCode) == true ? "chevron.left.forwardslash.chevron.right" : "doc"
        return Image(systemName:symbol).foregroundColor(item.folder ? Color.accentColor : Color.secondary)
    }
}

extension ProjectFilesView {
    func receiveDrop(_ providers:[NSItemProvider], _ folder:String) -> Bool {
        guard current, !busy, !storage, !providers.isEmpty,
              providers.count <= WorkspaceDropImportPolicy.maxBatchDropFiles else { return false }
        let offers = providers.map(DropOffer.init)
        importedName = nil
        perform {
            var skipped = 0
            for offer in offers {
                guard current, !workspace.isApplyingAgentCheckpoint else { return }
                var iterator = offer.copies.makeAsyncIterator()
                let copy = await iterator.next()
                let path: String
                do {
                    path = try await WorkspaceFileDropImporter.importRaw(offer.provider,parent:folder,root:root,prepared:copy) {
                        current && !workspace.isApplyingAgentCheckpoint
                    }
                } catch {
                    if current, (error as? CocoaError)?.code == .fileReadNoPermission {
                        retryDestination = folder
                        failure = L10n.tr("Không đọc được mục đã thả. Chọn thư mục từ Tệp để cấp quyền. Các mục được bảo vệ vẫn bị chặn.", "Cannot read this drop. Choose the folder in Files to grant access. Protected items remain blocked.")
                        return
                    }
                    throw error
                }
                workspace.onFileSavedOrChanged?()
                skipped += copy?.skipped ?? 0
                importedName = path
                if query != "" { query = "" }
                filter = .any
            }
            if skipped > 0 {
                failure = L10n.tr("Đã nhập. Bỏ qua mục được bảo vệ", "Imported. Skipped protected items") + " (\(skipped))"
            }
        }
        return true
    }
}
