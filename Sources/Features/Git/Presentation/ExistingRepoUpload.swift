import SwiftUI
import UniformTypeIdentifiers

struct ExistingRepoUpload: View {
    @ObservedObject var git: GitService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var account: GitHubAccountService
    @State private var repo = ""
    @State private var base = "main"
    @State private var branch = "upload/" + UUID().uuidString.prefix(8).lowercased()
    @State private var folder = ""
    @State private var title = ""
    @State private var pr = true
    @State private var picking = false
    @State private var directory = false
    @State private var busy = false
    @State private var error = ""
    @State private var snapshot: [RepositoryUpload.Item] = []
    @State private var selected = Set<String>()
    @State private var fork = false
    @State private var preview: UploadPreview?
    @State private var result: URL?

    var body: some View {
        Form {
            Section("GitHub") {
                Menu(repo.isEmpty ? L10n.tr("Chọn kho", "Choose repository") : repo) {
                    ForEach(account.repositories, id: \.fullName) { item in
                        Button(item.fullName) { repo = item.fullName; base = item.defaultBranch }
                    }
                }
                TextField("owner/repo", text: $repo)
                TextField("Base", text: $base)
                TextField(L10n.tr("Nhánh mới", "New branch"), text: $branch)
                TextField(L10n.tr("Thư mục đích (tùy chọn)", "Destination folder (optional)"), text: $folder)
            }
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            Section {
                Button(L10n.tr("Chọn tệp", "Choose files")) { directory = false; picking = true }
                Button(L10n.tr("Chọn thư mục", "Choose folder")) { directory = true; picking = true }
                if let tab = workspace.activeTab {
                    Button(tab.fileURL.lastPathComponent) { prepare([tab.fileURL]) }
                }
                Button(workspace.workspaceDisplayName) { prepare([workspace.rootURL]) }
            } footer: {
                Text(L10n.tr("Bản đã lưu trên đĩa · bỏ qua tệp ẩn · UTF-8 + Binary · tối đa 500 tệp, 2 MB/tệp, 10 MB tổng.", "Saved files only · hidden files skipped · UTF-8 + Binary · 500 files, 2 MB each, 10 MB total."))
            }
            if !snapshot.isEmpty {
                Section("\(selected.count) / \(snapshot.count)") {
                    ForEach(snapshot) { item in
                        Button {
                            if !selected.insert(item.id).inserted { selected.remove(item.id) }
                        } label: {
                            VStack(alignment: .leading) {
                                Label(item.id, systemImage: item.findings.isEmpty ? (selected.contains(item.id) ? "checkmark.circle.fill" : "circle") : "lock.fill")
                                if item.binary { Text("Binary · \(item.data.count) B").font(.caption.monospacedDigit()).foregroundColor(.orange) }
                                ForEach(item.findings.prefix(3), id: \.id) { finding in
                                    Text("\(finding.lineNumber) · \(finding.ruleTitle)").font(.caption).foregroundColor(.orange)
                                }
                            }
                        }.disabled(!item.findings.isEmpty)
                    }
                }
                if snapshot.contains(where: { $0.binary }) {
                    Label(L10n.tr("Kiểm tra nội dung tệp nhị phân trước khi chọn. Bộ quét chỉ đọc được một phần.", "Review binary files before selecting. Scanning is partial.", zh:"选择前检查二进制文件，扫描范围有限。", ja:"バイナリは一部のみ検査できます。選択前に確認してください。", ko:"바이너리 검사는 제한됩니다. 선택 전 확인하세요.", ru:"Проверка двоичных файлов частичная. Проверьте их перед выбором.", es:"Revisa los binarios antes de elegirlos. El análisis es parcial."),systemImage:"exclamationmark.triangle")
                        .font(.footnote).foregroundColor(.orange)
                }
                TextField("Commit", text: $title)
                Toggle("Fork → " + (account.activeAccount?.login ?? "GitHub"), isOn: $fork)
                Toggle("Draft Pull Request", isOn: $pr)
                Button("Review Diff →") { review() }
                    .disabled(selected.isEmpty || base == branch || repo.isEmpty || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || git.isBusy)
            }
            if busy { ProgressView() }
            if !error.isEmpty { Text(error).foregroundColor(.red).textSelection(.enabled) }
            if let result { Link(result.absoluteString, destination: result) }
        }
        .disabled(busy)
        .navigationTitle(L10n.tr("Kho có sẵn", "Existing repository"))
        .fileImporter(isPresented: $picking, allowedContentTypes: directory ? [.folder] : [.data], allowsMultipleSelection: !directory) { picked in
            do { prepare(try picked.get()) } catch { self.error = error.localizedDescription }
        }
        .sheet(item: $preview) { plan in
            UploadReviewSheet(git: git, plan: plan, branch: branch, pr: pr) {
                preview = nil
                submit(plan)
            }
        }
    }

