import SwiftUI
import CryptoKit

struct LargeFileOptions: View {
    @AppStorage("3012.large.limit") var limit = 10
    @AppStorage("3012.large.auto") var automatic = false
    @AppStorage("3012.large.highlight") var highlight = true
    @AppStorage("3012.large.backup") var backup = true
    static func effective(_ mb: Int) -> Int {
        let ram = ProcessInfo.processInfo.physicalMemory
        let auto = ram >= 7_000_000_000 ? 20 : ram >= 4_000_000_000 ? 10 : 5
        return ([2,5,10,20,50].contains(mb) ? mb : auto) * LargeTextDocument.mib
    }
    var body: some View {
        Form {
            Section {
                Picker(L10n.tr("Mở toàn bộ", "Full editor"), selection:$limit) {
                    Text("Auto · \(Self.effective(0) / LargeTextDocument.mib) MiB").tag(0)
                    ForEach([2,5,10,20,50],id:\.self) { n in Text("\(n) MiB").tag(n) }
                }
                Toggle(L10n.tr("Tự mở tệp trong giới hạn", "Automatically open files within the limit"),isOn:$automatic)
                Toggle(L10n.tr("Tô màu cú pháp đến 10 MiB", "Syntax highlighting up to 10 MiB"),isOn:$highlight)
                Toggle(L10n.tr("Giữ bản sao trước lần lưu gần nhất", "Keep a copy before the last save"),isOn:$backup)
            } footer: {
                Text(L10n.tr("Trên giới hạn, hãy sửa từng vùng 256 KiB. Tệp trên 200 MiB chỉ xem. Dùng chế độ theo vùng nếu máy ít RAM.", "Above the limit, edit in 256 KiB pages. Files over 200 MiB are read-only. Use pages when memory is limited."))
            }
        }.navigationTitle(L10n.tr("Tệp lớn","Large files"))
    }
}

struct LargeFileBar: View {
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences
    let tab: OpenTab
    @AppStorage("3012.large.limit") private var limit = 10
    @AppStorage("3012.large.auto") private var automatic = false
    @State private var show = false
    @State private var paged = false
    @State private var options = false
    @State private var opening = false
    @Environment(\.appInteractions) private var interactions
    @State private var size: Int?

    private func openInEditor() {
        guard !opening else { return }
        let epoch = workspace.projectEpoch
        let url = tab.fileURL
        let session = tab.editorSessionID
        let cap = min(10 * LargeTextDocument.mib,LargeFileOptions.effective(limit))
        opening = true
        Task { @MainActor in
            defer { opening = false }
            do {
                let doc = try await Task.detached(priority:.userInitiated) {
                    guard let rev = try LargeTextDocument.Revision.read(url), rev.size <= cap else {
                        throw CocoaError(.fileReadTooLarge)
                    }
                    return try LargeTextDocument.load(url,revision:rev,full:true)
                }.value
                guard !interactions.isLocked(), workspace.projectEpoch == epoch,
                      !workspace.isApplyingAgentCheckpoint, workspace.activeTabID == tab.id,
                      let i = workspace.openTabs.firstIndex(where: { $0.editorSessionID == session }),
                      workspace.openTabs[i].isReadOnlyLargeFile, !workspace.openTabs[i].isBinaryPreview,
                      !workspace.openTabs[i].requiresDiskReview, !workspace.openTabs[i].isDirty,
                      try LargeTextDocument.Revision.read(url) == doc.revision else { return }
                workspace.openTabs[i] = OpenTab(fileURL:url,content:doc.text,languageOverride:tab.languageOverride,isPinned:tab.isPinned)
                workspace.statusBannerMessage = nil
            } catch {
                if workspace.projectEpoch == epoch { workspace.statusBannerMessage = error.localizedDescription }
            }
        }
    }

