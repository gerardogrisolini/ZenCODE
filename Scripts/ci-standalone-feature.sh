#!/bin/bash
# Checks one standalone feature package exactly as the CI does:
#   1. resolve from the standalone lockfile, without updating it;
#   2. run the package tests, when the package declares a test target;
#   3. build the release product;
#   4. validate the `--list-tools` JSON schema.
#
# Usage: Scripts/ci-standalone-feature.sh <package-path> <product>
#
# Used by the `standalone-features` and `standalone-features-macos` jobs in
# .github/workflows/ci.yml. Compatible with the Bash 3.2 shipped by macOS.
set -euo pipefail

usage() {
    echo "Usage: $0 <package-path> <product>" >&2
}

if [[ $# -ne 2 || -z "$1" || -z "$2" ]]; then
    usage
    exit 2
fi

package_path="$1"
product="$2"

# Prints "true" when the package description (argument 1, JSON) declares a test
# target, "false" otherwise.
detect_test_targets() {
    PACKAGE_DESCRIPTION="$1" swift - <<'SWIFT'
import Foundation

let data = Data(ProcessInfo.processInfo.environment["PACKAGE_DESCRIPTION", default: ""].utf8)
guard let package = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let targets = package["targets"] as? [[String: Any]] else {
    fatalError("package description must contain a targets array")
}
print(targets.contains { $0["type"] as? String == "test" } ? "true" : "false")
SWIFT
}

# Validates the `--list-tools` output (argument 1, JSON).
validate_list_tools() {
    LIST_TOOLS_OUTPUT="$1" swift - <<'SWIFT'
import Foundation
let data = Data(ProcessInfo.processInfo.environment["LIST_TOOLS_OUTPUT", default: ""].utf8)
guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let tools = payload["tools"] as? [[String: Any]] else {
    fatalError("top-level tools must be an array")
}
for tool in tools {
    guard let name = tool["name"] as? String, !name.isEmpty,
          tool["description"] is String else {
        fatalError("each tool requires name and description")
    }
    if let schema = tool["inputSchema"] as? String {
        _ = try JSONSerialization.jsonObject(with: Data(schema.utf8))
    } else if !(tool["inputSchema"] is [String: Any]) {
        fatalError("tool.inputSchema must be JSON or a JSON string")
    }
}
SWIFT
}

# Resolve from the standalone lockfile
swift package --package-path "$package_path" resolve --only-use-versions-from-resolved-file
git diff --exit-code -- "$package_path/Package.resolved"

# Test standalone package
description="$(swift package --package-path "$package_path" describe --type json)"
has_test_targets="$(detect_test_targets "$description")"
if [[ "$has_test_targets" == "true" ]]; then
    swift test --package-path "$package_path"
elif [[ "$has_test_targets" == "false" ]]; then
    echo "No test target declared for $package_path; skipping swift test."
else
    echo "Unexpected test-target detection result: $has_test_targets" >&2
    exit 1
fi

# Build standalone executable
swift build -c release --package-path "$package_path" --product "$product"

# Validate --list-tools schema
output="$(swift run -c release --package-path "$package_path" "$product" --list-tools)"
# Tool descriptions can contain workflow command markers (for example the
# `##[error]` text in github-tools), which the GitHub runner would turn into
# annotations. In CI, stop command processing while the output is printed.
if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
    stop_token="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
    printf '::stop-commands::%s\n' "$stop_token"
    printf '%s\n' "$output"
    printf '::%s::\n' "$stop_token"
else
    printf '%s\n' "$output"
fi
validate_list_tools "$output"
