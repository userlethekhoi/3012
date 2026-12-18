import Foundation
import Combine
import UIKit
import JavaScriptCore
import Runestone

extension EditorAnalysisEngine {
    // MARK: - Helpers & Comprehensive Multi-Language Smart Catalog
    static func computeLineUTF16Offsets(lines: [String]) -> [Int] {
        var offsets: [Int] = []
        offsets.reserveCapacity(lines.count)
        var running = 0
        for line in lines {
            offsets.append(running)
            running += (line as NSString).length + 1
        }
        return offsets
    }

    static func maskHTMLIgnoredBlocks(in code: String) -> [String] {
        let chars = Array(code)
        let n = chars.count
        var out = [Character]()
        out.reserveCapacity(n)

        func matchesCI(_ idx: Int, _ target: [UInt8]) -> Bool {
            guard idx + target.count <= n else { return false }
            for k in 0..<target.count {
                let raw = chars[idx + k].asciiValue ?? 0
                let low = (raw >= 65 && raw <= 90) ? (raw + 32) : raw
                if low != target[k] { return false }
            }
            return true
        }

        func isBoundaryChar(_ ch: Character) -> Bool {
            ch == " " || ch == "\t" || ch == "\r" || ch == "\n" || ch == ">" || ch == "/"
        }

        let patCommentOpen: [UInt8] = Array("<!--".utf8)
        let patCommentClose: [UInt8] = Array("-->".utf8)
        let patScriptOpen: [UInt8] = Array("<script".utf8)
        let patScriptClose: [UInt8] = Array("</script".utf8)
        let patStyleOpen: [UInt8] = Array("<style".utf8)
        let patStyleClose: [UInt8] = Array("</style".utf8)

        enum HTMLMaskMode { case none, comment, script, style }
        var mode: HTMLMaskMode = .none
        var i = 0

        while i < n {
            let c = chars[i]
            switch mode {
            case .comment:
                if matchesCI(i, patCommentClose) {
                    out.append(contentsOf: [" ", " ", " "])
                    i += 3
                    mode = .none
                } else {
                    out.append(c == "\n" ? "\n" : " ")
                    i += 1
                }
            case .script:
                if matchesCI(i, patScriptClose), (i + 8 >= n || isBoundaryChar(chars[i + 8])) {
                    mode = .none
                    continue
                }
                out.append(c == "\n" ? "\n" : " ")
                i += 1
            case .style:
                if matchesCI(i, patStyleClose), (i + 7 >= n || isBoundaryChar(chars[i + 7])) {
                    mode = .none
                    continue
                }
                out.append(c == "\n" ? "\n" : " ")
                i += 1
            case .none:
                if matchesCI(i, patCommentOpen) {
                    out.append(contentsOf: [" ", " ", " ", " "])
                    i += 4
                    mode = .comment
                } else if matchesCI(i, patScriptOpen), (i + 7 >= n || isBoundaryChar(chars[i + 7])) {
                    while i < n && chars[i] != ">" {
                        out.append(chars[i])
                        i += 1
                    }
                    let selfClosing = i > 0 && chars[i - 1] == "/"
                    if i < n {
                        out.append(chars[i])
                        i += 1
                    }
                    if !selfClosing { mode = .script }
                } else if matchesCI(i, patStyleOpen), (i + 6 >= n || isBoundaryChar(chars[i + 6])) {
                    while i < n && chars[i] != ">" {
                        out.append(chars[i])
                        i += 1
                    }
                    let selfClosing = i > 0 && chars[i - 1] == "/"
                    if i < n {
                        out.append(chars[i])
                        i += 1
                    }
                    if !selfClosing { mode = .style }
                } else {
                    out.append(c)
                    i += 1
                }
            }
        }
        return String(out).components(separatedBy: "\n")
    }

    static func stripPythonTrailingComment(_ chars: [Character]) -> String {
        var inQuote: Character? = nil
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if let q = inQuote {
                if c == "\\" {
                    i += 2
                    continue
                } else if c == q {
                    inQuote = nil
                }
            } else {
                if c == "#" {
                    return String(chars[0..<i])
                } else if c == "\"" || c == "'" {
                    inQuote = c
                }
            }
            i += 1
        }
        return String(chars)
    }

    static func extractFirstInt(in text: String, after marker: String) -> Int? {
        guard let r = text.range(of: marker, options: .caseInsensitive) else { return nil }
        let tail = text[r.upperBound...]
        let digits = tail.prefix { $0.isNumber }
        return Int(digits)
    }
}
