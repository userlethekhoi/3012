import SwiftUI

struct BinaryPageView: View {
    let url: URL
    let palette: IDEColorPalette
    let workspace: WorkspaceManager
    @State private var offset = 0
    @State private var searching = false
    @State private var query = ""
    @State private var format = BinaryPage.Format.utf8
    @State private var hit: Range<Int>?
    @State private var searchTask: Task<Void,Never>?
    @State private var token = UUID()
    @State private var notice: String?
    @State private var jump = ""
    @State private var page: BinaryPage?
    @State private var failure: String?
    @State private var invalid = false
    @State private var editing: HexSelection?
    @State private var savedCopy: String?
    @State private var refresh = 0
    @AppStorage("3012.hex.zoom") private var zoom = 12.0
    @GestureState private var magnification: CGFloat = 1
    @FocusState private var focus: Bool
    private var fontSize: CGFloat { min(28,max(9,CGFloat(zoom)*magnification)) }

    var body: some View {
        VStack(spacing: 0) {
            controls
            if searching { searchBar }
            if let failure {
                Text(failure).font(.callout).padding()
                Button(L10n.tr("Thử lại","Retry")) { refresh += 1 }
            } else if let page {
                HStack {
                    Label("Hex · ASCII",systemImage:"pencil")
                    Spacer(minLength:4)
                    Text(verbatim:"\(page.total == 0 ? 0 : offset + 1)–\(offset + page.bytes.count) / \(page.total) B")
                        .multilineTextAlignment(.trailing)
                }.font(.caption.monospacedDigit()).padding(.horizontal,12).padding(.vertical,6)
                if let savedCopy {
                    HStack {
                        Image(systemName:"checkmark.circle")
                        Text(verbatim:savedCopy).font(.caption).lineLimit(2).truncationMode(.middle)
                        Spacer()
                        Button { self.savedCopy = nil } label: { Image(systemName:"xmark").frame(width:36,height:36) }
                    }.padding(.horizontal,10)
                }
                GeometryReader { geo in
                    let columns = geo.size.width >= 640 ? 16 : 8
                    ScrollView([.horizontal,.vertical]) {
                        LazyVStack(alignment:.leading,spacing:0) {
                            ForEach(0..<((page.bytes.count + columns - 1) / columns), id:\.self) { i in
                                byteRow(page, start:i*columns, columns:columns)
                            }
                        }.padding(.horizontal,8)
                    }
                    .id(page.offset)
                    .simultaneousGesture(MagnificationGesture()
                        .updating($magnification) { value,state,_ in state = value }
                        .onEnded { zoom = min(28,max(9,zoom*Double($0))) })
                }
            } else { ProgressView().padding() }
            Spacer(minLength:0)
        }
        .foregroundColor(Color(hex:palette.foreground))
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        .background(Color(hex:palette.editorBackground))
        .onDisappear { resetSearch() }
        .onChange(of:query) { _ in resetSearch() }
        .onChange(of:format) { _ in resetSearch() }
        .task(id:"\(url.path)-\(offset)-\(refresh)") {
            let start = offset, source = url
            failure = nil
            page = nil
            let result = await Task.detached { Result { try BinaryPage.read(source,offset:start) } }.value
            guard !Task.isCancelled else { return }
            do { page = try result.get() } catch { failure = error.localizedDescription }
        }
        .sheet(item:$editing) { selection in
            HexEditSheet(selection:selection, workspace:workspace) { backup in
                resetSearch()
                savedCopy = backup
                refresh += 1
            }
        }
    }

    private func resetSearch() {
        token = UUID()
        searchTask?.cancel()
        searchTask = nil
        hit = nil
        notice = nil
    }

    private func find(_ backwards:Bool) {
        guard let page, let bytes = format.encode(query) else { return }
        let pivot = hit.map { $0.lowerBound + (backwards ? 0 : 1) } ?? offset
        let source = url
        let id = UUID()
        token = id
        searchTask?.cancel()
        notice = nil
        searchTask = Task { @MainActor in
            let worker = Task.detached(priority:.userInitiated) {
                try page.find(source,pattern:bytes,from:pivot,backwards:backwards)
            }
            defer { if id == token { searchTask = nil } }
            do {
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                guard token == id, !Task.isCancelled else { return }
                if let result {
                    hit = result..<(result+bytes.count)
                    offset = result
                    jump = ""
                } else {
                    hit = nil
                    notice = L10n.tr("Không có kết quả","No results")
                }
            } catch {
                if token == id { notice = error.localizedDescription }
            }
        }
    }

