#!/usr/bin/env bash
set -euo pipefail

unset GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP_DIR="$(mktemp -d /tmp/wo004-blackbox-XXXXXX)"
MOCK_PID=""
cleanup() {
  if [[ -n "$MOCK_PID" ]]; then
    kill "$MOCK_PID" >/dev/null 2>&1 || true
    wait "$MOCK_PID" >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

export GRADLE_USER_HOME="${GRADLE_USER_HOME:-$HOME/.gradle}"
export GRADLE_OPTS="${GRADLE_OPTS:--Dorg.gradle.daemon=false -Dorg.gradle.workers.max=1}"
# Blackhole external network while allowing localhost mock GitHub API
export JAVA_TOOL_OPTIONS="${JAVA_TOOL_OPTIONS:-} -XX:ActiveProcessorCount=2 -Duser.home=$HOME -Dhttp.proxyHost=127.0.0.1 -Dhttp.proxyPort=1 -Dhttps.proxyHost=127.0.0.1 -Dhttps.proxyPort=1 -Dhttp.nonProxyHosts=127.0.0.1|localhost"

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
M2_REPO="$TMP_DIR/m2"
CONSUMER_DIR="$TMP_DIR/consumer"
NON_GIT_DIR="$TMP_DIR/non-git"
EMPTY_GIT_DIR="$TMP_DIR/empty-git"
CC_DIR="$TMP_DIR/cc-consumer"
MOCK_PORT_FILE="$TMP_DIR/mock-port"
CLI_LOG="$TMP_DIR/cli-invocations.log"
mkdir -p "$PLUGIN_REPO" "$M2_REPO" "$CONSUMER_DIR" "$NON_GIT_DIR" "$EMPTY_GIT_DIR" "$CC_DIR"

tar -C "$REPO_ROOT" \
  --exclude='.gradle' \
  --exclude='build' \
  --exclude='buildSrc/.gradle' \
  --exclude='buildSrc/build' \
  --exclude='.git-semver' \
  -cf - . | tar -C "$PLUGIN_REPO" -xf -
chmod -R u+rwX "$PLUGIN_REPO"

echo "[acceptance] Verifying README.md documents --json contract and tagSemver semantics"
python3 - "$REPO_ROOT/README.md" <<'PY'
import sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    readme = fh.read()
for token in [
    "--json",
    "current --repo",
    "next --repo",
    "tag --repo",
    "computedVersion",
    "tagSemver",
    "annotated",
    "PSanetra/git-semver",
]:
    assert token in readme, f"README.md missing expected documentation token: {token}"
PY

echo "[acceptance] Publishing plugin under test to temporary Maven repo $M2_REPO"
cat >"$TMP_DIR/publish-stub.sh" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "current" ]]; then
  printf '{"version":"9.9.9-qa"}\n'
elif [[ "${1:-}" == "next" ]]; then
  printf '{"current":"9.9.9-qa","next":"9.9.9-qa","bump":null}\n'
elif [[ "${1:-}" == "tag" ]]; then
  printf '{"tag":"v9.9.9-qa","version":"9.9.9-qa","dry_run":false,"kind":"annotated"}\n'
else
  printf '9.9.9-qa'
fi
EOF
chmod +x "$TMP_DIR/publish-stub.sh"
(
  cd "$PLUGIN_REPO"
  ./gradlew publishToMavenLocal -Dmaven.repo.local="$M2_REPO" -PgitSemver.binary="$TMP_DIR/publish-stub.sh" --offline --no-daemon --max-workers=1 >/dev/null
)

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
rootProject.name = 'wo004-qa-consumer'
EOF
  cat >"$dir/build.gradle" <<'EOF'
plugins {
    id 'com.fizzpod.git-semver' version '9.9.9-qa-SNAPSHOT'
}

gitSemver {
    if (providers.gradleProperty('dslRepo').present) {
        repository = providers.gradleProperty('dslRepo').get()
    }
    if (providers.gradleProperty('dslVersion').present) {
        version = providers.gradleProperty('dslVersion').get()
    }
    if (providers.gradleProperty('dslLocation').present) {
        location = providers.gradleProperty('dslLocation').get()
    }
    if (providers.gradleProperty('dslBinary').present) {
        binary = file(providers.gradleProperty('dslBinary').get())
    }
    if (providers.gradleProperty('dslApiBaseUrl').present) {
        apiBaseUrl = providers.gradleProperty('dslApiBaseUrl').get()
    }
    if (providers.gradleProperty('dslPrefix').present) {
        prefix = providers.gradleProperty('dslPrefix').get()
    }
    if (providers.gradleProperty('dslSnapshotSuffix').present) {
        snapshotSuffix = providers.gradleProperty('dslSnapshotSuffix').get()
    }
    if (providers.gradleProperty('dslDefaultVersion').present) {
        defaultVersion = providers.gradleProperty('dslDefaultVersion').get()
    }
    if (providers.gradleProperty('dslStable').present) {
        stable = providers.gradleProperty('dslStable').get().toBoolean()
    }
}

version = gitSemver.computedVersion.get()

tasks.register('printVersion') {
    def computedVer = gitSemver.computedVersion
    def projVer = project.version.toString()
    doLast {
        println "COMPUTED_VERSION=${computedVer.get()}"
        println "PROJECT_VERSION=${projVer}"
    }
}

