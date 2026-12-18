import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

struct FloatingBackgroundAgentPillHost: View {
    @ObservedObject var aiService: AIAgentService
    @ObservedObject var onDeviceAgent: OnDeviceAgentService
    let isDark: Bool
    let isVietnamese: Bool
    let bottomPadding: CGFloat
    let onOpen: () -> Void

    private var isVisible: Bool {
        aiService.isThinking || onDeviceAgent.isRunning || onDeviceAgent.pendingApproval != nil
    }

    private var needsApproval: Bool {
        onDeviceAgent.pendingApproval != nil
    }

    private var statusText: String {
        if needsApproval {
            return isVietnamese ? "Cần duyệt thao tác" : "Approval required"
        }
        let activity = onDeviceAgent.liveActivityLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !activity.isEmpty {
            return activity
        }
        let toolSummary = onDeviceAgent.currentToolSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !toolSummary.isEmpty {
            return toolSummary
        }
        return isVietnamese ? "AI đang chạy ngầm…" : "AI running in background…"
    }

    private var todoBadgeText: String? {
        guard !needsApproval, !onDeviceAgent.liveTodoItems.isEmpty else { return nil }
        let doneCount = onDeviceAgent.liveTodoItems.filter { $0.status == .done }.count
        return "\(doneCount)/\(onDeviceAgent.liveTodoItems.count)"
    }

    var body: some View {
        Group {
            if isVisible {
                FloatingBackgroundAgentPill(
                    needsApproval: needsApproval,
                    statusText: statusText,
                    todoBadgeText: todoBadgeText,
                    isDark: isDark,
                    isVietnamese: isVietnamese,
                    onOpen: onOpen,
                    onStop: {
                        if onDeviceAgent.isRunning || onDeviceAgent.pendingApproval != nil {
                            onDeviceAgent.stop()
                        }
                        if aiService.isThinking {
                            aiService.stopGenerating()
                        }
                    }
                )
                .padding(.horizontal, 12)
                .padding(.bottom, bottomPadding)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: isVisible)
    }
}

private struct FloatingBackgroundAgentPill: View {
    @Environment(\.appInteractions) var appInteractions
    let needsApproval: Bool
    let statusText: String
    let todoBadgeText: String?
    let isDark: Bool
    let isVietnamese: Bool
    let onOpen: () -> Void
    let onStop: () -> Void

    @State private var pulseExpanded: Bool = false

    private var indicatorColor: Color {
        needsApproval ? Color.orange : Color(red: 0.36, green: 0.45, blue: 0.98)
    }

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(indicatorColor.opacity(pulseExpanded ? 0.16 : 0.36))
                    .frame(width: pulseExpanded ? 14 : 9, height: pulseExpanded ? 14 : 9)
                Circle()
                    .fill(indicatorColor)
                    .frame(width: 7, height: 7)
            }
            .frame(width: 14, height: 14)

            Text(statusText)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(isDark ? Color.white.opacity(0.92) : Color.black.opacity(0.86))
                .lineLimit(1)
                .truncationMode(.tail)

            if let badge = todoBadgeText {
                Text(badge)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(isDark ? Color.white.opacity(0.62) : Color.black.opacity(0.55))
                    .fixedSize()
            }

            Button {
                appInteractions.lightHaptic()
                onOpen()
            } label: {
                Text(isVietnamese ? "Mở" : "Open")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(indicatorColor)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            Button {
                appInteractions.lightHaptic()
                onStop()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.red)
                    .frame(width: 24, height: 24)
                    .background(Color.red.opacity(isDark ? 0.22 : 0.14))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isVietnamese ? "Dừng AI đang chạy" : "Stop running AI")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 34)
        .background(
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(
                    isDark
                        ? Color(red: 0.09, green: 0.10, blue: 0.14).opacity(0.62)
                        : Color.white.opacity(0.74)
                )
            }
        )
        .overlay(
            Capsule().stroke(
                needsApproval
                    ? Color.orange.opacity(0.45)
                    : (isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.12)),
                lineWidth: 0.5
            )
        )
        .shadow(color: Color.black.opacity(isDark ? 0.36 : 0.14), radius: 10, x: 0, y: 4)
        .frame(maxWidth: 360)
        .onAppear {
            pulseExpanded = false
            withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                pulseExpanded = true
            }
        }
        .onDisappear {
            pulseExpanded = false
        }
    }
}
