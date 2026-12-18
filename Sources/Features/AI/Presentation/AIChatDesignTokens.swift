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
        canvas: Color(hex: "#0C0E13"),
        surface: Color(hex: "#151822"),
        elevatedChip: Color(hex: "#1D2230"),
        userBubble: Color(hex: "#1D2538"),
        border: Color.white.opacity(0.08),
        borderStrong: Color.white.opacity(0.14),
        accent: Color(hex: "#638CFF"),
        accentSecondary: Color(hex: "#8E7BFF"),
        textPrimary: Color(hex: "#F3F5FA"),
        textSecondary: Color(hex: "#949EB2"),
        codeHeader: Color(hex: "#1A1E2B"),
        codeBody: Color(hex: "#11141D"),
        drawerBackground: Color(hex: "#10131B"),
        shadow: Color.black.opacity(0.32)
    )

    static let alabaster = StudioAIChatTheme(
        isDark: false,
        canvas: Color(hex: "#FFFFFF"),
        surface: Color(hex: "#F3F5F9"),
        elevatedChip: Color(hex: "#EAEFF7"),
        userBubble: Color(hex: "#EAF1FF"),
        border: Color.black.opacity(0.08),
        borderStrong: Color.black.opacity(0.13),
        accent: Color(hex: "#2563EB"),
        accentSecondary: Color(hex: "#6D5EF5"),
        textPrimary: Color(hex: "#111827"),
        textSecondary: Color(hex: "#5E6778"),
        codeHeader: Color(hex: "#E9EEF6"),
        codeBody: Color(hex: "#F7F9FC"),
        drawerBackground: Color(hex: "#F7F8FB"),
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
            return .white
        case .custom(let color):
            return color
        }
    }

    private var fillColor: Color {
        switch tone {
        case .neutral:
            return theme.elevatedChip
        case .accent:
            return theme.accent.opacity(theme.isDark ? 0.16 : 0.11)
        case .positive:
            return theme.positive.opacity(theme.isDark ? 0.16 : 0.11)
        case .warning:
            return theme.warning.opacity(theme.isDark ? 0.16 : 0.12)
        case .destructive:
            return theme.destructive.opacity(theme.isDark ? 0.16 : 0.11)
        case .solidAccent:
            return theme.accent
        case .solidPositive:
            return theme.positive
        case .custom(let color):
            return color.opacity(theme.isDark ? 0.16 : 0.11)
        }
    }

    private var hairlineColor: Color {
        switch tone {
        case .neutral:
            return theme.border
        case .accent:
            return theme.accent.opacity(theme.isDark ? 0.34 : 0.28)
        case .positive:
            return theme.positive.opacity(theme.isDark ? 0.34 : 0.28)
        case .warning:
            return theme.warning.opacity(theme.isDark ? 0.36 : 0.30)
        case .destructive:
            return theme.destructive.opacity(theme.isDark ? 0.36 : 0.28)
        case .solidAccent:
            return theme.accent.opacity(0.45)
        case .solidPositive:
            return theme.positive.opacity(0.45)
        case .custom(let color):
            return color.opacity(theme.isDark ? 0.34 : 0.28)
        }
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
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.86)
                }
            }
            .foregroundColor(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: height)
            .background(fillColor)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(hairlineColor, lineWidth: 0.5)
            )
            .contentShape(Capsule())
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

// MARK: - Animated Gradient Thinking Ring (#5B8CFF -> #8B7CFF)

struct StudioThinkingRingView: View {
    var size: CGFloat = 13
    var lineWidth: CGFloat = 1.6

    @State private var isSpinning: Bool = false

    private static let ringGradient = AngularGradient(
        gradient: Gradient(colors: [
            Color(hex: "#5B8CFF").opacity(0.08),
            Color(hex: "#5B8CFF"),
            Color(hex: "#8B7CFF")
        ]),
        center: .center,
        startAngle: .degrees(0),
        endAngle: .degrees(300)
    )

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color(hex: "#5B8CFF").opacity(0.18), lineWidth: lineWidth)

            Circle()
                .trim(from: 0.08, to: 0.80)
                .stroke(
                    Self.ringGradient,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(isSpinning ? 360 : 0))
        }
        .frame(width: size, height: size)
        .onAppear {
            guard !isSpinning else { return }
            withAnimation(.linear(duration: 0.95).repeatForever(autoreverses: false)) {
                isSpinning = true
            }
        }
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