tasks.register('inspectContract') {
    def ext = gitSemver
    def taskNames = project.tasks.names.toList()
    doLast {
        def props = [
            'version', 'location', 'repository', 'prefix', 'os', 'arch',
            'flags', 'binary', 'apiBaseUrl', 'snapshotSuffix',
            'defaultVersion', 'ttl', 'stable', 'computedVersion'
        ]
        props.each { p ->
            if (!ext.hasProperty(p)) {
                throw new GradleException("Missing gitSemver property: " + p)
            }
        }
        ['semver', 'nextSemver', 'gitStatus', 'tagSemver', 'installSemver', 'installAllSemvers'].each { t ->
            if (!taskNames.contains(t)) {
                throw new GradleException("Missing task: " + t)
            }
        }
        println "CONTRACT_SURFACE_OK=true"
    }
}

tasks.named('semver') {
    doLast {
        println "SEMVER_PROP_CURRENT=${currentVersion.getOrNull()}"
    }
}

tasks.named('nextSemver') {
    doLast {
        println "NEXT_PROP_CURRENT=${currentVersion.getOrNull()}"
        println "NEXT_PROP_NEXT=${nextVersion.getOrNull()}"
        println "NEXT_PROP_BUMP=${bump.getOrNull()}"
        println "NEXT_PROP_BUMP_PRESENT=${bump.present}"
    }
}

tasks.named('tagSemver') {
    doLast {
        println "TAG_PROP_CREATED=${createdTag.getOrNull()}"
        println "TAG_PROP_VERSION=${taggedVersion.getOrNull()}"
        println "TAG_PROP_KIND=${tagKind.getOrNull()}"
        println "TAG_PROP_DRY_RUN=${dryRun.getOrNull()}"
    }
}
EOF
}

run_gradle() {
  local dir="$1"
  shift
  (cd "$dir" && "$PLUGIN_REPO/gradlew" --offline --no-daemon --max-workers=1 "$@")
}

echo "[acceptance] Starting mock GitHub Releases server for Rust & Legacy archives"
cat >"$TMP_DIR/mock_github.py" <<'PY'
import hashlib
import io
import json
import sys
import tarfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

port_file, cli_log = sys.argv[1:3]

def sha256_hex(data):
    return hashlib.sha256(data).hexdigest()

def make_rust_tar(tag, cur_ver, nxt_ver, bump_val):
    bump_json = "null" if bump_val is None else f'"{bump_val}"'
    script = (
        "#!/usr/bin/env bash\n"
        f"printf '%s\\n' \"$0 $*\" >> \"{cli_log}\"\n"
        "cmd=\"${1:-}\"\n"
        "if [[ \"$cmd\" == \"current\" ]]; then\n"
        f"  printf '{{\"version\":\"%s\"}}\\n' '{cur_ver}'\n"
        "elif [[ \"$cmd\" == \"next\" ]]; then\n"
        f"  printf '{{\"current\":\"%s\",\"next\":\"%s\",\"bump\":{bump_json}}}\\n' '{cur_ver}' '{nxt_ver}'\n"
        "elif [[ \"$cmd\" == \"tag\" ]]; then\n"
        "  repo_dir=\"\"; prefix=\"\"\n"
        "  shift\n"
        "  while [[ $# -gt 0 ]]; do\n"
        "    case \"$1\" in\n"
        "      --repo) repo_dir=\"${2:-}\"; shift 2 ;;\n"
        "      --prefix) prefix=\"${2:-}\"; shift 2 ;;\n"
        "      *) shift ;;\n"
        "    esac\n"
        "  done\n"
        f"  full_tag=\"${{prefix}}{nxt_ver}\"\n"
        "  git -C \"$repo_dir\" tag -a \"$full_tag\" -m \"Release $full_tag\"\n"
        f"  printf '{{\"tag\":\"%s\",\"version\":\"%s\",\"dry_run\":false,\"kind\":\"annotated\"}}\\n' \"$full_tag\" '{nxt_ver}'\n"
        "else\n"
        "  exit 9\n"
        "fi\n"
    ).encode("utf-8")
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tf:
        ti = tarfile.TarInfo(f"git-semver-{tag}/git-semver")
        ti.size = len(script)
        ti.mode = 0o755
        tf.addfile(ti, io.BytesIO(script))
    return buf.getvalue()

def make_legacy_tgz(latest_out, next_stable_out, next_unstable_out):
    script = (
        "#!/usr/bin/env bash\n"
        f"printf '%s\\n' \"LEGACY $*\" >> \"{cli_log}\"\n"
        "cmd=\"${1:-}\"\n"
        "if [[ \"$cmd\" == \"latest\" ]]; then\n"
        f"  printf '%s' '{latest_out}'\n"
        "elif [[ \"$cmd\" == \"next\" ]]; then\n"
        "  if [[ \"$*\" == *\"--stable=false\"* ]]; then\n"
        f"    printf '%s' '{next_unstable_out}'\n"
        "  else\n"
        f"    printf '%s' '{next_stable_out}'\n"
        "  fi\n"
        "else\n"
        "  exit 9\n"
        "fi\n"
    ).encode("utf-8")
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tf:
        ti = tarfile.TarInfo("git-semver")
        ti.size = len(script)
        ti.mode = 0o755
        tf.addfile(ti, io.BytesIO(script))
    return buf.getvalue()

