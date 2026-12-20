import Foundation

struct RepositoryUpload: Sendable {
    struct Item: Identifiable, Sendable {
        let id: String
        let data: Data
        let binary: Bool
        var text: String { String(decoding: data, as: UTF8.self) }
        let findings: [SecretFinding]
    }
    let files: [Item]

    static func prepare(_ urls: [URL]) throws -> Self {
        var files = [Item](), paths = Set<String>(), bytes = 0
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let meta = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard meta.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
            let folder = meta.isDirectory == true
            let root = folder ? url : url.deletingLastPathComponent()
            let prefix = root.standardizedFileURL.path + "/"
            var failed = false
            func append(_ file: URL) throws {
                try Task.checkCancellation()
                let full = file.standardizedFileURL.path
                guard full.hasPrefix(prefix) else { throw CocoaError(.fileReadNoPermission) }
                let path = String(full.dropFirst(prefix.count))
                guard AgentFilePatchEngine.isSafeRelativePath(path),
                      !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
                      paths.insert(path.lowercased()).inserted,
                      let opened = GitService.openRegularFileDescriptor(file) else { throw CocoaError(.fileReadNoPermission) }
                let handle = FileHandle(fileDescriptor: opened.fd, closeOnDealloc: true)
                defer { try? handle.close() }
                guard files.count < 500, opened.size <= 2_000_000, Int(opened.size) + bytes <= 10_000_000 else {
                    throw CocoaError(.fileReadTooLarge)
                }
                let data = try handle.read(upToCount: Int(opened.size) + 1) ?? Data()
                guard data.count == opened.size else { throw CocoaError(.fileReadCorruptFile) }
                let decoded = String(data: data, encoding: .utf8)
                let binary = data.contains(0) || decoded == nil
                let text = decoded ?? ""
                var width = 0
                let longLine = text.utf8.contains { byte in
                    width = byte == 10 ? 0 : width + 1
                    return width > 16000
                }
                var findings = PreCommitSecretScanner.scanFile(relativePath: path, content: "")
                // Overlap long lines so a match straddling the scanner limit cannot be missed.
                if !longLine && !binary {
                    findings = PreCommitSecretScanner.scanFile(relativePath: path, content: text)
                } else {
                    let raw = Array(data)
                    for i in stride(from: 0, to: raw.count, by: 15000) {
                        try Task.checkCancellation()
                        let part = String(decoding: raw[i..<min(i+16384,raw.count)], as: UTF8.self).replacingOccurrences(of: "\0", with:"\n")
                        let matches = PreCommitSecretScanner.scanFile(relativePath: path, content: part)
                        if !matches.isEmpty { findings = matches; break }
                    }
                }
                bytes += data.count
                files.append(Item(id: path, data: data, binary: binary, findings: findings))
            }
            if folder {
                guard let it = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles], errorHandler: { _,_ in failed = true; return false }) else { throw CocoaError(.fileReadNoPermission) }
                for case let file as URL in it {
                    let values = try file.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    if values.isSymbolicLink == true || GitService.ignoredWorkspaceEntries.contains(file.lastPathComponent) {
                        it.skipDescendants()
                        continue
                    }
                    if values.isDirectory != true { try append(file) }
                }
                if failed { throw CocoaError(.fileReadNoPermission) }
            } else { try append(url) }
        }
        guard !files.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        return Self(files: files.sorted { $0.id < $1.id })
    }
}

struct UploadPreview: Identifiable {
    struct Entry: Identifiable {
        var id: String { path }
        let path: String
        let file: RepositoryUpload.Item
        let previous: String?
        let mode: String
    }
    let id = UUID()
    let owner: String
    let repo: String
    let base: String
    let sha: String
    let tree: String
    let entries: [Entry]
    let username: String
    let fork: Bool
}

extension GitService {
    private typealias UploadJSON = [String: Any]

