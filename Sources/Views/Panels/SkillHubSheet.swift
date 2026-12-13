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

    private func isInstalled(_ slashCommand: String) -> Bool {
        aiService.allSkills.contains(where: { $0.slashCommand.lowercased() == slashCommand.lowercased() })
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

                    Section(preferences.tr("Thư viện Skill chuẩn hóa (\(filteredCatalog.count))", "Curated Engineering Skills (\(filteredCatalog.count))")) {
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
        let installed = isInstalled(pack.slashCommand)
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
                if installed {
                    Button(preferences.tr("Gỡ", "Remove")) {
                        if let existing = aiService.customSkills.first(where: { $0.slashCommand.lowercased() == pack.slashCommand.lowercased() }) {
                            aiService.deleteCustomSkill(id: existing.id)
                            statusBanner = preferences.tr("Đã gỡ \(pack.slashCommand).", "Removed \(pack.slashCommand).")
                        }
                    }
                    .font(.caption.bold())
                    .buttonStyle(.bordered)
                } else {
                    Button(preferences.tr("Cài", "Install")) {
                        aiService.addCustomSkill(
                            slashCommand: pack.slashCommand,
                            title: pack.title,
                            instruction: pack.instruction
                        )
                        statusBanner = preferences.tr("Đã cài \(pack.slashCommand) — gõ \(pack.slashCommand) trong khung Agent!", "Installed \(pack.slashCommand) — type \(pack.slashCommand) in Agent chat!")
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

                if canExportToRepo {
                    Button(preferences.tr("Lưu vào .3012/skills/", "Save to .3012/skills/")) {
                        exportToWorkspace(pack)
                    }
                    .font(.caption2)
                    .foregroundColor(.secondary)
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

    private func loadWorkspaceSkills() {
        let dir = workspace.rootURL.appendingPathComponent(".3012/skills", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            workspaceSkills = []
            return
        }
        workspaceSkills = entries
            .filter { $0.pathExtension.lowercased() == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url in
                guard let content = TextFileTransaction.readSnapshot(at: url, maxBytes: 64 * 1024) else { return nil }
                return SkillHubCore.parseWorkspaceSkillMarkdown(fileName: url.lastPathComponent, content: content)
            }
    }

    private func exportToWorkspace(_ pack: CuratedSkillPack) {
        let dir = workspace.rootURL.appendingPathComponent(".3012/skills", isDirectory: true)
        let slug = pack.slashCommand.replacingOccurrences(of: "/", with: "")
        let target = dir.appendingPathComponent("\(slug).md")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try TextFileTransaction.write(SkillHubCore.renderWorkspaceSkillMarkdown(skill: pack), to: target)
            loadWorkspaceSkills()
            statusBanner = preferences.tr("Đã lưu vào .3012/skills/\(slug).md", "Saved to .3012/skills/\(slug).md")
        } catch {
            statusBanner = error.localizedDescription
        }
    }
}
