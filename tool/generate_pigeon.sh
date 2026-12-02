#!/usr/bin/env bash
# Regenerates the Dart, Kotlin and Swift bindings of pigeons/native_api.dart
# and formats the Dart one. Run from anywhere; commit the three outputs.
set -euo pipefail
cd "$(dirname "$0")/.."
dart run pigeon --input pigeons/native_api.dart
dart format lib/src/native_api.g.dart
