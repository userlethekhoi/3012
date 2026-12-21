import SwiftUI

struct NativeGitPanel: View {
    @ObservedObject var git: GitService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var vault: BiometricVaultService
    let palette: IDEColorPalette
    var openGitHub: (Int) -> Void
    var expanded = false
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var draft = ""
    @State private var branch = ""
    @State private var remote = ""
    @State private var wide = false
    @State private var reviewPush = false
    @State private var mergeSource = ""
    @State private var reviewMerge = false
    @State private var inspection: Inspection?
    @State private var running = false
    @State private var showDetail = false
    @Environment(\.scenePhase) private var scenePhase

    private struct RefreshKey: Equatable {
        let root: URL
        let revision: UInt
        let active: Bool
    }

    private struct Inspection {
        let title: String
        let content: String
    }

    private var vi: Bool { AppLanguage.current == .vietnamese }
    private var state: NativeGitState {
        git.nativeRoot == workspace.rootURL ? git.nativeState ?? NativeGitState() : NativeGitState()
    }
    private var staged: [NativeGitFile] { state.files.filter { $0.staged != nil } }
    private var working: [NativeGitFile] { state.files.filter { $0.working != nil } }
    private var inactive: Bool { running || git.isBusy || vault.isLocked }
    private var destination: String {
        state.origin.isEmpty ? workspace.rootURL.lastPathComponent :
            state.origin.replacingOccurrences(of: "https://github.com/", with: "").replacingOccurrences(of: ".git", with: "")
    }

