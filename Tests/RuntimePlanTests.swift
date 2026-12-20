import Foundation

@main
enum RuntimePlanTests {
    static func main() throws {
        // Numeric and textual nonzero statuses must never become success by casting/defaulting.
        precondition(RunnerResponse.wandbox(["status": 1, "program_error": "bad"], httpStatus: 200).1)
        precondition(!RunnerResponse.wandbox(["status": 0, "program_error": "warning only"], httpStatus: 200).1)
        precondition(RunnerResponse.wandbox(["error": "compiler unavailable"], httpStatus: 200).1)
        precondition(RunnerResponse.wandbox(["status": "0"], httpStatus: 429).1)
        precondition(RunnerResponse.wandbox(["status": "0", "signal": "SIGSEGV"], httpStatus: 200).1)
        precondition(RunnerResponse.code(true) == nil)
        precondition(RunnerResponse.code(NSNumber(value: 0)) == 0)
        precondition(RunnerResponse.code("7") == 7)
        precondition(RunnerResponse.custom(Data("{\"output\":\"ok\",\"exitCode\":0}".utf8), httpStatus: 200).failed == false)
        precondition(RunnerResponse.custom(Data("{\"output\":\"error\",\"exit_code\":7}".utf8), httpStatus: 200).failed)
        precondition(RunnerResponse.custom(Data("{\"output\":\"unknown\"}".utf8), httpStatus: 200).failed)
        precondition(RunnerResponse.custom(Data(), httpStatus: 401).failed)
        precondition(RuntimeRunPlan.unsupportedPythonDocument("notebook.IPYNB") != nil)
        precondition(RuntimeRunPlan.unsupportedPythonDocument("types.pyi") != nil)
        precondition(RuntimeRunPlan.unsupportedPythonDocument("main.py") == nil)
        let luau = try RuntimeRunPlan.make(language: "Lua", entry: "src/demo.LUAU", code: "")
        precondition(luau.command.contains("command -v 'luau'") && luau.command.contains("luau './src/demo.LUAU'"))
        let lua = try RuntimeRunPlan.make(language: "Lua", entry: "demo.lua", code: "")
        precondition(lua.command.contains("LUA_PATH=") && !lua.command.contains("luau"))
        for language in RuntimeRunPlan.supported {
            let plan = try RuntimeRunPlan.make(language: language, entry: "thư mục's folder/main", code: "")
            precondition(!plan.command.isEmpty)
        }
        for invalid in ["../x", "/etc/x", "a/../../x", "a\\b", "a//b", ""] {
            do { _ = try RuntimeRunPlan.make(language: "Python", entry: invalid, code: ""); fatalError("Invalid path accepted") }
            catch { }
        }
        for language in ["HTML", "CSS", "JSON", "YAML", "Dockerfile", "Assembly", "Solidity", "Plain Text"] {
            do { _ = try RuntimeRunPlan.make(language: language, entry: "main", code: ""); fatalError("Unsupported language reported as runnable") }
            catch { }
        }
        var fixtures: [[String: Any]] = []
        func add(_ name: String, _ language: String, _ entry: String, _ code: String, _ files: [String: String], _ runtimes: [String], expected: String = "42", stdin: String = "", exit: Int = 0) throws {
            let plan = try RuntimeRunPlan.make(language: language, entry: entry, code: code)
            fixtures.append(["name": name, "language": language, "entry": entry, "code": code, "files": files, "runtimes": runtimes,
                             "command": plan.command, "expected": expected, "stdin": stdin, "exit": exit])
        }
        try add("python imports root and sibling + stdin", "Python", "thư mục's folder/main.py", "import shared\nfrom helper import value\nprint(shared.base + value + int(input()))\n", ["shared.py":"base = 20\n", "thư mục's folder/helper.py":"value = 20\n"], ["python3"], stdin: "2\n")
        try add("node require JSON + sibling", "JavaScript", "thư mục's folder/main.cjs", "console.log(require('./helper') + require('../data.json').base)", ["thư mục's folder/helper.js":"module.exports = 20;", "data.json":"{\"base\":22}"], ["node"])
        try add("C quoted path + header + stdin", "C", "thư mục's folder/main.c", "#include <stdio.h>\n#include \"helper.h\"\nint main(){int n;scanf(\"%d\",&n);printf(\"%d\\n\",BASE+n);}\n", ["thư mục's folder/helper.h":"#define BASE 40\n"], ["gcc"], stdin: "2\n")
        try add("C++ header", "C++", "src/main.cpp", "#include <iostream>\n#include \"helper.hpp\"\nint main(){ std::cout << answer() << '\\n'; }", ["src/helper.hpp":"inline int answer(){return 42;}\n"], ["g++"])
        try add("Perl module", "Perl", "src/main.pl", "use Helper; print Helper::value(), qq(\\n);", ["src/Helper.pm":"package Helper; sub value {42} 1;"], ["perl"])
        try add("Ruby require_relative", "Ruby", "src/main.rb", "require_relative 'helper'\nputs answer", ["src/helper.rb":"def answer; 42; end\n"], ["ruby"])
        try add("PHP require sibling", "PHP", "src/main.php", "<?php require __DIR__ . '/helper.php'; echo answer(), PHP_EOL;", ["src/helper.php":"<?php function answer(){return 42;}"], ["php"])
        try add("Lua require sibling", "Lua", "src/main.lua", "print(require('helper').value)", ["src/helper.lua":"return {value = 42}"], ["lua"])
        try add("Bash source + quoted path", "Shell (Bash/Zsh)", "thư mục's folder/main.sh", "source \"thư mục's folder/helper.sh\"\nprintf '%s\\n' \"$answer\"", ["thư mục's folder/helper.sh":"answer=42"], ["bash"])
        try add("Fish actual syntax", "Fish Shell", "main.fish", "set answer (math 40 + 2)\necho $answer\n", [:], ["fish"])
        try add("SQL", "SQL", "main.sql", "select 40 + 2;", [:], ["sqlite3"])
        try add("Go sibling source", "Go", "cmd/main.go", "package main\nimport \"fmt\"\nfunc main(){fmt.Println(answer())}\n", ["cmd/helper.go":"package main\nfunc answer() int{return 42}\n", "go.mod":"module example.com/test\ngo 1.18\n"], ["go"])
        try add("Rust mod sibling", "Rust", "src/main.rs", "mod helper; fn main(){println!(\"{}\", helper::answer());}\n", ["src/helper.rs":"pub fn answer() -> i32 {42}\n"], ["rustc"])
        try add("Java packaged helper", "Java", "src/demo/Main.java", "package demo; public class Main {public static void main(String[] args){System.out.println(Helper.answer());}}", ["src/demo/Helper.java":"package demo; class Helper {static int answer(){return 42;}}"], ["javac", "java"])
        try add("C# sibling class", "C#", "Program.cs", "class Program {static void Main(){System.Console.WriteLine(Helper.Answer());}}", ["Helper.cs":"class Helper {public static int Answer(){return 42;}}"], ["mcs", "mono"])
        try add("Swift script", "Swift", "main.swift", "print(40 + 2)", [:], ["swift"])
        try add("Python nonzero exit", "Python", "main.py", "print('expected failure')\nraise SystemExit(7)\n", [:], ["python3"], expected: "expected failure", exit: 7)
        try add("Python multiline input Unicode", "Python", "main.py", "a=input()\nb=input()\nprint(a + ' ' + b)\n", [:], ["python3"], expected: "Tiếng Việt 🙂", stdin: "Tiếng Việt\n🙂\n")
        try add("Python package import", "Python", "main.py", "from tools.maths import answer\nprint(answer())\n", ["tools/__init__.py":"", "tools/maths.py":"def answer(): return 42\n"], ["python3"])
        try add("Python adjacent data file", "Python", "src/main.py", "from pathlib import Path\nprint(Path(__file__).with_name('data.txt').read_text().strip())\n", ["src/data.txt":"42\n"], ["python3"])
        try add("Missing import is a failure", "Python", "main.py", "import nonexistent_3012_module\n", [:], ["python3"], expected: "ModuleNotFoundError", exit: 1)
        try add("C compile error is failure", "C", "main.c", "int main(){ broken syntax; }", [:], ["gcc"], expected: "error:", exit: 1)
        try add("Node missing require is failure", "JavaScript", "main.js", "require('./missing_helper_3012')", [:], ["node"], expected: "MODULE_NOT_FOUND", exit: 1)
        try add("Unknown runtime fails explicitly", "Fish Shell", "main.fish", "echo 42", [:], ["__force_missing_runtime"], expected: "Missing runtime", exit: 127)
        if CommandLine.arguments.count > 1 {
            try JSONSerialization.data(withJSONObject: fixtures, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        print("Runtime plan/response tests passed: \(RuntimeRunPlan.supported.count) executable routes, unsafe paths, explicit unsupported formats and real exit status decoding.")
    }
}
