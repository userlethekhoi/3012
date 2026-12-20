#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -f -- "$tmp/Guard.swift" "$tmp/check"; rmdir -- "$tmp"' EXIT
printf 'import Foundation\n' > "$tmp/Guard.swift"
sed -n '/public enum AgentContextSecretGuard/,/^}/p' Sources/Features/AI/Domain/AgentPatchCore.swift >> "$tmp/Guard.swift"
swiftc "$tmp/Guard.swift" Sources/Features/AI/Domain/AgentWorkReview.swift Sources/Features/AI/Domain/AgentImpactIndex.swift Tests/AgentWorkReviewTests.swift -o "$tmp/check"
"$tmp/check"
