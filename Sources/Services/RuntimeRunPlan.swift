import Foundation
#if canImport(CoreFoundation) && (os(macOS) || os(iOS) || os(tvOS) || os(watchOS))
import CoreFoundation
#endif

/// Native editor language names are stable IDs here; no dependency on UIKit/Tree-sitter.
struct RuntimeRunPlan {
    let command: String
    static let supported: Set<String> = ["C", "C++", "Objective-C", "Rust", "Go", "Zig", "D", "Nim", "Crystal", "Java", "Kotlin", "C#", "Dart", "Python", "JavaScript", "TypeScript", "TypeScript React (TSX)", "PHP", "Ruby", "Perl", "Lua", "R", "Julia", "Elixir", "Erlang", "Haskell", "OCaml", "Scala", "Groovy", "Lisp", "Pascal", "SQL", "Swift", "Shell (Bash/Zsh)", "Fish Shell", "PowerShell"]

    static func make(language: String, entry: String, code: String) throws -> RuntimeRunPlan {
        // Validate even before shell quoting. Relative filenames may contain spaces/Unicode.
        let pieces = entry.split(separator: "/", omittingEmptySubsequences: false)
        guard !entry.hasPrefix("/"), !entry.contains("\\"), !entry.contains("\0"),
              !pieces.isEmpty, !pieces.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            throw ProjectAgentFailure.invalidPath(entry)
        }
        if let reason = unsupportedPythonDocument(entry) { throw ProjectAgentFailure.recovery(reason) }
        let path = AgentTestScript.quote("./" + entry)
        let folder = (entry as NSString).deletingLastPathComponent
        let include = AgentTestScript.quote(folder.isEmpty ? "." : "./" + folder)
        func checked(_ binaries: [String], _ command: String) -> RuntimeRunPlan {
            let guardCommand = binaries.map { "command -v " + AgentTestScript.quote($0) + " >/dev/null || { printf '%s\\n' " + AgentTestScript.quote("[Runtime Error] Missing runtime: \($0). Install it on VPS or choose another backend.") + "; exit 127; }" }.joined(separator: "\n")
            return RuntimeRunPlan(command: guardCommand + "\n" + command)
        }
        switch language {
        case "C": return checked(["gcc"], "gcc -std=c17 -O2 -I . -I \(include) \(path) -o .3012-program && ./.3012-program")
        case "C++": return checked(["g++"], "g++ -std=c++20 -O2 -I . -I \(include) \(path) -o .3012-program && ./.3012-program")
        case "Objective-C": return checked(["clang"], "clang -I . -I \(include) \(path) -o .3012-program && ./.3012-program")
        case "Python": return checked(["python3"], "PYTHONPATH=\"$PWD${PYTHONPATH:+:$PYTHONPATH}\" python3 -u \(path)")
        case "JavaScript": return checked(["node"], "node -- \(path)")
        case "TypeScript", "TypeScript React (TSX)":
            // Use the project's installed toolchain; Run must not silently download arbitrary npx packages.
            return RuntimeRunPlan(command: "if [ -x node_modules/.bin/tsx ]; then node_modules/.bin/tsx \(path); elif command -v tsx >/dev/null; then tsx \(path); else printf '%s\\n' '[Runtime Error] Install tsx in your project/VPS first (npm install --save-dev tsx), or use a reviewed Agent install/test command.'; exit 127; fi")
        case "Ruby": return checked(["ruby"], "ruby -I . -I \(include) \(path)")
        case "Perl": return checked(["perl"], "perl -I . -I \(include) \(path)")
        case "PHP": return checked(["php"], "php \(path)")
        case "Lua":
            let paths = (folder.isEmpty ? "" : "./\(folder)/?.lua;./\(folder)/?/init.lua;") + "./?.lua;./?/init.lua;;"
            return checked(["lua"], "LUA_PATH=\(AgentTestScript.quote(paths)) lua \(path)")
        case "Rust": return checked(["rustc"], "if [ -f Cargo.toml ]; then command -v cargo >/dev/null || exit 127; cargo run --quiet; else rustc -O \(path) -o .3012-program && ./.3012-program; fi")
        case "Go": return checked(["go"], "if [ -f go.mod ]; then go run \(include); else GO111MODULE=off go run \(include); fi")
        case "Swift": return checked(["swift"], "if [ -f Package.swift ]; then swift run; else swift \(path); fi")
        case "Java":
            // Keep package identity and compile referenced project classes via sourcepath.
            let pattern = #"(?m)^\s*package\s+([\p{L}_$][\p{L}\p{N}_$]*(?:\.[\p{L}_$][\p{L}\p{N}_$]*)*)\s*;"#
            let regex = try NSRegularExpression(pattern: pattern)
            var package = ""
            if let match = regex.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)), let range = Range(match.range(at: 1), in: code) { package = String(code[range]) + "." }
            let name = ((entry as NSString).lastPathComponent as NSString).deletingPathExtension
            let packagePath = String(package.dropLast()).replacingOccurrences(of: ".", with: "/")
            let sourceRoot = !packagePath.isEmpty && folder.hasSuffix(packagePath) ? String(folder.dropLast(packagePath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/")) : folder
            return checked(["javac", "java"], "mkdir -p .3012-classes && javac -encoding UTF-8 -d .3012-classes -sourcepath \(AgentTestScript.quote(".:" + (sourceRoot.isEmpty ? "." : sourceRoot) + ":" + (folder.isEmpty ? "." : folder))) \(path) && java -cp .3012-classes \(AgentTestScript.quote(package + name))")
        case "Kotlin": return checked(["kotlinc", "java"], "kotlinc \(include)/*.kt -include-runtime -d .3012-program.jar && java -jar .3012-program.jar")
        case "C#": return checked(["mcs", "mono"], "mcs \(include)/*.cs -out:.3012-program.exe && mono .3012-program.exe")
        case "Dart": return checked(["dart"], "dart run \(path)")
        case "Zig": return checked(["zig"], "zig run \(path)")
        case "D": return checked(["dmd"], "dmd -run \(path)")
        case "Nim": return checked(["nim"], "nim r --hints:off \(path)")
        case "Crystal": return checked(["crystal"], "crystal run \(path)")
        case "R": return checked(["Rscript"], "Rscript \(path)")
        case "Julia": return checked(["julia"], "julia \(path)")
        case "Elixir": return checked(["elixir"], "elixir \(path)")
        case "Erlang": return checked(["escript"], "escript \(path)")
        case "Haskell": return checked(["runghc"], "runghc \(AgentTestScript.quote("-i" + (folder.isEmpty ? "." : folder))) \(path)")
        case "OCaml": return checked(["ocaml"], "ocaml -I \(include) \(path)")
        case "Scala": return checked(["scala"], "scala \(path)")
        case "Groovy": return checked(["groovy"], "groovy \(path)")
        case "Lisp": return checked(["clisp"], "clisp \(path)")
        case "Pascal": return checked(["fpc"], "fpc \(path) -o.3012-program && ./.3012-program")
        case "SQL": return checked(["sqlite3"], "sqlite3 :memory: < \(path)")
        case "Shell (Bash/Zsh)":
            let runtime = entry.hasSuffix(".zsh") || code.hasPrefix("#!/bin/zsh") || code.hasPrefix("#!/usr/bin/env zsh") ? "zsh" : "bash"
            return checked([runtime], "\(runtime) \(path)")
        case "Fish Shell": return checked(["fish"], "fish \(path)")
        case "PowerShell": return checked(["pwsh"], "pwsh -NoProfile -File \(path)")
        default: throw ProjectAgentFailure.recovery("\(language) is an editor/preview format or has no configured executable runner. Use Live Preview, the project build command, or a reviewed VPS Agent command.")
        }
    }

    static func unsupportedPythonDocument(_ entry: String) -> String? {
        switch (entry as NSString).pathExtension.lowercased() {
        case "ipynb": return "Jupyter notebooks contain JSON cells, not a Python script. Export the code cells to .py or use Jupyter on VPS; direct notebook execution is not supported yet."
        case "pyi": return "A .pyi file contains type stubs. Run the corresponding .py implementation instead."
        default: return nil
        }
    }
}

