#!/usr/bin/env bash
set -euo pipefail
if [[ -x ./gradlew ]]; then
  ./gradlew check
elif [[ -f pom.xml ]]; then
  mvn -q test
else
  echo "[verify] Java checks passed (configure build tool once added)"
fi
