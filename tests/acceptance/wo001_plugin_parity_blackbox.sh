#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/tests/acceptance/lib/common.sh"

qa_unset_git_env
qa_detect_platform

TMP_DIR="$(mktemp -d /tmp/wo001-blackbox-XXXXXX)"
cleanup() {
  qa_cleanup_dir "$TMP_DIR"
}
trap cleanup EXIT

qa_pool_init "$TMP_DIR"
qa_ensure_published_plugin "$REPO_ROOT" "$TMP_DIR"

export JAVA_TOOL_OPTIONS="${JAVA_TOOL_OPTIONS:-} -XX:ActiveProcessorCount=2 -Duser.home=$HOME -Dhttp.proxyHost=127.0.0.1 -Dhttp.proxyPort=1 -Dhttps.proxyHost=127.0.0.1 -Dhttps.proxyPort=1"

write_consumer_build_gradle() {
  local dir="$1"
  local plugin_decl="$2"
  cat >"$dir/build.gradle" <<EOF
plugins {
    ${plugin_decl}
}

gitSemver {
    if (providers.gradleProperty('qaRepo').present) {
        repository = providers.gradleProperty('qaRepo').get()
    }
    if (providers.gradleProperty('qaVersion').present) {
        version = providers.gradleProperty('qaVersion').get()
    }
    if (providers.gradleProperty('qaPrefix').present) {
        prefix = providers.gradleProperty('qaPrefix').get()
    }
    if (providers.gradleProperty('qaSnapshotSuffix').present) {
        snapshotSuffix = providers.gradleProperty('qaSnapshotSuffix').get()
    }
    if (providers.gradleProperty('qaDefaultVersion').present) {
        defaultVersion = providers.gradleProperty('qaDefaultVersion').get()
    }
    if (providers.gradleProperty('qaStable').present) {
        stable = providers.gradleProperty('qaStable').get().toBoolean()
    }
}

version = gitSemver.computedVersion.get()

tasks.register('printDefaults') {
    doLast {
        println "DEFAULTS|repo=\${gitSemver.repository.get()}|ver=\${gitSemver.version.get()}|loc=\${gitSemver.location.get()}|ttl=\${gitSemver.ttl.get()}|prefix=\${gitSemver.prefix.get()}|suffix=\${gitSemver.snapshotSuffix.get()}|default=\${gitSemver.defaultVersion.get()}|stable=\${gitSemver.stable.get()}"
    }
}

tasks.register('printVersion') {
    doLast {
        println "PROJECT_VERSION=\${project.version}"
        println "COMPUTED_VERSION=\${gitSemver.computedVersion.get()}"
    }
}
EOF
}

write_m2_consumer_files() {
  local dir="$1"
  cat >"$dir/settings.gradle" <<EOF
pluginManagement {
    repositories {
        maven {
            url = uri('$M2_REPO')
        }
        gradlePluginPortal()
        mavenCentral()
    }
}
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.PREFER_SETTINGS)
    repositories {
        mavenCentral()
    }
}
rootProject.name = 'qa-consumer'
EOF
  write_consumer_build_gradle "$dir" "id 'com.fizzpod.git-semver' version '9.9.9-qa-SNAPSHOT'"
}

write_includebuild_consumer_files() {
  local dir="$1"
  local include_repo="$2"
  cat >"$dir/settings.gradle" <<EOF
pluginManagement {
    includeBuild('$include_repo')
    repositories {
        gradlePluginPortal()
        mavenCentral()
    }
}
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.PREFER_SETTINGS)
    repositories {
        mavenCentral()
    }
}
rootProject.name = 'qa-consumer'
EOF
  write_consumer_build_gradle "$dir" "id 'com.fizzpod.git-semver'"
}

