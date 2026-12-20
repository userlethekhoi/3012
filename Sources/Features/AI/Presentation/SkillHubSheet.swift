import Darwin
import Foundation
import SwiftUI

/// Skill Hub: browse curated engineering skills and `.3012/skills/*.md` workspace skills,
/// inspect exact instructions before enabling, and install 1-tap into the Coding Agent.
public struct SkillHubSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var aiService: AIAgentService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences

    @State private var selectedCategory: SkillHubCategory = .all
    @State private var searchText: String = ""
    @State private var workspaceSkills: [CuratedSkillPack] = []
    @State private var expandedSkillID: String? = nil
    @State private var statusBanner: String? = nil

    public init(
        aiService: AIAgentService,
        workspace: WorkspaceManager,
        preferences: EditorPreferences
    ) {
        self.aiService = aiService
        self.workspace = workspace
        self.preferences = preferences
    }

    private var filteredCatalog: [CuratedSkillPack] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return CuratedSkillPack.catalog.filter { item in
            let catOK = (selectedCategory == .all || item.category == selectedCategory)
            let searchOK = q.isEmpty
                || item.slashCommand.lowercased().contains(q)
                || item.title.lowercased().contains(q)
                || item.summary.lowercased().contains(q)
            return catOK && searchOK
        }
    }

    private func isCustomInstalled(_ slashCommand: String) -> Bool {
        let needle = slashCommand.lowercased()
        return aiService.customSkills.contains(where: { $0.slashCommand.lowercased() == needle })
    }

    private func isBuiltInCommand(_ slashCommand: String) -> Bool {
        let needle = slashCommand.lowercased()
        return !isCustomInstalled(slashCommand)
            && aiService.allSkills.contains(where: { $0.slashCommand.lowercased() == needle })
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                // Search + Category Filter
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                        TextField(preferences.tr("Tìm skill (/swiftui, /perf, /review...)", "Search skills (/swiftui, /perf, /review...)"), text: $searchText)
                            .font(.system(size: 13))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(SkillHubCategory.allCases) { cat in
                                Button {
                                    selectedCategory = cat
                                } label: {
                                    Text(cat.rawValue)
                                        .font(.system(size: 11, weight: selectedCategory == cat ? .bold : .medium))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(selectedCategory == cat ? Color.accentColor : Color.secondary.opacity(0.14))
                                        .foregroundColor(selectedCategory == cat ? .white : .primary)
                                        .cornerRadius(7)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if let statusBanner {
                        Text(statusBanner)
                            .font(.caption)
                            .foregroundColor(.green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(uiColor: .secondarySystemGroupedBackground))

                Divider()

                List {
                    if !workspaceSkills.isEmpty {
                        Section(preferences.tr("Skills trong dự án (.3012/skills/*.md)", "Workspace Skills (.3012/skills/*.md)")) {
                            ForEach(workspaceSkills) { pack in
                                skillRow(pack, canExportToRepo: false)
                            }
                        }
                    }

                    Section(preferences.tr("Thư viện Skill chuẩn hóa (\(filteredCatalog.count))", "Curated Engineering Skills ({0})", values: ["\(filteredCatalog.count)"])) {
                        ForEach(filteredCatalog) { pack in
                            skillRow(pack, canExportToRepo: true)
                        }
                    }
                }
            }
            .navigationTitle("3012 Skill Hub")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Xong", "Done")) { dismiss() }
                }
            }
            .onAppear {
                loadWorkspaceSkills()
            }
        }
    }

    @ViewBuilder
    private func skillRow(_ pack: CuratedSkillPack, canExportToRepo: Bool) -> some View {
        let customInstalled = isCustomInstalled(pack.slashCommand)
        let builtInCommand = isBuiltInCommand(pack.slashCommand)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(pack.slashCommand)
                            .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                            .foregroundColor(.orange)
                        Text(pack.title)
                            .font(.system(size: 13, weight: .bold))
                    }
                    Text(pack.summary)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("\(pack.category.rawValue) • \(pack.sourceLabel)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer()
                if customInstalled {
                    Button(preferences.tr("Gỡ", "Remove")) {
                        if let existing = aiService.customSkills.first(where: { $0.slashCommand.lowercased() == pack.slashCommand.lowercased() }) {
                            aiService.deleteCustomSkill(id: existing.id)
                            statusBanner = preferences.tr("Đã gỡ \(pack.slashCommand).", "Removed {0}.", values: ["\(pack.slashCommand)"])
                        }
                    }
                    .font(.caption.bold())
                    .buttonStyle(.bordered)
                } else if builtInCommand {
                    Text(preferences.tr("Mặc định", "Built-in"))
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.14))
                        .clipShape(Capsule())
                } else {
                    Button(preferences.tr("Cài", "Install")) {
                        aiService.addCustomSkill(
                            slashCommand: pack.slashCommand,
                            title: pack.title,
                            instruction: pack.instruction
                        )
                        statusBanner = preferences.tr("Đã cài \(pack.slashCommand) — gõ \(pack.slashCommand) trong khung Agent!", "Installed {0} — type {1} in Agent chat!", values: ["\(pack.slashCommand)", "\(pack.slashCommand)"])
                    }
                    .font(.caption.bold())
                    .buttonStyle(.borderedProminent)
                }
            }

            HStack(spacing: 12) {
                Button(expandedSkillID == pack.id ? preferences.tr("Ẩn prompt", "Hide Prompt") : preferences.tr("Xem prompt gốc", "Inspect Prompt")) {
                    expandedSkillID = (expandedSkillID == pack.id) ? nil : pack.id
                }
                .font(.caption2.bold())
                .buttonStyle(.borderless)

                if canExportToRepo {
                    Button(preferences.tr("Lưu vào .3012/skills/", "Save to .3012/skills/")) {
                        exportToWorkspace(pack)
                    }
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .buttonStyle(.borderless)
                }
            }

            if expandedSkillID == pack.id {
                Text(pack.instruction)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.primary)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(6)
            }
        }
        .padding(.vertical, 3)
    }

    private static func lstatFileType(atPath path: String) -> (exists: Bool, fileType: UInt32?, err: Int32) {
        var st = Darwin.stat()
        if Darwin.lstat(path, &st) == 0 {
            return (true, UInt32(st.st_mode) & UInt32(S_IFMT), 0)
        }
        return (false, nil, errno)
    }

    private static func canonicalPathResolvingDeepestAncestor(_ url: URL) -> String {
        var ancestor = url
        var suffix: [String] = []
        while !FileManager.default.fileExists(atPath: ancestor.path) {
            suffix.insert(ancestor.lastPathComponent, at: 0)
            let parent = ancestor.deletingLastPathComponent()
            if parent.path == ancestor.path { break }
            ancestor = parent
        }
        var resolved = WorkspaceManager.canonicalPath(ancestor)
        for comp in suffix {
            resolved = resolved == "/" ? "/\(comp)" : "\(resolved)/\(comp)"
        }
        return resolved
    }

    private static func isInsideWorkspaceRoot(_ url: URL, rootPrefix: String) -> Bool {
        canonicalPathResolvingDeepestAncestor(url).hasPrefix(rootPrefix)
    }

    private func loadWorkspaceSkills() {
        let rootURL = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let dot3012Dir = rootURL.appendingPathComponent(".3012", isDirectory: true)
        let skillsDir = dot3012Dir.appendingPathComponent("skills", isDirectory: true)

        let dotStat = Self.lstatFileType(atPath: dot3012Dir.path)
        guard dotStat.exists,
              dotStat.fileType != UInt32(S_IFLNK),
              dotStat.fileType == UInt32(S_IFDIR),
              Self.isInsideWorkspaceRoot(dot3012Dir, rootPrefix: rootPrefix) else {
            workspaceSkills = []
            return
        }

        let skillsStat = Self.lstatFileType(atPath: skillsDir.path)
        guard skillsStat.exists,
              skillsStat.fileType != UInt32(S_IFLNK),
              skillsStat.fileType == UInt32(S_IFDIR),
              Self.isInsideWorkspaceRoot(skillsDir, rootPrefix: rootPrefix) else {
            workspaceSkills = []
            return
        }

        guard let entries = try? FileManager.default.contentsOfDirectory(at: skillsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            workspaceSkills = []
            return
        }
        workspaceSkills = entries
            .filter { $0.pathExtension.lowercased() == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url in
                let fileStat = Self.lstatFileType(atPath: url.path)
                guard fileStat.exists,
                      fileStat.fileType != UInt32(S_IFLNK),
                      fileStat.fileType == UInt32(S_IFREG),
                      Self.isInsideWorkspaceRoot(url, rootPrefix: rootPrefix) else {
                    return nil
                }
                guard let content = TextFileTransaction.readSnapshot(at: url, maxBytes: 64 * 1024) else { return nil }
                return SkillHubCore.parseWorkspaceSkillMarkdown(fileName: url.lastPathComponent, content: content)
            }
    }

    private func exportToWorkspace(_ pack: CuratedSkillPack) {
        let rootURL = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let dot3012Dir = rootURL.appendingPathComponent(".3012", isDirectory: true)
        let skillsDir = dot3012Dir.appendingPathComponent("skills", isDirectory: true)

        let slug = pack.slashCommand
            .replacingOccurrences(of: "/", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !slug.isEmpty, slug != ".", slug != "..", !slug.contains("\\") else {
            statusBanner = preferences.tr("Tên skill không hợp lệ.", "Invalid skill filename.")
            return
        }

        for dirURL in [dot3012Dir, skillsDir] {
            let dirStat = Self.lstatFileType(atPath: dirURL.path)
            if dirStat.exists {
                guard dirStat.fileType != UInt32(S_IFLNK),
                      dirStat.fileType == UInt32(S_IFDIR),
                      Self.isInsideWorkspaceRoot(dirURL, rootPrefix: rootPrefix) else {
                    statusBanner = preferences.tr(
                        "Từ chối ghi: thư mục .3012/skills là symlink hoặc nằm ngoài workspace.",
                        "Refused to write: .3012/skills is a symlink or resolves outside the workspace."
                    )
                    return
                }
            } else if dirStat.err != ENOENT {
                statusBanner = NSError(domain: NSPOSIXErrorDomain, code: Int(dirStat.err)).localizedDescription
                return
            } else if !Self.isInsideWorkspaceRoot(dirURL, rootPrefix: rootPrefix) {
                statusBanner = preferences.tr(
                    "Từ chối ghi: đường dẫn nằm ngoài workspace.",
                    "Refused to write: path resolves outside the workspace."
                )
                return
            }
        }

        let target = skillsDir.appendingPathComponent("\(slug).md")
        do {
            try FileManager.default.createDirectory(at: skillsDir, withIntermediateDirectories: true)

            let postDotStat = Self.lstatFileType(atPath: dot3012Dir.path)
            let postSkillsStat = Self.lstatFileType(atPath: skillsDir.path)
            guard postDotStat.exists, postDotStat.fileType == UInt32(S_IFDIR), postDotStat.fileType != UInt32(S_IFLNK),
                  postSkillsStat.exists, postSkillsStat.fileType == UInt32(S_IFDIR), postSkillsStat.fileType != UInt32(S_IFLNK),
                  Self.isInsideWorkspaceRoot(skillsDir, rootPrefix: rootPrefix) else {
                statusBanner = preferences.tr(
                    "Từ chối ghi: thư mục .3012/skills không hợp lệ.",
                    "Refused to write: .3012/skills directory is invalid or symlinked."
                )
                return
            }

            let targetStat = Self.lstatFileType(atPath: target.path)
            if targetStat.exists {
                guard targetStat.fileType != UInt32(S_IFLNK),
                      targetStat.fileType == UInt32(S_IFREG) else {
                    statusBanner = preferences.tr(
                        "Từ chối ghi đè symlink hoặc đường dẫn không phải tệp thường.",
                        "Refused to overwrite a symlink or non-regular file."
                    )
                    return
                }
            } else if targetStat.err != ENOENT {
                statusBanner = NSError(domain: NSPOSIXErrorDomain, code: Int(targetStat.err)).localizedDescription
                return
            }

            guard Self.isInsideWorkspaceRoot(target, rootPrefix: rootPrefix) else {
                statusBanner = preferences.tr(
                    "Từ chối ghi: tệp đích nằm ngoài workspace.",
                    "Refused to write: target file resolves outside the workspace."
                )
                return
            }

            try TextFileTransaction.write(SkillHubCore.renderWorkspaceSkillMarkdown(skill: pack), to: target)
            loadWorkspaceSkills()
            statusBanner = preferences.tr("Đã lưu vào .3012/skills/\(slug).md", "Saved to .3012/skills/{0}.md", values: ["\(slug)"])
        } catch {
            statusBanner = error.localizedDescription
        }
    }
}
