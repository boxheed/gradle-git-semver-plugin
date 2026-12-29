#!/usr/bin/env bash
set -euo pipefail

unset GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP_DIR="$(mktemp -d /tmp/wo001-blackbox-XXXXXX)"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

export GRADLE_USER_HOME="${GRADLE_USER_HOME:-$HOME/.gradle}"
export GRADLE_OPTS="${GRADLE_OPTS:--Dorg.gradle.daemon=false -Dorg.gradle.workers.max=1}"
export JAVA_TOOL_OPTIONS="${JAVA_TOOL_OPTIONS:-} -XX:ActiveProcessorCount=2 -Duser.home=$HOME -Dhttp.proxyHost=127.0.0.1 -Dhttp.proxyPort=1 -Dhttps.proxyHost=127.0.0.1 -Dhttps.proxyPort=1"

case "$(uname -s)" in
  Linux*) OS_ID="linux" ;;
  Darwin*) OS_ID="darwin" ;;
  *) echo "[acceptance] Unsupported OS: $(uname -s)" >&2; exit 1 ;;
esac

case "$(uname -m)" in
  x86_64|amd64) ARCH_ID="amd64" ;;
  aarch64|arm64) ARCH_ID="arm64" ;;
  *) echo "[acceptance] Unsupported arch: $(uname -m)" >&2; exit 1 ;;
esac

PLUGIN_REPO="$TMP_DIR/repo"
CONSUMER_DIR="$TMP_DIR/consumer"
NON_GIT_DIR="$TMP_DIR/non-git"
EMPTY_GIT_DIR="$TMP_DIR/empty-git"
mkdir -p "$PLUGIN_REPO" "$CONSUMER_DIR" "$NON_GIT_DIR" "$EMPTY_GIT_DIR"

tar -C "$REPO_ROOT" \
  --exclude='.gradle' \
  --exclude='build' \
  --exclude='buildSrc/.gradle' \
  --exclude='buildSrc/build' \
  --exclude='.git-semver' \
  -cf - . | tar -C "$PLUGIN_REPO" -xf -
chmod -R u+rwX "$PLUGIN_REPO"

init_git_repo() {
  local dir="$1"
  git -C "$dir" init -q
  git -C "$dir" config user.email "qa@example.com"
  git -C "$dir" config user.name "QA Tester"
  git -C "$dir" config core.hooksPath /dev/null
}

