#!/usr/bin/env bash
set -euo pipefail
python3 Tests/verify_quickjs_vendor.py
mkdir -p build/js-interrupt
for file in quickjs dtoa libregexp libunicode cutils; do
  cc -O2 -std=gnu11 -include Sources/Runtime/AppJavaScriptConfig.h -I Vendor/QuickJS -c "Vendor/QuickJS/$file.c" -o "build/js-interrupt/$file.o"
done
cc -O2 -std=gnu11 -I Vendor/QuickJS -c Sources/Runtime/AppJavaScript.c -o build/js-interrupt/AppJavaScript.o
swiftc -swift-version 5 -warnings-as-errors -import-objc-header Sources/Runtime/AppJavaScript.h \
  Sources/Infrastructure/Storage/TextFileTransaction.swift Sources/Features/AI/Domain/ProjectAgentCore.swift \
  Sources/Infrastructure/Execution/CommonJSModuleResolver.swift Sources/Infrastructure/Execution/InterruptibleJavaScriptRuntime.swift Sources/Infrastructure/Execution/JavaScriptFileBridge.swift \
  Tests/JavaScriptInterruptTests.swift build/js-interrupt/*.o -o build/js-interrupt/tests
python3 -c 'import subprocess; subprocess.run(["build/js-interrupt/tests"],check=True,timeout=40)'
