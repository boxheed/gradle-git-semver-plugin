#!/usr/bin/env bash
# Common setup, isolation, and Gradle invocation helpers for acceptance tests.
# Preserves --no-daemon and per-case /tmp folder isolation across parallel workers.

if [[ -n "${_QA_COMMON_SH_LOADED:-}" ]]; then
  return 0
fi
_QA_COMMON_SH_LOADED=1

QA_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=parallel.sh
source "$QA_LIB_DIR/parallel.sh"

qa_unset_git_env() {
  unset GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
}

qa_detect_platform() {
  case "$(uname -s)" in
    Linux*) OS_ID="linux" ;;
    Darwin*) OS_ID="darwin" ;;
    *) echo "[acceptance] Unsupported OS: $(uname -s)" >&2; return 1 ;;
  esac

  case "$(uname -m)" in
    x86_64|amd64) ARCH_ID="amd64" ;;
    aarch64|arm64) ARCH_ID="arm64" ;;
    *) echo "[acceptance] Unsupported arch: $(uname -m)" >&2; return 1 ;;
  esac
  export OS_ID ARCH_ID
}

qa_cleanup_dir() {
  local dir="$1"
  if [[ -n "$dir" && -d "$dir" ]]; then
    chmod -R u+w "$dir" >/dev/null 2>&1 || true
    rm -rf "$dir"
  fi
}

qa_copy_repo() {
  local repo_root="$1"
  local dest_dir="$2"
  mkdir -p "$dest_dir"
  tar -C "$repo_root" \
    --exclude='.gradle' \
    --exclude='build' \
    --exclude='buildSrc/.gradle' \
    --exclude='buildSrc/build' \
    --exclude='.git-semver' \
    -cf - . | tar -C "$dest_dir" -xf -
  chmod -R u+rwX "$dest_dir"
}

qa_init_git_repo() {
  local dir="$1"
  git -C "$dir" init -q
  git -C "$dir" config user.email "qa@example.com"
  git -C "$dir" config user.name "QA Tester"
  git -C "$dir" config core.hooksPath /dev/null
  git -C "$dir" config commit.gpgsign false
  git -C "$dir" config tag.gpgSign false
}

qa_clone_dir() {
  local src_dir="$1"
  local dst_dir="$2"
  mkdir -p "$(dirname "$dst_dir")"
  rm -rf "$dst_dir"
  cp -a "$src_dir" "$dst_dir"
}

qa_wait_for_port_file() {
  local port_file="$1"
  local i
  for i in $(seq 1 100); do
    if [[ -s "$port_file" ]]; then
      cat "$port_file"
      return 0
    fi
    sleep 0.05
  done
  echo "[acceptance] ERROR: Timed out waiting for mock server port file $port_file" >&2
  return 1
}

qa_publish_plugin_to_m2() {
  local plugin_repo="$1"
  local m2_repo="$2"
  local stub_path="$3"
  mkdir -p "$m2_repo"
  cat >"$stub_path" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "current" ]]; then
  printf '{"version":"9.9.8-qa"}\n'
elif [[ "${1:-}" == "next" ]]; then
  printf '{"current":"9.9.8-qa","next":"9.9.9-qa","bump":"patch"}\n'
elif [[ "${1:-}" == "tag" ]]; then
  printf '{"tag":"v9.9.9-qa","version":"9.9.9-qa","dry_run":false,"kind":"annotated"}\n'
else
  printf '9.9.9-qa'
fi
EOF
  chmod +x "$stub_path"
  (
    cd "$plugin_repo"
    GRADLE_USER_HOME="$QA_BASE_GRADLE_USER_HOME" \
    GRADLE_OPTS="${QA_BUILD_GRADLE_OPTS:--Dorg.gradle.daemon=false -Dorg.gradle.workers.max=1}" \
    JAVA_TOOL_OPTIONS="${JAVA_TOOL_OPTIONS:-} -XX:ActiveProcessorCount=2 -Duser.home=$HOME" \
      ./gradlew publishToMavenLocal \
        -Dmaven.repo.local="$m2_repo" \
        -PgitSemver.binary="$stub_path" \
        --offline --no-daemon --max-workers=1 >/dev/null
  )
  chmod -R a-w "$m2_repo"
}

# Ensures M2_REPO and QA_GRADLEW are ready.
# Reuses read-only artifacts pre-published by scripts/run-acceptance.sh when available;
# otherwise publishes into $tmp_dir/m2 for standalone script execution.
qa_ensure_published_plugin() {
  local repo_root="$1"
  local tmp_dir="$2"

  if [[ -n "${QA_SHARED_M2_REPO:-}" && -d "${QA_SHARED_M2_REPO}" && -x "${QA_SHARED_GRADLEW:-}" ]]; then
    M2_REPO="$QA_SHARED_M2_REPO"
    QA_GRADLEW="$QA_SHARED_GRADLEW"
    PLUGIN_REPO="${QA_SHARED_PLUGIN_REPO:-$repo_root}"
    return 0
  fi

  PLUGIN_REPO="$tmp_dir/repo"
  M2_REPO="$tmp_dir/m2"
  qa_copy_repo "$repo_root" "$PLUGIN_REPO"
  echo "[acceptance] Publishing plugin under test to temporary Maven repo $M2_REPO"
  qa_with_base_gradle_slot qa_publish_plugin_to_m2 "$PLUGIN_REPO" "$M2_REPO" "$tmp_dir/publish-stub.sh"
  QA_GRADLEW="$PLUGIN_REPO/gradlew"
}

# Run a consumer Gradle invocation in an isolated slot GRADLE_USER_HOME with --no-daemon.
qa_run_gradle() {
  local dir="$1"
  shift
  qa_with_slot _qa_exec_consumer_gradle "$dir" "$@"
}

_qa_exec_consumer_gradle() {
  local dir="$1"
  shift
  cd "$dir"
  GRADLE_USER_HOME="${QA_PINNED_GRADLE_USER_HOME:-$QA_SLOT_GRADLE_USER_HOME}" \
  GRADLE_RO_DEP_CACHE="$QA_BASE_GRADLE_USER_HOME/caches" \
  GRADLE_OPTS="${QA_CONSUMER_GRADLE_OPTS:--Dorg.gradle.daemon=false -Dorg.gradle.workers.max=1 -Xms128m -Xmx512m}" \
    "$QA_GRADLEW" --offline --no-daemon --max-workers=1 "$@"
}

# Run a Gradle invocation that requires the full base GRADLE_USER_HOME (e.g. includeBuild / verify.sh).
qa_run_gradle_base() {
  local dir="$1"
  shift
  qa_with_base_gradle_slot _qa_exec_base_gradle "$dir" "$@"
}

_qa_exec_base_gradle() {
  local dir="$1"
  shift
  cd "$dir"
  GRADLE_USER_HOME="$QA_BASE_GRADLE_USER_HOME" \
  GRADLE_OPTS="${QA_BUILD_GRADLE_OPTS:--Dorg.gradle.daemon=false -Dorg.gradle.workers.max=1}" \
    "$QA_GRADLEW" --offline --no-daemon --max-workers=1 "$@"
}
