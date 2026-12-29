#!/usr/bin/env bash
# Shared concurrency primitives for isolated parallel acceptance tests.
# Provides:
#   - Global blocking FIFO worker slot pool (0% polling CPU, bounds concurrent Gradle JVMs container-wide)
#   - Per-slot isolated GRADLE_USER_HOME + GRADLE_RO_DEP_CACHE (eliminates cache lock contention)
#   - Per-script bounded parallel batch submission and fail summary reporting

if [[ -n "${_QA_PARALLEL_SH_LOADED:-}" ]]; then
  return 0
fi
_QA_PARALLEL_SH_LOADED=1

qa_default_max_jobs() {
  local cpus
  cpus="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
  local jobs=$(( cpus / 2 ))
  if (( jobs < 2 )); then
    jobs=2
  elif (( jobs > 6 )); then
    jobs=6
  fi
  printf '%s\n' "$jobs"
}

qa_init_slot_gradle_home() {
  local slot_dir="$1"
  local base_guh="$2"
  mkdir -p "$slot_dir/caches"
  if [[ -d "$base_guh/wrapper" && ! -e "$slot_dir/wrapper" ]]; then
    ln -s "$base_guh/wrapper" "$slot_dir/wrapper"
  fi
  if [[ -d "$base_guh/jdks" && ! -e "$slot_dir/jdks" ]]; then
    ln -s "$base_guh/jdks" "$slot_dir/jdks"
  fi
}

qa_pool_init() {
  local base_dir="$1"
  local requested_jobs="${2:-${QA_MAX_JOBS:-}}"

  export QA_BASE_GRADLE_USER_HOME="${QA_BASE_GRADLE_USER_HOME:-${GRADLE_USER_HOME:-$HOME/.gradle}}"

  # Reuse an already-initialized global pool exported by scripts/run-acceptance.sh.
  if [[ -n "${QA_POOL_DIR:-}" && -p "${QA_POOL_DIR}/slots.fifo" && -n "${QA_MAX_JOBS:-}" ]]; then
    return 0
  fi

  if [[ -z "$requested_jobs" ]]; then
    requested_jobs="$(qa_default_max_jobs)"
  fi
  if ! [[ "$requested_jobs" =~ ^[1-9][0-9]*$ ]]; then
    echo "[acceptance] ERROR: Invalid QA_MAX_JOBS='$requested_jobs'" >&2
    return 1
  fi

  export QA_MAX_JOBS="$requested_jobs"
  export QA_POOL_DIR="$base_dir/qa-pool"
  mkdir -p "$QA_POOL_DIR"
  : >"$QA_POOL_DIR/fifo-read.lock"
  : >"$QA_POOL_DIR/base-guh.lock"
  mkfifo "$QA_POOL_DIR/slots.fifo"

  # Keep FIFO open read-write for the lifetime of the pool owner so readers block cleanly
  # without EOF and writers never block when returning a slot token.
  exec {_QA_FIFO_KEEPER_FD}<>"$QA_POOL_DIR/slots.fifo"
  export QA_FIFO_KEEPER_FD="$_QA_FIFO_KEEPER_FD"

  local slot
  for ((slot = 1; slot <= QA_MAX_JOBS; slot++)); do
    qa_init_slot_gradle_home "$QA_POOL_DIR/gradle-home-slot-${slot}" "$QA_BASE_GRADLE_USER_HOME"
    printf '%s\n' "$slot" >&"$_QA_FIFO_KEEPER_FD"
  done
}

# Acquire a global worker slot via blocking kernel FIFO read (zero polling, zero forks while waiting),
# exporting QA_SLOT_ID and QA_SLOT_GRADLE_USER_HOME to the invoked command.
qa_with_slot() {
  local slot=""
  local lock_fd=""

  # Serialize 1-line FIFO reads so concurrent readers never split a token line.
  exec {lock_fd}>"$QA_POOL_DIR/fifo-read.lock"
  flock "$lock_fd"
  IFS= read -r slot <"$QA_POOL_DIR/slots.fifo"
  exec {lock_fd}>&-

  # Return the slot token in a single subshell-safe wrapper even on non-zero exit or signal.
  local rc=0
  (
    trap 'printf "%s\n" "'"$slot"'" >"'"$QA_POOL_DIR/slots.fifo"'"' EXIT
    if [[ -n "${QA_FIFO_KEEPER_FD:-}" ]]; then
      eval "exec ${QA_FIFO_KEEPER_FD}>&-" 2>/dev/null || true
    fi
    QA_SLOT_ID="$slot" \
    QA_SLOT_GRADLE_USER_HOME="$QA_POOL_DIR/gradle-home-slot-${slot}" \
      "$@"
  ) || rc=$?
  return "$rc"
}