write_consumer_files() {
  local dir="$1"
  cat >"$dir/settings.gradle" <<EOF
pluginManagement {
    includeBuild('$PLUGIN_REPO')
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
  cat >"$dir/build.gradle" <<'EOF'
plugins {
    id 'com.fizzpod.git-semver'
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
        println "DEFAULTS|repo=${gitSemver.repository.get()}|ver=${gitSemver.version.get()}|loc=${gitSemver.location.get()}|ttl=${gitSemver.ttl.get()}|prefix=${gitSemver.prefix.get()}|suffix=${gitSemver.snapshotSuffix.get()}|default=${gitSemver.defaultVersion.get()}|stable=${gitSemver.stable.get()}"
    }
}

tasks.register('printVersion') {
    doLast {
        println "PROJECT_VERSION=${project.version}"
        println "COMPUTED_VERSION=${gitSemver.computedVersion.get()}"
    }
}
EOF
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

run_gradle() {
  local dir="$1"
  shift
  (cd "$dir" && "$PLUGIN_REPO/gradlew" --offline --no-daemon --max-workers=1 "$@")
}

echo "[acceptance] Setup consumer git repo with initial commit and v1.2.3 tag"
init_git_repo "$CONSUMER_DIR"
write_consumer_files "$CONSUMER_DIR"
printf '.gradle/\n.git-semver/\nbuild/\n' >"$CONSUMER_DIR/.gitignore"
echo "hello" >"$CONSUMER_DIR/README.md"
git -C "$CONSUMER_DIR" add .gitignore settings.gradle build.gradle README.md
git -C "$CONSUMER_DIR" commit -q -m "chore: initial commit"
git -C "$CONSUMER_DIR" tag v1.2.3

LOG_FILE="$TMP_DIR/stub-invocations.log"
STUB_BIN="$CONSUMER_DIR/.git-semver/boxheed__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v0.2.0_${OS_ID}_${ARCH_ID}"

echo "[acceptance] Case 1: Default extension properties"
write_stub_binary "$STUB_BIN" "1.2.3" "1.2.3" "1.2.4-rc.1" 0 0 "$LOG_FILE"
out="$(run_gradle "$CONSUMER_DIR" printDefaults)"
echo "$out" | grep -q 'DEFAULTS|repo=boxheed/git-semver|ver=latest|loc=.git-semver|ttl=86400000|prefix=v|suffix=-SNAPSHOT|default=0.0.0|stable=true' || {
  echo "$out"
  echo "[acceptance] FAIL: Unexpected plugin extension defaults" >&2
  exit 1
}

echo "[acceptance] Case 2: Clean tagged state (next == current) yields clean version and clean gitStatus"
out="$(run_gradle "$CONSUMER_DIR" printVersion gitStatus)"
echo "$out" | grep -q '^PROJECT_VERSION=1\.2\.3$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.3$' || { echo "$out"; exit 1; }
echo "$out" | grep -q 'No Changes' || { echo "$out"; exit 1; }

echo "[acceptance] Case 3: Ahead state (next != current), JSON stdout whitespace tolerance, Rust --json CLI, and legacy PSanetra stable=false parity"
: >"$LOG_FILE"
write_stub_binary "$STUB_BIN" $'  1.2.3 \n' "1.2.4" "1.2.4-rc.1" 0 0 "$LOG_FILE"
out="$(run_gradle "$CONSUMER_DIR" printVersion semver nextSemver)"
echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^PROJECT_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out"; exit 1; }
grep -q "current --repo $CONSUMER_DIR --json" "$LOG_FILE" || { cat "$LOG_FILE"; exit 1; }
grep -q "next --repo $CONSUMER_DIR --json" "$LOG_FILE" || { cat "$LOG_FILE"; exit 1; }

# stable=false is accepted as a no-op for boxheed/git-semver
: >"$LOG_FILE"
out="$(run_gradle "$CONSUMER_DIR" nextSemver -PqaStable=false)"
echo "$out" | grep -q '1\.2\.4' || { echo "$out"; exit 1; }
grep -q "next --repo $CONSUMER_DIR --json" "$LOG_FILE" || { cat "$LOG_FILE"; exit 1; }

# Explicit PSanetra/git-semver retains legacy CLI flags
LEGACY_STUB="$CONSUMER_DIR/.git-semver/psanetra__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v6.10.0_${OS_ID}_${ARCH_ID}"
write_stub_binary "$LEGACY_STUB" "1.2.3" "1.2.4" "1.2.4-rc.1" 0 0 "$LOG_FILE" "PSanetra/git-semver" "psanetra__git-semver" "v6.10.0" "legacy"
out="$(run_gradle "$CONSUMER_DIR" nextSemver -PqaRepo=PSanetra/git-semver -PqaStable=false)"
echo "$out" | grep -q '1\.2\.4-rc\.1' || { echo "$out"; exit 1; }
grep -q "next --stable=false -w $CONSUMER_DIR" "$LOG_FILE" || { cat "$LOG_FILE"; exit 1; }
rm -f "$LEGACY_STUB" "${LEGACY_STUB}.meta.json"

echo "[acceptance] Case 4: Dirty working tree forces snapshotSuffix (including custom suffix) and rejects tagSemver (adversarial)"
write_stub_binary "$STUB_BIN" "1.2.3" "1.2.3" "1.2.4-rc.1" 0 0 "$LOG_FILE"
echo "dirty" >"$CONSUMER_DIR/dirty.txt"
out="$(run_gradle "$CONSUMER_DIR" printVersion gitStatus -PqaSnapshotSuffix=-DEV)"
echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.3-DEV$' || { echo "$out"; exit 1; }
echo "$out" | grep -q 'dirty.txt' || { echo "$out"; exit 1; }

if run_gradle "$CONSUMER_DIR" tagSemver >/dev/null 2>&1; then
  echo "[acceptance] FAIL: tagSemver succeeded on dirty working tree" >&2
  exit 1
fi
if git -C "$CONSUMER_DIR" rev-parse -q --verify refs/tags/v1.2.4 >/dev/null 2>&1; then
  echo "[acceptance] FAIL: tagSemver created tag despite dirty working tree" >&2
  exit 1
fi
rm -f "$CONSUMER_DIR/dirty.txt"

echo "[acceptance] Case 5: Clean tagSemver creates tag with configured prefix and fails if tag already exists (adversarial)"
write_stub_binary "$STUB_BIN" "1.2.3" "1.2.4" "1.2.4-rc.1" 0 0 "$LOG_FILE"
run_gradle "$CONSUMER_DIR" tagSemver -PqaPrefix=rel- >/dev/null
git -C "$CONSUMER_DIR" rev-parse -q --verify refs/tags/rel-1.2.4 >/dev/null || {
  echo "[acceptance] FAIL: Expected tag rel-1.2.4 to be created" >&2
  exit 1
}
if run_gradle "$CONSUMER_DIR" tagSemver -PqaPrefix=rel- >/dev/null 2>&1; then
  echo "[acceptance] FAIL: Duplicate tagSemver should fail when tag already exists" >&2
  exit 1
fi

echo "[acceptance] Case 6: TTL newest-mtime selection for latest and source/pinned isolation (WO-002)"
OLDER_BIN="$CONSUMER_DIR/.git-semver/boxheed__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v0.1.0_${OS_ID}_${ARCH_ID}"
write_stub_binary "$OLDER_BIN" "0.1.0" "0.1.0" "0.1.1-rc.1" 0 0 "$LOG_FILE" "boxheed/git-semver" "boxheed__git-semver" "v0.1.0"
write_stub_binary "$STUB_BIN" "0.2.0" "0.2.0" "0.2.1-rc.1" 0 0 "$LOG_FILE" "boxheed/git-semver" "boxheed__git-semver" "v0.2.0"
touch -d '2 hours ago' "$OLDER_BIN"
touch -d '10 minutes ago' "$STUB_BIN"
out="$(run_gradle "$CONSUMER_DIR" printVersion -PqaVersion=v0.1.0)"
echo "$out" | grep -q '^COMPUTED_VERSION=0\.1\.0$' || { echo "$out"; exit 1; }
out="$(run_gradle "$CONSUMER_DIR" printVersion)"
echo "$out" | grep -q '^COMPUTED_VERSION=0\.2\.0$' || { echo "$out"; exit 1; }
out="$(run_gradle "$CONSUMER_DIR" printVersion -PqaRepo=custom/other-repo -PqaVersion=v0.1.0)"
echo "$out" | grep -q '^COMPUTED_VERSION=0\.0\.0-INSTALL-FAILED$' || { echo "$out"; exit 1; }
rm -f "$OLDER_BIN" "${OLDER_BIN}.meta.json"

echo "[acceptance] Case 7: Non-zero binary exit handling & error sentinel fallbacks (adversarial)"
write_stub_binary "$STUB_BIN" "1.2.3" "1.2.4" "1.2.4-rc.1" 2 0 "$LOG_FILE"
if run_gradle "$CONSUMER_DIR" semver >/dev/null 2>&1; then
  echo "[acceptance] FAIL: semver should fail when binary exits non-zero" >&2
  exit 1
fi
# In Rust/default mode, computedVersion invokes only next --json, so current failing does not break computedVersion
out="$(run_gradle "$CONSUMER_DIR" printVersion)"
echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out"; exit 1; }

write_stub_binary "$STUB_BIN" "1.2.3" "1.2.4" "1.2.4-rc.1" 0 3 "$LOG_FILE"
if run_gradle "$CONSUMER_DIR" nextSemver >/dev/null 2>&1; then
  echo "[acceptance] FAIL: nextSemver should fail when binary exits non-zero" >&2
  exit 1
fi
out="$(run_gradle "$CONSUMER_DIR" printVersion)"
echo "$out" | grep -q '^COMPUTED_VERSION=0\.0\.0-LATEST-FAILED$' || { echo "$out"; exit 1; }

# Legacy PSanetra/git-semver returns LATEST-FAILED when latest fails, and falls back to currentVersion when next fails
LEGACY_STUB="$CONSUMER_DIR/.git-semver/psanetra__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v6.10.0_${OS_ID}_${ARCH_ID}"
write_stub_binary "$LEGACY_STUB" "1.2.3" "1.2.4" "1.2.4-rc.1" 2 0 "$LOG_FILE" "PSanetra/git-semver" "psanetra__git-semver" "v6.10.0" "legacy"
out="$(run_gradle "$CONSUMER_DIR" printVersion -PqaRepo=PSanetra/git-semver)"
echo "$out" | grep -q '^COMPUTED_VERSION=0\.0\.0-LATEST-FAILED$' || { echo "$out"; exit 1; }

write_stub_binary "$LEGACY_STUB" "1.2.3" "1.2.4" "1.2.4-rc.1" 0 3 "$LOG_FILE" "PSanetra/git-semver" "psanetra__git-semver" "v6.10.0" "legacy"
out="$(run_gradle "$CONSUMER_DIR" printVersion -PqaRepo=PSanetra/git-semver)"
echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.3$' || { echo "$out"; exit 1; }
rm -f "$LEGACY_STUB" "${LEGACY_STUB}.meta.json"

echo "[acceptance] Case 8: Expired TTL cache triggers download failure offline and INSTALL-FAILED sentinel (adversarial)"
touch -d '48 hours ago' "$STUB_BIN"
if run_gradle "$CONSUMER_DIR" installSemver >/dev/null 2>&1; then
  echo "[acceptance] FAIL: installSemver should fail offline when cached binary TTL is expired" >&2
  exit 1
fi
out="$(run_gradle "$CONSUMER_DIR" printVersion)"
echo "$out" | grep -q '^COMPUTED_VERSION=0\.0\.0-INSTALL-FAILED$' || { echo "$out"; exit 1; }

echo "[acceptance] Case 9: NOT_A_GIT_REPO and NO_COMMITS fallbacks return defaultVersion"
write_consumer_files "$NON_GIT_DIR"
out="$(run_gradle "$NON_GIT_DIR" printVersion -PqaDefaultVersion=9.9.9)"
echo "$out" | grep -q '^COMPUTED_VERSION=9\.9\.9$' || { echo "$out"; exit 1; }

init_git_repo "$EMPTY_GIT_DIR"
write_consumer_files "$EMPTY_GIT_DIR"
out="$(run_gradle "$EMPTY_GIT_DIR" printVersion -PqaDefaultVersion=8.8.8)"
echo "$out" | grep -q '^COMPUTED_VERSION=8\.8\.8$' || { echo "$out"; exit 1; }

echo "[acceptance] wo001_plugin_parity_blackbox passed"
