#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/tests/acceptance/lib/common.sh"

qa_unset_git_env

TMP_DIR="$(mktemp -d /tmp/wo001-verify-XXXXXX)"
cleanup() {
  qa_cleanup_dir "$TMP_DIR"
}
trap cleanup EXIT

qa_pool_init "$TMP_DIR"

export GRADLE_OPTS="${GRADLE_OPTS:--Dorg.gradle.daemon=false -Dorg.gradle.workers.max=1}"
BASE_JAVA_OPTS="${JAVA_TOOL_OPTIONS:-} -XX:ActiveProcessorCount=2 -Duser.home=$HOME"

WORK_REPO="$TMP_DIR/repo"
echo "[acceptance] Copying repository to isolated workspace $WORK_REPO"
qa_copy_repo "$REPO_ROOT" "$WORK_REPO"

run_verify_step() {
  local log_file="$1"
  (
    cd "$WORK_REPO"
    GRADLE_USER_HOME="$QA_BASE_GRADLE_USER_HOME" \
    JAVA_TOOL_OPTIONS="$BASE_JAVA_OPTS" \
      ./scripts/verify.sh
  ) >"$log_file" 2>&1
}

run_offline_test_step() {
  local log_file="$1"
  (
    cd "$WORK_REPO"
    GRADLE_USER_HOME="$QA_BASE_GRADLE_USER_HOME" \
    JAVA_TOOL_OPTIONS="$BASE_JAVA_OPTS -Dhttp.proxyHost=127.0.0.1 -Dhttp.proxyPort=1 -Dhttps.proxyHost=127.0.0.1 -Dhttps.proxyPort=1" \
      ./gradlew test --offline --rerun-tasks --no-daemon --max-workers=1
  ) >"$log_file" 2>&1
}

echo "[acceptance] Step 1: Running ./scripts/verify.sh end-to-end"
VERIFY_LOG="$TMP_DIR/verify.log"
qa_with_base_gradle_slot run_verify_step "$VERIFY_LOG" || {
  cat "$VERIFY_LOG"
  echo "[acceptance] FAIL: ./scripts/verify.sh exited non-zero" >&2
  exit 1
}

grep -q '\[verify\] All checks passed' "$VERIFY_LOG" || {
  cat "$VERIFY_LOG"
  echo "[acceptance] FAIL: Expected '[verify] All checks passed' in verify.sh output" >&2
  exit 1
}

echo "[acceptance] Step 2: Verifying required test suites ran without failures or skipped tests"
TEST_RESULTS_DIR="$WORK_REPO/build/test-results/test"
REQUIRED_SPECS=(
  "com.fizzpod.gradle.plugins.gitsemver.GitHubClientSpec"
  "com.fizzpod.gradle.plugins.gitsemver.GitSemverInstallationSpec"
  "com.fizzpod.gradle.plugins.gitsemver.GitSemverValueSourceSpec"
  "com.fizzpod.gradle.plugins.gitsemver.GitSemverPluginSpec"
  "com.fizzpod.gradle.plugins.gitsemver.GitSemverFunctionalSpec"
  "com.fizzpod.gradle.plugins.gitsemver.OsSpec"
)

for spec in "${REQUIRED_SPECS[@]}"; do
  xml="$TEST_RESULTS_DIR/TEST-${spec}.xml"
  if [[ ! -f "$xml" ]]; then
    echo "[acceptance] FAIL: Missing test report $xml" >&2
    exit 1
  fi
  if ! python3 - "$xml" <<'PY'
import sys, xml.etree.ElementTree as ET
tree = ET.parse(sys.argv[1])
root = tree.getroot()
tests = int(root.attrib.get("tests", "0"))
failures = int(root.attrib.get("failures", "0"))
errors = int(root.attrib.get("errors", "0"))
skipped = int(root.attrib.get("skipped", "0"))
print(f"  {root.attrib.get('name')}: tests={tests} failures={failures} errors={errors} skipped={skipped}")
if tests <= 0 or failures != 0 or errors != 0 or skipped != 0:
    sys.exit(1)
PY
  then
    echo "[acceptance] FAIL: Test report check failed for $spec" >&2
    exit 1
  fi
done

echo "[acceptance] Step 3: Re-running test suite with Gradle --offline and external HTTP/HTTPS blackholed"
OFFLINE_LOG="$TMP_DIR/offline-test.log"
qa_with_base_gradle_slot run_offline_test_step "$OFFLINE_LOG" || {
  cat "$OFFLINE_LOG"
  echo "[acceptance] FAIL: Offline/network-blackholed test run failed" >&2
  exit 1
}

echo "[acceptance] Step 4: Verifying legacy-binary-cache-audit.md deliverable"
AUDIT_DOC="$REPO_ROOT/docs/architecture/legacy-binary-cache-audit.md"
if [[ ! -s "$AUDIT_DOC" ]]; then
  echo "[acceptance] FAIL: Missing or empty $AUDIT_DOC" >&2
  exit 1
fi

python3 - "$AUDIT_DOC" <<'PY'
import sys

with open(sys.argv[1], "r", encoding="utf-8") as fh:
    content = fh.read()
lower = content.lower()

required_checks = [
    ("cache path pattern", ".git-semver" in content and "git-semver_" in content),
    ("TTL window", "86_400_000" in content or "86400000" in content or "24 h" in lower),
    ("resolveTtl regex", "resolvettl" in lower and ".*" in content),
    ("memoization", "memoize" in lower and "githubclient" in lower and "gitsemverinstallation" in lower),
    ("missing owner/repo identity gap", "owner/repo" in lower or "source identity" in lower),
    ("version pinning bypass gap", "toolversion" in lower or "pinned" in lower),
    ("checksum/integrity gap", "checksum" in lower or "sha-256" in lower or "sha256" in lower),
    ("prerelease regex gap", "prerelease" in lower or "-rc.1" in lower),
    ("archive/binary assumptions", ".tgz" in lower and ("rename" in lower or "archive" in lower)),
]

missing = [name for name, ok in required_checks if not ok]
if missing:
    print("Missing audit topics:", ", ".join(missing), file=sys.stderr)
    sys.exit(1)
PY

echo "[acceptance] wo001_verify_and_offline_suite passed"