    private func uploadRequest(_ owner: String, _ repo: String, _ path: [String], _ token: String,
                               _ payload: UploadJSON? = nil, allowMissing: Bool = false) async throws -> UploadJSON {
        try Task.checkCancellation()
        guard !token.isEmpty, let url = githubAPIURL(pathSegments: ["repos",owner,repo] + path) else { throw URLError(.badURL) }
        var req = makeGitHubRequest(url: url, method: payload == nil ? "GET" : "POST", pat: token)
        if let payload {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        }
        let (data,response) = try await performBoundedGitHubRequest(req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if allowMissing && status == 404 { return [:] }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? UploadJSON
        guard (200...299).contains(status), let json else {
            throw NSError(domain: "GitHub", code: status, userInfo: [NSLocalizedDescriptionKey: "HTTP \(status) · " + String(((json?["message"] as? String) ?? "GitHub").prefix(160))])
        }
        return json
    }

    func reviewUpload(_ files: [RepositoryUpload.Item], repoName: String, base: String, folder: String,
                      username: String, fork: Bool) async throws -> UploadPreview {
        guard let (owner,repo) = parseGitHubOwnerRepo(repoName), repoName == "\(owner)/\(repo)",
              !username.isEmpty, !fork || username.lowercased() != owner.lowercased(),
              isValidGitBranchName(base), !files.isEmpty, files.allSatisfy({ $0.findings.isEmpty }),
              folder.isEmpty || (AgentFilePatchEngine.isSafeRelativePath(folder) && !folder.split(separator: "/").contains(where: { $0.hasPrefix(".") })) else { throw CocoaError(.fileWriteInvalidFileName) }
        let token = resolvedGitHubToken
        guard let head = await fetchRemoteBranchHeadSHA(owner: owner, repo: repo, branch: base, pat: token),
              let tree = try await uploadRequest(owner,repo,["git","commits",head],token)["tree"] as? UploadJSON,
              let root = tree["sha"] as? String else { throw URLError(.resourceUnavailable) }
        var cache = [String:[String:UploadJSON]]()
        var entries = [UploadPreview.Entry]()
        for file in files {
            let path = folder.isEmpty ? file.id : folder + "/" + file.id
            var cursor = root
            var previous: String?, mode = "100644"
            let parts = path.components(separatedBy:"/")
            for (index,part) in parts.enumerated() {
                if cache[cursor] == nil {
                    let listing = try await uploadRequest(owner,repo,["git","trees",cursor],token)
                    guard listing["truncated"] as? Bool != true, let items = listing["tree"] as? [UploadJSON] else { throw URLError(.cannotParseResponse) }
                    var byName = [String:UploadJSON]()
                    for item in items { if let key = item["path"] as? String { byName[key] = item } }
                    if cache.count >= 24 { cache.removeAll(keepingCapacity: true) }
                    cache[cursor] = byName
                }
                guard let child = cache[cursor]?[part], let sha = child["sha"] as? String else { break }
                if index == parts.count - 1 {
                    guard let oldMode = child["mode"] as? String, ["100644","100755"].contains(oldMode) else { throw CocoaError(.fileWriteFileExists) }
                    mode = oldMode
                    previous = sha
                } else {
                    guard child["type"] as? String == "tree" else { throw CocoaError(.fileWriteFileExists) }
                    cursor = sha
                }
            }
            entries.append(.init(path: path, file: file, previous: previous, mode: mode))
        }
        return .init(owner: owner, repo: repo, base: base, sha: head, tree: root, entries: entries, username: username, fork: fork)
    }

    func previewChanges(_ item: UploadPreview.Entry, in snapshot: UploadPreview) async throws -> String {
        var old = Data()
        if let sha = item.previous {
            let blob = try await uploadRequest(snapshot.owner,snapshot.repo,["git","blobs",sha],resolvedGitHubToken)
            guard let value = blob["content"] as? String, let data = Data(base64Encoded:value,options:.ignoreUnknownCharacters) else { throw URLError(.cannotDecodeContentData) }
            old = data
        }
        let before = old
        return await Task.detached {
            let file = item.file
            if before == file.data && item.previous != nil { return "≡ \(file.data.count) B" }
            if !file.binary, !before.contains(0), before.count + file.data.count < 512000, let text = String(data:before,encoding:.utf8) {
                let changes = HunkDiffEngine.computeHunks(oldText:text,newText:file.text)
                let lines = changes.flatMap(\.lines)
                if !lines.isEmpty { return lines.prefix(800).joined(separator:"\n") + (lines.count > 800 ? "\n…" : "") }
            }
            let diff = zip(before,file.data).prefix(while: { $0 == $1 }).count
            func bytes(_ data:Data) -> String { data.dropFirst(diff).prefix(32).map { String(format:"%02x",$0) }.joined(separator:" ") }
            return "\(before.count) B → \(file.data.count) B\n@ \(diff)\n− \(bytes(before))\n+ \(bytes(file.data))"
        }.value
    }

    func uploadSnapshot(_ snapshot: UploadPreview, branch: String, title: String, pullRequest: Bool) async throws -> URL {
        let token = resolvedGitHubToken
        let owner = snapshot.owner, repo = snapshot.repo, base = snapshot.base
        guard !isBusy, GitHubAccountService.shared.activeAccount?.login == snapshot.username, !token.isEmpty,
              isValidGitBranchName(branch), base != branch, !title.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
        isBusy = true
        defer { isBusy = false }
        guard await fetchRemoteBranchHeadSHA(owner:owner,repo:repo,branch:base,pat:token) == snapshot.sha else {
            throw NSError(domain:"GitHub",code:409,userInfo:[NSLocalizedDescriptionKey:"GitHub · \(base) ≠ \(snapshot.sha.prefix(8)) · Refresh Diff"])
        }
        let target = snapshot.fork ? snapshot.username : owner
        if snapshot.fork {
            var fork = try await uploadRequest(target,repo,[],token,allowMissing:true)
            if fork.isEmpty {
                _ = try await uploadRequest(owner,repo,["forks"],token,["default_branch_only":true])
                for _ in 0..<8 {
                    try await Task.sleep(nanoseconds: 1_500_000_000)
                    fork = try await uploadRequest(target,repo,[],token,allowMissing:true)
                    if !fork.isEmpty { break }
                }
            }
            guard let parent = fork["parent"] as? UploadJSON,
                  (parent["full_name"] as? String)?.lowercased() == "\(owner)/\(repo)".lowercased() else {
                throw NSError(domain:"GitHub",code:409,userInfo:[NSLocalizedDescriptionKey:"Fork \(target)/\(repo) · \(owner)/\(repo)?"])
            }
        }
        var entries = [[String:String]]()
        for entry in snapshot.entries {
            let blob = try await uploadRequest(target,repo,["git","blobs"],token,["encoding":"base64","content":entry.file.data.base64EncodedString()])
            guard let id = blob["sha"] as? String else { throw URLError(.badServerResponse) }
            entries.append(["path":entry.path,"mode":entry.mode,"type":"blob","sha":id])
        }
        let tree = try await uploadRequest(target,repo,["git","trees"],token,["base_tree":snapshot.tree,"tree":entries])
        guard let treeID = tree["sha"] as? String, treeID != snapshot.tree else {
            throw NSError(domain:"GitHub",code:0,userInfo:[NSLocalizedDescriptionKey:L10n.tr("Không có thay đổi","No changes")])
        }
        let commit = try await uploadRequest(target,repo,["git","commits"],token,["message":title,"tree":treeID,"parents":[snapshot.sha]])
        guard let sha = commit["sha"] as? String, let link = URL(string:"https://github.com/\(target)/\(repo)/commit/\(sha)") else { throw URLError(.badServerResponse) }
        _ = try await uploadRequest(target,repo,["git","refs"],token,["ref":"refs/heads/"+branch,"sha":sha])
        if pullRequest {
            do {
                let pr = try await uploadRequest(owner,repo,["pulls"],token,["title":title,"base":base,"head":snapshot.fork ? "\(target):\(branch)" : branch,"draft":true])
                if let number = pr["number"] as? Int, let url = URL(string:"https://github.com/\(owner)/\(repo)/pull/\(number)") { return url }
            } catch {
                throw NSError(domain:"GitHub",code:1,userInfo:[NSLocalizedDescriptionKey:L10n.tr("Đã tạo nhánh, chưa tạo được PR","Branch created, PR failed") + " · \(target)/\(branch)\n" + error.localizedDescription])
            }
        }
        return link
    }
}
