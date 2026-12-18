import Foundation
import Combine
import UIKit
import JavaScriptCore
import Runestone

extension EditorAnalysisEngine {
    // MARK: - Remote VPS Compiler Diagnostics Parser
    static func runRemoteCompilerDiagnostics(
        code: String,
        language: CodeLanguage,
        sshService: SSHWorkspaceService
    ) async -> [EditorDiagnostic] {
        guard code.utf8.count <= 90_000 else { return [] }
        let b64 = Data(code.utf8).base64EncodedString()
        let tmpDir = "/tmp/3012_diag_\(UUID().uuidString.prefix(8))"
        let cmd: String
        switch language {
        case .cpp:
            cmd = "echo '\(b64)' | base64 -d | g++ -std=c++20 -fsyntax-only -Wall -x c++ - 2>&1; true"
        case .c:
            cmd = "echo '\(b64)' | base64 -d | gcc -std=c17 -fsyntax-only -Wall -x c - 2>&1; true"
        case .python:
            cmd = "mkdir -p '\(tmpDir)' && trap 'rm -rf \"\(tmpDir)\"' EXIT && echo '\(b64)' | base64 -d > '\(tmpDir)/live.py' && python3 -m py_compile '\(tmpDir)/live.py' 2>&1; true"
        case .php:
            cmd = "echo '\(b64)' | base64 -d | php -l 2>&1; true"
        case .ruby:
            cmd = "echo '\(b64)' | base64 -d | ruby -c 2>&1; true"
        case .rust:
            cmd = "mkdir -p '\(tmpDir)' && trap 'rm -rf \"\(tmpDir)\"' EXIT && echo '\(b64)' | base64 -d > '\(tmpDir)/live.rs' && rustc --emit=metadata -o '\(tmpDir)/live.rmeta' '\(tmpDir)/live.rs' 2>&1; true"
        case .shell:
            cmd = "echo '\(b64)' | base64 -d | bash -n 2>&1; true"
        default:
            return []
        }

        let raw = await sshService.executeCommandOnVPS(cmd)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("Syntax OK"), !trimmed.hasPrefix("No syntax errors") else { return [] }

        let lines = code.components(separatedBy: "\n")
        let offsets = computeLineUTF16Offsets(lines: lines)
        let totalUTF16Len = (code as NSString).length
        func rangeForLine(_ l: Int) -> NSRange {
            guard totalUTF16Len > 0, !offsets.isEmpty else { return NSRange(location: 0, length: 0) }
            let idx = min(max(0, l - 1), max(0, lines.count - 1))
            guard idx < offsets.count else { return NSRange(location: 0, length: 0) }
            let start = min(max(0, offsets[idx]), totalUTF16Len)
            let maxAvail = max(0, totalUTF16Len - start)
            let lineLen = (lines[idx] as NSString).length
            let safeLen = min(max(lineLen, min(1, maxAvail)), maxAvail)
            return NSRange(location: start, length: safeLen)
        }

        var parsed: [EditorDiagnostic] = []
        let gccRegex = Self.regexCache.gccDiag
        let genericLineRegex = Self.regexCache.genericLine

        for outLine in trimmed.components(separatedBy: "\n") {
            let ns = outLine as NSString
            if let m = gccRegex?.firstMatch(in: outLine, range: NSRange(location: 0, length: ns.length)) {
                let lineNum = Int(ns.substring(with: m.range(at: 1))) ?? 1
                let colNum = Int(ns.substring(with: m.range(at: 2))) ?? 1
                let sevStr = ns.substring(with: m.range(at: 3))
                let msg = ns.substring(with: m.range(at: 4))
                parsed.append(EditorDiagnostic(
                    line: lineNum,
                    column: colNum,
                    severity: sevStr.contains("warning") ? .warning : .error,
                    message: msg,
                    range: rangeForLine(lineNum)
                ))
            } else if let pm = genericLineRegex?.firstMatch(in: outLine, range: NSRange(location: 0, length: ns.length)) {
                let lineNum = Int(ns.substring(with: pm.range(at: 1))) ?? 1
                parsed.append(EditorDiagnostic(
                    line: lineNum,
                    severity: .error,
                    message: trimmed.components(separatedBy: "\n").last ?? outLine,
                    range: rangeForLine(lineNum)
                ))
            }
        }
        return parsed
    }
}