# Acquire both a worker slot and exclusive access to the base GRADLE_USER_HOME
# (used only for full plugin/TestKit/includeBuild runs that require generated-gradle-jars).
qa_with_base_gradle_slot() {
  qa_with_slot _qa_run_with_base_lock "$@"
}

_qa_run_with_base_lock() {
  local base_lock="$QA_POOL_DIR/base-guh.lock"
  local fd=""
  local rc=0
  exec {fd}>"$base_lock"
  flock "$fd"
  "$@" || rc=$?
  exec {fd}>&-
  return "$rc"
}

# --- Per-script bounded parallel batch helpers ---

QA_BATCH_DIR=""
QA_BATCH_PIDS=()
QA_BATCH_NAMES=()
QA_BATCH_LOGS=()
QA_BATCH_STARTS=()

qa_batch_init() {
  QA_BATCH_DIR="$1"
  mkdir -p "$QA_BATCH_DIR"
  QA_BATCH_PIDS=()
  QA_BATCH_NAMES=()
  QA_BATCH_LOGS=()
  QA_BATCH_STARTS=()
}

# Submit a parallel job to the current batch using a single background subshell.
# Bounds live subshells per script so total bash processes stay minimal.
qa_batch_submit() {
  local name="$1"
  shift
  local safe_name
  safe_name="$(printf '%s' "$name" | tr -c 'A-Za-z0-9_.-' '_')"
  local log_file="$QA_BATCH_DIR/${safe_name}.log"
  local rc_file="${log_file}.rc"
  local end_file="${log_file}.end"
  rm -f "$rc_file" "$end_file"

  local max_inflight="$QA_MAX_JOBS"

  while (( $(jobs -pr | wc -l) >= max_inflight )); do
    wait -n 2>/dev/null || true
  done

  local start_ts
  start_ts="$(date +%s)"
  (
    set -euo pipefail
    trap 'rc=$?; printf "%s\n" "$rc" >"'"$rc_file"'"; date +%s >"'"$end_file"'"; exit "$rc"' EXIT
    "$@"
  ) >"$log_file" 2>&1 &
  local pid=$!

  QA_BATCH_PIDS+=("$pid")
  QA_BATCH_NAMES+=("$name")
  QA_BATCH_LOGS+=("$log_file")
  QA_BATCH_STARTS+=("$start_ts")
}

qa_batch_wait() {
  local failed=0
  local i pid name log_file rc_file end_file start_ts end_ts rc
  for ((i = 0; i < ${#QA_BATCH_PIDS[@]}; i++)); do
    pid="${QA_BATCH_PIDS[$i]}"
    name="${QA_BATCH_NAMES[$i]}"
    log_file="${QA_BATCH_LOGS[$i]}"
    rc_file="${log_file}.rc"
    end_file="${log_file}.end"
    start_ts="${QA_BATCH_STARTS[$i]}"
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
    local dur=$(( end_ts - start_ts ))
    if (( rc == 0 )); then
      echo "[acceptance]   PASS ${name} (${dur}s)"
    else
      echo "[acceptance]   FAIL ${name} (exit=${rc}, ${dur}s)" >&2
      echo "----- begin log: ${name} -----" >&2
      cat "$log_file" >&2 || true
      echo "----- end log: ${name} -----" >&2
      failed=1
    fi
  done

  QA_BATCH_PIDS=()
  QA_BATCH_NAMES=()
  QA_BATCH_LOGS=()
  QA_BATCH_STARTS=()
  return "$failed"
}