FILES = {}
RUST_ASSETS = []
SUMS_LINES = []
for target in ["x86_64-unknown-linux-musl", "aarch64-unknown-linux-gnu", "x86_64-apple-darwin", "aarch64-apple-darwin"]:
    fname = f"git-semver-v0.2.0-{target}.tar.gz"
    blob = make_rust_tar("v0.2.0", "1.2.3", "1.3.0", "minor")
    FILES[f"/dl/rust/{fname}"] = blob
    dig = sha256_hex(blob)
    SUMS_LINES.append(f"{dig}  {fname}")
    RUST_ASSETS.append((fname, f"/dl/rust/{fname}", f"sha256:{dig}"))
FILES["/dl/rust/SHA256SUMS"] = ("\n".join(SUMS_LINES) + "\n").encode("utf-8")
RUST_SUMS_DIGEST = f"sha256:{sha256_hex(FILES['/dl/rust/SHA256SUMS'])}"

ALT_NAME = "git-semver-v0.9.0-x86_64-unknown-linux-musl.tar.gz"
ALT_BLOB = make_rust_tar("v0.9.0", "44.0.0", "44.0.0", None)
FILES[f"/dl/alt/{ALT_NAME}"] = ALT_BLOB
FILES["/dl/alt/SHA256SUMS"] = f"{sha256_hex(ALT_BLOB)}  {ALT_NAME}\n".encode("utf-8")

for os_n in ["linux", "darwin"]:
    for arch_n in ["amd64", "arm64"]:
        lname = f"git-semver_v6.10.0_{os_n}_{arch_n}.tgz"
        FILES[f"/dl/legacy/{lname}"] = make_legacy_tgz("6.10.0", "6.10.1", "6.10.1-rc.1")

class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        return

    def send_json(self, code, payload):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        base = f"http://127.0.0.1:{self.server.server_port}"
        if self.path in FILES:
            data = FILES[self.path]
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if self.path in ("/repos/boxheed/git-semver/releases/latest", "/repos/boxheed/git-semver/releases/tags/v0.2.0"):
            assets = [{"name": n, "browser_download_url": f"{base}{p}", "digest": d} for n, p, d in RUST_ASSETS]
            assets.append({"name": "SHA256SUMS", "browser_download_url": f"{base}/dl/rust/SHA256SUMS", "digest": RUST_SUMS_DIGEST})
            self.send_json(200, {"tag_name": "v0.2.0", "assets": assets})
            return
        if self.path == "/alt/repos/boxheed/git-semver/releases/latest":
            self.send_json(200, {
                "tag_name": "v0.9.0",
                "assets": [
                    {"name": ALT_NAME, "browser_download_url": f"{base}/dl/alt/{ALT_NAME}"},
                    {"name": "SHA256SUMS", "browser_download_url": f"{base}/dl/alt/SHA256SUMS"},
                ],
            })
            return
        if self.path in ("/repos/PSanetra/git-semver/releases/latest", "/repos/PSanetra/git-semver/releases/tags/v6.10.0"):
            assets = []
            for os_n in ["linux", "darwin"]:
                for arch_n in ["amd64", "arm64"]:
                    lname = f"git-semver_v6.10.0_{os_n}_{arch_n}.tgz"
                    dig = sha256_hex(FILES[f"/dl/legacy/{lname}"])
                    assets.append({"name": lname, "browser_download_url": f"{base}/dl/legacy/{lname}", "digest": f"sha256:{dig}"})
            self.send_json(200, {"tag_name": "v6.10.0", "assets": assets})
            return
        self.send_json(404, {"message": "Not Found"})

server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(port_file, "w", encoding="utf-8") as fh:
    fh.write(str(server.server_port))
server.serve_forever()
PY

python3 "$TMP_DIR/mock_github.py" "$MOCK_PORT_FILE" "$CLI_LOG" &
MOCK_PID=$!
for _ in $(seq 1 50); do
  [[ -s "$MOCK_PORT_FILE" ]] && break
  sleep 0.1
done
MOCK_PORT="$(cat "$MOCK_PORT_FILE")"
MOCK_URL="http://127.0.0.1:${MOCK_PORT}"

init_git_repo "$CONSUMER_DIR"
write_consumer_files "$CONSUMER_DIR"
printf '.gradle/\n.git-semver/\nbuild/\ntools/\n' >"$CONSUMER_DIR/.gitignore"
echo "hello" >"$CONSUMER_DIR/README.md"
git -C "$CONSUMER_DIR" add .gitignore settings.gradle build.gradle README.md
git -C "$CONSUMER_DIR" commit -q -m "chore: initial commit"
git -C "$CONSUMER_DIR" tag v1.2.3

# Helper to create configurable JSON stub binary
MOCK_BIN="$CONSUMER_DIR/tools/json-stub"
mkdir -p "$CONSUMER_DIR/tools"
write_json_stub() {
  local current_json="$1"
  local next_json="$2"
  local tag_mode="${3:-annotated}"
  local current_rc="${4:-0}"
  local next_rc="${5:-0}"
  local tag_rc="${6:-0}"
  local tag_err="${7:-}"
  local dry_run_flag="${8:-false}"
  local override_tag_json="${9:-}"
  local has_override_tag_json="${10:-0}"
  cat >"$MOCK_BIN" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$CLI_LOG"
cmd="\${1:-}"
shift || true
has_json=0
json_count=0
repo_dir=""
prefix=""
has_prefix_flag=0
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    --json)
      has_json=1
      json_count=\$((json_count + 1))
      shift
      ;;
    --json=*)
      echo "error: --json=true is forbidden" >&2
      exit 91
      ;;
    -w|--stable=*)
      echo "error: legacy flag \$1 forbidden in Rust mode" >&2
      exit 92
      ;;
    --repo)
      repo_dir="\${2:-}"
      shift 2
      ;;
    --prefix)
      has_prefix_flag=1
      prefix="\${2:-}"
      shift 2
      ;;
    *)
      shift
      ;;
  esac
