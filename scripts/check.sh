#!/usr/bin/env bash
# The single source of truth for "is this app OK": regenerates code with the
# locked dependencies, then fails on unformatted code, stale generated files,
# analyzer issues or test failures. Used by both
# .githooks/pre-push and release.yml's test job, so there's exactly one
# place that defines what passing means.
set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)
cd "$repo_root"

# A clean CI checkout has no package configuration. Running build_runner via
# `dart` cannot resolve Flutter SDK dependencies on its own.
flutter/bin/flutter pub get --enforce-lockfile
flutter/bin/dart run build_runner build

echo "== formatting =="
flutter/bin/dart format --output=none --set-exit-if-changed lib test

# Generated code and the lockfile must already be committed.
git diff --exit-code -- lib test pubspec.lock

echo "== analyzing =="
flutter/bin/flutter analyze lib test
flutter/bin/dart run dart_code_linter:metrics analyze --fatal-style lib test integration_test tool

echo "== testing =="
flutter/bin/flutter test