    private func review() {
        busy = true
        error = ""
        result = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                preview = try await git.reviewUpload(snapshot.filter { selected.contains($0.id) }, repoName: repo,
                                                     base: base, folder: folder, username: account.activeAccount?.login ?? "", fork: fork)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func prepare(_ urls: [URL]) {
        busy = true
        snapshot = []
        selected = []
        result = nil
        error = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                snapshot = try await Task.detached(priority: .userInitiated) { try RepositoryUpload.prepare(urls) }.value.files
                selected = Set(snapshot.filter { $0.findings.isEmpty && !$0.binary }.map(\.id))
            } catch { self.error = error.localizedDescription }
        }
    }

    private func submit(_ plan: UploadPreview) {
        busy = true
        result = nil
        error = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                result = try await git.uploadSnapshot(plan, branch: branch, title: title, pullRequest: pr)
                selected = []
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct UploadReviewSheet: View {
    let git: GitService
    let plan: UploadPreview
    let branch: String
    let pr: Bool
    let submit: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false
    var body: some View {
        NavigationView {
            List {
                Section {
                    Label("\(plan.owner)/\(plan.repo) · \(plan.base)", systemImage: "arrow.triangle.branch")
                    Text("\(plan.sha.prefix(8)) → \(plan.fork ? plan.username : plan.owner)/\(branch)").font(.footnote.monospaced())
                    if plan.fork { Text("Fork → \(plan.username)/\(plan.repo)").foregroundColor(.orange) }
                }
                ForEach(plan.entries) { item in
                    NavigationLink {
                        UploadFileDiff(git: git, plan: plan, item: item)
                    } label: {
                        Label(item.path, systemImage: item.previous == nil ? "plus.circle" : "pencil.circle")
                            .foregroundColor(item.previous == nil ? .green : .primary)
                    }
                }
            }
            .navigationTitle("Diff · \(plan.entries.count)")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button(L10n.tr("Đóng","Close")) { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button(plan.fork ? "Fork + Push" : "Push") { confirm = true }
                        .confirmationDialog("\(plan.entries.count) → \(plan.fork ? plan.username : plan.owner)/\(plan.repo) · \(branch)",isPresented:$confirm,titleVisibility:.visible) {
                            Button(pr ? "Push + Draft PR" : "Push", action: submit)
                        } message: {
                            Text(L10n.tr("Tệp cùng đường dẫn sẽ được thay trên nhánh mới. Nhánh gốc không đổi.", "Matching paths will be replaced on the new branch. The base branch stays unchanged."))
                        }
                }
            }
        }.navigationViewStyle(.stack)
    }
}

private struct UploadFileDiff: View {
    let git: GitService
    let plan: UploadPreview
    let item: UploadPreview.Entry
    @State private var lines: [String]?
    var body: some View {
        ScrollView([.horizontal,.vertical]) {
            if let lines {
                LazyVStack(alignment:.leading,spacing:3) {
                    ForEach(lines.indices,id:\.self) { i in
                        Text(verbatim:lines[i]).font(.system(.footnote,design:.monospaced))
                            .foregroundColor(lines[i].hasPrefix("+") ? .green : lines[i].hasPrefix("-") ? .red : .primary)
                    }
                }.padding()
            } else { ProgressView() }
        }
        .navigationTitle(item.path)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do { lines = try await git.previewChanges(item,in:plan).components(separatedBy:"\n") }
            catch { lines = [error.localizedDescription] }
        }
    }
}