done
if [[ "\$has_json" -ne 1 || "\$json_count" -ne 1 ]]; then
  echo "error: expected exactly one bare --json flag, got count=\$json_count" >&2
  exit 93
fi
if [[ "\$cmd" == "current" ]]; then
  if [[ "$current_rc" -ne 0 ]]; then
    echo "error: current failed" >&2
    exit "$current_rc"
  fi
  printf '%s' '$current_json'
  exit 0
elif [[ "\$cmd" == "next" ]]; then
  if [[ "$next_rc" -ne 0 ]]; then
    echo "error: next failed" >&2
    exit "$next_rc"
  fi
  printf '%s' '$next_json'
  exit 0
elif [[ "\$cmd" == "tag" ]]; then
  if [[ "\$has_prefix_flag" -ne 1 ]]; then
    echo "error: expected --prefix flag" >&2
    exit 94
  fi
  if [[ "$tag_rc" -ne 0 ]]; then
    echo "$tag_err" >&2
    exit "$tag_rc"
  fi
  if [[ "$has_override_tag_json" -eq 1 ]]; then
    printf '%s' '$override_tag_json'
    exit 0
  fi
  full_tag="\${prefix}1.2.4"
  if [[ "$tag_mode" == "annotated" ]]; then
    git -C "\$repo_dir" tag -a "\$full_tag" -m "Release \$full_tag"
    printf '{"tag":"%s","version":"1.2.4","dry_run":%s,"kind":"annotated"}\n' "\$full_tag" "$dry_run_flag"
  else
    git -C "\$repo_dir" tag "\$full_tag"
    printf '{"tag":"%s","version":"1.2.4","dry_run":%s,"kind":"lightweight"}\n' "\$full_tag" "$dry_run_flag"
  fi
  exit 0
fi
echo "error: unknown subcommand \$cmd" >&2
exit 95
EOF
  chmod +x "$MOCK_BIN"
}

echo "[acceptance] Case 0: Public DSL property & task surface preserved"
write_json_stub '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.3","bump":null}'
out="$(run_gradle "$CONSUMER_DIR" inspectContract -PgitSemver.binary="tools/json-stub")"
echo "$out" | grep -q '^CONTRACT_SURFACE_OK=true$' || { echo "$out"; exit 1; }

echo "[acceptance] Case 1: semver & nextSemver --json contract, extra fields, bump variants (major/minor/patch/null), and stable=false no-op"
: >"$CLI_LOG"
# Include leading/trailing whitespace and unknown extra fields for forward compatibility
write_json_stub $'  {"version":"1.2.3","git_sha":"abc123"} \n' $'\n{"current":"1.2.3","next":"1.3.0","bump":"minor","extra":{"nested":true}}  '
out="$(run_gradle "$CONSUMER_DIR" semver nextSemver -PgitSemver.binary="tools/json-stub" -PdslStable=false)"
echo "$out" | grep -q '^SEMVER_PROP_CURRENT=1\.2\.3$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^NEXT_PROP_CURRENT=1\.2\.3$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^NEXT_PROP_NEXT=1\.3\.0$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^NEXT_PROP_BUMP=minor$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^NEXT_PROP_BUMP_PRESENT=true$' || { echo "$out"; exit 1; }
grep -q "^current --repo $CONSUMER_DIR --json$" "$CLI_LOG" || { cat "$CLI_LOG"; exit 1; }
grep -q "^next --repo $CONSUMER_DIR --json$" "$CLI_LOG" || { cat "$CLI_LOG"; exit 1; }

# Verify bump=major and bump=patch
for bump_val in major patch; do
  write_json_stub '{"version":"1.2.3"}' "{\"current\":\"1.2.3\",\"next\":\"2.0.0\",\"bump\":\"$bump_val\"}"
  out="$(run_gradle "$CONSUMER_DIR" nextSemver -PgitSemver.binary="tools/json-stub")"
  echo "$out" | grep -q "^NEXT_PROP_BUMP=$bump_val$" || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^NEXT_PROP_BUMP_PRESENT=true$' || { echo "$out"; exit 1; }
done

# Verify bump=null leaves nextSemver.bump unset (not present, not string "null")
write_json_stub '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.3","bump":null}'
out="$(run_gradle "$CONSUMER_DIR" nextSemver -PgitSemver.binary="tools/json-stub")"
echo "$out" | grep -q '^NEXT_PROP_CURRENT=1\.2\.3$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^NEXT_PROP_NEXT=1\.2\.3$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^NEXT_PROP_BUMP_PRESENT=false$' || { echo "$out"; exit 1; }

# Verify NOT_A_GIT_REPO and NO_COMMITS still return defaultVersion cleanly
write_consumer_files "$NON_GIT_DIR"
out="$(run_gradle "$NON_GIT_DIR" printVersion nextSemver -PgitSemver.binary="$MOCK_BIN" -PqaDefaultVersion=9.9.9 -PdslDefaultVersion=9.9.9)"
echo "$out" | grep -q '^COMPUTED_VERSION=9\.9\.9$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^NEXT_PROP_NEXT=9\.9\.9$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^NEXT_PROP_BUMP_PRESENT=false$' || { echo "$out"; exit 1; }

