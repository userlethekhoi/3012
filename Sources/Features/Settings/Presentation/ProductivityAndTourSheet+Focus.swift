import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ProductivityAndTourSheet {
    // MARK: - Tab 1: Focus Pomodoro & Dev Activity Analytics (#37)

    var pomodoroTab: some View {
        let presetBinding = Binding<PomodoroPreset>(
            get: { pomodoroState.preset },
            set: { newPreset in
                selectPomodoroPreset(newPreset)
            }
        )
        let phaseColor = pomodoroPhaseColor(pomodoroState.phase)
        let elapsedWorkSeconds = pomodoroState.phase == .work
            ? max(0, pomodoroState.totalPhaseSeconds - pomodoroState.remainingSeconds)
            : 0

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Timer Card
                VStack(spacing: 14) {
                    Picker("Pomodoro Preset", selection: presetBinding) {
                        ForEach(PomodoroPreset.allCases) { preset in
                            Text(preset.shortLabel).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 8) {
                        Text(pomodoroPhaseLocalizedTitle(pomodoroState.phase))
                            .font(.system(size: 11.5, weight: .bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(phaseColor.opacity(0.16))
                            .foregroundColor(phaseColor)
                            .cornerRadius(999)

                        Text(pomodoroState.activeLanguage)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.secondary.opacity(0.14))
                            .foregroundColor(.primary)
                            .cornerRadius(999)

                        Spacer()

                        Text(L10n.tr(
                            "Phiên #\(pomodoroState.completedWorkSessions + 1)",
                            "Session #\(pomodoroState.completedWorkSessions + 1)"
                        ))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(.secondary)
                    }

                    // Circular progress ring
                    ZStack {
                        Circle()
                            .stroke(phaseColor.opacity(0.18), lineWidth: 12)

                        Circle()
                            .trim(from: 0, to: CGFloat(pomodoroState.progress))
                            .stroke(
                                phaseColor,
                                style: StrokeStyle(lineWidth: 12, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                            .animation(.linear(duration: 0.25), value: pomodoroState.progress)

                        VStack(spacing: 4) {
                            Text(pomodoroState.formattedRemaining)
                                .font(.system(size: 38, weight: .bold, design: .monospaced))
                            Text(pomodoroState.isRunning
                                 ? L10n.tr("Đang tập trung...", "Focusing...")
                                 : L10n.tr("Sẵn sàng", "Ready"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                    }
                    .frame(width: 176, height: 176)
                    .padding(.vertical, 4)

                    // Action buttons
                    HStack(spacing: 10) {
                        IDEActionButton(
                            prominence: .prominent,
                            tint: pomodoroState.isRunning ? .orange : phaseColor,
                            compact: true
                        ) {
                            if pomodoroState.isRunning {
                                pausePomodoroTimer()
                            } else {
                                startPomodoroTimer()
                            }
                        } label: {
                            Image(systemName: pomodoroState.isRunning ? "pause.fill" : "play.fill")
                            Text(pomodoroState.isRunning
                                 ? L10n.tr("Tạm dừng", "Pause")
                                 : L10n.tr("Bắt đầu", "Start"))
                        }

                        IDEActionButton(
                            prominence: .secondary,
                            tint: .secondary,
                            fullWidth: false,
                            compact: true
                        ) {
                            skipPomodoroPhase()
                        } label: {
                            Image(systemName: "forward.end.fill")
                            Text(L10n.tr("Bỏ qua", "Skip"))
                        }

                        IDEActionButton(
                            prominence: .secondary,
                            tint: .secondary,
                            fullWidth: false,
                            compact: true
                        ) {
                            resetPomodoroPhase()
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                    }

                    if elapsedWorkSeconds >= 60 {
                        IDEPillButton(prominence: .secondary, tint: .green) {
                            logPartialElapsedFocus()
                        } label: {
                            Image(systemName: "checkmark.circle.fill")
                            Text(L10n.tr(
                                "Ghi nhận \(PomodoroAndActivityCore.formatDuration(elapsedWorkSeconds)) đã tập trung",
                                "Log \(PomodoroAndActivityCore.formatDuration(elapsedWorkSeconds)) Focused"
                            ))
                        }
                    }
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Stats cards (2x2)
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        analyticsMetricCard(
                            title: L10n.tr("Hôm nay", "Today"),
                            value: PomodoroAndActivityCore.formatDuration(activitySummary.todaySeconds),
                            icon: "clock.fill",
                            color: .blue
                        )
                        analyticsMetricCard(
                            title: L10n.tr("Chuỗi ngày", "Streak"),
                            value: L10n.tr("\(activitySummary.currentStreakDays) ngày", "\(activitySummary.currentStreakDays)d"),
                            icon: "flame.fill",
                            color: .orange
                        )
                    }
                    HStack(spacing: 8) {
                        analyticsMetricCard(
                            title: L10n.tr("Kỷ lục chuỗi", "Best Streak"),
                            value: L10n.tr("\(activitySummary.longestStreakDays) ngày", "\(activitySummary.longestStreakDays)d"),
                            icon: "star.fill",
                            color: Color(red: 0.78, green: 0.54, blue: 0.0)
                        )
                        analyticsMetricCard(
                            title: L10n.tr("Pomodoro", "Pomodoros"),
                            value: "\(activitySummary.completedPomodoros)",
                            icon: "timer",
                            color: .green
                        )
                    }
                }

                // Per-language bar chart
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: "chart.bar.fill")
                            .foregroundColor(.accentColor)
                        Text(L10n.tr("Thời gian theo ngôn ngữ", "Focus Time by Language"))
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        Text(PomodoroAndActivityCore.formatDuration(activitySummary.totalSeconds))
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    if activitySummary.byLanguage.isEmpty {
                        Text(L10n.tr(
                            "Hoàn thành một phiên Focus Pomodoro để ghi nhận biểu đồ thời gian lập trình theo ngôn ngữ.",
                            "Complete a Focus Pomodoro session to populate your per-language coding breakdown."
                        ))
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .padding(.vertical, 6)
                    } else {
                        ForEach(activitySummary.byLanguage.prefix(8)) { item in
                            languageBarRow(item)
                        }
                    }

                    Divider()

                    HStack {
                        Text(L10n.tr(
                            "\(activityRecords.count) bản ghi hoạt động",
                            "\(activityRecords.count) logged session\(activityRecords.count == 1 ? "" : "s")"
                        ))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)

                        Spacer()

                        IDEPillButton(prominence: .destructive, tint: .red) {
                            showResetActivityAlert = true
                        } label: {
                            Image(systemName: "trash")
                            Text(L10n.tr("Xóa thống kê", "Reset Activity"))
                        }
                        .disabled(activityRecords.isEmpty)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    private func analyticsMetricCard(title: String, value: String, icon: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(color)
                .frame(width: 34, height: 34)
                .background(color.opacity(0.14))
                .cornerRadius(8)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Text(value)
                    .font(.system(size: 15, weight: .bold, design: .monospaced))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(10)
    }

    private func languageBarRow(_ item: LanguageTimeSummary) -> some View {
        let fraction = max(0.02, min(1.0, item.percentage / 100.0))
        let barColor = languageAccentColor(item.language)

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Circle()
                    .fill(barColor)
                    .frame(width: 8, height: 8)
                Text(item.language)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("\(PomodoroAndActivityCore.formatDuration(item.totalSeconds)) (\(Int(item.percentage.rounded()))%)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.15))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(4, geo.size.width * CGFloat(fraction)))
                }
            }
            .frame(height: 8)
        }
    }
}
