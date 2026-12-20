import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ProductivityAndTourSheet {
    // MARK: - Tab 2: 30s Interactive Onboarding Tour (#38)

    var onboardingTourTab: some View {
        let totalSteps = OnboardingTourCore.steps.count
        let doneCount = isTourCompleted ? totalSteps : completedTourStepIDs.count
        let tourProgress = totalSteps > 0 ? Double(doneCount) / Double(totalSteps) : 0

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Header card
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: isTourCompleted ? "checkmark.circle.fill" : "map")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(isTourCompleted ? .green : .accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Tour tương tác 30 giây", "30-Second Interactive Onboarding Tour"))
                                .font(.system(size: 13.5, weight: .bold))
                            Text(isTourCompleted
                                 ? L10n.tr("Bạn đã hoàn thành tour khởi động nhanh!", "Tour completed! Revisit any step anytime.")
                                 : L10n.tr("Trải nghiệm Live Server, Python Runner, AI Agent & Checkpoints.", "Try Live Server, 1-Tap Runner, AI Agent & Checkpoints hands-on."))
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text("\(doneCount)/\(totalSteps)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background((isTourCompleted ? Color.green : Color.accentColor).opacity(0.15))
                            .foregroundColor(isTourCompleted ? .green : .accentColor)
                            .cornerRadius(6)
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.secondary.opacity(0.16))
                            Capsule()
                                .fill(isTourCompleted ? Color.green : Color.accentColor)
                                .frame(width: max(0, geo.size.width * CGFloat(tourProgress)))
                        }
                    }
                    .frame(height: 7)

                    HStack(spacing: 8) {
                        IDEActionButton(prominence: .prominent, tint: .accentColor, compact: true) {
                            createDemoTourSandboxAtomically()
                        } label: {
                            if isCreatingSandbox {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "folder.badge.plus")
                            }
                            Text(isSandboxReady
                                 ? L10n.tr("Làm mới \(OnboardingTourCore.demoFolderName)", "Refresh {0}", values: ["\(OnboardingTourCore.demoFolderName)"])
                                 : L10n.tr("Tạo Sandbox \(OnboardingTourCore.demoFolderName)", "Create {0} Sandbox", values: ["\(OnboardingTourCore.demoFolderName)"]))
                        }
                        .disabled(isCreatingSandbox || workspace.isApplyingAgentCheckpoint)
                    }

                    HStack(spacing: 6) {
                        Image(systemName: isSandboxReady ? "checkmark.shield.fill" : "doc.badge.plus")
                            .font(.system(size: 11))
                            .foregroundColor(isSandboxReady ? .green : .secondary)
                        Text(isSandboxReady
                             ? L10n.tr("Đã sẵn sàng 4 tệp mẫu trong \(OnboardingTourCore.demoFolderName)/", "4 starter files ready inside {0}/", values: ["\(OnboardingTourCore.demoFolderName)"])
                             : L10n.tr("Ghi nguyên tử qua ProjectAgent Checkpoint (4 tệp mẫu).", "Writes 4 starter files atomically via ProjectAgent Checkpoint."))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // 5 Tour Step Cards
                ForEach(OnboardingTourCore.steps) { step in
                    onboardingStepCard(step)
                }

                // Mark Complete / Reset Tour toggle
                IDEActionButton(
                    prominence: isTourCompleted ? .secondary : .prominent,
                    tint: isTourCompleted ? .secondary : .green,
                    compact: true
                ) {
                    toggleTourCompleted()
                } label: {
                    Image(systemName: isTourCompleted ? "arrow.counterclockwise" : "checkmark.circle.fill")
                    Text(isTourCompleted
                         ? L10n.tr("Đặt lại trạng thái Tour", "Restart Tour Progress")
                         : L10n.tr("Đánh dấu đã hoàn thành Tour", "Mark Tour Complete"))
                }
            }
            .padding(12)
        }
    }

    private func onboardingStepCard(_ step: OnboardingTourStep) -> some View {
        let isDone = isTourCompleted || completedTourStepIDs.contains(step.id)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Button {
                    toggleStepCompleted(step.id)
                } label: {
                    Image(systemName: isDone ? "checkmark.circle.fill" : step.iconName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(isDone ? .green : .accentColor)
                        .frame(width: 34, height: 34)
                        .background((isDone ? Color.green : Color.accentColor).opacity(0.14))
                        .cornerRadius(9)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("0\(step.stepIndex)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(.secondary)
                        Text(step.title)
                            .font(.system(size: 13, weight: .bold))
                            .lineLimit(1)
                    }
                    Text(step.summary)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .lineLimit(3)
                }

                Spacer(minLength: 0)
            }

            HStack {
                Text(step.targetRelativePath)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)

                Spacer()

                IDEPillButton(prominence: .secondary, tint: .accentColor) {
                    performTourStepAction(step)
                } label: {
                    Image(systemName: "arrow.right.circle.fill")
                    Text(step.actionLabel)
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }
}
