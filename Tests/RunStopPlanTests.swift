import Foundation

@main enum RunStopPlanTests {
    static func main() throws {
        var cases: [[String: Any]] = []
        func add(_ language: String, _ entry: String, _ code: String, _ runtimes: [String]) throws {
            cases.append(["language": language, "entry": entry, "code": code, "runtimes": runtimes,
                          "command": try RuntimeRunPlan.make(language: language, entry: entry, code: code).command])
        }
        try add("Python", "main.py", "from pathlib import Path\nPath('ready').touch()\nwhile True: pass", ["python3"])
        try add("JavaScript", "main.cjs", "require('fs').writeFileSync('ready','');while(true){}", ["node"])
        try add("C", "main.c", "#include <stdio.h>\nint main(){fclose(fopen(\"ready\",\"w\"));for(;;){}}", ["gcc"])
        try add("C++", "main.cpp", "#include <fstream>\nint main(){std::ofstream(\"ready\");for(;;){}}", ["g++"])
        try add("Ruby", "main.rb", "File.write('ready','');loop {}", ["ruby"])
        try add("Perl", "main.pl", "open(my $f,'>','ready');close($f);while(1){}", ["perl"])
        try add("PHP", "main.php", "<?php file_put_contents('ready','');while(true){}", ["php"])
        try add("Lua", "main.lua", "io.open('ready','w'):close();while true do end", ["lua"])
        try add("Shell (Bash/Zsh)", "main.sh", "touch ready; while :; do :; done", ["bash"])
        try add("Fish Shell", "main.fish", "touch ready; while true; end", ["fish"])
        try add("Rust", "main.rs", "fn main(){std::fs::write(\"ready\",\"\").unwrap();loop{std::hint::spin_loop();}}", ["rustc"])
        try add("Go", "main.go", "package main\nimport \"os\"\nfunc main(){os.WriteFile(\"ready\",[]byte{},0600);for{}}", ["go"])
        try add("Java", "Main.java", "class Main {public static void main(String[] a)throws Exception{new java.io.File(\"ready\").createNewFile();while(true){}}}", ["javac", "java"])
        try add("C#", "Main.cs", "class MainClass {static void Main(){System.IO.File.WriteAllText(\"ready\",\"\");while(true){}}}", ["mcs", "mono"])
        try add("Swift", "main.swift", "import Foundation\nFileManager.default.createFile(atPath: \"ready\", contents: nil)\nwhile true {}", ["swift"])
        try add("SQL", "main.sql", ".shell touch ready\nWITH RECURSIVE x(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM x) SELECT sum(n) FROM x;", ["sqlite3"])
        // Use the exact app command builders in the process tests, including shell quoting.
        let directory = "/tmp/3012 test's Unicode 🙂"
        let report: [String: Any] = ["cases": cases, "directory": directory,
            "launch": RemoteRunProtocol.launch(directory), "poll": RemoteRunProtocol.poll(directory),
            "cancel": RemoteRunProtocol.poll(directory, cancel: true)]
        let status = try RemoteRunProtocol.status("{\"state\":\"finished\",\"exitCode\":130,\"output\":\"\"}")
        precondition(status.exitCode == 130)
        try JSONSerialization.data(withJSONObject: report).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        print("Run/Stop protocol plans generated for 16 executable languages.")
    }
}