    private var searchBar: some View {
        VStack(alignment:.leading,spacing:2) {
            HStack(spacing:0) {
                Menu {
                    Picker("",selection:$format) {
                        ForEach(BinaryPage.Format.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }
                } label: { Text(format.rawValue).font(.caption).frame(minHeight:44) }
                TextField(L10n.tr("Tìm kiếm","Search"),text:$query)
                    .textInputAutocapitalization(.never).disableAutocorrection(true)
                    .padding(.horizontal,8).submitLabel(.search).onSubmit { find(false) }
                if searchTask != nil {
                    Button { resetSearch() } label: { Image(systemName:"stop.circle").frame(width:44,height:44) }
                } else {
                    Group {
                        Button { find(true) } label: { Image(systemName:"chevron.up").frame(width:42,height:44) }
                        Button { find(false) } label: { Image(systemName:"chevron.down").frame(width:42,height:44) }
                    }.disabled(format.encode(query) == nil || page == nil)
                }
            }
            if let notice { Text(notice).font(.footnote) }
            if !query.isEmpty && format.encode(query) == nil {
                Text(L10n.tr("Dữ liệu không hợp lệ hoặc vượt 4096 byte","Invalid input or over 4096 bytes")).font(.footnote)
            }
            if let hit, let page, page.offset == hit.lowerBound,
               let bytes = format.encode(query), page.bytes.starts(with:bytes) {
                Button {
                    editing = HexSelection(url:url,page:page,index:0,epoch:workspace.projectEpoch,
                                           format:format,original:query)
                } label: {
                    Label(L10n.tr("Sửa kết quả","Edit match"),systemImage:"pencil")
                    Text(verbatim:String(format:"0x%08llX · %d B",Int64(hit.lowerBound),hit.count))
                }.font(.callout).frame(minHeight:40)
            }
        }.padding(.horizontal,12)
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Button { searching.toggle(); resetSearch() } label: {
                Image(systemName:searching ? "xmark" : "magnifyingglass").frame(width:42,height:44)
            }
            Button { resetSearch(); offset = max(0,offset - BinaryPage.length) } label: {
                Image(systemName: "chevron.left").frame(width:44,height:44)
            }.disabled(offset == 0)
            TextField("0x" + String(format:"%08llX",Int64(offset)),text:$jump)
                .font(.callout.monospaced()).focused($focus)
                .textInputAutocapitalization(.never).disableAutocorrection(true)
                .foregroundColor(invalid ? .red : Color(hex:palette.foreground))
                .onChange(of:jump) { _ in invalid = false }
                .onSubmit(go).submitLabel(.go)
            Button(action:go) { Image(systemName:"arrow.turn.down.left").frame(width:44,height:44) }
                .disabled(jump.isEmpty)
            Menu {
                Button { zoom = min(28,zoom+1) } label: { Label("A+",systemImage:"plus.magnifyingglass") }
                Button { zoom = max(9,zoom-1) } label: { Label("A−",systemImage:"minus.magnifyingglass") }
                Button("100%") { zoom = 12 }
            } label: { Text("\(Int(zoom))pt").font(.caption.monospacedDigit()).frame(width:44,height:44) }
            Button { resetSearch(); offset += BinaryPage.length } label: {
                Image(systemName: "chevron.right").frame(width:44,height:44)
            }.disabled((page?.total ?? 0) - offset <= BinaryPage.length)
        }.background(Color(hex:palette.headerBackground))
    }