    var body: some View {
        GeometryReader { geo in
            let split = geo.size.width >= 720
            VStack(spacing: 8) {
                header
                if !git.statusBanner.isEmpty { notice }
                HStack(spacing: 0) {
                    if geo.size.width >= 960 {
                        ScrollView { branchList.padding(12) }.frame(width: 218)
                        Divider()
                    }
                    VStack(spacing: 6) {
                        Picker("Git", selection: $tab) {
                            Text(vi ? "Thay đổi" : "Changes").tag(0)
                            Text(vi ? "Lịch sử" : "History").tag(1)
                            Text(vi ? "Nhánh" : "Branches").tag(2)
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 12)
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                if tab == 0 { changes }
                                else if tab == 1 { history }
                                else { branchList }
                            }
                            .padding(.horizontal, 12)
                            .padding(.bottom, 12)
                        }
                        .id(tab)
                    }
                    .frame(maxWidth: split ? 358 : .infinity)
                    if split {
                        Divider()
                        detail
                    }
                }
            }
            .disabled(inactive)
            .overlay(alignment: .top) {
                if inactive { ProgressView().padding(8).background(.thinMaterial, in: Capsule()) }
            }
            .onAppear { wide = split }
            .onChange(of: split) { wide = $0 }
        }
        .background(Color(hex: palette.sidebarBackground))
        .foregroundColor(Color(hex: palette.foreground))
        .task(id: RefreshKey(root: workspace.rootURL, revision: workspace.diskChangeVersion,
                             active: !vault.isLocked && scenePhase == .active)) {
            guard !vault.isLocked, scenePhase == .active else { return }
            let root = workspace.rootURL
            do {
                if git.nativeRoot == root { try await Task.sleep(nanoseconds: 250_000_000) }
                while running || git.isBusy { try await Task.sleep(nanoseconds: 150_000_000) }
            } catch { return }
            guard !Task.isCancelled, root == workspace.rootURL, !vault.isLocked else { return }
            _ = await git.performNative(.status, root: root)
        }
        .sheet(isPresented: $showDetail) {
            if !vault.isLocked { detail }
        }
        .confirmationDialog("Push · \(destination) → \(state.branch)", isPresented: $reviewPush, titleVisibility: .visible) {
            Button("Push \(state.head.prefix(8))") { run(.push) }
        } message: {
            Text((state.tracking.isEmpty ? "↑ \(state.branch)" : "↑ \(state.ahead)") + " · " +
                 (state.history.first { $0.id == state.head }?.title ?? ""))
        }
        .confirmationDialog("Merge · " + mergeSource + " → " + state.branch, isPresented: $reviewMerge, titleVisibility: .visible) {
            Button("Merge") { run(.merge(mergeSource)) }
        } message: {
            Text(vi ? "Kiểm tra kết quả rồi commit để hoàn tất." : "Review the result and commit to finish.")
        }
        .accessibilityIdentifier("3012.nativeGit")
    }

    private var header: some View {
        VStack(spacing: 2) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(destination).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.branch")
                        Text(state.branch).lineLimit(1).truncationMode(.middle)
                        Text(state.tracking.isEmpty ? "↑ –  ↓ –" : "↑ \(state.ahead)  ↓ \(state.behind)").monospacedDigit()
                    }.font(.caption).foregroundColor(.secondary)
                }
                Spacer(minLength: 0)
                Button { run(.status) } label: { Image(systemName: "arrow.clockwise").frame(width: 44, height: 44) }
                    .accessibilityLabel(vi ? "Làm mới" : "Refresh")
                if expanded {
                    Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                        .accessibilityLabel(vi ? "Đóng" : "Close")
                } else {
                    Menu {
                        Button(vi ? "Mở rộng" : "Expand") { showStudio = true }
                        Button("GitHub") { openGitHub(0) }
                        Button(vi ? "Kho GitHub" : "Repositories") { openGitHub(1) }
                        Button("Publish / PR") { openGitHub(2) }
                    } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                }
            }
            if !state.origin.isEmpty {
                HStack(spacing: 6) {
                    action("Fetch", "arrow.down.circle") { run(.fetch) }
                    action("Pull", "arrow.down") { run(.pull) }
                    action("Push", "arrow.up") { reviewPush = true }.disabled(!state.canPush)
                        .opacity(state.canPush ? 1 : 0.45)
                }
            }
        }
        .padding(.horizontal, 12)
        .sheet(isPresented: $showStudio) {
            NativeGitPanel(git: git, workspace: workspace, vault: vault, palette: palette,
                           openGitHub: openGitHub, expanded: true)
        }
    }

    @State private var showStudio = false

    private func action(_ title: String, _ icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: icon).labelStyle(IDEInlineLabelStyle())
                .ideActionCapsule(Color(hex: palette.accent), compact: true, fullWidth: true)
        }.buttonStyle(.plain)
    }

    private var notice: some View {
        HStack {
            if let url = git.verifiedCommitURL {
                Link(destination: url) { Label(git.statusBanner, systemImage: "arrow.up.right.square") }
            } else { Text(git.statusBanner).lineLimit(4).textSelection(.enabled) }
            Spacer(minLength: 0)
            Button { git.statusBanner = "" } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
        }.font(.footnote).padding(.leading, 12)
    }

    @ViewBuilder private var changes: some View {
        if state.origin.isEmpty {
            HStack {
                TextField("owner/repo", text: $remote).textInputAutocapitalization(.never).disableAutocorrection(true)
                Button("+ origin") { run(.remote(remote)) }.disabled(remote.isEmpty)
            }.font(.subheadline).frame(minHeight: 44)
        }
        if state.merging {
            Text(vi ? "Đang hợp nhất · Xử lý tệp có dấu ! trong trình soạn thảo rồi stage và commit." : "Merging · Resolve ! files in the editor, then stage and commit.")
                .font(.footnote).foregroundColor(.orange)
        }
        TextField(vi ? "Nội dung commit" : "Commit message", text: $draft)
            .textFieldStyle(.roundedBorder).padding(.top, 5)
        let ready = (!staged.isEmpty || state.merging) && !working.contains { $0.working == "!" }
            && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        action("Commit · \(staged.count)", "checkmark") { run(.commit(draft)) }
            .disabled(!ready)
        if !state.origin.isEmpty && state.origin != "Unsupported origin" && ready && state.behind == 0 {
            action("Commit & Push", "arrow.up.circle") { run(.commit(draft), pushAfterCommit: true) }
        }
        if state.behind > 0 && !state.merging {
            Text(vi ? "Nhánh trên GitHub có commit mới. Pull hoặc hợp nhất trước khi Push." :
                    "Pull or merge remote changes before pushing.")
                .font(.footnote).foregroundColor(.secondary)
        }
        if workspace.openTabs.contains(where: { $0.isDirty }) {
            Button(vi ? "Lưu tệp và làm mới" : "Save files and refresh") { run(.status) }
                .font(.subheadline).frame(minHeight: 44)
        } else if state.files.isEmpty && !state.merging {
            Label(vi ? "Không có thay đổi" : "Working tree clean", systemImage: "checkmark.circle")
                .font(.subheadline).foregroundColor(.secondary).padding(.vertical)
        }
        fileGroup(staged, cached: true)
        fileGroup(working, cached: false)
    }

    @ViewBuilder private func fileGroup(_ files: [NativeGitFile], cached: Bool) -> some View {
        if !files.isEmpty {
            HStack {
                Text((cached ? (vi ? "Đã stage" : "Staged") : (vi ? "Chưa stage" : "Unstaged")) + " · \(files.count)")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button(cached ? "Unstage all" : "Stage all") {
                    run(cached ? .unstage(files.map(\.path)) : .stage(files.map(\.path)))
                }.font(.footnote).frame(minHeight: 44)
            }
            ForEach(files) { file in
                HStack(spacing: 0) {
                    Button { run(.diff(file.path, cached)) } label: {
                        HStack(spacing: 8) {
                            let badge = (cached ? file.staged : file.working) ?? "?"
                            Text(badge).font(.footnote.monospaced().weight(.semibold))
                                .foregroundColor(badge == "D" || badge == "!" ? .red : .accentColor)
                            Text(file.path).lineLimit(2).truncationMode(.middle).font(.footnote.monospaced())
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }
                    Button { run(cached ? .unstage([file.path]) : .stage([file.path])) } label: {
                        Image(systemName: cached ? "minus.circle" : "plus.circle").frame(width: 44, height: 44)
                    }.accessibilityLabel((cached ? "Unstage " : "Stage ") + file.path)
                }.buttonStyle(.plain)
            }
        }
    }

    private func passThrough(_ row: GitGraphCommit, _ rows: [GitGraphCommit]) -> [Int] {
        var active = Set<Int>()
        for item in rows {
            active.remove(item.lane)
            if item.id == row.id { break }
            active.formUnion(item.parentLanes)
        }
        return active.sorted()
    }

    private var history: some View {
        let rows = state.graphRows
        let lanes = (rows.map(\.lane).max() ?? 0) + 1
        return VStack(spacing: 0) {
            ForEach(rows) { row in
                Button { run(.show(row.sha)) } label: {
                    HStack(spacing: 8) {
                        CommitGraphRailCell(lane: row.lane, parentLanes: row.parentLanes, passThroughLanes: passThrough(row, rows),
                            hasIncomingRail: rows.contains { $0.parents.contains(row.sha) },
                            isMergeCommit: row.parents.count > 1, maxLaneCount: lanes)
                        VStack(alignment: .leading, spacing: 3) {
                            if !row.refs.isEmpty { Text(row.refs.joined(separator: " · ")).font(.caption).foregroundColor(.accentColor) }
                            Text(row.subject).font(.subheadline.weight(.medium)).lineLimit(2)
                            Text("\(row.shortSHA) · \(row.author) · \(row.relativeDate)").font(.caption).foregroundColor(.secondary).lineLimit(1)
                        }.padding(.vertical, 8)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var branchList: some View {
        HStack {
            TextField(vi ? "Tên nhánh mới" : "New branch", text: $branch)
                .textInputAutocapitalization(.never).disableAutocorrection(true)
            Button { run(.branch(branch)) } label: { Image(systemName: "plus.circle").frame(width: 44, height: 44) }
                .disabled(branch.isEmpty || state.head.isEmpty)
        }
        ForEach(state.branches, id: \.self) { name in
            Button { run(.checkout(name)) } label: {
                Label(name, systemImage: name == state.branch ? "checkmark" : "arrow.triangle.branch")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }.disabled(name == state.branch)
        }
        ForEach(state.remoteBranches.filter { !state.branches.contains($0) }, id: \.self) { name in
            Button { run(.track(name)) } label: {
                Label("origin/" + name, systemImage: "icloud.and.arrow.down")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
        if !state.head.isEmpty {
            Menu {
                ForEach(state.branches.filter { $0 != state.branch }, id: \.self) { name in
                    Button(name) { mergeSource = "refs/heads/" + name; reviewMerge = true }
                }
                ForEach(state.remoteBranches, id: \.self) { name in
                    Button("origin/" + name) { mergeSource = "refs/remotes/origin/" + name; reviewMerge = true }
                }
            } label: {
                Label("Merge → " + state.branch, systemImage: "arrow.triangle.merge")
                    .ideActionCapsule(.accentColor, compact: true, fullWidth: true)
            }.disabled(state.merging || !state.files.isEmpty)
        }
        Divider()
        action("Stash", "tray.and.arrow.down") { run(.stash) }
            .disabled(state.files.isEmpty || state.head.isEmpty)
        if let top = state.stashes.first {
            action("Apply stash · \(top.prefix(7))", "tray.and.arrow.up") { run(.restore(top)) }
        }
    }

    @ViewBuilder private var detail: some View {
        if let inspection {
            VStack(alignment: .leading, spacing: 4) {
                Text(inspection.title).font(.subheadline.monospaced()).lineLimit(2).padding()
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(inspection.content.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line).font(.footnote.monospaced())
                                .foregroundColor(line.hasPrefix("+") ? .green : line.hasPrefix("-") ? .red : .primary)
                        }
                    }.padding(12).textSelection(.enabled)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            Text(vi ? "Chọn tệp hoặc commit để xem thay đổi" : "Select a file or commit to view changes")
                .foregroundColor(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func run(_ action: NativeGitAction, pushAfterCommit: Bool = false) {
        guard !inactive else { return }
        let target = state
        running = true
        let root = workspace.rootURL
        Task { @MainActor in
            defer { running = false }
            guard await workspace.saveAllTabsAsync(allowed: { !vault.isLocked }),
                  workspace.rootURL == root, !vault.isLocked,
                  let result = await git.performNative(action, root: root),
                  workspace.rootURL == root, !vault.isLocked else { return }
            switch action {
            case .diff(let path, _): inspection = Inspection(title: path, content: result); showDetail = !wide
            case .show(let sha): inspection = Inspection(title: sha, content: result); showDetail = !wide
            case .commit(let message):
                if message == draft { draft = "" }
                guard pushAfterCommit, state.branch == target.branch, state.origin == target.origin,
                      state.head == result, state.canPush else { return }
                if await git.performNative(.push, root: root) == nil, workspace.rootURL == root, !vault.isLocked {
                    let prefix = vi ? "Đã commit trên máy. Chưa xác nhận Push." : "Committed locally. Push unconfirmed."
                    git.statusBanner = prefix + " " + git.statusBanner
                }
            case .branch: branch = ""
            case .checkout, .pull, .stash, .restore, .merge, .track:
                if case .merge(let source) = action, state.merging {
                    tab = 0
                    if draft.isEmpty { draft = "Merge " + source + " into " + state.branch }
                }
                inspection = nil
                workspace.reloadTree()
                workspace.reloadOpenTabsFromDisk()
            default: break
            }
        }
    }
}
