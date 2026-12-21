#!/usr/bin/env bash
# Use a disposable simulator, never a developer's device or existing app container.
set -euo pipefail
mkdir -p build
device=$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
choices = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    if ".iOS-" not in runtime:
        continue
    for device in devices:
        if device["name"].startswith("iPhone") and device.get("deviceTypeIdentifier"):
            choices.append((tuple(map(int,re.findall(r"\d+",runtime))), device["deviceTypeIdentifier"],runtime))
if not choices:
    sys.exit("No installed iPhone simulator runtime")
_, kind, runtime = max(choices)
print(kind, runtime)
')
read -r kind runtime <<< "$device"
udid=$(xcrun simctl create "3012-Smoke-$$" "$kind" "$runtime")
cleanup() {
    xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
    xcrun simctl delete "$udid"
}
trap cleanup EXIT
if ! xcodebuild build -project App3012.xcodeproj -scheme App3012 -configuration Debug \
    -destination "platform=iOS Simulator,id=$udid" -derivedDataPath build/Simulator \
    -clonedSourcePackagesDirPath build/SourcePackages -quiet \
    CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES DEBUG_INFORMATION_FORMAT=dwarf \
    >build/simulator.log 2>&1; then
    tail -60 build/simulator.log
    grep -E 'error:|fatal error:' build/simulator.log | head -20 | sed 's/^/::error::/' || true
    exit 1
fi
app=build/Simulator/Build/Products/Debug-iphonesimulator/3012.app
bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
test "$bundle" = com.dev.app3012
xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid"
xcrun simctl install "$udid" "$app"
for phase in fresh relaunch; do
    container=$(xcrun simctl get_app_container "$udid" "$bundle" data)
    rm -f "$container/tmp/folder-drop.ok"
    launch=$(SIMCTL_CHILD_APP3012_DROP_SMOKE=1 xcrun simctl launch "$udid" "$bundle")
    pid=$(echo "$launch" | awk -v id="$bundle:" '$1==id {print $2}')
    [[ "$pid" =~ ^[0-9]+$ ]]
    for sample in 1 2 3; do
        sleep 5
        if ! kill -0 "$pid" 2>/dev/null; then
            echo "::error::3012 exited during $phase before sample $sample"
            exit 1
        fi
        ps -p "$pid" -o pid=,rss=,%cpu=,etime=
    done
    test "$(cat "$container/tmp/folder-drop.ok")" = ok
    echo "::notice::Folder provider, nested content and duplicate import passed on $phase"
    rss=$(ps -p "$pid" -o rss= | tr -d ' ')
    echo "::notice::3012 $phase survived 15s on $runtime. Debug simulator RSS $rss KiB"
    xcrun simctl terminate "$udid" "$bundle"
done