write_stub_binary() {
  local path="$1"
  local current_out="$2"
  local next_stable_out="$3"
  local next_unstable_out="$4"
  local current_rc="${5:-0}"
  local next_rc="${6:-0}"
  local log_file="$7"
  local repo="${8:-boxheed/git-semver}"
  local source_key="${9:-boxheed__git-semver}"
  local ver="${10:-v0.2.0}"
  local cli_mode="${11:-rust}"
  local cur_trimmed next_trimmed
  cur_trimmed="$(printf '%s' "$current_out" | tr -d '[:space:]')"
  next_trimmed="$(printf '%s' "$next_stable_out" | tr -d '[:space:]')"
  mkdir -p "$(dirname "$path")"
  cat >"$path" <<EOF
#!/usr/bin/env bash
echo "\$0 \$*" >> "$log_file"
cmd="\${1:-}"
shift || true
if [[ "$cli_mode" == "rust" ]]; then
  has_json=0
  repo_dir=""
  prefix=""
  while [[ \$# -gt 0 ]]; do
    case "\$1" in
      -w|--stable=*)
        echo "unexpected legacy flag in rust mode: \$1" >&2
        exit 8
        ;;
      --json)
        has_json=1
        shift
        ;;
      --repo)
        repo_dir="\${2:-}"
        shift 2
        ;;
      --prefix)
        prefix="\${2:-}"
        shift 2
        ;;
      *)
        shift
        ;;
    esac
  done
  if [[ "\$has_json" -ne 1 ]]; then
    echo "missing --json flag in rust mode" >&2
    exit 8
  fi
  if [[ "\$cmd" == "current" ]]; then
    if [[ "$current_rc" -ne 0 ]]; then
      echo "stub current failed" >&2
      exit "$current_rc"
    fi
    if [[ "$current_out" != "$cur_trimmed" ]]; then
      printf '  {"version":"%s"} \n' "$cur_trimmed"
    else
      printf '{"version":"%s"}\n' "$cur_trimmed"
    fi
    exit 0
  elif [[ "\$cmd" == "next" ]]; then
    if [[ "$next_rc" -ne 0 ]]; then
      echo "stub next failed" >&2
      exit "$next_rc"
    fi
    if [[ "$cur_trimmed" == "$next_trimmed" ]]; then
      printf '{"current":"%s","next":"%s","bump":null}\n' "$cur_trimmed" "$next_trimmed"
    else
      printf '{"current":"%s","next":"%s","bump":"patch"}\n' "$cur_trimmed" "$next_trimmed"
    fi
    exit 0
  elif [[ "\$cmd" == "tag" ]]; then
    if [[ "$next_rc" -ne 0 ]]; then
      echo "stub tag failed" >&2
      exit "$next_rc"
    fi
    if [[ -n "\$(git -C "\$repo_dir" status --porcelain)" ]]; then
      echo "error: working tree has uncommitted changes" >&2
      exit 4
    fi
    if [[ "$cur_trimmed" == "$next_trimmed" ]]; then
      echo "error: no releasable bump found" >&2
      exit 5
    fi
    full_tag="\${prefix}${next_trimmed}"
    if git -C "\$repo_dir" rev-parse -q --verify "refs/tags/\${full_tag}" >/dev/null 2>&1; then
      echo "error: tag \${full_tag} already exists" >&2
      exit 6
    fi
    git -C "\$repo_dir" tag -a "\${full_tag}" -m "Release \${full_tag}"
    printf '{"tag":"%s","version":"%s","dry_run":false,"kind":"annotated"}\n' "\${full_tag}" "$next_trimmed"
    exit 0
  fi
  echo "unexpected rust command: \$cmd" >&2
  exit 9
else
  if [[ "\$cmd" == "latest" ]]; then
    if [[ "$current_rc" -ne 0 ]]; then
      echo "stub latest failed" >&2
      exit "$current_rc"
    fi
    printf '%s' "$current_out"
    exit 0
  elif [[ "\$cmd" == "next" ]]; then
    if [[ "$next_rc" -ne 0 ]]; then
      echo "stub next failed" >&2
      exit "$next_rc"
    fi
    if [[ "\$*" == *"--stable=false"* ]]; then
      printf '%s' "$next_unstable_out"
    else
      printf '%s' "$next_stable_out"
    fi
    exit 0
  fi
  echo "unexpected legacy command: \$cmd" >&2
  exit 9