enum RunnerResponse {
    static func custom(_ data: Data, httpStatus: Int) -> (output: String, failed: Bool) {
        guard (200...299).contains(httpStatus) else { return ("[Runtime Error] Private runner HTTP \(httpStatus). Source was not sent to another backend.", true) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let output = json["output"] as? String,
              let exit = code(json["exitCode"]) ?? code(json["exit_code"]) else {
            return ("[Runtime Error] Private runner must return JSON output and a numeric exitCode/exit_code; execution could not be verified.", true)
        }
        return (output, exit != 0)
    }
    static func code(_ raw: Any?) -> Int? {
        #if canImport(CoreFoundation) && (os(macOS) || os(iOS) || os(tvOS) || os(watchOS))
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        #else
        if raw is Bool { return nil }
        #endif
        if let number = raw as? Int { return number }
        if let text = raw as? String { return Int(text) }
        return nil
    }
    static func wandbox(_ json: [String: Any], httpStatus: Int) -> (String, Bool) {
        guard (200...299).contains(httpStatus), let status = code(json["status"]) else {
            let reason = (json["error"] as? String) ?? (json["message"] as? String) ?? "Missing execution status"
            return ("[Runtime Error] Compiler service HTTP \(httpStatus): \(reason.prefix(1000))", true)
        }
        let output = [json["compiler_error"] as? String, json["program_output"] as? String,
                      json["program_message"] as? String, json["program_error"] as? String]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        let signal = code(json["signal"]) ?? ((json["signal"] as? String).map { $0.isEmpty || $0 == "0" ? 0 : 1 } ?? 0)
        return ((output.isEmpty ? "(No output)" : output) + (status == 0 && signal == 0 ? "" : "\n[Exit code: \(status == 0 ? 128 + signal : status)]"), status != 0 || signal != 0)
    }
}