    private func byteRow(_ page: BinaryPage,start:Int,columns:Int) -> some View {
        let row = page.row(start,columns:columns)
        return HStack(spacing:6) {
            Text(verbatim:row.address).foregroundColor(Color(hex:palette.accent))
            HStack(spacing:0) {
                ForEach(start..<min(start+columns,page.bytes.count),id:\.self) { index in
                    Button {
                        focus = false
                        editing = HexSelection(url:url,page:page,index:index,epoch:workspace.projectEpoch)
                    } label: {
                        Text(verbatim:String(format:"%02X",page.bytes[index]))
                            .frame(width:fontSize*1.85,height:max(27,fontSize*1.7))
                            .background(hit?.contains(page.offset+index) == true ? Color.orange.opacity(0.4) : Color.clear)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.frame(width:CGFloat(columns)*fontSize*1.85,alignment:.leading)
            Button {
                focus = false
                editing = HexSelection(url:url,page:page,index:start,epoch:workspace.projectEpoch,format:.utf8)
            } label: {
                Text(verbatim:row.ascii).foregroundColor(Color(hex:palette.string)).frame(minHeight:27)
            }.buttonStyle(.plain)
        }.font(.system(size:fontSize,design:.monospaced)).fixedSize()
    }

    private func go() {
        let s = jump.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        guard let n = Int(s.hasPrefix("0x") ? String(s.dropFirst(2)) : s,radix:16),
              n >= 0, n < (page?.total ?? 0) else { invalid = true; return }
        invalid = false
        focus = false
        resetSearch()
        offset = n
        jump = ""
    }
}

private struct HexSelection: Identifiable {
    let id = UUID()
    let url: URL
    let page: BinaryPage
    let index: Int
    let epoch: UInt64
    var format: BinaryPage.Format = .hex
    var original: String? = nil
}

private struct HexEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appInteractions) private var interactions
    let selection: HexSelection
    let workspace: WorkspaceManager
    let saved: (String) -> Void
    @State private var bytes: [UInt8]
    @State private var index: Int
    @State private var input = ""
    @State private var mode: BinaryPage.Format
    @State private var undo = [(Int,[UInt8])]()
    @State private var busy = false
    @State private var error: String?
    @State private var discard = false

    init(selection:HexSelection,workspace:WorkspaceManager,saved:@escaping (String)->Void) {
        self.selection = selection
        self.workspace = workspace
        self.saved = saved
        _bytes = State(initialValue:selection.page.bytes)
        _index = State(initialValue:selection.index)
        _mode = State(initialValue:selection.format)
        _input = State(initialValue:selection.original ?? "")
    }

    private var parsed: [UInt8]? {
        guard let patch = mode.encode(input),patch.count <= bytes.count-index, requiredCount == nil || requiredCount == patch.count else { return nil }
        return patch
    }
    private var requiredCount: Int? { selection.original.flatMap { selection.format.encode($0)?.count } }
    private var dirty: Bool { bytes != selection.page.bytes || input != (selection.original ?? "") }
    private var canSave: Bool {
        guard !input.isEmpty else { return bytes != selection.page.bytes }
        guard let parsed else { return false }
        var scratch = bytes
        scratch.replaceSubrange(index..<index+parsed.count,with:parsed)
        return scratch != selection.page.bytes
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    HStack {
                        Button { index -= 1 } label: { Image(systemName:"chevron.left").frame(width:36,height:44) }
                            .disabled(requiredCount != nil || index == 0 || !input.isEmpty)
                        Spacer()
                        Text(verbatim:String(format:"0x%08llX  ·  %02X",Int64(selection.page.offset+index),bytes[index]))
                            .font(.body.monospaced())
                        Spacer()
                        Button { index += 1 } label: { Image(systemName:"chevron.right").frame(width:36,height:44) }
                            .disabled(requiredCount != nil || index+1 >= bytes.count || !input.isEmpty)
                    }.buttonStyle(.borderless)
                    Picker("",selection:$mode) {
                        ForEach(BinaryPage.Format.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).disabled(!input.isEmpty || requiredCount != nil)
                    TextField(mode == .hex ? "00 FF A1 …" : mode.rawValue, text:$input)
                        .disableAutocorrection(true).textInputAutocapitalization(.never)
                        .font(.body.monospaced())
                    if let count = requiredCount {
                        Text(L10n.tr("Giữ nguyên số byte","Keep the same byte count") + " · " + String(mode.encode(input)?.count ?? 0) + " / " + String(count))
                            .foregroundColor(parsed == nil ? .orange : .secondary)
                    } else if mode != .hex && !input.isEmpty {
                        let count = mode.encode(input)?.count ?? 0
                        Text(verbatim:String(count) + " B · " + (mode.decode(Array(bytes.dropFirst(index).prefix(count))) ?? "…") + " → " + input)
                            .font(.footnote.monospaced())
                        if parsed == nil { Text(L10n.tr("Dữ liệu không hợp lệ hoặc vượt 4096 byte","Invalid input or over 4096 bytes")).foregroundColor(.red) }
                    } else if !input.isEmpty && parsed == nil {
                        Text(L10n.tr("Nhập từng cặp 00–FF trong phạm vi trang.", "Enter pairs from 00 to FF within this page."))
                            .font(.footnote).foregroundColor(.red)
                    }
                    HStack {
                        if requiredCount == nil { Button(L10n.tr("Áp dụng","Apply")) { apply() }.disabled(parsed == nil) }
                        Spacer()
                        Button(L10n.tr("Hoàn tác","Undo")) {
                            if let original = selection.original { input = original; return }
                            if !input.isEmpty { input = ""; return }
                            if let last = undo.popLast() { index = last.0; bytes = last.1 }
                        }.disabled(undo.isEmpty && input == (selection.original ?? ""))
                    }.buttonStyle(.borderless)
                } footer: {
                    Text(L10n.tr("Ghi đè byte trong bản ở dự án. Khi lưu, bản gốc được giữ cạnh tệp dưới dạng .bak.", "Overwrite bytes in the project copy. Saving keeps the original beside it as a .bak file."))
                }
                Section {
                    let start = max(0,index-8)
                    let end = min(bytes.count,index+16)
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:38))],spacing:2) {
                        ForEach(start..<end,id:\.self) { i in
                            Button { index = i } label: {
                                Text(verbatim:String(format:"%02X",bytes[i])).font(.body.monospaced())
                                    .frame(width:38,height:40)
                                    .foregroundColor(bytes[i] == selection.page.bytes[i] ? .primary : .orange)
                                    .background(Color.accentColor.opacity(i == index ? 0.25 : 0),in:RoundedRectangle(cornerRadius:7))
                            }.buttonStyle(.plain).disabled(requiredCount != nil || !input.isEmpty)
                        }
                    }
                }
                if let error { Text(error).foregroundColor(.red) }
                if busy { ProgressView() }
            }
            .disabled(busy)
            .navigationTitle(selection.url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button(L10n.tr("Hủy","Cancel")) { if dirty { discard = true } else { dismiss() } }.disabled(busy)
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button(L10n.tr("Lưu","Save")) { save() }.disabled(!canSave || busy)
                }
            }
            .confirmationDialog(L10n.tr("Hủy","Cancel"),isPresented:$discard) {
                Button(L10n.tr("Bỏ thay đổi","Discard changes"),role:.destructive) { dismiss() }
            }
        }.navigationViewStyle(.stack).interactiveDismissDisabled(dirty || busy)
    }

    private func apply() {
        guard let patch = parsed else { return }
        if undo.count >= 64 { undo.removeFirst() }
        undo.append((index,bytes))
        bytes.replaceSubrange(index..<index+patch.count,with:patch)
        index = min(bytes.count-1,index+patch.count)
        input = ""
    }

    private func save() {
        guard !busy, canSave else { return }
        apply()
        busy = true
        error = nil
        let patch = bytes, target = selection.url, page = selection.page
        Task { @MainActor in
            defer { busy = false }
            do {
                guard await workspace.awaitBaseline(selection.epoch), !interactions.isLocked(),
                      let path = workspace.relativePathIfInsideRoot(target),
                      WorkspaceManager.canonicalPath(try ProjectFileCatalog.resolve(path,root:workspace.rootURL)) == WorkspaceManager.canonicalPath(target),
                      !workspace.openTabs.contains(where: { $0.fileURL == target && $0.isDirty }) else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                let edit = try await Task.detached(priority:.userInitiated) {
                    try page.stage(target,replacement:patch)
                }.value
                do {
                    guard workspace.projectEpoch == selection.epoch, !workspace.isApplyingAgentCheckpoint,
                          !interactions.isLocked(), WorkspaceManager.canonicalPath(try ProjectFileCatalog.resolve(path,root:workspace.rootURL)) == WorkspaceManager.canonicalPath(target) else {
                        throw CocoaError(.userCancelled)
                    }
                    try edit.commit()
                } catch { edit.discard(); throw error }
                workspace.reloadTree()
                workspace.onFileSavedOrChanged?()
                saved(edit.backup.lastPathComponent)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
