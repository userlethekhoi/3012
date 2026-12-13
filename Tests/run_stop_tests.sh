#!/usr/bin/env bash
set -euo pipefail
mkdir -p build
swiftc -swift-version 5 -warnings-as-errors Sources/Services/TextFileTransaction.swift Sources/Services/ProjectAgentCore.swift Sources/Services/RuntimeRunPlan.swift Sources/Services/RemoteRunProtocol.swift Tests/RunStopPlanTests.swift -o build/run-stop-tests
build/run-stop-tests build/run-stop-fixtures.json
python3 Tests/test_run_supervisor.py build/run-stop-fixtures.json "$@"
if [ "$(uname)" = Darwin ]; then
  # Extract actual language IDs, without importing the editor's Tree-sitter UI packages.
  python3 - <<'PY'
from pathlib import Path
s = Path('Sources/Models/WorkspaceModels.swift').read_text()
s = s[s.index('public enum CodeLanguage:'):s.index('    public var id: String')]
s = s.replace('CaseIterable, Identifiable, Codable', 'CaseIterable, Codable')
Path('build/TestCodeLanguage.swift').write_text(s + '}\n')
PY
  swiftc -swift-version 5 -warnings-as-errors -import-objc-header Sources/Runtime/AppJavaScript.h \
    Sources/Services/TextFileTransaction.swift Sources/Services/ProjectAgentCore.swift Sources/Services/RuntimeRunPlan.swift \
    Sources/Services/CommonJSModuleResolver.swift Sources/Services/JavaScriptFileBridge.swift \
    Sources/Services/InterruptibleJavaScriptRuntime.swift Sources/Services/SQLiteRunnerCore.swift Sources/Services/CodeRunnerService.swift \
    build/TestCodeLanguage.swift Tests/ForegroundRunTests.swift build/js-interrupt/*.o -lsqlite3 -o build/foreground-run-tests
  python3 -c 'import subprocess; subprocess.run(["build/foreground-run-tests"],check=True,timeout=25)'
fi
