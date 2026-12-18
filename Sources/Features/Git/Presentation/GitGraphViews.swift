import Darwin
import Foundation
import SwiftUI
import UIKit

// MARK: - Visual Swim-Lane Commit Graph Rail (#16)

struct CommitGraphRailCell: View {
    let lane: Int
    let parentLanes: [Int]
    let passThroughLanes: [Int]
    let hasIncomingRail: Bool
    let isMergeCommit: Bool
    let maxLaneCount: Int

    private static let laneColors: [Color] = [
        Color(hex: "#38BDF8"),
        Color(hex: "#34D399"),
        Color(hex: "#A78BFA"),
        Color(hex: "#FB923C"),
        Color(hex: "#F472B6"),
        Color(hex: "#FACC15")
    ]

    private func colorForLane(_ col: Int) -> Color {
        let palette = CommitGraphRailCell.laneColors
        return palette[abs(col) % palette.count]
    }

    var body: some View {
        let laneSpacing: CGFloat = 14
        let leftPad: CGFloat = 10
        let totalCols = max(1, min(maxLaneCount, 6))
        let canvasWidth = leftPad * 2 + CGFloat(max(0, totalCols - 1)) * laneSpacing

        Canvas { context, size in
            let midY = size.height * 0.5
            let nodeX = leftPad + CGFloat(min(lane, 5)) * laneSpacing

            // Continuous pass-through vertical rails
            for col in passThroughLanes where col < 6 {
                let x = leftPad + CGFloat(col) * laneSpacing
                var rail = Path()
                rail.move(to: CGPoint(x: x, y: 0))
                rail.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(rail, with: .color(colorForLane(col).opacity(0.65)), lineWidth: 2)
            }

            // Incoming segment from top to commit node
            if hasIncomingRail {
                var incoming = Path()
                incoming.move(to: CGPoint(x: nodeX, y: 0))
                incoming.addLine(to: CGPoint(x: nodeX, y: midY))
                context.stroke(incoming, with: .color(colorForLane(lane)), lineWidth: 2.2)
            }

            // Outgoing curves from commit node to each parent lane
            for parentCol in parentLanes {
                let clampedCol = min(parentCol, 5)
                let parentX = leftPad + CGFloat(clampedCol) * laneSpacing
                var edge = Path()
                edge.move(to: CGPoint(x: nodeX, y: midY))
                if clampedCol == min(lane, 5) {
                    edge.addLine(to: CGPoint(x: parentX, y: size.height))
                } else {
                    edge.addCurve(
                        to: CGPoint(x: parentX, y: size.height),
                        control1: CGPoint(x: nodeX, y: midY + (size.height - midY) * 0.65),
                        control2: CGPoint(x: parentX, y: midY + (size.height - midY) * 0.35)
                    )
                }
                let strokeColor = clampedCol == min(lane, 5) ? colorForLane(lane) : colorForLane(clampedCol)
                context.stroke(edge, with: .color(strokeColor), lineWidth: 2.2)
            }

            // Commit node circle
            let radius: CGFloat = isMergeCommit ? 5.2 : 4.4
            let circleRect = CGRect(
                x: nodeX - radius,
                y: midY - radius,
                width: radius * 2,
                height: radius * 2
            )
            context.fill(Path(ellipseIn: circleRect), with: .color(colorForLane(lane)))
            if isMergeCommit {
                let innerRect = circleRect.insetBy(dx: 2.0, dy: 2.0)
                context.fill(Path(ellipseIn: innerRect), with: .color(Color.white))
            }
        }
        .frame(width: canvasWidth)
    }
}

// MARK: - Colored Monospace Diff Viewer

struct MonospaceDiffBlockView: View {
    let lines: [String]
    let palette: IDEColorPalette

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(textColor(for: line))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 1.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(backgroundColor(for: line))
                }
            }
            .padding(.vertical, 6)
        }
        .background(Color(hex: palette.editorBackground))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
        )
    }

    private func textColor(for line: String) -> Color {
        if line.hasPrefix("+++") || line.hasPrefix("---") {
            return Color(hex: palette.accent)
        }
        if line.hasPrefix("@@") {
            return Color.purple
        }
        if line.hasPrefix("+") {
            return Color.green
        }
        if line.hasPrefix("-") {
            return Color.red
        }
        return Color(hex: palette.foreground)
    }

    private func backgroundColor(for line: String) -> Color {
        if line.hasPrefix("+++") || line.hasPrefix("---") {
            return Color.blue.opacity(0.08)
        }
        if line.hasPrefix("+") {
            return Color.green.opacity(0.14)
        }
        if line.hasPrefix("-") {
            return Color.red.opacity(0.14)
        }
        return Color.clear
    }
}
