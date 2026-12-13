import SwiftUI
import UIKit

/// AI Model Arena: run 2 configured AI profiles side-by-side on the exact same prompt & code context,
/// compare latency/quality live, and copy or adopt the winning response in 1 tap.
public struct AIArenaSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var aiService: AIAgentService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences

    @State private var leftProfileID: UUID? = nil
    @State private var rightProfileID: UUID? = nil
    @State private var promptInput: String = ""
    @State private var includeActiveFile: Bool = true

    @State private var leftText: String = ""
    @State private var rightText: String = ""
    @State private var leftMeta: String = ""
    @State private var rightMeta: String = ""
    @State private var leftRunning: Bool = false
    @State private var rightRunning: Bool = false
    @State private var noticeBanner: String? = nil

    @State private var leftTask: Task<Void, Never>? = nil
    @State private var rightTask: Task<Void, Never>? = nil

    public init(
        aiService: AIAgentService,
        workspace: WorkspaceManager,
        preferences: EditorPreferences
    ) {
        self.aiService = aiService
        self.workspace = workspace
        self.preferences = preferences
    }

    private var eligibleProfiles: [AIProviderProfile] {
        aiService.profiles.filter { $0.format != .codexAccount }
    }

    private var isAnyRunning: Bool { leftRunning || rightRunning }

    public var body: some View {
        let palette = preferences.activePalette

        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                if eligibleProfiles.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "square.split.2x1")
                            .font(.system(size: 34))
                            .foregroundColor(.accentColor)
                        Text(preferences.tr("Chưa có cấu hình AI để so sánh", "No AI Profiles Configured"))
                            .font(.headline)
                        Text(preferences.tr(
                            "Thêm ít nhất 2 nhà cung cấp AI (như Groq Free, Gemini Free, GitHub Models, DeepSeek...) trong Cấu hình AI để so sánh trực tiếp trong Arena.",
                            "Add at least 2 AI providers (e.g. Groq Free, Gemini Free, GitHub Models, DeepSeek) in AI Settings to battle them side-by-side."
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    // Model A vs Model B Selector Bar
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            profilePicker(label: "Model A", selection: $leftProfileID, accent: .blue)
                            Text("VS")
                                .font(.system(size: 11, weight: .black, design: .monospaced))
                                .foregroundColor(.orange)
                            profilePicker(label: "Model B", selection: $rightProfileID, accent: .purple)
                        }

                        HStack(spacing: 8) {
                            TextField(
                                preferences.tr("Nhập bài toán / yêu cầu code để 2 model đấu trực tiếp...", "Enter prompt to benchmark both models..."),
                                text: $promptInput
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5))
                            .onSubmit { startArenaBattle() }

                            if isAnyRunning {
                                Button {
                                    stopBattle()
                                } label: {
                                    Image(systemName: "stop.circle.fill")
                                        .font(.system(size: 24))
                                        .foregroundColor(.red)
                                }
                            } else {
                                Button {
                                    startArenaBattle()
                                } label: {
                                    Image(systemName: "arrow.up.circle.fill")
                                        .font(.system(size: 26))
                                        .foregroundColor(promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .gray : Color.accentColor)
                                }
                                .disabled(promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }

                        HStack {
                            if let tab = workspace.activeTab {
                                Toggle(preferences.tr("Đính kèm file \(tab.title)", "Attach \(tab.title)"), isOn: $includeActiveFile)
                                    .font(.caption)
                            }
                            Spacer()
                            if let noticeBanner {
                                Text(noticeBanner)
                                    .font(.caption2.bold())
                                    .foregroundColor(.green)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))

                    Divider()

                    // Side-by-Side (Wide) or Stacked (Compact iPhone) Output Cards
                    GeometryReader { geo in
                        if geo.size.width >= 620 {
                            HStack(spacing: 10) {
                                arenaCard(title: "Model A", accent: .blue, meta: leftMeta, text: leftText, running: leftRunning, palette: palette)
                                arenaCard(title: "Model B", accent: .purple, meta: rightMeta, text: rightText, running: rightRunning, palette: palette)
                            }
                            .padding(10)
                        } else {
                            VStack(spacing: 10) {
                                arenaCard(title: "Model A", accent: .blue, meta: leftMeta, text: leftText, running: leftRunning, palette: palette)
                                arenaCard(title: "Model B", accent: .purple, meta: rightMeta, text: rightText, running: rightRunning, palette: palette)
                            }
                            .padding(10)
                        }
                    }
                }
            }
            .navigationTitle("AI Model Arena")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        stopBattle()
                        dismiss()
                    }
                }
            }
            .onAppear {
                if leftProfileID == nil {
                    leftProfileID = aiService.activeProfile?.id ?? eligibleProfiles.first?.id
                }
                if rightProfileID == nil {
                    rightProfileID = eligibleProfiles.first(where: { $0.id != leftProfileID })?.id ?? eligibleProfiles.first?.id
                }
            }
            .onDisappear {
                stopBattle()
            }
        }
    }

    @ViewBuilder
    private func profilePicker(label: String, selection: Binding<UUID?>, accent: Color) -> some View {
        Menu {
            ForEach(eligibleProfiles) { profile in
                Button {
                    selection.wrappedValue = profile.id
                } label: {
                    if selection.wrappedValue == profile.id {
                        Label("\(profile.name) (\(profile.resolvedModelID))", systemImage: "checkmark")
                    } else {
                        Text("\(profile.name) (\(profile.resolvedModelID))")
                    }
                }
            }
        } label: {
            let chosen = eligibleProfiles.first(where: { $0.id == selection.wrappedValue })
            HStack(spacing: 4) {
                Circle().fill(accent).frame(width: 7, height: 7)
                Text(chosen?.name ?? label)
                    .font(.system(size: 11.5, weight: .bold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(accent.opacity(0.14))
            .foregroundColor(accent)
            .cornerRadius(7)
        }
    }

    @ViewBuilder
    private func arenaCard(
        title: String,
        accent: Color,
        meta: String,
        text: String,
        running: Bool,
        palette: IDEColorPalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(accent)
                if running {
                    ProgressView().scaleEffect(0.65)
                }
                Text(meta)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer()
                if !text.isEmpty && !running {
                    Button {
                        UIPasteboard.general.string = text
                        noticeBanner = preferences.tr("Đã chọn & chép kết quả \(title)!", "Copied \(title) winner response!")
                    } label: {
                        Text(preferences.tr("Chọn & Chép", "Pick & Copy"))
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(accent.opacity(0.20))
                            .foregroundColor(accent)
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(hex: palette.headerBackground))

            Divider()

            ScrollView {
                Text(text.isEmpty ? (running ? "..." : preferences.tr("Chưa có phản hồi.", "No response yet.")) : text)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(Color(hex: palette.foreground))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
                    .textSelection(.enabled)
            }
            .background(Color(hex: palette.editorBackground))
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(accent.opacity(0.35), lineWidth: 1))
    }

    private func stopBattle() {
        leftTask?.cancel()
        rightTask?.cancel()
        leftTask = nil
        rightTask = nil
        leftRunning = false
        rightRunning = false
    }

    private func startArenaBattle() {
        let cleanPrompt = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPrompt.isEmpty else { return }
        stopBattle()
        noticeBanner = nil
        leftText = ""
        rightText = ""
        leftMeta = ""
        rightMeta = ""

        var fullUserPrompt = cleanPrompt
        if includeActiveFile, let active = workspace.activeTab {
            let rel = workspace.relativePath(for: active.fileURL)
            if !AgentContextSecretGuard.isSensitivePath(rel) {
                fullUserPrompt += "\n\nActive File (\(rel)):\n```\n\(String(active.content.prefix(5000)))\n```"
            }
        }
        let sysPrompt = "You are a senior software engineer competing in a live coding benchmark. Give a concise, accurate, directly usable answer."
        let history = [AIChatTurn(role: .user, text: fullUserPrompt)]

        if let lid = leftProfileID {
            leftRunning = true
            leftTask = Task { @MainActor in
                defer { leftRunning = false }
                let t0 = Date()
                let prepared = await aiService.streamDirectTurn(profileID: lid, systemPrompt: sysPrompt, history: history)
                switch prepared {
                case .failure(let err):
                    leftMeta = "Error"
                    leftText = err.localizedDescription
                case .success(let req):
                    leftMeta = req.modelLabel
                    do {
                        for try await chunk in req.stream {
                            if Task.isCancelled { break }
                            leftText += chunk
                        }
                        let ms = Int(Date().timeIntervalSince(t0) * 1000)
                        leftMeta = "\(req.modelLabel) • \(ms)ms • \(leftText.count) ch"
                    } catch {
                        if !Task.isCancelled {
                            leftText += "\n\n[Error] \(error.localizedDescription)"
                        }
                    }
                }
            }
        }

        if let rid = rightProfileID {
            rightRunning = true
            rightTask = Task { @MainActor in
                defer { rightRunning = false }
                let t0 = Date()
                let prepared = await aiService.streamDirectTurn(profileID: rid, systemPrompt: sysPrompt, history: history)
                switch prepared {
                case .failure(let err):
                    rightMeta = "Error"
                    rightText = err.localizedDescription
                case .success(let req):
                    rightMeta = req.modelLabel
                    do {
                        for try await chunk in req.stream {
                            if Task.isCancelled { break }
                            rightText += chunk
                        }
                        let ms = Int(Date().timeIntervalSince(t0) * 1000)
                        rightMeta = "\(req.modelLabel) • \(ms)ms • \(rightText.count) ch"
                    } catch {
                        if !Task.isCancelled {
                            rightText += "\n\n[Error] \(error.localizedDescription)"
                        }
                    }
                }
            }
        }
    }
}
