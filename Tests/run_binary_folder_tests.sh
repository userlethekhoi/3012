#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Compile the Foundation-only parts on Linux, leaving iOS file coordination to the app build.
d=$(mktemp -d)
trap 'rm -f -- "$d/Core.swift" "$d/run"; rmdir -- "$d"' EXIT
python3 - "$d" <<'PY'
from pathlib import Path
import sys
def load(f):return next(Path("Sources").rglob(f+".swift")).read_text()
s=load("ProjectImport").split("    static func stage(")[0]+"}\n"
a=load("AgentPatchCore")
s+=a[a.index("public enum AgentContextSecretGuard"):a.index("public enum AgentFilePatchEngine")]+ "\n"
s+="public enum AgentFilePatchEngine {\n"+a[a.index("    public static func isSafeRelativePath"):a.index("    public static func parseHunks")]+"}\n"
a=load("ProductivityAndWalkthroughCore")
s+=a[a.index("public enum WorkspaceDropImportPolicy"):a.index("    public static func uniqueRelativePath")]+"}\n"
a=load("NativeFileDrop")
s+="\n".join(line for line in a[a.index("final class DropCopy"):a.index("struct DropOffer")].splitlines() if "SecurityScopedResource" not in line)+"\n"
a=load("ProjectAgentCore")
s+=a[a.index("enum ProjectAgentFailure"):a.index("    static func text(at url:")]+"}\n"
a=load("ProjectFileCatalog")
s+=a[a.index("struct ProjectEntry"):a.index("    // Read just")] + a[a.index("    static func destination("):a.index("    // Validate every")]+"}\n"
a=load("WorkspaceManager+Imports")
# Exercise the real direct copy path without iOS NSFileCoordinator.
x=a[a.index("    nonisolated private static func stageExternalFile"):a.index("    public func handleIncomingURL")]
s+="enum ExternalStage {\n"+x[:x.index("        do {\n            do { try copy(url)")].replace("nonisolated private static","static")+"        try copy(url)\n        return tmp\n    }\n}\n"
Path(sys.argv[1],"Core.swift").write_text(s)
PY
swiftc "$d/Core.swift" Sources/Features/Editor/Domain/BinaryPage.swift Tests/BinaryAndFolderTests.swift -o "$d/run" && "$d/run"
