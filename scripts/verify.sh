#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ ! -x ./gradlew ]]; then
  echo "[verify] ERROR: ./gradlew not found or not executable" >&2
  exit 1
fi

echo "[verify] Running Gradle verification (compile, Spotless, Spock tests, JaCoCo, plugin validation)..."
./gradlew check --console=plain
echo "[verify] All checks passed"
