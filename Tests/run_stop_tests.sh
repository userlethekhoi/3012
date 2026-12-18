#!/usr/bin/env bash
set -euo pipefail
mkdir -p build
swiftc -swift-version 5 -warnings-as-errors Sources/Infrastructure/Storage/TextFileTransaction.swift Sources/Features/AI/Domain/ProjectAgentCore.swift Sources/Infrastructure/Execution/RuntimeRunPlan.swift Sources/Infrastructure/Execution/RemoteRunProtocol.swift Tests/RunStopPlanTests.swift -o build/run-stop-tests
build/run-stop-tests build/run-stop-fixtures.json
python3 Tests/test_run_supervisor.py build/run-stop-fixtures.json "$@"
if [ "$(uname)" = Darwin ]; then
  # Extract actual language IDs, without importing the editor's Tree-sitter UI packages.
  python3 - <<'PY'
from pathlib import Path
s = Path('Sources/Features/Workspace/Domain/WorkspaceModels.swift').read_text()
s = s[s.index('public enum CodeLanguage:'):s.index('    public var id: String')]
s = s.replace('CaseIterable, Identifiable, Codable', 'CaseIterable, Codable')
Path('build/TestCodeLanguage.swift').write_text(s + '}\n')
PY
  swiftc -swift-version 5 -warnings-as-errors -import-objc-header Sources/Runtime/AppJavaScript.h \
    Sources/Infrastructure/Storage/TextFileTransaction.swift Sources/Features/AI/Domain/ProjectAgentCore.swift Sources/Infrastructure/Execution/RuntimeRunPlan.swift \
    Sources/Infrastructure/Execution/CommonJSModuleResolver.swift Sources/Infrastructure/Execution/JavaScriptFileBridge.swift \
    Sources/Infrastructure/Execution/InterruptibleJavaScriptRuntime.swift Sources/Infrastructure/Execution/SQLiteRunnerCore.swift Sources/Infrastructure/Execution/CodeRunnerService.swift \
    build/TestCodeLanguage.swift Tests/ForegroundRunTests.swift build/js-interrupt/*.o -lsqlite3 -o build/foreground-run-tests
  python3 -c 'import subprocess; subprocess.run(["build/foreground-run-tests"],check=True,timeout=25)'
fi
