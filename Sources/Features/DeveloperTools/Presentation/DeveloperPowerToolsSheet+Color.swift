import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit

extension DeveloperPowerToolsSheet {
    // MARK: - 4. Color Picker & Clipboard Snippet History
    var colorClipboardView: some View {
        let uiColor = UIColor(pickedColor)
        var rf: CGFloat = 0
        var gf: CGFloat = 0
        var bf: CGFloat = 0
        var af: CGFloat = 1
        if !uiColor.getRed(&rf, green: &gf, blue: &bf, alpha: &af),
           let srgb = CGColorSpace(name: CGColorSpace.sRGB),
           let converted = uiColor.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
           let comps = converted.components, comps.count >= 3 {
            rf = comps[0]
            gf = comps[1]
            bf = comps[2]
        }
        let clampByte: (CGFloat) -> Int = { c in
            guard c.isFinite else { return 0 }
            return Int(round(min(max(c, 0), 1) * 255))
        }
        let r = clampByte(rf)
        let g = clampByte(gf)
        let b = clampByte(bf)
        let hexStr = String(format: "#%02X%02X%02X", r, g, b)
        let rgbStr = "rgb(\(r), \(g), \(b))"
        let swiftUIStr = String(format: "Color(red: %.2f, green: %.2f, blue: %.2f)", Double(r) / 255.0, Double(g) / 255.0, Double(b) / 255.0)

        return Form {
            Section(preferences.tr("Chọn & Chuyển mã Màu CSS / SwiftUI", "CSS & SwiftUI Color Generator")) {
                ColorPicker(preferences.tr("Chọn màu trực quan", "Pick Color"), selection: $pickedColor, supportsOpacity: false)
                colorRow("HEX", hexStr)
                colorRow("CSS", rgbStr)
                colorRow("SwiftUI", swiftUIStr)
            }

            Section(preferences.tr("Lịch sử Snippet / Clipboard nhanh", "Quick Snippet & Clipboard Vault")) {
                HStack {
                    TextField(preferences.tr("Lưu nhanh lệnh hoặc đoạn code...", "Save snippet or note..."), text: $newClipText)
                        .font(.system(size: 12.5, design: .monospaced))
                    IDEPillButton(prominence: .prominent, tint: .accentColor) {
                        let clean = newClipText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !clean.isEmpty else { return }
                        clipNotes.insert(clean, at: 0)
                        newClipText = ""
                        persistClipboardHistory()
                    } label: {
                        Text(preferences.tr("Lưu", "Save"))
                    }
                }

                Button {
                    if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                        clipNotes.insert(clip, at: 0)
                        persistClipboardHistory()
                    }
                } label: {
                    Label(preferences.tr("Lưu nội dung hiện có trong Clipboard", "Capture Current Clipboard"), systemImage: "doc.on.clipboard")
                }

                ForEach(Array(clipNotes.enumerated()), id: \.offset) { idx, note in
                    HStack {
                        Text(note)
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(2)
                        Spacer()
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            UIPasteboard.general.string = note
                        } label: {
                            Text(preferences.tr("Copy", "Copy"))
                        }
                        Button(role: .destructive) {
                            if clipNotes.indices.contains(idx) {
                                clipNotes.remove(at: idx)
                                persistClipboardHistory()
                            }
                        } label: {
                            Image(systemName: "trash")
                                .foregroundColor(.red)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    private func colorRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.caption.monospaced())
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
            IDEPillButton(prominence: .secondary, tint: .accentColor) {
                UIPasteboard.general.string = value
            } label: {
                Text(preferences.tr("Copy", "Copy"))
            }
        }
    }

    func loadClipboardHistory() {
        clipNotes = UserDefaults.standard.stringArray(forKey: "3012.clipVault") ?? []
    }

    private func persistClipboardHistory() {
        if clipNotes.count > 30 {
            clipNotes = Array(clipNotes.prefix(30))
        }
        UserDefaults.standard.set(clipNotes, forKey: "3012.clipVault")
    }
}