fi
EOF
  chmod +x "$path"
  python3 - "$path" "$repo" "$source_key" "$ver" "$OS_ID" "$ARCH_ID" <<'PY'
import hashlib, json, os, sys, time
path, repo, source_key, ver, os_id, arch_id = sys.argv[1:]
with open(path, "rb") as fh:
    sha = hashlib.sha256(fh.read()).hexdigest()
meta = {
    "schemaVersion": 1,
    "repository": repo,
    "sourceKey": source_key,
    "version": ver,
    "os": os_id,
    "arch": arch_id,
    "binaryName": os.path.basename(path),
    "binarySha256": sha,
    "assetDigest": None,
    "assetName": f"{os.path.basename(path)}.tar.gz",
    "downloadUrl": f"https://example.invalid/{source_key}/{ver}.tar.gz",
    "installedAt": int(time.time() * 1000),
}
with open(path + ".meta.json", "w", encoding="utf-8") as fh:
    json.dump(meta, fh, indent=2)
PY
}

# Build clean consumer git repo template once
BASE_CONSUMER="$TMP_DIR/base-consumer"
mkdir -p "$BASE_CONSUMER"
qa_init_git_repo "$BASE_CONSUMER"
write_m2_consumer_files "$BASE_CONSUMER"
printf '.gradle/\n.git-semver/\nbuild/\n' >"$BASE_CONSUMER/.gitignore"
echo "hello" >"$BASE_CONSUMER/README.md"
git -C "$BASE_CONSUMER" add .gitignore settings.gradle build.gradle README.md
git -C "$BASE_CONSUMER" commit -q -m "chore: initial commit"
git -C "$BASE_CONSUMER" tag v1.2.3

stub_path_for() {
  local dir="$1"
  printf '%s/.git-semver/boxheed__git-semver/%s_%s/git-semver_v0.2.0_%s_%s\n' "$dir" "$OS_ID" "$ARCH_ID" "$OS_ID" "$ARCH_ID"
}

case1_defaults_includebuild() {
  local work="$TMP_DIR/cases/case1"
  local include_repo="$work/include-repo"
  local dir="$work/consumer"
  local log_file="$work/stub.log"
  qa_copy_repo "$REPO_ROOT" "$include_repo"
  mkdir -p "$dir"
  qa_init_git_repo "$dir"
  write_includebuild_consumer_files "$dir" "$include_repo"
  printf '.gradle/\n.git-semver/\nbuild/\n' >"$dir/.gitignore"
  echo "hello" >"$dir/README.md"
  git -C "$dir" add .gitignore settings.gradle build.gradle README.md
  git -C "$dir" commit -q -m "chore: initial commit"
  git -C "$dir" tag v1.2.3

  local stub_bin
  stub_bin="$(stub_path_for "$dir")"
  write_stub_binary "$stub_bin" "1.2.3" "1.2.3" "1.2.4-rc.1" 0 0 "$log_file"
  local out
  out="$(qa_run_gradle_base "$dir" printDefaults)"
  echo "$out" | grep -q 'DEFAULTS|repo=boxheed/git-semver|ver=latest|loc=.git-semver|ttl=86400000|prefix=v|suffix=-SNAPSHOT|default=0.0.0|stable=true' || {
    echo "$out"
    echo "[acceptance] FAIL: Unexpected plugin extension defaults" >&2
    exit 1
  }
}

case2_clean_tagged() {
  local work="$TMP_DIR/cases/case2"
  local dir="$work/consumer"
  local log_file="$work/stub.log"
  qa_clone_dir "$BASE_CONSUMER" "$dir"
  local stub_bin
  stub_bin="$(stub_path_for "$dir")"
  write_stub_binary "$stub_bin" "1.2.3" "1.2.3" "1.2.4-rc.1" 0 0 "$log_file"
  local out
  out="$(qa_run_gradle "$dir" printVersion gitStatus)"
  echo "$out" | grep -q '^PROJECT_VERSION=1\.2\.3$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.3$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q 'No Changes' || { echo "$out"; exit 1; }
}

