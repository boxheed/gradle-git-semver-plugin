#!/usr/bin/env bash
# Parallel black-box acceptance test suite runner.
# Preserves --no-daemon and per-case /tmp folder isolation while running scripts
# and independent test cases concurrently through a bounded global slot pool.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../tests/acceptance/lib/common.sh
source "$ROOT_DIR/tests/acceptance/lib/common.sh"

qa_unset_git_env

RUN_START="$(date +%s)"
RUN_TMP="$(mktemp -d /tmp/qa-acceptance-suite-XXXXXX)"
SCRIPT_PIDS=()

cleanup() {
  local pid
  for pid in "${SCRIPT_PIDS[@]:-}"; do
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" >/dev/null 2>&1 || true
    fi
  done
  wait >/dev/null 2>&1 || true
  qa_cleanup_dir "$RUN_TMP"
}
trap cleanup EXIT INT TERM

qa_pool_init "$RUN_TMP" "${QA_MAX_JOBS:-}"
echo "[acceptance] Initialized global pool: QA_MAX_JOBS=${QA_MAX_JOBS} (slot-isolated GRADLE_USER_HOME + --no-daemon)"

# Collect target scripts (CLI args or all tests/acceptance/*.sh)
SCRIPTS=()
if (( $# > 0 )); then
  SCRIPTS=("$@")
else
  shopt -s nullglob
  SCRIPTS=("$ROOT_DIR"/tests/acceptance/*.sh)
  shopt -u nullglob
fi

if (( ${#SCRIPTS[@]} == 0 )); then
  echo "[acceptance] ERROR: No acceptance scripts found" >&2
  exit 1
fi

# Publish plugin once to a read-only temp Maven repo shared across consumer scripts.
SHARED_PLUGIN_REPO="$RUN_TMP/plugin-repo"
SHARED_M2_REPO="$RUN_TMP/m2"
PUB_START="$(date +%s)"
echo "[acceptance] Copying repository and publishing plugin once to read-only $SHARED_M2_REPO"
qa_copy_repo "$ROOT_DIR" "$SHARED_PLUGIN_REPO"
qa_publish_plugin_to_m2 "$SHARED_PLUGIN_REPO" "$SHARED_M2_REPO" "$RUN_TMP/publish-stub.sh"
PUB_END="$(date +%s)"
echo "[acceptance] Published plugin in $(( PUB_END - PUB_START ))s"

export QA_SHARED_M2_REPO="$SHARED_M2_REPO"
export QA_SHARED_PLUGIN_REPO="$SHARED_PLUGIN_REPO"
export QA_SHARED_GRADLEW="$SHARED_PLUGIN_REPO/gradlew"
export QA_SUITE_MODE=1

LOGS_DIR="$RUN_TMP/script-logs"
mkdir -p "$LOGS_DIR"

SCRIPT_NAMES=()
SCRIPT_LOGS=()
SCRIPT_STARTS=()

echo "[acceptance] Launching ${#SCRIPTS[@]} acceptance scripts in parallel..."
for script in "${SCRIPTS[@]}"; do
  name="$(basename "$script")"
  log_file="$LOGS_DIR/${name}.log"
  rc_file="${log_file}.rc"
  end_file="${log_file}.end"
  start_ts="$(date +%s)"
  (
    rc=0
    bash "$script" || rc=$?
    printf '%s\n' "$rc" >"$rc_file"
    date +%s >"$end_file"
    exit "$rc"
  ) >"$log_file" 2>&1 &
  SCRIPT_PIDS+=("$!")
  SCRIPT_NAMES+=("$name")
  SCRIPT_LOGS+=("$log_file")
  SCRIPT_STARTS+=("$start_ts")
done

failed=0
for ((i = 0; i < ${#SCRIPT_PIDS[@]}; i++)); do
  pid="${SCRIPT_PIDS[$i]}"
  name="${SCRIPT_NAMES[$i]}"
  log_file="${SCRIPT_LOGS[$i]}"
  rc_file="${log_file}.rc"
  end_file="${log_file}.end"
  start_ts="${SCRIPT_STARTS[$i]}"
  rc=0
  wait "$pid" 2>/dev/null || rc=$?
  if [[ -f "$rc_file" ]]; then
    rc="$(cat "$rc_file")"
  fi
  if [[ -f "$end_file" ]]; then
    end_ts="$(cat "$end_file")"
  else
    end_ts="$(date +%s)"
  fi
  dur=$(( end_ts - start_ts ))
  if (( rc == 0 )); then
    echo "[acceptance] PASS ${name} (${dur}s)"
  else
    echo "[acceptance] FAIL ${name} (exit=${rc}, ${dur}s)" >&2
    echo "================ FAIL LOG: ${name} ================" >&2
    cat "$log_file" >&2 || true
    echo "================ END LOG: ${name} =================" >&2
    failed=1
  fi
done

RUN_END="$(date +%s)"
TOTAL_DUR=$(( RUN_END - RUN_START ))
if (( failed == 0 )); then
  echo "[acceptance] All ${#SCRIPTS[@]} acceptance scripts passed in ${TOTAL_DUR}s"
else
  echo "[acceptance] Acceptance suite FAILED in ${TOTAL_DUR}s" >&2
  exit 1
fi
