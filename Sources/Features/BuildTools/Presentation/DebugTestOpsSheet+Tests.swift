import Darwin
import Foundation
import SwiftUI
import UIKit

extension DebugTestOpsSheet {
    // MARK: - Tab 1: Test Explorer & LCOV Coverage (#22)

    @ViewBuilder
    var testExplorerTab: some View {
        let hasSSHMount = boundRemoteDirectory != nil

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Control Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(L10n.tr("Trình chạy Kiểm thử & Độ phủ", "Test Explorer & Coverage"), systemImage: "checkmark.shield.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                        Spacer()
                        Text(L10n.tr("Tự động: \(detectedFramework.displayName)", "Auto: {0}", values: ["\(detectedFramework.displayName)"]))
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.15))
                            .foregroundColor(.blue)
                            .clipShape(Capsule())
                    }

                    HStack {
                        Text(L10n.tr("Framework", "Framework"))
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Picker(L10n.tr("Khung phát triển", "Framework"), selection: $selectedFramework) {
                            ForEach(TestFrameworkKind.allCases) { fw in
                                Text(fw.displayName).tag(fw)
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    Toggle(isOn: $testWithCoverage) {
                        Text(L10n.tr("Thu thập độ phủ mã (LCOV)", "Collect Code Coverage (LCOV)"))
                            .font(.system(size: 13))
                    }
                    .tint(.green)

                    HStack(spacing: 8) {
                        Button {
                            testTask?.cancel()
                            testTask = Task { @MainActor in
                                await runAllTestsOnSSH()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if isRunningTests {
                                    ProgressView()
                                } else {
                                    Image(systemName: "play.fill")
                                }
                                Text(L10n.tr("Chạy toàn bộ Test", "Run All Tests"))
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRunningTests || rerunningTestID != nil || !hasSSHMount)

                        Button {
                            showTestOfflinePaste.toggle()
                        } label: {
                            Label(L10n.tr("Offline", "Offline"), systemImage: "doc.text")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                    }

                    if !hasSSHMount {
                        Text(L10n.tr(
                            "Mount workspace qua SSH VPS để chạy test trực tiếp, hoặc dán kết quả test & LCOV offline.",
                            "Mount this workspace via SSH VPS to run tests directly, or paste test & LCOV output offline."
                        ))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Offline Paste Inspector
                if showTestOfflinePaste {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.tr("Dán đầu ra Test (\(selectedFramework.displayName))", "Paste Test Output ({0})", values: ["\(selectedFramework.displayName)"]))
                            .font(.system(size: 12.5, weight: .semibold))
                        TextEditor(text: $testOfflineOutputPaste)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(minHeight: 80, maxHeight: 130)
                            .padding(4)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)

                        Text(L10n.tr("Dán nội dung LCOV (tùy chọn)", "Paste LCOV Coverage (optional)"))
                            .font(.system(size: 12.5, weight: .semibold))
                        TextEditor(text: $testOfflineLCOVPaste)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(minHeight: 70, maxHeight: 110)
                            .padding(4)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)

                        Button {
                            parseOfflineTestsAndLCOV()
                        } label: {
                            Label(L10n.tr("Phân tích Kết quả & LCOV", "Parse Output & LCOV"), systemImage: "magnifyingglass")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(
                            testOfflineOutputPaste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                && testOfflineLCOVPaste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }

                // Summary Chips & Filters
                if let summary = testSummary {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            summaryChip(title: L10n.tr("Đạt", "Passed"), value: "\(summary.passedCount)", color: .green)
                            summaryChip(title: L10n.tr("Lỗi", "Failed"), value: "\(summary.failedCount)", color: .red)
                            summaryChip(title: L10n.tr("Bỏ qua", "Skipped"), value: "\(summary.skippedCount)", color: .orange)
                            if let totalMs = summary.totalDurationMs {
                                summaryChip(title: L10n.tr("Thời gian", "Time"), value: "\(totalMs)ms", color: .blue)
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                testFilterPill(.all, label: L10n.tr("Tất cả (\(summary.cases.count))", "All ({0})", values: ["\(summary.cases.count)"]))
                                testFilterPill(.failed, label: L10n.tr("Lỗi (\(summary.failedCount))", "Failed ({0})", values: ["\(summary.failedCount)"]))
                                testFilterPill(.passed, label: L10n.tr("Đạt (\(summary.passedCount))", "Passed ({0})", values: ["\(summary.passedCount)"]))
                                testFilterPill(.skipped, label: L10n.tr("Bỏ qua (\(summary.skippedCount))", "Skipped ({0})", values: ["\(summary.skippedCount)"]))
                            }
                        }

                        if filteredTestCases.isEmpty {
                            Text(L10n.tr("Không có test case nào khớp bộ lọc.", "No test cases match the active filter."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(Array(filteredTestCases.enumerated()), id: \.offset) { _, testCase in
                                testCaseRow(testCase, hasSSHMount: hasSSHMount)
                            }
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }

                if !testRawOutput.isEmpty && (testSummary?.cases.isEmpty ?? true) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Đầu ra Kiểm thử gốc", "Raw Test Output"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(String(testRawOutput.prefix(6000)))
                                .font(.system(size: 10.5, design: .monospaced))
                                .padding(8)
                        }
                        .frame(maxHeight: 140)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .cornerRadius(8)
                    }
                }

                // LCOV Coverage Section
                VStack(alignment: .leading, spacing: 8) {
                    Label(
                        L10n.tr("Độ phủ mã LCOV (\(coverageSummaries.count) tệp)", "LCOV File Coverage ({0} files)", values: ["\(coverageSummaries.count)"]),
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.system(size: 13.5, weight: .semibold))

                    if coverageSummaries.isEmpty {
                        Text(L10n.tr("Chưa có dữ liệu LCOV. Bật Độ phủ khi chạy test hoặc dán nội dung LCOV.", "No LCOV data yet. Enable Coverage when running tests or paste LCOV content."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(Array(coverageSummaries.enumerated()), id: \.offset) { _, cov in
                            Button {
                                let targetLine = cov.uncoveredLines.first ?? 1
                                safeJumpToWorkspaceLocation(rawPath: cov.filePath, line: targetLine)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text(cov.filePath)
                                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text(String(format: "%.1f%% (%d/%d)", cov.percentage, cov.linesHit, cov.linesFound))
                                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                                            .foregroundColor(coverageColor(cov.percentage))
                                    }

                                    ProgressView(value: min(max(cov.percentage, 0), 100), total: 100)
                                        .tint(coverageColor(cov.percentage))

                                    if !cov.uncoveredLines.isEmpty {
                                        let previewLines = cov.uncoveredLines.prefix(10).map(String.init).joined(separator: ", ")
                                        let suffix = cov.uncoveredLines.count > 10 ? " (+\(cov.uncoveredLines.count - 10))" : ""
                                        Text(L10n.tr("Dòng chưa phủ: \(previewLines)\(suffix)", "Uncovered lines: {0}{1}", values: ["\(previewLines)", "\(suffix)"]))
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(9)
                                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                .cornerRadius(8)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    private func summaryChip(title: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundColor(color)
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(color.opacity(0.12))
        .cornerRadius(8)
    }

    private func testFilterPill(_ filter: TestFilterKind, label: String) -> some View {
        let active = testFilter == filter
        return Button {
            testFilter = filter
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(active ? Color.accentColor : Color(uiColor: .tertiarySystemGroupedBackground))
                .foregroundColor(active ? .white : .primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func testCaseRow(_ testCase: TestCaseResult, hasSSHMount: Bool) -> some View {
        let isExpanded = expandedFailedTestIDs.contains(testCase.id)
        let iconName: String = {
            switch testCase.outcome {
            case .passed: return "checkmark.circle.fill"
            case .failed: return "xmark.circle.fill"
            case .skipped: return "minus.circle.fill"
            }
        }()
        let iconColor: Color = {
            switch testCase.outcome {
            case .passed: return .green
            case .failed: return .red
            case .skipped: return .orange
            }
        }()

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: iconName)
                    .foregroundColor(iconColor)
                    .font(.system(size: 14))

                VStack(alignment: .leading, spacing: 2) {
                    Text(testCase.name)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.primary)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text(testCase.suite)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let ms = testCase.durationMs {
                            Text("\(ms)ms")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Spacer()

                if testCase.outcome == .failed {
                    Button {
                        testTask?.cancel()
                        testTask = Task { @MainActor in
                            await rerunSingleTestCase(testCase)
                        }
                    } label: {
                        if rerunningTestID == testCase.id {
                            ProgressView()
                        } else {
                            Label(L10n.tr("Chạy lại", "Re-Run"), systemImage: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!hasSSHMount || isRunningTests || rerunningTestID != nil)
                }

                if let filePath = testCase.filePath {
                    Button {
                        safeJumpToWorkspaceLocation(rawPath: filePath, line: testCase.lineNumber ?? 1)
                    } label: {
                        Image(systemName: "arrow.right.circle.fill")
                            .foregroundColor(.blue)
                    }
                    .buttonStyle(.plain)
                }

                if testCase.failureMessage != nil {
                    Button {
                        if isExpanded {
                            expandedFailedTestIDs.remove(testCase.id)
                        } else {
                            expandedFailedTestIDs.insert(testCase.id)
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if isExpanded, let failMsg = testCase.failureMessage, !failMsg.isEmpty {
                Text(failMsg)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.red)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08))
                    .cornerRadius(6)
                    .textSelection(.enabled)
            }
        }
        .padding(9)
        .background(Color(uiColor: .tertiarySystemGroupedBackground))
        .cornerRadius(8)
    }

    private func coverageColor(_ pct: Double) -> Color {
        if pct >= 80.0 { return .green }
        if pct >= 50.0 { return .orange }
        return .red
    }

    private func runAllTestsOnSSH() async {
        guard !isRunningTests, rerunningTestID == nil else { return }
        guard let remoteDir = boundRemoteDirectory else {
            errorNotice = L10n.tr("Cần mount workspace qua SSH VPS để chạy test.", "Mount this workspace via SSH VPS to run tests.")
            return
        }

        let fw = selectedFramework
        let collectCov = testWithCoverage
        let cmd = TestExplorerCore.buildRunAllCommand(framework: fw, withCoverage: collectCov)

        testRunID &+= 1
        let runID = testRunID
        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        rerunningTestID = nil
        isRunningTests = true
        errorNotice = nil
        defer {
            if testRunID == runID {
                isRunningTests = false
                testTask = nil
            }
        }

        await sshService.flushPendingSFTPWrites()
        guard !Task.isCancelled,
              testRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch,
              sshService.isConnected else {
            return
        }

        let wrapped = "cd \(SSHWorkspaceService.shellQuote(remoteDir)) && (\(cmd))"
        let output = await sshService.executeCommandOnVPS(wrapped)

        guard !Task.isCancelled,
              testRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch else {
            return
        }

        if Self.isSSHErrorOutput(output) {
            actionNotice = nil
            errorNotice = output
            return
        }

        testRawOutput = output
        let parsed = TestExplorerCore.parseTestOutput(output, framework: fw)
        testSummary = parsed
        recomputeFilteredTestCases()

        if collectCov {
            let lcovCmd = "cd \(SSHWorkspaceService.shellQuote(remoteDir)) && W=$(pwd -P) && for f in coverage.lcov coverage/lcov.info lcov.info; do if [ -f \"$f\" ] && [ ! -L \"$f\" ] && [ ! -L coverage ]; then D=$(cd \"$(dirname -- \"$f\")\" 2>/dev/null && pwd -P); case \"$D/$(basename -- \"$f\")\" in \"$W\"/*) head -c 2097152 \"$f\"; break ;; esac; fi; done"
            let lcovOut = await sshService.executeCommandOnVPS(lcovCmd)
            guard !Task.isCancelled,
                  testRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
                  sshService.connectionEpoch == capturedEpoch else {
                return
            }
            if !Self.isSSHErrorOutput(lcovOut) {
                coverageSummaries = TestExplorerCore.parseLCOVCoverage(lcovOut)
            }
        } else {
            coverageSummaries = []
        }

        actionNotice = L10n.tr(
            "Hoàn tất \(fw.displayName): \(parsed.passedCount) đạt, \(parsed.failedCount) lỗi, \(parsed.skippedCount) bỏ qua.",
            "Finished {0}: {1} passed, {2} failed, {3} skipped.", values: ["\(fw.displayName)", "\(parsed.passedCount)", "\(parsed.failedCount)", "\(parsed.skippedCount)"])
    }

    private func rerunSingleTestCase(_ testCase: TestCaseResult) async {
        guard !isRunningTests, rerunningTestID == nil else { return }
        guard let remoteDir = boundRemoteDirectory else {
            errorNotice = L10n.tr("Cần mount workspace qua SSH VPS để chạy lại test.", "Mount this workspace via SSH VPS to re-run this test.")
            return
        }
        let fw = testSummary?.framework ?? selectedFramework
        guard let cmd = TestExplorerCore.buildRerunSingleTestCommand(
            framework: fw,
            suite: testCase.suite,
            testName: testCase.name
        ) else {
            errorNotice = L10n.tr("Từ chối chạy lại test vì tên suite/test không an toàn.", "Refused to re-run test due to unsafe suite or test name.")
            return
        }

        testRunID &+= 1
        let runID = testRunID
        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        rerunningTestID = testCase.id
        errorNotice = nil
        defer {
            if testRunID == runID {
                rerunningTestID = nil
                testTask = nil
            }
        }

        await sshService.flushPendingSFTPWrites()
        guard !Task.isCancelled,
              testRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch,
              sshService.isConnected else {
            return
        }

        let wrapped = "cd \(SSHWorkspaceService.shellQuote(remoteDir)) && (\(cmd))"
        let output = await sshService.executeCommandOnVPS(wrapped)

        guard !Task.isCancelled,
              testRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch else {
            return
        }

        if Self.isSSHErrorOutput(output) {
            actionNotice = nil
            errorNotice = output
            return
        }

        let singleSummary = TestExplorerCore.parseTestOutput(output, framework: fw)
        if let updated = singleSummary.cases.first(where: { $0.name == testCase.name }) ?? singleSummary.cases.first,
           let existing = testSummary {
            var mergedCases = existing.cases
            if let idx = mergedCases.firstIndex(where: { $0.id == testCase.id }) {
                mergedCases[idx] = updated
            }
            let passed = mergedCases.filter { $0.outcome == .passed }.count
            let failed = mergedCases.filter { $0.outcome == .failed }.count
            let skipped = mergedCases.filter { $0.outcome == .skipped }.count
            testSummary = TestSuiteSummary(
                framework: existing.framework,
                cases: mergedCases,
                passedCount: passed,
                failedCount: failed,
                skippedCount: skipped,
                totalDurationMs: existing.totalDurationMs
            )
            recomputeFilteredTestCases()
            actionNotice = L10n.tr(
                "Đã chạy lại \(testCase.name): \(updated.outcome.rawValue.uppercased()).",
                "Re-ran {0}: {1}.", values: ["\(testCase.name)", "\(updated.outcome.rawValue.uppercased())"])
        } else {
            actionNotice = L10n.tr("Đã chạy lại \(testCase.name).", "Re-ran {0}.", values: ["\(testCase.name)"])
        }
    }

    private func parseOfflineTestsAndLCOV() {
        let outText = testOfflineOutputPaste.trimmingCharacters(in: .whitespacesAndNewlines)
        if !outText.isEmpty {
            let parsed = TestExplorerCore.parseTestOutput(testOfflineOutputPaste, framework: selectedFramework)
            testSummary = parsed
            recomputeFilteredTestCases()
        }
        let lcovText = testOfflineLCOVPaste.trimmingCharacters(in: .whitespacesAndNewlines)
        if !lcovText.isEmpty {
            coverageSummaries = TestExplorerCore.parseLCOVCoverage(testOfflineLCOVPaste)
        }
        errorNotice = nil
        actionNotice = L10n.tr(
            "Đã phân tích offline \(testSummary?.cases.count ?? 0) test và \(coverageSummaries.count) tệp LCOV.",
            "Parsed {0} test cases and {1} LCOV files offline.", values: ["\(testSummary?.cases.count ?? 0)", "\(coverageSummaries.count)"])
    }
}