case3_ahead_rust_and_legacy() {
  local work="$TMP_DIR/cases/case3"
  local dir="$work/consumer"
  local log_file="$work/stub.log"
  qa_clone_dir "$BASE_CONSUMER" "$dir"
  local stub_bin
  stub_bin="$(stub_path_for "$dir")"

  : >"$log_file"
  write_stub_binary "$stub_bin" $'  1.2.3 \n' "1.2.4" "1.2.4-rc.1" 0 0 "$log_file"
  local out
  out="$(qa_run_gradle "$dir" printVersion semver nextSemver)"
  echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^PROJECT_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out"; exit 1; }
  grep -q "current --repo $dir --json" "$log_file" || { cat "$log_file"; exit 1; }
  grep -q "next --repo $dir --json" "$log_file" || { cat "$log_file"; exit 1; }

  : >"$log_file"
  out="$(qa_run_gradle "$dir" nextSemver -PqaStable=false)"
  echo "$out" | grep -q '1\.2\.4' || { echo "$out"; exit 1; }
  grep -q "next --repo $dir --json" "$log_file" || { cat "$log_file"; exit 1; }

  local legacy_stub="$dir/.git-semver/psanetra__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v6.10.0_${OS_ID}_${ARCH_ID}"
  write_stub_binary "$legacy_stub" "1.2.3" "1.2.4" "1.2.4-rc.1" 0 0 "$log_file" "PSanetra/git-semver" "psanetra__git-semver" "v6.10.0" "legacy"
  : >"$log_file"
  if out="$(qa_run_gradle "$dir" nextSemver -PqaRepo=PSanetra/git-semver -PqaStable=false 2>&1)"; then
    echo "$out"
    echo "[acceptance] FAIL: PSanetra/git-semver should fail fast even when psanetra__git-semver cache exists" >&2
    exit 1
  fi
  echo "$out" | grep -q 'PSanetra/git-semver' || { echo "$out"; exit 1; }
  echo "$out" | grep -q 'boxheed/git-semver' || { echo "$out"; exit 1; }
  if [[ -s "$log_file" ]]; then
    echo "[acceptance] FAIL: Legacy cached binary must not be executed for PSanetra/git-semver" >&2
    cat "$log_file" >&2
    exit 1
  fi
}

case4_dirty_tree() {
  local work="$TMP_DIR/cases/case4"
  local dir="$work/consumer"
  local log_file="$work/stub.log"
  qa_clone_dir "$BASE_CONSUMER" "$dir"
  local stub_bin
  stub_bin="$(stub_path_for "$dir")"

  write_stub_binary "$stub_bin" "1.2.3" "1.2.3" "1.2.4-rc.1" 0 0 "$log_file"
  echo "dirty" >"$dir/dirty.txt"
  local out
  out="$(qa_run_gradle "$dir" printVersion gitStatus -PqaSnapshotSuffix=-DEV)"
  echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.3-DEV$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q 'dirty.txt' || { echo "$out"; exit 1; }

  if qa_run_gradle "$dir" tagSemver >/dev/null 2>&1; then
    echo "[acceptance] FAIL: tagSemver succeeded on dirty working tree" >&2
    exit 1
  fi
  if git -C "$dir" rev-parse -q --verify refs/tags/v1.2.4 >/dev/null 2>&1; then
    echo "[acceptance] FAIL: tagSemver created tag despite dirty working tree" >&2
    exit 1
  fi
}

