#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p .build
fixture=$(mktemp -d "$PWD/.build/native-menu-check.XXXXXX")
app="$fixture/NativeMenuFixture.app"
binary="$app/Contents/MacOS/NativeMenuFixture"
case_dir=
printf 'Fixture %s. Cleanup terminates the recorded fixture PID and removes this directory.\n' "$app" > "$fixture/registration.txt"

stop_fixture() {
    if [[ -n "$case_dir" && -s "$case_dir/pid" ]]; then
        local pid
        pid=$(cat "$case_dir/pid")
        if [[ "$(ps -p "$pid" -o comm=)" == "$binary" ]]; then
            kill -TERM "$pid"
            for _ in {1..30}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
            ! kill -0 "$pid" 2>/dev/null
        fi
    fi
}
cleanup() {
    if ! stop_fixture; then
        printf 'Fixture cleanup is pending: %s\n' "$fixture" >&2
        return
    fi
    python3 -c 'from pathlib import Path; import shutil, sys; p = Path(sys.argv[1]); assert p.parent.name == ".build" and p.name.startswith("native-menu-check."); shutil.rmtree(p); assert not p.exists()' "$fixture"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

mkdir -p "$(dirname "$binary")"
swiftc -swift-version 6 -parse-as-library Tests/NativeAppStoreMenuFixture.swift \
    Sources/AccountSwitch/Services/{AppStoreLogin,AccountAuthorization,AccountPasswordVault}.swift \
    Sources/AccountSwitch/Models/AccountProfile.swift -o "$binary"
plutil -create xml1 "$app/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string org.accountswitch.AccountSwitch.NativeMenuFixture "$app/Contents/Info.plist"
plutil -insert CFBundleExecutable -string NativeMenuFixture "$app/Contents/Info.plist"
plutil -insert CFBundlePackageType -string APPL "$app/Contents/Info.plist"
codesign --sign - "$app"

for scenario in signed-out switch same; do
    case_dir="$fixture/$scenario"
    mkdir "$case_dir"
    open -g -n "$app" --args fixture "$scenario" "$case_dir"
    for _ in {1..50}; do [[ ! -s "$case_dir/pid" ]] || break; sleep 0.1; done
    "$binary" verify "$scenario" "$case_dir"
    stop_fixture
done
