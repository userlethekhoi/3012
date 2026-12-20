import SwiftUI
import Foundation

private struct HubListing: Decodable {
    struct Project: Decodable, Identifiable {
        let id: String
        let title: String
        let owner_username: String
        let slug: String
    }
    let projects: [Project]
}

private struct HubDownload: Decodable {
    let owner: String
    let slug: String
    let files: [CloudHubFile]
}

private struct HubReceipt: Decodable {
    let owner: String
    let slug: String
}

private enum HubDisk {
    static func candidates(in root: URL) throws -> [String] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey]
        let types = Set("html htm css js ts jsx tsx json md py swift c cpp h hpp m mm x xm sh txt svg xml".split(separator: " ").map(String.init))
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { throw CocoaError(.fileReadUnknown) }
        var paths = [String]()
        var count = 0
        for case let url as URL in walker {
            count += 1
            guard count <= 20000 else { throw CocoaError(.fileReadTooLarge) }
            let path = url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            let values = try url.resourceValues(forKeys: keys)
            guard values.isSymbolicLink != true, CloudHubFile.safe(path) else {
                walker.skipDescendants()
                continue
            }
            let name = url.lastPathComponent.lowercased()
            guard values.isRegularFile == true, (values.fileSize ?? Int.max) <= 700 * 1024,
                  types.contains(url.pathExtension.lowercased()) || name == "makefile" || name == "control",
                  !["secret", "credential", "token", "private_key", "password"].contains(where: { name.contains($0) })
            else { continue }
            paths.append(path)
        }
        return paths.sorted()
    }

    static func snapshot(_ paths: [String], in root: URL) throws -> [CloudHubFile] {
        var files = [CloudHubFile]()
        for path in paths {
            let url = try ProjectFileAccess.target(path, root: root)
            guard let text = try ProjectFileAccess.text(at: url) else { throw CocoaError(.fileReadUnknown) }
            files.append(CloudHubFile(path: path, content: text))
            try CloudHubFile.validate(files)
        }
        return files
    }

    static func importCopy(_ download: HubDownload, into docs: URL) throws -> URL {
        try CloudHubFile.validate(download.files)
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        for file in download.files {
            let url = try ProjectFileAccess.target(file.path, root: staging)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(file.content.utf8).write(to: url, options: .withoutOverwriting)
        }
        let name = "\(download.slug)-\(UUID().uuidString.prefix(8))"
        let target = docs.appendingPathComponent(name, isDirectory: true)
        try fm.moveItem(at: staging, to: target)
        return target
    }
}

