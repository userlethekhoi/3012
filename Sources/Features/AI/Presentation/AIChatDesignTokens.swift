import Foundation
import SwiftUI

// MARK: - Studio AI Adaptive Design System (Obsidian Dark & Alabaster Light)

struct StudioAIChatTheme: Equatable {
    let isDark: Bool
    let canvas: Color
    let surface: Color
    let elevatedChip: Color
    let userBubble: Color
    let border: Color
    let borderStrong: Color
    let accent: Color
    let accentSecondary: Color
    let textPrimary: Color
    let textSecondary: Color
    let codeHeader: Color
    let codeBody: Color
    let drawerBackground: Color
    let shadow: Color

    static let obsidian = StudioAIChatTheme(
        isDark: true,
        canvas: Color(hex: "#111214"),
        surface: Color(hex: "#1C1E21"),
        elevatedChip: Color(hex: "#292B2E"),
        userBubble: Color(hex: "#26282B"),
        border: Color.white.opacity(0.08),
        borderStrong: Color.white.opacity(0.14),
        accent: Color(hex: "#FF805F"),
        accentSecondary: Color(hex: "#C4C6CA"),
        textPrimary: Color(hex: "#F4F4F5"),
        textSecondary: Color(hex: "#A6ABB3"),
        codeHeader: Color(hex: "#242629"),
        codeBody: Color(hex: "#151618"),
        drawerBackground: Color(hex: "#161719"),
        shadow: Color.black.opacity(0.32)
    )

    static let alabaster = StudioAIChatTheme(
        isDark: false,
        canvas: Color(hex: "#FAFAF9"),
        surface: Color(hex: "#FFFFFF"),
        elevatedChip: Color(hex: "#EEEFED"),
        userBubble: Color(hex: "#ECEDEB"),
        border: Color.black.opacity(0.08),
        borderStrong: Color.black.opacity(0.13),
        accent: Color(hex: "#B53619"),
        accentSecondary: Color(hex: "#555961"),
        textPrimary: Color(hex: "#191A1C"),
        textSecondary: Color(hex: "#595E66"),
        codeHeader: Color(hex: "#ECEDEA"),
        codeBody: Color(hex: "#F4F5F3"),
        drawerBackground: Color(hex: "#F5F5F3"),
        shadow: Color.black.opacity(0.07)
    )

    static func resolve(isDark: Bool) -> StudioAIChatTheme {
        isDark ? .obsidian : .alabaster
    }

    static func resolve(for palette: IDEColorPalette) -> StudioAIChatTheme {
        palette.isDark ? .obsidian : .alabaster
    }

    static func resolve(for colorScheme: ColorScheme) -> StudioAIChatTheme {
        colorScheme == .dark ? .obsidian : .alabaster
    }

    var positive: Color {
        isDark ? Color(hex: "#34D399") : Color(hex: "#16A34A")
    }

    var warning: Color {
        isDark ? Color(hex: "#FBBF24") : Color(hex: "#D97706")
    }

    var destructive: Color {
        isDark ? Color(hex: "#F87171") : Color(hex: "#DC2626")
    }
}

// MARK: - Slim 26-28pt Micro-Pill Button (0.5pt Hairline)

struct StudioMicroPillButton: View {
    enum Tone {
        case neutral
        case accent
        case positive
        case warning
        case destructive
        case solidAccent
        case solidPositive
        case custom(Color)
    }

    let title: String
    var icon: String? = nil
    var tone: Tone = .neutral
    let theme: StudioAIChatTheme
    var height: CGFloat = 26
    var horizontalPadding: CGFloat = 9
    var isLoading: Bool = false
    var isDisabled: Bool = false
    var fillsWidth: Bool = false
    let action: () -> Void

    private var foregroundColor: Color {
        switch tone {
        case .neutral:
            return theme.textPrimary
        case .accent:
            return theme.accent
        case .positive:
            return theme.positive
        case .warning:
            return theme.warning
        case .destructive:
            return theme.destructive
        case .solidAccent, .solidPositive:
            return theme.textPrimary
        case .custom(let color):
            return color
        }
    }

    private var fillColor: Color {
        switch tone {
        case .neutral:
            return theme.elevatedChip
        case .accent, .positive, .warning, .destructive:
            return theme.elevatedChip
        case .solidAccent:
            return theme.accent.opacity(0.14)
        case .solidPositive:
            return theme.positive.opacity(0.14)
        case .custom(let color):
            return color.opacity(theme.isDark ? 0.16 : 0.11)
        }
    }

    private var hairlineColor: Color {
        theme.border
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if isLoading {
                    StudioThinkingRingView(size: 11, lineWidth: 1.5)
                } else if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                }
                if !title.isEmpty {
                    Text(title)
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                        .allowsTightening(true)
                }
            }
            .foregroundColor(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(minHeight: max(28, height))
            .background(fillColor)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(hairlineColor, lineWidth: 0.5)
            )
            .frame(minHeight: height >= 32 ? 44 : height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled || isLoading)
        .opacity(isDisabled ? 0.45 : 1.0)
    }
}

// MARK: - Tactile 28x28 / 30x30 Icon Chip Button

struct StudioIconChipButton: View {
    let systemImage: String
    let theme: StudioAIChatTheme
    var size: CGFloat = 28
    var iconSize: CGFloat = 13
    var weight: Font.Weight = .medium
    var tint: Color? = nil
    var fill: Color? = nil
    var borderColor: Color? = nil
    var showsBackground: Bool = true
    var isDisabled: Bool = false
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: weight))
                .foregroundColor(tint ?? theme.textPrimary)
                .frame(width: size, height: size)
                .background(showsBackground ? (fill ?? theme.elevatedChip) : Color.clear)
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .stroke(
                            showsBackground ? (borderColor ?? theme.border) : Color.clear,
                            lineWidth: 0.5
                        )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1.0)
        .accessibilityLabel(accessibilityLabel)
    }
}

// MARK: - Agent activity

struct StudioThinkingRingView: View {
    var size: CGFloat = 13
    var lineWidth: CGFloat = 1.6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                Circle().trim(from: 0.12, to: 0.88)
                    .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            } else {
                ProgressView().progressViewStyle(.circular).controlSize(.small)
                    .scaleEffect(size / 16)
            }
        }
        .foregroundColor(.secondary)
        .frame(width: size, height: size)
    }
}

// MARK: - Sleek 4pt Quota & Context Progress Bar (Green -> Amber @ 75% -> Red @ 92%)

struct StudioProgressBar: View {
    let progress: Double
    let theme: StudioAIChatTheme
    var height: CGFloat = 4
    var overrideColor: Color? = nil

    static func statusColor(for fraction: Double) -> Color {
        let clamped = min(1.0, max(0.0, fraction))
        if clamped >= 0.92 {
            return Color(hex: "#EF4444")
        }
        if clamped >= 0.75 {
            return Color(hex: "#F59E0B")
        }
        return Color(hex: "#22C55E")
    }

    private var clampedProgress: Double {
        min(1.0, max(0.0, progress))
    }

    private var barColor: Color {
        overrideColor ?? Self.statusColor(for: clampedProgress)
    }

    var body: some View {
        GeometryReader { geo in
            let fillWidth = clampedProgress > 0
                ? max(height, geo.size.width * CGFloat(clampedProgress))
                : 0
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(theme.isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.08))
                    .frame(height: height)

                if fillWidth > 0 {
                    Capsule()
                        .fill(barColor)
                        .frame(width: min(geo.size.width, fillWidth), height: height)
                }
            }
        }
        .frame(height: height)
    }
}