case5_tag_and_duplicate() {
  local work="$TMP_DIR/cases/case5"
  local dir="$work/consumer"
  local log_file="$work/stub.log"
  qa_clone_dir "$BASE_CONSUMER" "$dir"
  local stub_bin
  stub_bin="$(stub_path_for "$dir")"

  write_stub_binary "$stub_bin" "1.2.3" "1.2.4" "1.2.4-rc.1" 0 0 "$log_file"
  qa_run_gradle "$dir" tagSemver -PqaPrefix=rel- >/dev/null
  git -C "$dir" rev-parse -q --verify refs/tags/rel-1.2.4 >/dev/null || {
    echo "[acceptance] FAIL: Expected tag rel-1.2.4 to be created" >&2
    exit 1
  }
  if qa_run_gradle "$dir" tagSemver -PqaPrefix=rel- >/dev/null 2>&1; then
    echo "[acceptance] FAIL: Duplicate tagSemver should fail when tag already exists" >&2
    exit 1
  fi
}

case6_ttl_mtime_and_isolation() {
  local work="$TMP_DIR/cases/case6"
  local dir="$work/consumer"
  local log_file="$work/stub.log"
  qa_clone_dir "$BASE_CONSUMER" "$dir"
  local stub_bin older_bin out
  stub_bin="$(stub_path_for "$dir")"
  older_bin="$dir/.git-semver/boxheed__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v0.1.0_${OS_ID}_${ARCH_ID}"

  write_stub_binary "$older_bin" "0.1.0" "0.1.0" "0.1.1-rc.1" 0 0 "$log_file" "boxheed/git-semver" "boxheed__git-semver" "v0.1.0"
  write_stub_binary "$stub_bin" "0.2.0" "0.2.0" "0.2.1-rc.1" 0 0 "$log_file" "boxheed/git-semver" "boxheed__git-semver" "v0.2.0"
  touch -d '2 hours ago' "$older_bin"
  touch -d '10 minutes ago' "$stub_bin"

  out="$(qa_run_gradle "$dir" printVersion -PqaVersion=v0.1.0)"
  echo "$out" | grep -q '^COMPUTED_VERSION=0\.1\.0$' || { echo "$out"; exit 1; }
  out="$(qa_run_gradle "$dir" printVersion)"
  echo "$out" | grep -q '^COMPUTED_VERSION=0\.2\.0$' || { echo "$out"; exit 1; }
  out="$(qa_run_gradle "$dir" printVersion -PqaRepo=custom/other-repo -PqaVersion=v0.1.0)"
  echo "$out" | grep -q '^COMPUTED_VERSION=0\.0\.0-INSTALL-FAILED$' || { echo "$out"; exit 1; }
}

case7a_rust_nonzero_exit() {
  local work="$TMP_DIR/cases/case7a"
  local dir="$work/consumer"
  local log_file="$work/stub.log"
  qa_clone_dir "$BASE_CONSUMER" "$dir"
  local stub_bin out
  stub_bin="$(stub_path_for "$dir")"

  write_stub_binary "$stub_bin" "1.2.3" "1.2.4" "1.2.4-rc.1" 2 0 "$log_file"
  if qa_run_gradle "$dir" semver >/dev/null 2>&1; then
    echo "[acceptance] FAIL: semver should fail when binary exits non-zero" >&2
    exit 1
  fi
  out="$(qa_run_gradle "$dir" printVersion)"
  echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out"; exit 1; }

  write_stub_binary "$stub_bin" "1.2.3" "1.2.4" "1.2.4-rc.1" 0 3 "$log_file"
  if qa_run_gradle "$dir" nextSemver >/dev/null 2>&1; then
    echo "[acceptance] FAIL: nextSemver should fail when binary exits non-zero" >&2
    exit 1
  fi
  out="$(qa_run_gradle "$dir" printVersion)"
  echo "$out" | grep -q '^COMPUTED_VERSION=0\.0\.0-LATEST-FAILED$' || { echo "$out"; exit 1; }
}