init_git_repo "$EMPTY_GIT_DIR"
write_consumer_files "$EMPTY_GIT_DIR"
out="$(run_gradle "$EMPTY_GIT_DIR" printVersion nextSemver -PgitSemver.binary="$MOCK_BIN" -PdslDefaultVersion=8.8.8)"
echo "$out" | grep -q '^COMPUTED_VERSION=8\.8\.8$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^NEXT_PROP_NEXT=8\.8\.8$' || { echo "$out"; exit 1; }

echo "[acceptance] Case 2: computedVersion executes next --json EXACTLY ONCE (no current call) and enforces snapshot rules"
# Clean + bump:null + next==current -> bare next
: >"$CLI_LOG"
write_json_stub '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.3","bump":null}'
out="$(run_gradle "$CONSUMER_DIR" printVersion -PgitSemver.binary="tools/json-stub")"
echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.3$' || { echo "$out"; exit 1; }
line_count="$(wc -l < "$CLI_LOG" | tr -d '[:space:]')"
if [[ "$line_count" -ne 1 ]]; then
  echo "[acceptance] FAIL: Expected exactly 1 subprocess call for computedVersion, got $line_count:" >&2
  cat "$CLI_LOG" >&2
  exit 1
fi
grep -q "^next --repo $CONSUMER_DIR --json$" "$CLI_LOG" || { cat "$CLI_LOG"; exit 1; }
if grep -q "current" "$CLI_LOG"; then
  echo "[acceptance] FAIL: computedVersion must NOT invoke current in Rust mode:" >&2
  cat "$CLI_LOG" >&2
  exit 1
fi

# Clean + bump:"patch" + next==current -> snapshotSuffix appended due to bump != null
write_json_stub '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.3","bump":"patch"}'
out="$(run_gradle "$CONSUMER_DIR" printVersion -PgitSemver.binary="tools/json-stub")"
echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.3-SNAPSHOT$' || { echo "$out"; exit 1; }

# Clean + bump:null + next!=current -> snapshotSuffix appended due to !next.equals(current)
write_json_stub '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.4","bump":null}'
out="$(run_gradle "$CONSUMER_DIR" printVersion -PgitSemver.binary="tools/json-stub")"
echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out"; exit 1; }

# Dirty working tree + bump:null + next==current -> snapshotSuffix appended
write_json_stub '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.3","bump":null}'
echo "dirty" >"$CONSUMER_DIR/untracked.txt"
out="$(run_gradle "$CONSUMER_DIR" printVersion -PgitSemver.binary="tools/json-stub" -PdslSnapshotSuffix=-DEV)"
echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.3-DEV$' || { echo "$out"; exit 1; }
rm -f "$CONSUMER_DIR/untracked.txt"

echo "[acceptance] Case 3: tagSemver delegates to tag --repo --prefix --json, creates annotated tags, populates properties, and enforces guardrails"
# Default prefix 'v' -> annotated tag v1.2.4
: >"$CLI_LOG"
write_json_stub '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.4","bump":"patch"}' "annotated"
out="$(run_gradle "$CONSUMER_DIR" tagSemver -PgitSemver.binary="tools/json-stub")"
echo "$out" | grep -q 'Tagged repository with:' || { echo "$out"; exit 1; }
echo "$out" | grep -q 'v1\.2\.4' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^TAG_PROP_CREATED=v1\.2\.4$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^TAG_PROP_VERSION=1\.2\.4$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^TAG_PROP_KIND=annotated$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^TAG_PROP_DRY_RUN=false$' || { echo "$out"; exit 1; }
grep -q "^tag --repo $CONSUMER_DIR --prefix v --json$" "$CLI_LOG" || { cat "$CLI_LOG"; exit 1; }
TAG_OBJ_TYPE="$(git -C "$CONSUMER_DIR" cat-file -t refs/tags/v1.2.4)"
if [[ "$TAG_OBJ_TYPE" != "tag" ]]; then
  echo "[acceptance] FAIL: Expected annotated tag object type 'tag', got '$TAG_OBJ_TYPE'" >&2
  exit 1
fi

# Custom prefix 'release-'
: >"$CLI_LOG"
out="$(run_gradle "$CONSUMER_DIR" tagSemver -PgitSemver.binary="tools/json-stub" -PdslPrefix=release-)"
echo "$out" | grep -q '^TAG_PROP_CREATED=release-1\.2\.4$' || { echo "$out"; exit 1; }
grep -q "^tag --repo $CONSUMER_DIR --prefix release- --json$" "$CLI_LOG" || { cat "$CLI_LOG"; exit 1; }
[[ "$(git -C "$CONSUMER_DIR" cat-file -t refs/tags/release-1.2.4)" == "tag" ]] || exit 1

# Empty prefix ''
: >"$CLI_LOG"
out="$(run_gradle "$CONSUMER_DIR" tagSemver -PgitSemver.binary="tools/json-stub" -PdslPrefix=)"
echo "$out" | grep -q '^TAG_PROP_CREATED=1\.2\.4$' || { echo "$out"; exit 1; }
grep -q "^tag --repo $CONSUMER_DIR --prefix  --json$" "$CLI_LOG" || { cat "$CLI_LOG"; exit 1; }
[[ "$(git -C "$CONSUMER_DIR" cat-file -t refs/tags/1.2.4)" == "tag" ]] || exit 1

