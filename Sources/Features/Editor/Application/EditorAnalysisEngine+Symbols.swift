import Foundation
import Combine
import UIKit
import JavaScriptCore
import Runestone

extension EditorAnalysisEngine {
    // MARK: - Universal Symbol & Signature Extractor (Across Languages)
    static func extractSymbols(from code: String, language: CodeLanguage) -> [DocumentSymbolItem] {
        guard code.utf8.count <= 512 * 1024 else { return [] }
        let lines = code.components(separatedBy: "\n")
        let offsets = computeLineUTF16Offsets(lines: lines)
        var items: [DocumentSymbolItem] = []

        let patterns: [(regex: String, group: Int, kind: String, icon: String)]
        switch language {
        case .swift:
            patterns = [
                (#"\b(class|struct|enum|protocol|actor|extension)\s+([A-Za-z_][A-Za-z0-9_.]*)"#, 2, "Type", "cube"),
                (#"\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)\s*\("#, 1, "Function", "function")
            ]
        case .rust:
            patterns = [
                (#"\b(struct|enum|trait|impl|mod)\s+([A-Za-z_][A-Za-z0-9_]*)"#, 2, "Type", "cube"),
                (#"\bfn\s+([A-Za-z_][A-Za-z0-9_]*)\s*[<(]"#, 1, "Function", "function")
            ]
        case .go:
            patterns = [
                (#"\btype\s+([A-Za-z_][A-Za-z0-9_]*)\s+(?:struct|interface)"#, 1, "Type", "cube"),
                (#"\bfunc\s+(?:\([^)]+\)\s*)?([A-Za-z_][A-Za-z0-9_]*)\s*\("#, 1, "Function", "function")
            ]
        case .java, .csharp, .dart, .groovy, .solidity:
            patterns = [
                (#"\b(class|interface|enum|record|struct|contract)\s+([A-Za-z_][A-Za-z0-9_]*)"#, 2, "Type", "cube"),
                (#"^\s*(?:public|private|protected|static|async|virtual|override|\s)+[A-Za-z0-9_<>\[\]?]+\s+([A-Za-z_][A-Za-z0-9_]*)\s*\("#, 1, "Method", "function")
            ]
        case .kotlin, .scala:
            patterns = [
                (#"\b(class|interface|object|trait)\s+([A-Za-z_][A-Za-z0-9_]*)"#, 2, "Type", "cube"),
                (#"\b(?:fun|def)\s+([A-Za-z_][A-Za-z0-9_]*)\s*[<(]"#, 1, "Function", "function")
            ]
        case .c, .cpp, .objectiveC, .zig, .dlang:
            patterns = [
                (#"^\s*%hook\s+([A-Za-z_][A-Za-z0-9_]*)"#, 1, "%hook", "cube"),
                (#"^\s*[-+]\s*\([^)]+\)\s*([A-Za-z_][A-Za-z0-9_:]*)"#, 1, "Method", "function"),
                (#"\b(class|struct|namespace|enum)\s+([A-Za-z_][A-Za-z0-9_]*)"#, 2, "Type", "cube"),
                (#"^\s*(?:[A-Za-z_][A-Za-z0-9_:<>\*\s&]+)\s+([A-Za-z_~][A-Za-z0-9_:]*)\s*\([^;]*\)\s*(?:const)?\s*\{"#, 1, "Function", "function")
            ]
        case .python:
            patterns = [
                (#"^\s*class\s+([A-Za-z_][A-Za-z0-9_]*)"#, 1, "Class", "cube"),
                (#"^\s*(?:async\s+)?def\s+([A-Za-z_][A-Za-z0-9_]*)\s*\("#, 1, "Function", "function")
            ]
        case .php, .ruby, .elixir, .lua, .julia:
            patterns = [
                (#"\b(class|module|defmodule)\s+([A-Za-z_][A-Za-z0-9_.:]*)"#, 2, "Type", "cube"),
                (#"\b(?:function|def|defp)\s+([A-Za-z_][A-Za-z0-9_?!.]*)"#, 1, "Function", "function")
            ]
        case .javascript, .typescript, .tsx:
            patterns = [
                (#"\b(class|interface|type|enum)\s+([A-Za-z_$][A-Za-z0-9_$]*)"#, 2, "Type", "cube"),
                (#"\b(?:async\s+)?function\s+([A-Za-z_$][A-Za-z0-9_$]*)\s*\("#, 1, "Function", "function"),
                (#"\b(?:const|let|var)\s+([A-Za-z_$][A-Za-z0-9_$]*)\s*=\s*(?:async\s*)?\([^)]*\)\s*=>"#, 1, "Function", "function")
            ]
        case .html, .vue, .svelte, .astro:
            patterns = [
                (#"<(header|nav|main|section|article|footer|form|script|style|template)[^>]*>"#, 1, "Section", "chevron.left.forwardslash.chevron.right"),
                (#"id\s*=\s*["']([^"']+)["']"#, 1, "#id", "number")
            ]
        case .css, .scss:
            patterns = [(#"^\s*([.#@a-zA-Z][^{]+)\s*\{"#, 1, "Selector", "curlybraces")]
        case .sql:
            patterns = [(#"(?i)\bCREATE\s+(?:OR\s+REPLACE\s+)?(?:TABLE|VIEW|FUNCTION|PROCEDURE|INDEX)\s+(?:IF\s+NOT\s+EXISTS\s+)?([A-Za-z0-9_.]+)"#, 1, "Schema", "cylinder.split.1x2")]
        case .markdown:
            patterns = [(#"^(#{1,4}\s+.+)$"#, 1, "Heading", "list.bullet.indent")]
        case .shell, .fish:
            patterns = [(#"^\s*(?:function\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*\(\s*\)"#, 1, "Function", "terminal.fill")]
        default:
            patterns = []
        }

        let compiled = Self.regexCache.cachedSymbols(for: language) {
            patterns.compactMap { pat -> (NSRegularExpression, Int, String, String)? in
                guard let rx = try? NSRegularExpression(pattern: pat.regex) else { return nil }
                return (rx, pat.group, pat.kind, pat.icon)
            }
        }
        guard !compiled.isEmpty else { return [] }

        for (i, line) in lines.enumerated() {
            let nsLine = line as NSString
            guard nsLine.length > 0 else { continue }
            for (rx, grp, kind, icon) in compiled {
                if let m = rx.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)),
                   m.numberOfRanges > grp {
                    let rawName = nsLine.substring(with: m.range(at: grp)).trimmingCharacters(in: .whitespaces)
                    let disallowed: Set<String> = ["if", "for", "while", "switch", "catch", "else", "return"]
                    guard !rawName.isEmpty, !disallowed.contains(rawName) else { continue }
                    let sig = line.trimmingCharacters(in: .whitespaces)
                        .replacingOccurrences(of: #"\s*\{$"#, with: "", options: .regularExpression)
                        .replacingOccurrences(of: #":$"#, with: "", options: .regularExpression)
                    let docRange = NSRange(location: offsets[i], length: nsLine.length)
                    items.append(DocumentSymbolItem(
                        name: rawName,
                        signature: String(sig.prefix(90)),
                        detail: "\(kind) • Line \(i + 1)",
                        systemIcon: icon,
                        line: i + 1,
                        range: docRange
                    ))
                    break
                }
            }
        }
        return items
    }
}
