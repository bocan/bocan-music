#!/usr/bin/env bash
# Tests for Scripts/pr-test-modules.py, hermetic against a fixture module DAG.
# Run: Scripts/tests/pr-test-modules-test.sh   (also `make test-scripts`; CI runs it on Linux)

set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/pr-test-modules.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1" >&2; failures=$((failures + 1)); }

make_module() {
    local name="$1"
    shift
    local dir="$WORK/repo/Modules/$name"
    mkdir -p "$dir"
    {
        echo "// swift-tools-version: 6.2"
        echo "let package = Package(name: \"$name\", dependencies: ["
        for dep in "$@"; do
            echo "    .package(path: \"../$dep\"),"
        done
        echo "])"
    } > "$dir/Package.swift"
}

mkdir -p "$WORK/repo"
make_module Observability
make_module Persistence Observability
make_module Metadata Observability
make_module Acoustics Observability
make_module AudioEngine Observability
make_module Library Observability Persistence Metadata Acoustics
make_module Subsonic Observability Persistence
make_module Jellyfin Observability Persistence
make_module Podcasts Observability Persistence
make_module Playback Observability Persistence AudioEngine
make_module Scrobble Observability Persistence Playback
make_module SyncServer Observability Persistence AudioEngine Library Metadata Podcasts
make_module UI Observability Persistence AudioEngine Playback Library Acoustics Scrobble Subsonic Jellyfin

run_case() {
    local name="$1"
    local expected="$2"
    local changed="$3"
    local actual
    actual="$(printf '%s\n' "$changed" | python3 "$SCRIPT" --root "$WORK/repo")"
    if [[ "$actual" != "$expected" ]]; then
        fail "$name"
        echo "    expected: $expected" >&2
        echo "    actual:   $actual" >&2
        return
    fi
    pass "$name"
}

echo "pr-test-modules.py:"

run_case "UI source selects only UI" \
    '[{"module": "UI", "make": "test-ui"}]' \
    "Modules/UI/Sources/UI/Thing.swift"

run_case "Metadata selects its reverse dependency closure" \
    '[{"module": "Metadata", "make": "test-metadata"}, {"module": "Library", "make": "test-library"}, {"module": "SyncServer", "make": "test-sync-server"}, {"module": "UI", "make": "test-ui"}]' \
    "Modules/Metadata/Sources/Metadata/Thing.swift"

run_case "Podcasts selects Podcasts and SyncServer" \
    '[{"module": "Podcasts", "make": "test-podcasts"}, {"module": "SyncServer", "make": "test-sync-server"}]' \
    "Modules/Podcasts/Sources/Podcasts/Thing.swift"

run_case "AudioEngine selects its reverse dependency closure" \
    '[{"module": "AudioEngine", "make": "test-audio-engine"}, {"module": "Playback", "make": "test-playback"}, {"module": "Scrobble", "make": "test-scrobble"}, {"module": "SyncServer", "make": "test-sync-server"}, {"module": "UI", "make": "test-ui"}]' \
    "Modules/AudioEngine/Sources/AudioEngine/Thing.swift"

all_modules='[{"module": "Observability", "make": "test-observability"}, {"module": "Persistence", "make": "test-persistence"}, {"module": "Metadata", "make": "test-metadata"}, {"module": "Acoustics", "make": "test-acoustics"}, {"module": "AudioEngine", "make": "test-audio-engine"}, {"module": "Library", "make": "test-library"}, {"module": "Subsonic", "make": "test-subsonic"}, {"module": "Jellyfin", "make": "test-jellyfin"}, {"module": "Podcasts", "make": "test-podcasts"}, {"module": "Playback", "make": "test-playback"}, {"module": "Scrobble", "make": "test-scrobble"}, {"module": "SyncServer", "make": "test-sync-server"}, {"module": "UI", "make": "test-ui"}]'

run_case "module-shared Makefile change selects every module" \
    "$all_modules" \
    "Makefile"

run_case "module-shared FFmpeg build script selects every module" \
    "$all_modules" \
    "Scripts/build-ffmpeg-lgpl.sh"

run_case "module-shared Package.resolved change selects every module" \
    "$all_modules" \
    "Bocan.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"

run_case "App change selects no package module" \
    '[]' \
    "App/BocanApp.swift"

run_case "Xcode test change selects no package module" \
    '[]' \
    "UITests/FoundationJourneys.swift"

run_case "CI workflow change selects no package module" \
    '[]' \
    ".github/workflows/pr.yml"

run_case "CI helper script change selects no package module" \
    '[]' \
    "Scripts/pr-test-modules.py"

run_case "documentation only selects no package" \
    '[]' \
    $'docs/design.md\nCHANGELOG.md\nModules/UI/README.md\nwebsite/index.md'

run_case "documentation mixed with a module change is ignored" \
    '[{"module": "UI", "make": "test-ui"}]' \
    $'CHANGELOG.md\nModules/UI/Sources/UI/Thing.swift'

run_case "Library selects Library, SyncServer, and UI" \
    '[{"module": "Library", "make": "test-library"}, {"module": "SyncServer", "make": "test-sync-server"}, {"module": "UI", "make": "test-ui"}]' \
    "Modules/Library/Sources/Library/Thing.swift"

if [[ "$failures" -ne 0 ]]; then
    echo "$failures test(s) failed" >&2
    exit 1
fi