# Dry-run + lightweight payload parsing
write_json_stub '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.4","bump":"patch"}' "lightweight" 0 0 0 "" "true" '{"tag":"dry-1.2.4","version":"1.2.4","dry_run":true,"kind":"lightweight"}'
out="$(run_gradle "$CONSUMER_DIR" tagSemver -PgitSemver.binary="tools/json-stub" -PdslPrefix=dry-)"
echo "$out" | grep -q '^TAG_PROP_CREATED=dry-1\.2\.4$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^TAG_PROP_KIND=lightweight$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^TAG_PROP_DRY_RUN=true$' || { echo "$out"; exit 1; }

# Guardrail delegation on dirty working tree (must invoke tag --json and fail loudly)
echo "dirty" >"$CONSUMER_DIR/dirty-tag.txt"
: >"$CLI_LOG"
write_json_stub '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.4","bump":"patch"}' "annotated" 0 0 1 "error: working tree has uncommitted changes"
if run_gradle "$CONSUMER_DIR" tagSemver -PgitSemver.binary="tools/json-stub" -PdslPrefix=dirty- >"$TMP_DIR/guard-dirty.log" 2>&1; then
  cat "$TMP_DIR/guard-dirty.log"
  echo "[acceptance] FAIL: tagSemver should fail when git-semver tag rejects dirty tree" >&2
  exit 1
fi
grep -q 'Unable to tag repository' "$TMP_DIR/guard-dirty.log" || { cat "$TMP_DIR/guard-dirty.log"; exit 1; }
grep -q "^tag --repo $CONSUMER_DIR --prefix dirty- --json$" "$CLI_LOG" || { cat "$CLI_LOG"; exit 1; }
if git -C "$CONSUMER_DIR" rev-parse -q --verify refs/tags/dirty-1.2.4 >/dev/null 2>&1; then
  echo "[acceptance] FAIL: Tag dirty-1.2.4 should not exist" >&2
  exit 1
fi
rm -f "$CONSUMER_DIR/dirty-tag.txt"

# Guardrails: no bump, duplicate tag, invalid prefix
for guardrail_case in \
  "no-bump|error: no releasable commits found" \
  "dup-tag|error: tag v1.2.4 already exists" \
  "bad-prefix|error: invalid tag prefix"; do
  name="${guardrail_case%%|*}"
  msg="${guardrail_case#*|}"
  write_json_stub '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.3","bump":null}' "annotated" 0 0 1 "$msg"
  if run_gradle "$CONSUMER_DIR" tagSemver -PgitSemver.binary="tools/json-stub" -PdslPrefix="guard-$name-" >"$TMP_DIR/guard-$name.log" 2>&1; then
    cat "$TMP_DIR/guard-$name.log"
    echo "[acceptance] FAIL: Guardrail $name should fail" >&2
    exit 1
  fi
  grep -q 'Unable to tag repository' "$TMP_DIR/guard-$name.log" || { cat "$TMP_DIR/guard-$name.log"; exit 1; }
  if git -C "$CONSUMER_DIR" rev-parse -q --verify "refs/tags/guard-$name-1.2.3" >/dev/null 2>&1; then
    echo "[acceptance] FAIL: Tag guard-$name-1.2.3 should not exist" >&2
    exit 1
  fi
done

echo "[acceptance] Case 4: Strict JSON validation & adversarial malformed payloads (no silent plain-text fallback)"
assert_strict_json_rejection() {
  local label="$1"
  local cur_payload="$2"
  local nxt_payload="$3"
  local tag_payload="$4"
  local cur_rc="${5:-0}"
  local nxt_rc="${6:-0}"
  local tag_rc="${7:-0}"

  write_json_stub "$cur_payload" "$nxt_payload" "annotated" "$cur_rc" "$nxt_rc" "$tag_rc" "error: simulated failure" "false" "$tag_payload" "1"

  # 1. semver must fail loudly
  if run_gradle "$CONSUMER_DIR" semver -PgitSemver.binary="tools/json-stub" >"$TMP_DIR/err-cur-$label.log" 2>&1; then
    cat "$TMP_DIR/err-cur-$label.log"
    echo "[acceptance] FAIL ($label): semver unexpectedly succeeded" >&2
    exit 1
  fi
  grep -q 'Unable to run git-semver' "$TMP_DIR/err-cur-$label.log" || {
    cat "$TMP_DIR/err-cur-$label.log"
    echo "[acceptance] FAIL ($label): semver missing 'Unable to run git-semver'" >&2
    exit 1
  }

  # 2. nextSemver must fail loudly
  if run_gradle "$CONSUMER_DIR" nextSemver -PgitSemver.binary="tools/json-stub" >"$TMP_DIR/err-nxt-$label.log" 2>&1; then
    cat "$TMP_DIR/err-nxt-$label.log"
    echo "[acceptance] FAIL ($label): nextSemver unexpectedly succeeded" >&2
    exit 1
  fi
  grep -q 'Unable to run git-semver' "$TMP_DIR/err-nxt-$label.log" || {
    cat "$TMP_DIR/err-nxt-$label.log"
    echo "[acceptance] FAIL ($label): nextSemver missing 'Unable to run git-semver'" >&2
    exit 1
  }

  # 3. computedVersion must return 0.0.0-LATEST-FAILED
  out="$(run_gradle "$CONSUMER_DIR" printVersion -PgitSemver.binary="tools/json-stub")"
  echo "$out" | grep -q '^COMPUTED_VERSION=0\.0\.0-LATEST-FAILED$' || {
    echo "$out"
    echo "[acceptance] FAIL ($label): computedVersion did not return 0.0.0-LATEST-FAILED" >&2
    exit 1
  }

  # 4. tagSemver must fail loudly
  if run_gradle "$CONSUMER_DIR" tagSemver -PgitSemver.binary="tools/json-stub" -PdslPrefix="bad-$label-" >"$TMP_DIR/err-tag-$label.log" 2>&1; then
    cat "$TMP_DIR/err-tag-$label.log"
    echo "[acceptance] FAIL ($label): tagSemver unexpectedly succeeded" >&2
    exit 1
  fi
  grep -q 'Unable to tag repository' "$TMP_DIR/err-tag-$label.log" || {
    cat "$TMP_DIR/err-tag-$label.log"
    echo "[acceptance] FAIL ($label): tagSemver missing 'Unable to tag repository'" >&2
    exit 1
  }
}

