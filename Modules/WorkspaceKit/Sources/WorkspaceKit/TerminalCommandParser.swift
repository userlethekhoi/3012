import Foundation

public enum TerminalCommandParser {
    public static func tokenizeArgs(_ input: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character? = nil
        for ch in input {
            if let q = quote {
                if ch == q {
                    quote = nil
                } else {
                    current.append(ch)
                }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    public static func splitChainedCommands(_ line: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var quote: Character? = nil
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if let q = quote {
                current.append(ch)
                if ch == q { quote = nil }
                i += 1
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                current.append(ch)
                i += 1
                continue
            }
            if ch == ";" {
                segments.append(current)
                current = ""
                i += 1
                continue
            }
            if ch == "&", i + 1 < chars.count, chars[i + 1] == "&" {
                segments.append(current)
                current = ""
                i += 2
                continue
            }
            current.append(ch)
            i += 1
        }
        if !current.isEmpty {
            segments.append(current)
        }
        return segments
    }

    public static func extractRedirection(_ segment: String) -> (cmd: String, file: String?, append: Bool) {
        var quote: Character? = nil
        let chars = Array(segment)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if let q = quote {
                if ch == q { quote = nil }
                i += 1
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                i += 1
                continue
            }
            if ch == ">" {
                let isAppend = (i + 1 < chars.count && chars[i + 1] == ">")
                let cmdPart = String(chars[0..<i]).trimmingCharacters(in: .whitespaces)
                let startIdx = isAppend ? i + 2 : i + 1
                let targetPart = stripQuotes(String(chars[startIdx..<chars.count]).trimmingCharacters(in: .whitespaces))
                return (cmdPart, targetPart.isEmpty ? nil : targetPart, isAppend)
            }
            i += 1
        }
        return (segment, nil, false)
    }

    public static func stripQuotes(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count >= 2, ((t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'"))) {
            return String(t.dropFirst().dropLast())
        }
        return t
    }

    public static func stripANSIEscapes(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{001B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
    }
}
