#!/usr/bin/env bash
# The gate every agent runs before handing work back.
#
#   1. CEF distribution present (run scripts/fetch-cef.sh first)
#   2. Module dependency rules (see docs/ARCHITECTURE.md)
#   3. Generate the Xcode project, build the app, run the EngineKit integration test
#   4. Run every package's tests
#   5. SwiftLint (strict: warnings fail)
#
# Exits non-zero on the first failing stage; test failures in one package do
# not stop the other packages from being tested, but still fail the script.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

FEATURES=(Sidebar CommandBar Spaces Archive Essentials SplitView QuickWindow Theming Protection Importers Routing Media Extras)
FOUNDATION=(EngineKit BrowserCore AppShell DesignSystem)

stage() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
fail() { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

# A test process that crashes or exits non-zero after its last test fails `swift test`
# even when every test printed as passed. Name its crash report, if there is one.
explain_failure() {
  local pkg="$1" started="$2" report found=0
  for _ in 1 2 3 4 5; do  # ReportCrash writes its report a moment after the crash
    for report in "$HOME"/Library/Logs/DiagnosticReports/swiftpm-testing-helper-*.ips; do
      [[ -f "$report" ]] || continue
      [[ "$(stat -f %m "$report")" -ge "$started" ]] || continue
      grep -qE "[\"/]${pkg}Tests\"" "$report" || continue
      echo "  $pkg: the test process crashed; crash report: $report"
      found=1
    done
    [[ $found -eq 1 ]] && return 0
    sleep 1
  done
  echo "  $pkg: no crash report. If every test passed, the test process exited non-zero or was killed after the run (SIGKILL and SIGTERM leave no report)."
}

# 1. CEF ----------------------------------------------------------------------
stage "CEF distribution"
[[ -f Vendor/cef/current/build/libcef_dll_wrapper/libcef_dll_wrapper.a ]] \
  || fail "CEF not fetched. Run scripts/fetch-cef.sh (or make cef) first."
installed="$(readlink Vendor/cef/current)"
expected="cef_binary_$(tr -d '[:space:]' < cef.version)_macosarm64"
[[ "$installed" == "$expected" ]] \
  || fail "Vendor/cef/current is $installed but cef.version wants $expected. Run scripts/fetch-cef.sh."
echo "ok: $installed"

# Native libraries built from source (Protection's adblock-rust); no-op when current.
stage "Native libraries"
Packages/Protection/scripts/build-adblock.sh --if-needed

# 2. Dependency rules ---------------------------------------------------------
stage "Dependency rules"
violations=0
for feature in "${FEATURES[@]}"; do
  manifest="Packages/$feature/Package.swift"
  for other in "${FEATURES[@]}"; do
    [[ "$other" == "$feature" ]] && continue
    if grep -q "\"\.\./$other\"" "$manifest"; then
      echo "  $feature depends on feature module $other (features never depend on each other)"
      violations=1
    fi
  done
done
if grep -rqE '^\s*import\s+(AppKit|SwiftUI|EngineKit|AppShell|Cocoa)\b' Packages/BrowserCore/Sources; then
  echo "  BrowserCore imports UI or EngineKit (it must stay pure data and state)"
  violations=1
fi
for pkg in BrowserCore DesignSystem; do
  if grep -qE '"\.\./(EngineKit|AppShell)"' "Packages/$pkg/Package.swift"; then
    echo "  $pkg depends on EngineKit or AppShell"
    violations=1
  fi
done
if grep -rlE '(#include|#import)\s*[<"](include/)?(cef_|capi/cef_|wrapper/cef_)' App Packages \
     --include='*.h' --include='*.m' --include='*.mm' --include='*.cpp' --include='*.swift' 2>/dev/null \
   | grep -v '^Packages/EngineKit/'; then
  echo "  CEF headers referenced outside EngineKit (files above)"
  violations=1
fi
if grep -rlE '^\s*import\s+(EngineKitCEF|CEFBridge)\b' Packages --include='*.swift' \
   | grep -v '^Packages/EngineKit/'; then
  echo "  modules import the real engine (files above); depend on EngineKit's protocols only"
  violations=1
fi
[[ $violations -eq 0 ]] || fail "dependency rules violated"
echo "ok"

# 3. Project + app build ------------------------------------------------------
stage "Generate Xcode project"
xcodegen generate --spec project.yml --quiet

stage "Build Keystone.app"
xcodebuild -project Keystone.xcodeproj -scheme Keystone -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData \
  -quiet build

# Needs a logged-in GUI session (CEF opens a window). Set
# KEYSTONE_SKIP_ENGINE_TEST=1 to skip it on headless machines.
stage "EngineKit integration test"
if [[ "${KEYSTONE_SKIP_ENGINE_TEST:-0}" == "1" ]]; then
  echo "skipped (KEYSTONE_SKIP_ENGINE_TEST=1)"
else
  scripts/engine-test.sh
fi

# 4. Package tests ------------------------------------------------------------
stage "Package tests"
failed=()
for pkg in "${FOUNDATION[@]}" "${FEATURES[@]}"; do
  printf -- '--- %s\n' "$pkg"
  started="$(date +%s)"
  # Tests use Swift Testing; skipping the XCTest runner drops its "Executed 0 tests" noise.
  if ! swift test --package-path "Packages/$pkg" --quiet --disable-xctest; then
    failed+=("$pkg")
    explain_failure "$pkg" "$started"
  fi
done
[[ ${#failed[@]} -eq 0 ]] || fail "tests failed in: ${failed[*]}"

# 5. Lint ---------------------------------------------------------------------
stage "SwiftLint"
swiftlint lint --strict --quiet

printf '\n\033[32mcheck.sh: all green\033[0m\n'