assert_strict_json_rejection "plain-text"       "1.2.3"                        "1.2.4"                                             "v1.2.4"
assert_strict_json_rejection "malformed-json"   "{bad-json"                    "{bad-json"                                         "{bad-json"
assert_strict_json_rejection "empty-stdout"     ""                             ""                                                  ""
assert_strict_json_rejection "whitespace-only"  $'   \n\t '                    $'   \n\t '                                         $'   \n\t '
assert_strict_json_rejection "array-root"       '["1.2.3"]'                    '["1.2.4"]'                                         '["v1.2.4"]'
assert_strict_json_rejection "string-root"      '"1.2.3"'                      '"1.2.4"'                                           '"v1.2.4"'
assert_strict_json_rejection "missing-key"      '{"ver":"1.2.3"}'              '{"current":"1.2.3","next":"1.2.4"}'                '{"tag":"v1.2.4","version":"1.2.4","dry_run":false}'
assert_strict_json_rejection "blank-field"      '{"version":"   "}'            '{"current":"","next":"1.2.4","bump":"patch"}'      '{"tag":"v1.2.4","version":" ","dry_run":false,"kind":"annotated"}'
assert_strict_json_rejection "invalid-enum"     '{"version":123}'              '{"current":"1.2.3","next":"1.2.4","bump":"pre"}'   '{"tag":"v1.2.4","version":"1.2.4","dry_run":false,"kind":"signed"}'
assert_strict_json_rejection "wrong-type"       '{"version":true}'             '{"current":"1.2.3","next":"1.2.4","bump":42}'      '{"tag":"v1.2.4","version":"1.2.4","dry_run":"false","kind":"annotated"}'
assert_strict_json_rejection "trailing-garbage" '{"version":"1.2.3"}garbage'   '{"current":"1.2.3","next":"1.2.4","bump":null}xyz' '{"tag":"v1.2.4","version":"1.2.4","dry_run":false,"kind":"annotated"}{}'
assert_strict_json_rejection "nonzero-exit"     '{"version":"1.2.3"}'          '{"current":"1.2.3","next":"1.2.4","bump":"patch"}' '{"tag":"v1.2.4","version":"1.2.4","dry_run":false,"kind":"annotated"}' 2 2 2

echo "[acceptance] Case 5: Legacy PSanetra/git-semver fallback parity (plain-text, 2-call fallback, lightweight tag)"
LOC_MAIN="$TMP_DIR/loc-main"
: >"$CLI_LOG"
# Mock server + env var override
out="$(GIT_SEMVER_REPOSITORY="PSanetra/git-semver" run_gradle "$CONSUMER_DIR" printVersion semver nextSemver -PgitSemver.location="$LOC_MAIN" -PgitSemver.apiBaseUrl="$MOCK_URL" -PdslStable=false)"
echo "$out" | grep -q '^COMPUTED_VERSION=6\.10\.1-rc\.1-SNAPSHOT$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^SEMVER_PROP_CURRENT=6\.10\.0$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^NEXT_PROP_NEXT=6\.10\.1-rc\.1$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^NEXT_PROP_BUMP_PRESENT=false$' || { echo "$out"; exit 1; }
grep -q "LEGACY latest -w $CONSUMER_DIR" "$CLI_LOG" || { cat "$CLI_LOG"; exit 1; }
grep -q "LEGACY next --stable=false -w $CONSUMER_DIR" "$CLI_LOG" || { cat "$CLI_LOG"; exit 1; }

# Legacy next-failure fallback in computedVersion + lightweight tag in tagSemver
LEGACY_LOCAL="$CONSUMER_DIR/tools/legacy-local"
cat >"$LEGACY_LOCAL" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "latest" ]]; then
  printf '6.10.0'
  exit 0
elif [[ "${1:-}" == "next" ]]; then
  echo "legacy next error" >&2
  exit 3
fi
EOF
chmod +x "$LEGACY_LOCAL"
out="$(run_gradle "$CONSUMER_DIR" printVersion -PdslRepo="PSanetra/git-semver" -PgitSemver.binary="tools/legacy-local")"
echo "$out" | grep -q '^COMPUTED_VERSION=6\.10\.0$' || { echo "$out"; exit 1; }

cat >"$LEGACY_LOCAL" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "latest" ]]; then
  printf '6.10.0'
elif [[ "${1:-}" == "next" ]]; then
  printf '6.10.2'
fi
EOF
out="$(run_gradle "$CONSUMER_DIR" tagSemver -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.binary="tools/legacy-local" -PdslPrefix=leg-)"
echo "$out" | grep -q '^TAG_PROP_CREATED=leg-6\.10\.2$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^TAG_PROP_KIND=lightweight$' || { echo "$out"; exit 1; }
TAG_TYPE_LEG="$(git -C "$CONSUMER_DIR" cat-file -t refs/tags/leg-6.10.2)"
if [[ "$TAG_TYPE_LEG" != "commit" ]]; then
  echo "[acceptance] FAIL: Expected lightweight tag object type 'commit' in legacy mode, got '$TAG_TYPE_LEG'" >&2
  exit 1
