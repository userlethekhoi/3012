import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit

extension DeveloperPowerToolsSheet {
    // MARK: - 1. Competitive Programming Multi-Test Judge
    var cpJudgeView: some View {
        Form {
            Section {
                if let tab = workspace.activeTab {
                    HStack {
                        Label(tab.title, systemImage: "doc.text")
                        Spacer()
                        Text(tab.language.rawValue)
                            .font(.caption.monospaced())
                            .foregroundColor(.secondary)
                    }
                } else {
                    Text(preferences.tr("Hãy mở 1 file code (C++, Python, Go...) để chấm test.", "Open a code file to judge test cases."))
                        .foregroundColor(.secondary)
                }

                HStack {
                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                        testCases.append(CPTestCaseItem(input: "", expectedOutput: ""))
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus.circle")
                            Text(preferences.tr("Thêm Test", "Add Test"))
                        }
                        .font(.system(size: 12, weight: .semibold))
                    }

                    Spacer()

                    IDEPillButton(prominence: .prominent, tint: .accentColor) {
                        startCPJudge()
                    } label: {
                        HStack(spacing: 6) {
                            if isJudging { ProgressView().scaleEffect(0.75) }
                            Text(preferences.tr("Chấm toàn bộ (\(testCases.count))", "Run All Tests ({0})", values: ["\(testCases.count)"]))
                                .font(.system(size: 12.5, weight: .bold))
                        }
                    }
                    .disabled(isJudging || workspace.activeTab == nil)
                }
            }

            ForEach(Array(testCases.enumerated()), id: \.element.id) { idx, tc in
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(L10n.tr("Kiểm thử số \(idx + 1)", "Test #{0}", values: ["\(idx + 1)"]))
                                .font(.system(size: 13, weight: .bold))
                            Spacer()
                            if let ms = tc.durationMs {
                                Text("\(ms) ms")
                                    .font(.caption.monospaced())
                                    .foregroundColor(.secondary)
                            }
                            if let passed = tc.passed {
                                Text(passed ? "AC" : "WA")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background((passed ? Color.green : Color.red).opacity(0.2))
                                    .foregroundColor(passed ? .green : .red)
                                    .clipShape(Capsule())
                            }
                            Button(role: .destructive) {
                                testCases.removeAll { $0.id == tc.id }
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundColor(.red)
                            }
                            .buttonStyle(.borderless)
                        }

                        Text(L10n.tr("Đầu vào (stdin):", "Input (stdin):"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        TextEditor(text: bindingForTestCaseInput(id: tc.id))
                            .font(.system(size: 12, design: .monospaced))
                            .frame(minHeight: 54)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

                        Text(L10n.tr("Kết quả mong đợi:", "Expected Output:"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        TextEditor(text: bindingForTestCaseExpected(id: tc.id))
                            .font(.system(size: 12, design: .monospaced))
                            .frame(minHeight: 54)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

                        if !tc.actualOutput.isEmpty {
                            Text(L10n.tr("Kết quả thực tế:", "Actual Output:"))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text(tc.actualOutput)
                                .font(.system(size: 12, design: .monospaced))
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(uiColor: .secondarySystemGroupedBackground))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                                .cornerRadius(6)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func bindingForTestCaseInput(id: UUID) -> Binding<String> {
        Binding(
            get: { testCases.first(where: { $0.id == id })?.input ?? "" },
            set: { newValue in
                if let idx = testCases.firstIndex(where: { $0.id == id }) {
                    testCases[idx].input = newValue
                }
            }
        )
    }

    private func bindingForTestCaseExpected(id: UUID) -> Binding<String> {
        Binding(
            get: { testCases.first(where: { $0.id == id })?.expectedOutput ?? "" },
            set: { newValue in
                if let idx = testCases.firstIndex(where: { $0.id == id }) {
                    testCases[idx].expectedOutput = newValue
                }
            }
        )
    }

    private func startCPJudge() {
        cpJudgeTask?.cancel()
        cpJudgeRunID &+= 1
        let runID = cpJudgeRunID
        cpJudgeTask = Task { @MainActor in
            await runAllTests(runID: runID)
        }
    }

    private func runAllTests(runID: UInt64) async {
        guard let initialTab = workspace.activeTab,
              await workspace.saveAllTabsAsync(),
              let tab = workspace.activeTab,
              tab.editorSessionID == initialTab.editorSessionID else {
            if cpJudgeRunID == runID {
                cpJudgeTask = nil
            }
            return
        }
        let snapshot = testCases
        let codeSnapshot = tab.content
        let langSnapshot = tab.language
        let titleSnapshot = tab.title
        let rootSnapshot = workspace.rootURL
        let entrySnapshot = workspace.relativePath(for: tab.fileURL)
        isJudging = true
        defer {
            if cpJudgeRunID == runID {
                isJudging = false
                cpJudgeTask = nil
            }
        }

        for item in snapshot {
            guard !Task.isCancelled, cpJudgeRunID == runID, workspace.rootURL == rootSnapshot else { break }
            let res = await runner.executeCodeSnapshot(
                code: codeSnapshot,
                language: langSnapshot,
                fileName: titleSnapshot,
                stdin: item.input,
                sshService: sshService,
                projectRoot: rootSnapshot,
                entryPath: entrySnapshot,
                bypassCache: false
            )
            guard !Task.isCancelled, cpJudgeRunID == runID, workspace.rootURL == rootSnapshot else { break }
            guard let idx = testCases.firstIndex(where: { $0.id == item.id }) else { continue }
            let normActual = normalizeCPOutput(res.output)
            let normExpected = normalizeCPOutput(testCases[idx].expectedOutput)
            testCases[idx].actualOutput = res.output
            testCases[idx].durationMs = res.durationMs
            testCases[idx].passed = !res.failed && (normActual == normExpected)
        }
    }

    private func normalizeCPOutput(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var methodAllowsBody: Bool {
        !["GET", "HEAD", "DELETE"].contains(httpMethod)
    }
}