@MainActor
struct CloudHubSheet: View {
    @ObservedObject var workspace: WorkspaceManager
    let link: CloudHubLink?
    @ObservedObject private var cloud = CloudAccountService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var projects = [HubListing.Project]()
    @State private var files = [String]()
    @State private var selected = Set<String>()
    @State private var title = ""
    @State private var slug = ""
    @State private var visibility = "private"
    @State private var category = "web"
    @State private var tab = 0
    @State private var message = ""
    @State private var busy = false
    @State private var confirm = false
    @State private var pending: HubDownload?
    @State private var root: URL?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        NavigationView {
            List {
                if let link { Section("3012 Hub") { downloadButton(link, title: link.path) } }
                IDESectionTabs(selection: $tab, items: [
                    (0, "safari", L10n.tr("Khám phá", "Explore")),
                    (1, "folder", L10n.tr("Của tôi", "Mine")),
                    (2, "square.and.arrow.up", L10n.tr("Đăng dự án", "Publish")),
                ])
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                if busy { ProgressView() }
                if !message.isEmpty { Text(message).font(.callout).textSelection(.enabled) }
                if tab != 0 && !cloud.isSignedIn {
                    Text(L10n.tr("Đăng nhập 3012 Cloud trong Cài đặt để tiếp tục.", "Sign in to 3012 Cloud in Settings first."))
                } else if tab == 2 {
                    publishForm
                } else {
                    ForEach(projects) { project in
                        if let item = CloudHubLink(owner: project.owner_username, slug: project.slug) {
                            downloadButton(item, title: project.title)
                        }
                    }
                    if projects.isEmpty && !busy && message.isEmpty {
                        Text(L10n.tr("Chưa có dự án.", "No projects yet."))
                    }
                }
            }
            .disabled(busy)
            .navigationTitle("3012 Hub")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Đóng", "Close")) { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(action: reload) { Label(L10n.tr("Làm mới", "Refresh"), systemImage: "arrow.clockwise") }.labelStyle(.iconOnly).disabled(busy)
                }
            }
            .onAppear { reload() }
            .onChange(of: tab) { _ in reload() }
            .onChange(of: cloud.user?.id) { _ in pending = nil; reload() }
            .sheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
                if let bundle = pending { review(bundle) }
            }
            .onDisappear { operation?.cancel() }
            .confirmationDialog(L10n.tr("\(visibility) · \(selected.count) tệp · \(cloud.currentBaseURL)", "{0} · {1} files · {2}", values: ["\(visibility)", "\(selected.count)", "\(cloud.currentBaseURL)"]), isPresented: $confirm, titleVisibility: .visible) {
                Button(L10n.tr("Đăng bản đã lưu", "Publish saved files")) { publish() }
            } message: {
                Text(L10n.tr("Chỉ gửi các tệp đã chọn. Kiểm tra và loại bỏ khóa bí mật trước khi đăng.", "Only selected files will be sent. Remove secrets before publishing."))
            }
        }.navigationViewStyle(.stack).interactiveDismissDisabled(busy)
    }

    private var publishForm: some View {
        Group {
            Section(workspace.workspaceDisplayName) {
                TextField(L10n.tr("Tên dự án", "Project name"), text: $title)
                TextField(L10n.tr("Tên trên URL (my-project)", "Slug (my-project)"), text: $slug).textInputAutocapitalization(.never).autocorrectionDisabled()
                Picker(L10n.tr("Hiển thị", "Visibility"), selection: $visibility) {
                    ForEach(["private", "unlisted", "public"], id: \.self) { Text($0) }
                }
                Picker(L10n.tr("Loại", "Category"), selection: $category) {
                    ForEach(["web", "python", "swift", "tweak", "skill", "theme", "snapcode"], id: \.self) { Text($0) }
                }
                Button(L10n.tr("Đăng dự án", "Publish project")) { confirm = true }
                    .disabled(selected.isEmpty || selected.count > 60 || title.count < 2 || title.count > 100 ||
                        CloudHubLink(owner: "me", slug: slug) == nil)
            }
            Section(L10n.tr("Chọn tệp mã nguồn", "Select source files") + " · \(selected.count)/60") {
                ForEach(files, id: \.self) { path in
                    Button {
                        if selected.contains(path) { selected.remove(path) }
                        else if selected.count < 60 { selected.insert(path) }
                    } label: {
                        Label(path, systemImage: selected.contains(path) ? "checkmark.circle.fill" : "circle")
                    }
                }
            }
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        operation?.cancel()
        busy = true
        message = ""
        operation = Task { @MainActor in
            defer { if !Task.isCancelled { busy = false } }
            do { try await work() }
            catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }

    private func reload() {
        selected.removeAll()
        projects = []
        files = []
        run {
            if tab == 2 {
                let dir = workspace.rootURL
                root = dir
                let paths = try await Task.detached { try HubDisk.candidates(in: dir) }.value
                try Task.checkCancellation()
                files = paths
            } else if tab == 0 || cloud.isSignedIn {
                projects = try await cloud.hubRequest(HubListing.self, mine: tab == 1).projects
            }
        }
    }

    private func downloadButton(_ item: CloudHubLink, title: String) -> some View {
        Button {
            run {
                let bundle = try await cloud.hubRequest(HubDownload.self, project: item)
                guard bundle.slug == item.slug, bundle.owner == item.owner else { throw CocoaError(.fileReadCorruptFile) }
                try CloudHubFile.validate(bundle.files)
                if bundle.files.contains(where: \.affectsAgent) {
                    pending = bundle
                } else {
                    try await openCopy(bundle)
                }
            }
        } label: {
            VStack(alignment: .leading) {
                Label(title, systemImage: "arrow.down.doc")
                Text(item.path + " · " + L10n.tr("Mở bản sao mới", "Open a new copy")).font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private func openCopy(_ bundle: HubDownload) async throws {
        guard !workspace.isApplyingAgentCheckpoint, await workspace.saveAllTabsAsync() else { throw CocoaError(.fileWriteUnknown) }
        let dest = try HubDisk.importCopy(bundle, into: workspace.documentsDirectory)
        workspace.refreshAvailableWorkspaces()
        workspace.switchWorkspaceFolder(to: dest)
        if workspace.lastFolderOpenSucceeded { dismiss() }
        else { message = dest.lastPathComponent }
    }

    private func review(_ bundle: HubDownload) -> some View {
        NavigationView {
            List {
                Text(L10n.tr("Các tệp dưới đây có thể thay đổi cách AI làm việc trong dự án. Chỉ nhập nếu bạn tin tưởng nội dung.",
                             "These files may change AI behavior in this project. Import only if you trust them."))
                ForEach(bundle.files.filter(\.affectsAgent), id: \.path) { file in
                    Section(file.path) {
                        Text(verbatim: file.content).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    }
                }
                Button(L10n.tr("Nhập dự án cùng quy tắc AI", "Import project with AI rules")) {
                    pending = nil
                    run { try await openCopy(bundle) }
                }
            }
            .navigationTitle(L10n.tr("Xem quy tắc AI", "Review AI rules"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Hủy", "Cancel")) { pending = nil }
                }
            }
        }.navigationViewStyle(.stack)
    }

    private func publish() {
        run {
            guard let dir = root, dir == workspace.rootURL, await workspace.saveAllTabsAsync(), dir == workspace.rootURL else {
                throw CocoaError(.fileWriteUnknown)
            }
            let paths = selected.sorted()
            let account = cloud.sessionToken
            let origin = cloud.currentBaseURL
            let snapshot = try await Task.detached { try HubDisk.snapshot(paths, in: dir) }.value
            try Task.checkCancellation()
            guard account == cloud.sessionToken, origin == cloud.currentBaseURL, dir == workspace.rootURL else {
                throw CancellationError()
            }
            let result = try await cloud.hubRequest(HubReceipt.self, upload: [
                "title": title, "slug": slug, "visibility": visibility, "category": category,
                "files": snapshot.map { ["path": $0.path, "content": $0.content] }
            ])
            message = L10n.tr("Đã đăng", "Published") + " · \(result.owner)/\(result.slug)"
            selected.removeAll()
            slug = ""
        }
    }
}