fi

echo "[acceptance] Case 6: Gradle 9.9.4 --configuration-cache reuse and invalidation under --json contract"
init_git_repo "$CC_DIR"
write_consumer_files "$CC_DIR"
printf '.gradle/\n.git-semver/\nbuild/\n' >"$CC_DIR/.gitignore"
echo "cc" >"$CC_DIR/README.md"
git -C "$CC_DIR" add .gitignore settings.gradle build.gradle README.md
git -C "$CC_DIR" commit -q -m "chore: initial commit"
git -C "$CC_DIR" tag v1.0.0

CC_LOC="$TMP_DIR/cc-loc"
CC_LOC_ALT="$TMP_DIR/cc-loc-alt"
CC_BIN_1="$TMP_DIR/cc-bin-1"
CC_BIN_2="$TMP_DIR/cc-bin-2"
printf '#!/usr/bin/env bash\nif [[ "${1:-}" == "current" ]]; then printf '\''{"version":"5.0.0"}'\''; else printf '\''{"current":"5.0.0","next":"5.0.0","bump":null}'\''; fi\n' >"$CC_BIN_1"
printf '#!/usr/bin/env bash\nif [[ "${1:-}" == "current" ]]; then printf '\''{"version":"6.0.0"}'\''; else printf '\''{"current":"6.0.0","next":"6.1.0","bump":"minor"}'\''; fi\n' >"$CC_BIN_2"
chmod +x "$CC_BIN_1" "$CC_BIN_2"

out1="$(run_gradle "$CC_DIR" printVersion semver nextSemver --configuration-cache -PgitSemver.location="$CC_LOC" -PgitSemver.apiBaseUrl="$MOCK_URL")"
echo "$out1" | grep -q '^COMPUTED_VERSION=1\.3\.0-SNAPSHOT$' || { echo "$out1"; exit 1; }
echo "$out1" | grep -q '^SEMVER_PROP_CURRENT=1\.2\.3$' || { echo "$out1"; exit 1; }
echo "$out1" | grep -q '^NEXT_PROP_BUMP=minor$' || { echo "$out1"; exit 1; }
echo "$out1" | grep -q 'Configuration cache entry stored\.' || { echo "$out1"; exit 1; }

out2="$(run_gradle "$CC_DIR" printVersion semver nextSemver --configuration-cache -PgitSemver.location="$CC_LOC" -PgitSemver.apiBaseUrl="$MOCK_URL")"
echo "$out2" | grep -q '^COMPUTED_VERSION=1\.3\.0-SNAPSHOT$' || { echo "$out2"; exit 1; }
echo "$out2" | grep -q 'Reusing configuration cache\.' || { echo "$out2"; exit 1; }

# Invalidate by repository change to PSanetra/git-semver
out3="$(run_gradle "$CC_DIR" printVersion --configuration-cache -PgitSemver.location="$CC_LOC" -PgitSemver.apiBaseUrl="$MOCK_URL" -PgitSemver.repository="PSanetra/git-semver")"
echo "$out3" | grep -q '^COMPUTED_VERSION=6\.10\.1-SNAPSHOT$' || { echo "$out3"; exit 1; }
echo "$out3" | grep -q 'Configuration cache entry stored\.' || { echo "$out3"; exit 1; }

# Invalidate by version change
out4="$(run_gradle "$CC_DIR" printVersion --configuration-cache -PgitSemver.location="$CC_LOC" -PgitSemver.apiBaseUrl="$MOCK_URL" -PgitSemver.version=v0.2.0)"
echo "$out4" | grep -q '^COMPUTED_VERSION=1\.3\.0-SNAPSHOT$' || { echo "$out4"; exit 1; }
echo "$out4" | grep -q 'Configuration cache entry stored\.' || { echo "$out4"; exit 1; }

# Invalidate by apiBaseUrl (env var) and location
out5="$(GIT_SEMVER_API_BASE_URL="$MOCK_URL/alt" run_gradle "$CC_DIR" printVersion --configuration-cache -PgitSemver.location="$CC_LOC_ALT")"
echo "$out5" | grep -q '^COMPUTED_VERSION=44\.0\.0$' || { echo "$out5"; exit 1; }
echo "$out5" | grep -q 'Configuration cache entry stored\.' || { echo "$out5"; exit 1; }

# Invalidate by binary change (DSL / -P)
out6="$(run_gradle "$CC_DIR" printVersion nextSemver --configuration-cache -PgitSemver.binary="$CC_BIN_1")"
echo "$out6" | grep -q '^COMPUTED_VERSION=5\.0\.0$' || { echo "$out6"; exit 1; }
echo "$out6" | grep -q 'Configuration cache entry stored\.' || { echo "$out6"; exit 1; }

out7="$(run_gradle "$CC_DIR" printVersion nextSemver --configuration-cache -PdslBinary="$CC_BIN_2")"
echo "$out7" | grep -q '^COMPUTED_VERSION=6\.1\.0-SNAPSHOT$' || { echo "$out7"; exit 1; }
echo "$out7" | grep -q '^NEXT_PROP_BUMP=minor$' || { echo "$out7"; exit 1; }
echo "$out7" | grep -q 'Configuration cache entry stored\.' || { echo "$out7"; exit 1; }

echo "[acceptance] wo004_semver_json_contract passed"