case7b_psanetra_fail_fast() {
  local work="$TMP_DIR/cases/case7b"
  local dir="$work/consumer"
  local log_file="$work/stub.log"
  qa_clone_dir "$BASE_CONSUMER" "$dir"
  local legacy_stub="$dir/.git-semver/psanetra__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v6.10.0_${OS_ID}_${ARCH_ID}"
  local out

  write_stub_binary "$legacy_stub" "1.2.3" "1.2.4" "1.2.4-rc.1" 2 0 "$log_file" "PSanetra/git-semver" "psanetra__git-semver" "v6.10.0" "legacy"
  : >"$log_file"
  if out="$(qa_run_gradle "$dir" printVersion -PqaRepo=PSanetra/git-semver 2>&1)"; then
    echo "$out"
    echo "[acceptance] FAIL: PSanetra/git-semver should fail fast in computedVersion" >&2
    exit 1
  fi
  echo "$out" | grep -q 'PSanetra/git-semver' || { echo "$out"; exit 1; }
  echo "$out" | grep -q 'boxheed/git-semver' || { echo "$out"; exit 1; }
  if [[ -s "$log_file" ]]; then
    echo "[acceptance] FAIL: Legacy cached binary must not be executed" >&2
    cat "$log_file" >&2
    exit 1
  fi
}

case8_expired_ttl() {
  local work="$TMP_DIR/cases/case8"
  local dir="$work/consumer"
  local log_file="$work/stub.log"
  qa_clone_dir "$BASE_CONSUMER" "$dir"
  local stub_bin out
  stub_bin="$(stub_path_for "$dir")"

  write_stub_binary "$stub_bin" "1.2.3" "1.2.3" "1.2.4-rc.1" 0 0 "$log_file"
  touch -d '48 hours ago' "$stub_bin"
  if qa_run_gradle "$dir" installSemver >/dev/null 2>&1; then
    echo "[acceptance] FAIL: installSemver should fail offline when cached binary TTL is expired" >&2
    exit 1
  fi
  out="$(qa_run_gradle "$dir" printVersion)"
  echo "$out" | grep -q '^COMPUTED_VERSION=0\.0\.0-INSTALL-FAILED$' || { echo "$out"; exit 1; }
}

case9_non_git_and_empty_git() {
  local work="$TMP_DIR/cases/case9"
  local non_git="$work/non-git"
  local empty_git="$work/empty-git"
  mkdir -p "$non_git" "$empty_git"
  local out

  write_m2_consumer_files "$non_git"
  out="$(qa_run_gradle "$non_git" printVersion -PqaDefaultVersion=9.9.9)"
  echo "$out" | grep -q '^COMPUTED_VERSION=9\.9\.9$' || { echo "$out"; exit 1; }

  qa_init_git_repo "$empty_git"
  write_m2_consumer_files "$empty_git"
  out="$(qa_run_gradle "$empty_git" printVersion -PqaDefaultVersion=8.8.8)"
  echo "$out" | grep -q '^COMPUTED_VERSION=8\.8\.8$' || { echo "$out"; exit 1; }
}

echo "[acceptance] Running wo001_plugin_parity_blackbox cases in parallel..."
qa_batch_init "$TMP_DIR/batch-logs"
qa_batch_submit "case1-defaults-includebuild" case1_defaults_includebuild
qa_batch_submit "case2-clean-tagged"          case2_clean_tagged
qa_batch_submit "case3-ahead-rust-legacy"     case3_ahead_rust_and_legacy
qa_batch_submit "case4-dirty-tree"            case4_dirty_tree
qa_batch_submit "case5-tag-and-duplicate"     case5_tag_and_duplicate
qa_batch_submit "case6-ttl-mtime-isolation"   case6_ttl_mtime_and_isolation
qa_batch_submit "case7a-rust-nonzero-exit"    case7a_rust_nonzero_exit
qa_batch_submit "case7b-psanetra-fail-fast"   case7b_psanetra_fail_fast
qa_batch_submit "case8-expired-ttl"           case8_expired_ttl
qa_batch_submit "case9-non-git-empty-git"     case9_non_git_and_empty_git
qa_batch_wait

echo "[acceptance] wo001_plugin_parity_blackbox passed"