    var body: some View {
        HStack(spacing:12) {
            Image(systemName:"doc.text.magnifyingglass").foregroundColor(.secondary)
            if let size {
                Text(String(format:"%.2f MiB",Double(size)/1048576)).font(.caption.monospacedDigit()).lineLimit(1)
            }
            Spacer(minLength:0)
            if let size, size <= LargeFileOptions.effective(limit) {
                if size <= 10 * LargeTextDocument.mib {
                    Button { openInEditor() } label: {
                        if opening { ProgressView() } else { Label(L10n.tr("Sửa trực tiếp","Edit in place"),systemImage:"pencil") }
                    }.disabled(opening)
                } else {
                    Button(L10n.tr("Chỉnh sửa","Edit")) { paged = false; show = true }
                }
            }
            Button(L10n.tr("Theo vùng","Pages")) { paged = true; show = true }
            Menu {
                Button(L10n.tr("Mở toàn bộ","Full editor")) { paged = false; show = true }
                    .disabled((size ?? Int.max) > LargeFileOptions.effective(limit))
                Button(L10n.tr("Tệp lớn","Large files")) { options = true }
            } label: {
                Image(systemName:"slider.horizontal.3").frame(width:40,height:44)
            }.accessibilityLabel(L10n.tr("Tệp lớn","Large files"))
        }
        .font(.subheadline.weight(.medium)).padding(.leading,14).padding(.trailing,4)
        .background(Color.primary.opacity(0.04))
        .task(id:tab.editorSessionID) {
            let url = tab.fileURL
            let value = await Task.detached { try? TextFileTransaction.Revision.read(url)?.size }.value
            guard !Task.isCancelled else { return }
            size = value
            if automatic, let value, value <= LargeFileOptions.effective(limit) {
                paged = false
                show = true
            }
        }
        .sheet(isPresented:$options) {
            NavigationView {
                LargeFileOptions().toolbar { Button(L10n.tr("Đóng","Close")) { options = false } }
            }.navigationViewStyle(.stack)
        }
        .fullScreenCover(isPresented:$show) {
            LargeFileEditor(workspace:workspace,preferences:preferences,tab:tab,paged:paged,limit:LargeFileOptions.effective(limit))
        }
    }
}

private struct LargeDraft: Codable, Sendable {
    let offset: Int
    let length: Int
    let paged: Bool
    let inode: UInt64
    let modified: Date
    let size: Int
    let text: String
    func matches(_ revision: LargeTextDocument.Revision) -> Bool {
        revision.inode == inode && revision.modified == modified && revision.size == size
    }
}

private struct LargeFileEditor: View {
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences
    @ObservedObject private var vault = BiometricVaultService.shared
    let tab: OpenTab
    let paged: Bool
    let limit: Int
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("3012.large.highlight") private var highlight = true
    @AppStorage("3012.large.backup") private var backup = true
    @State private var document: LargeTextDocument?
    @State private var content = ""
    @State private var dirty = false
    @State private var busy = false
    @State private var progress = 0.0
    @State private var task: Task<Void,Never>?
    @State private var draftTask: Task<Void,Never>?
    @State private var error = ""
    @State private var query = ""
    @State private var matchCase = false
    @State private var searchFrom = 0
    @State private var selection: SelectRangeRequest?
    @State private var confirmClose = false
    @State private var share: URL?
    @State private var hasBackup = false
    @State private var generation = UUID()
    nonisolated private static let drafts = DispatchQueue(label:"3012.large.draft",qos:.utility)

    private var valid: Bool {
        !vault.isLocked && !workspace.isApplyingAgentCheckpoint &&
        workspace.openTabs.contains { $0.editorSessionID == tab.editorSessionID && $0.fileURL == tab.fileURL && $0.isReadOnlyLargeFile && !$0.requiresDiskReview }
    }
    private var storage: URL {
        let key = SHA256.hash(data:Data(tab.fileURL.standardizedFileURL.path.utf8)).map { String(format:"%02x",$0) }.joined()
        return FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("LargeText",isDirectory:true).appendingPathComponent(key,isDirectory:true)
    }
    private var backupURL: URL { storage.appendingPathComponent(tab.fileURL.lastPathComponent + ".bak") }
    private var draftURL: URL { storage.appendingPathComponent("draft.plist") }

