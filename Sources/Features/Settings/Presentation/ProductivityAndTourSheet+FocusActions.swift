import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ProductivityAndTourSheet {
    // MARK: - Actions: Pomodoro & Dev Activity (#37)

    func syncDetectedLanguage() {
        let ext = workspace.activeTab?.fileURL.pathExtension ?? ""
        let detected = ext.isEmpty ? "Swift" : PomodoroAndActivityCore.languageName(forFileExtension: ext)
        pomodoroState.activeLanguage = detected
    }

    func loadActivityRecordsFromDefaults() {
        if let data = UserDefaults.standard.data(forKey: ProductivityAndTourSheet.activityLogDefaultsKey) {
            activityRecords = PomodoroAndActivityCore.decodeRecords(data)
        } else {
            activityRecords = []
        }
        recomputeActivitySummary()
    }

    private func persistActivityRecords() {
        if let encoded = PomodoroAndActivityCore.encodeRecords(activityRecords) {
            UserDefaults.standard.set(encoded, forKey: ProductivityAndTourSheet.activityLogDefaultsKey)
        }
        recomputeActivitySummary()
    }

    private func recomputeActivitySummary() {
        let todayKey = PomodoroAndActivityCore.dayKey(for: Date())
        activitySummary = PomodoroAndActivityCore.summarize(records: activityRecords, todayKey: todayKey)
    }

    func selectPomodoroPreset(_ preset: PomodoroPreset) {
        pausePomodoroTimer()
        let currentLang = pomodoroState.activeLanguage
        let completed = pomodoroState.completedWorkSessions
        pomodoroState = PomodoroState(
            phase: .work,
            preset: preset,
            remainingSeconds: preset.workSeconds,
            isRunning: false,
            completedWorkSessions: completed,
            activeLanguage: currentLang
        )
    }

    func startPomodoroTimer() {
        pomodoroTimerTask?.cancel()
        pomodoroTimerRunID &+= 1
        let runID = pomodoroTimerRunID
        pomodoroState.isRunning = true
        lastTimerTickDate = Date()
        pomodoroTimerTask = Task { @MainActor in
            while !Task.isCancelled && pomodoroTimerRunID == runID && pomodoroState.isRunning {
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    break
                }
                guard !Task.isCancelled, pomodoroTimerRunID == runID, pomodoroState.isRunning else { break }
                let now = Date()
                let elapsed = max(1, min(3_600, Int(now.timeIntervalSince(lastTimerTickDate).rounded(.down))))
                lastTimerTickDate = now
                applyPomodoroTick(seconds: elapsed, at: now)
            }
        }
    }

    func pausePomodoroTimer() {
        pomodoroTimerTask?.cancel()
        pomodoroTimerTask = nil
        pomodoroTimerRunID &+= 1
        pomodoroState.isRunning = false
    }

    func skipPomodoroPhase() {
        pausePomodoroTimer()
        pomodoroState = pomodoroState.skippedToNextPhase()
    }

    func resetPomodoroPhase() {
        pausePomodoroTimer()
        pomodoroState = pomodoroState.resetCurrentPhase()
    }

    private func applyPomodoroTick(seconds: Int, at now: Date) {
        let result = pomodoroState.ticked(by: seconds)
        pomodoroState = result.state
        if result.didCompletePhase {
            pausePomodoroTimer()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if result.completedWorkSeconds > 0 {
                let record = DevActivitySessionRecord(
                    dayKey: PomodoroAndActivityCore.dayKey(for: now),
                    language: pomodoroState.activeLanguage,
                    durationSeconds: result.completedWorkSeconds,
                    completedPomodoros: 1,
                    recordedAtEpoch: now.timeIntervalSince1970
                )
                activityRecords.append(record)
                if activityRecords.count > PomodoroAndActivityCore.maxStoredRecords {
                    activityRecords = Array(activityRecords.suffix(PomodoroAndActivityCore.maxStoredRecords))
                }
                persistActivityRecords()
                actionNotice = L10n.tr(
                    "Hoàn thành 1 Pomodoro (\(pomodoroState.activeLanguage))! Đến giờ \(pomodoroPhaseLocalizedTitle(pomodoroState.phase)).",
                    "Completed 1 Pomodoro ({0})! Time for {1}.", values: ["\(pomodoroState.activeLanguage)", "\(pomodoroPhaseLocalizedTitle(pomodoroState.phase))"])
            } else {
                actionNotice = L10n.tr(
                    "Hết giờ nghỉ — sẵn sàng cho phiên tập trung tiếp theo!",
                    "Break complete — ready for your next focus session!"
                )
            }
        }
    }

    func logPartialElapsedFocus() {
        guard pomodoroState.phase == .work else { return }
        let elapsed = max(0, pomodoroState.totalPhaseSeconds - pomodoroState.remainingSeconds)
        guard elapsed >= 60 else { return }
        pausePomodoroTimer()
        let loggedLanguage = pomodoroState.activeLanguage
        pomodoroState = pomodoroState.resetCurrentPhase()
        let now = Date()
        let record = DevActivitySessionRecord(
            dayKey: PomodoroAndActivityCore.dayKey(for: now),
            language: loggedLanguage,
            durationSeconds: elapsed,
            completedPomodoros: 0,
            recordedAtEpoch: now.timeIntervalSince1970
        )
        activityRecords.append(record)
        if activityRecords.count > PomodoroAndActivityCore.maxStoredRecords {
            activityRecords = Array(activityRecords.suffix(PomodoroAndActivityCore.maxStoredRecords))
        }
        persistActivityRecords()
        actionNotice = L10n.tr(
            "Đã ghi nhận \(PomodoroAndActivityCore.formatDuration(elapsed)) lập trình \(loggedLanguage).",
            "Logged {0} of {1} focus time.", values: ["\(PomodoroAndActivityCore.formatDuration(elapsed))", "\(loggedLanguage)"])
    }

    func resetActivityHistory() {
        activityRecords = []
        UserDefaults.standard.removeObject(forKey: ProductivityAndTourSheet.activityLogDefaultsKey)
        recomputeActivitySummary()
        actionNotice = L10n.tr("Đã xóa lịch sử hoạt động lập trình.", "Cleared developer activity history.")
    }

    func pomodoroPhaseLocalizedTitle(_ phase: PomodoroPhase) -> String {
        switch phase {
        case .work: return L10n.tr("Tập trung", "Focus Work")
        case .shortBreak: return L10n.tr("Nghỉ ngắn", "Short Break")
        case .longBreak: return L10n.tr("Nghỉ dài", "Long Break")
        }
    }

    func pomodoroPhaseColor(_ phase: PomodoroPhase) -> Color {
        switch phase {
        case .work: return .red
        case .shortBreak: return .green
        case .longBreak: return .blue
        }
    }

    func languageAccentColor(_ language: String) -> Color {
        switch language.lowercased() {
        case "swift": return .orange
        case "python": return .blue
        case "typescript": return .indigo
        case "javascript": return Color(red: 0.78, green: 0.54, blue: 0.0)
        case "rust": return .red
        case "go": return .teal
        case "html": return .pink
        case "css", "scss": return .purple
        case "c++", "c": return .mint
        default: return .accentColor
        }
    }
}