    var body: some View {
        NavigationView {
            VStack(spacing:0) {
                if !vault.isLocked {
                    if let doc = document {
                        controls(doc)
                        Divider()
                        editor(doc)
                            .id(generation)
                    }
                    if !error.isEmpty {
                        Text(error).font(.footnote).foregroundColor(.orange).padding(8)
                    }
                    if busy {
                        VStack {
                            ProgressView(value:progress)
                            Button(L10n.tr("Hủy","Cancel")) { task?.cancel() }
                        }.padding()
                    }
                    if document == nil { Spacer() }
                }
            }
            .navigationTitle(tab.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button(L10n.tr("Đóng","Close")) {
                        if dirty { confirmClose = true } else { dismiss() }
                    }.disabled(busy)
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button(L10n.tr("Lưu","Save")) { save() }.disabled(!dirty || busy || !valid)
                }
            }
            .confirmationDialog(L10n.tr("Đóng khi chưa lưu?", "Close without saving?"),isPresented:$confirmClose,titleVisibility:.visible) {
                Button(L10n.tr("Bỏ thay đổi","Discard changes"),role:.destructive) { clearDraft(); dismiss() }
                Button(L10n.tr("Hủy","Cancel"),role:.cancel) {}
            }
            .onAppear { if document == nil && !busy { load(initial:true) } }
            .onChange(of:phase) { if $0 != .active { queueDraft(immediate:true) } }
            .onChange(of:vault.isLocked) { locked in
                if locked { task?.cancel(); queueDraft(immediate:true); dismiss() }
            }
            .onDisappear { task?.cancel(); if dirty { queueDraft(immediate:true) } }
            .sheet(isPresented:Binding(get:{ share != nil },set:{ if !$0 { share = nil } })) {
                if let share { LargeBackupShare(url:share) }
            }
        }.navigationViewStyle(.stack)
    }

    private func controls(_ doc: LargeTextDocument) -> some View {
        VStack(spacing:6) {
            HStack {
                if doc.paged {
                    Button { load(endingAt:doc.range.lowerBound) } label: {
                        Image(systemName:"chevron.left").frame(width:40,height:40)
                    }.disabled(dirty || doc.range.lowerBound == 0)
                }
                Text("\(doc.range.lowerBound)–\(doc.range.upperBound) / \(doc.revision.size) B")
                    .font(.caption.monospacedDigit()).minimumScaleFactor(0.75).lineLimit(1)
                if dirty { Circle().fill(Color.orange).frame(width:6,height:6) }
                Spacer(minLength:0)
                if hasBackup {
                    Button { share = backupURL } label: { Image(systemName:"square.and.arrow.up").frame(width:40,height:40) }
                        .accessibilityLabel("Backup")
                }
                if doc.paged {
                    Button { load(offset:doc.range.upperBound) } label: {
                        Image(systemName:"chevron.right").frame(width:40,height:40)
                    }.disabled(dirty || doc.range.upperBound >= doc.revision.size)
                }
            }
            HStack {
                TextField(L10n.tr("Tìm trong tệp hoặc #dòng","Find in file or #line"),text:$query)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of:query) { _ in searchFrom = 0 }.onSubmit { search() }
                Button { matchCase.toggle(); searchFrom = 0 } label: {
                    Text("Aa").foregroundColor(matchCase ? Color.accentColor : Color.secondary)
                        .frame(width:40,height:44)
                }.accessibilityLabel(L10n.tr("Phân biệt hoa thường","Match case"))
                Button { search() } label: { Image(systemName:"magnifyingglass").frame(width:44,height:44) }
            }
            .padding(.leading,10).background(Color.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:10))
            .disabled(dirty)
            if dirty { Text(L10n.tr("Lưu để tìm kiếm hoặc đổi vùng.", "Save before searching or changing pages.")).font(.caption).foregroundColor(.secondary) }
        }.padding(.horizontal,12).padding(.bottom,6).disabled(busy)
    }

    private func editor(_ doc: LargeTextDocument) -> some View {
        RunestoneEditorView(fileURL:tab.fileURL,text:content,
            language:highlight && !doc.paged && doc.revision.size <= 10 * LargeTextDocument.mib ? tab.language : .plainText,
            preferences:preferences,isEditable:doc.writable && valid && !busy,
            selectRangeRequest:selection,onTextChange:{ text,_ in
                guard !busy && valid && doc.writable else { return }
                content = text
                dirty = true
                queueDraft(immediate:false)
            },onSelectionChange:{ _ in },onToggleAI:{})
    }

    private func queueDraft(immediate: Bool) {
        guard dirty, let doc = document else { return }
        draftTask?.cancel()
        let draft = LargeDraft(offset:doc.range.lowerBound,length:doc.range.count,paged:doc.paged,
                               inode:doc.revision.inode,modified:doc.revision.modified,size:doc.revision.size,text:content)
        let target = draftURL
        func enqueue() {
            Self.drafts.async {
                do {
                    let encoder = PropertyListEncoder()
                    encoder.outputFormat = .binary
                    try encoder.encode(draft).write(to:target, options:[.atomic,.completeFileProtection])
                } catch {
                    DispatchQueue.main.async { self.error = error.localizedDescription }
                }
            }
        }
        if immediate { enqueue() }
        else {
            draftTask = Task { @MainActor in
                do { try await Task.sleep(nanoseconds:900_000_000) } catch { return }
                enqueue()
            }
        }
    }

    private func clearDraft() {
        dirty = false
        draftTask?.cancel()
        let target = draftURL
        Self.drafts.async { try? FileManager.default.removeItem(at:target) }
    }

    private func search() {
        guard !busy, !dirty, !query.isEmpty else { return }
        load(find:query)
    }

    private func load(initial: Bool = false, offset: Int = 0, endingAt: Int? = nil, find: String? = nil) {
        guard valid && !busy && !dirty else { return }
        busy = true
        progress = 0
        error = ""
        let url = tab.fileURL, old = document, directory = storage, draftPath = draftURL, backupPath = backupURL
        let sensitive = matchCase, start = searchFrom, usePages = paged, cap = limit
        task = Task { @MainActor in
            defer { busy = false }
            let update: LargeTextDocument.Progress = { value in
                DispatchQueue.main.async { progress = value }
            }
            let worker = Task.detached(priority:.userInitiated) { () throws -> (LargeTextDocument,LargeDraft?,Int?,Bool) in
                guard let rev = try LargeTextDocument.Revision.read(url), old == nil || rev == old?.revision else { throw TextFileTransaction.Failure.conflict }
                let fm = FileManager.default
                try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.complete])
                var resume: LargeDraft?
                if initial {
                    try Self.drafts.sync {
                        if fm.fileExists(atPath:draftPath.path) {
                            let data = try Data(contentsOf:draftPath)
                            let draft = try PropertyListDecoder().decode(LargeDraft.self,from:data)
                            if draft.matches(rev) { resume = draft }
                            else { try fm.moveItem(at:draftPath,to:directory.appendingPathComponent(UUID().uuidString + ".stale")) }
                        }
                    }
                }
                let pages = resume?.paged ?? (old?.paged ?? usePages)
                if !pages && rev.size > cap && resume == nil { throw CocoaError(.fileReadTooLarge) }
                var target = resume?.offset ?? offset
                var found: Int?
                if let find {
                    let number = find.hasPrefix("#") ? Int(find.dropFirst()) : nil
                    found = try LargeTextDocument.locate(url,revision:rev,query:find,from:number == nil ? start : 0,line:number,matchCase:sensitive)
                    if found == nil && start > 0 { found = try LargeTextDocument.locate(url,revision:rev,query:find,matchCase:sensitive) }
                    guard let found else { throw CocoaError(.fileNoSuchFile) }
                    target = pages ? found : 0
                }
                let doc = try LargeTextDocument.load(url,revision:rev,full:!pages,offset:target,endingAt:endingAt,progress:update)
                guard resume == nil || resume?.length == doc.range.count else { throw TextFileTransaction.Failure.conflict }
                return (doc,resume,found,fm.fileExists(atPath:backupPath.path))
            }
            do {
                let (doc,resume,found,copy) = try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
                try Task.checkCancellation()
                guard valid else { return }
                document = doc
                content = resume?.text ?? doc.text
                dirty = resume != nil
                hasBackup = copy
                selection = nil
                generation = UUID()
                if let found, let find {
                    let line = find.hasPrefix("#") && Int(find.dropFirst()) != nil
                    searchFrom = min(doc.revision.size,found + find.utf8.count)
                    let location = String(decoding:doc.text.utf8.prefix(found - doc.range.lowerBound),as:UTF8.self).utf16.count
                    selection = SelectRangeRequest(range:NSRange(location:location,length:line ? 0 : find.utf16.count))
                }
            } catch is CancellationError { }
            catch {
                self.error = find != nil && (error as? CocoaError)?.code == .fileNoSuchFile
                    ? L10n.tr("Không tìm thấy","No matches") : error.localizedDescription
            }
        }
    }

    private func save() {
        guard !busy, valid, dirty, let doc = document, doc.writable else { return }
        busy = true
        progress = 0
        error = ""
        let next = content, copy = backup ? backupURL : nil
        task = Task { @MainActor in
            let update: LargeTextDocument.Progress = { value in DispatchQueue.main.async { progress = value } }
            let worker = Task.detached(priority:.userInitiated) { try doc.prepare(next,backup:copy,progress:update) }
            do {
                let stage = try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
                defer { stage.discard() }
                try Task.checkCancellation()
                guard valid else { throw TextFileTransaction.Failure.conflict }
                try stage.commit()
                clearDraft()
                workspace.reloadTabFromDisk(at:doc.url)
                try workspace.syncFileChangeBackToExternalMirror(localFileURL:doc.url,content:next)
                workspace.onFileSavedOrChanged?()
                busy = false
                searchFrom = 0
                document = nil
                if valid { load(offset:doc.paged ? min(doc.range.lowerBound,doc.revision.size - doc.range.count + next.utf8.count) : 0) }
                else { dismiss() }
            } catch {
                busy = false
                if !(error is CancellationError) { self.error = error.localizedDescription }
            }
        }
    }
}

private struct LargeBackupShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems:[url],applicationActivities:nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
