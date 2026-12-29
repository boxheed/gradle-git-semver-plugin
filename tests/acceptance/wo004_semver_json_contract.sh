#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/tests/acceptance/lib/common.sh"

qa_unset_git_env
qa_detect_platform

TMP_DIR="$(mktemp -d /tmp/wo004-blackbox-XXXXXX)"
MOCK_PID=""
cleanup() {
  if [[ -n "$MOCK_PID" ]]; then
    kill "$MOCK_PID" >/dev/null 2>&1 || true
    wait "$MOCK_PID" >/dev/null 2>&1 || true
  fi
  qa_cleanup_dir "$TMP_DIR"
}
trap cleanup EXIT

qa_pool_init "$TMP_DIR"
qa_ensure_published_plugin "$REPO_ROOT" "$TMP_DIR"

# Blackhole external network while allowing localhost mock GitHub API
export JAVA_TOOL_OPTIONS="${JAVA_TOOL_OPTIONS:-} -XX:ActiveProcessorCount=2 -Duser.home=$HOME -Dhttp.proxyHost=127.0.0.1 -Dhttp.proxyPort=1 -Dhttps.proxyHost=127.0.0.1 -Dhttps.proxyPort=1 -Dhttp.nonProxyHosts=127.0.0.1|localhost"

MOCK_PORT_FILE="$TMP_DIR/mock-port"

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

echo "[acceptance] Starting mock GitHub Releases server for Rust & Legacy archives"
cat >"$TMP_DIR/mock_github.py" <<'PY'
import hashlib
import io
import json
import sys
import tarfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

port_file = sys.argv[1]

def sha256_hex(data):
    return hashlib.sha256(data).hexdigest()

def make_rust_tar(tag, cur_ver, nxt_ver, bump_val):
    bump_json = "null" if bump_val is None else f'"{bump_val}"'
    script = (
        "#!/usr/bin/env bash\n"
        'if [[ -n "${QA_CLI_LOG:-}" ]]; then printf \'%s\\n\' "$0 $*" >> "$QA_CLI_LOG"; fi\n'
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
        'if [[ -n "${QA_CLI_LOG:-}" ]]; then printf \'%s\\n\' "LEGACY $*" >> "$QA_CLI_LOG"; fi\n'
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

ACME_NAME = "git-semver-v0.5.0-x86_64-unknown-linux-musl.tar.gz"
ACME_BLOB = make_rust_tar("v0.5.0", "7.0.0", "7.1.0", "minor")
FILES[f"/dl/acme/{ACME_NAME}"] = ACME_BLOB
FILES["/dl/acme/SHA256SUMS"] = f"{sha256_hex(ACME_BLOB)}  {ACME_NAME}\n".encode("utf-8")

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
        if self.path == "/repos/acme/custom-semver/releases/latest":
            self.send_json(200, {
                "tag_name": "v0.5.0",
                "assets": [
                    {"name": ACME_NAME, "browser_download_url": f"{base}/dl/acme/{ACME_NAME}"},
                    {"name": "SHA256SUMS", "browser_download_url": f"{base}/dl/acme/SHA256SUMS"},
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

python3 "$TMP_DIR/mock_github.py" "$MOCK_PORT_FILE" &
MOCK_PID=$!
MOCK_PORT="$(qa_wait_for_port_file "$MOCK_PORT_FILE")"
MOCK_URL="http://127.0.0.1:${MOCK_PORT}"

# Build clean consumer git repo template once
BASE_CONSUMER="$TMP_DIR/base-consumer"
mkdir -p "$BASE_CONSUMER/tools"
qa_init_git_repo "$BASE_CONSUMER"
write_consumer_files "$BASE_CONSUMER"
printf '.gradle/\n.git-semver/\nbuild/\ntools/\n' >"$BASE_CONSUMER/.gitignore"
echo "hello" >"$BASE_CONSUMER/README.md"
git -C "$BASE_CONSUMER" add .gitignore settings.gradle build.gradle README.md
git -C "$BASE_CONSUMER" commit -q -m "chore: initial commit"
git -C "$BASE_CONSUMER" tag v1.2.3

write_json_stub() {
  local stub_path="$1"
  local cli_log="$2"
  local current_json="$3"
  local next_json="$4"
  local tag_mode="${5:-annotated}"
  local current_rc="${6:-0}"
  local next_rc="${7:-0}"
  local tag_rc="${8:-0}"
  local tag_err="${9:-}"
  local dry_run_flag="${10:-false}"
  local override_tag_json="${11:-}"
  local has_override_tag_json="${12:-0}"
  mkdir -p "$(dirname "$stub_path")"
  cat >"$stub_path" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$cli_log"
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
  chmod +x "$stub_path"
}

case0_contract_surface() {
  local work="$TMP_DIR/cases/case0"
  local dir="$work/consumer"
  local cli_log="$work/cli.log"
  qa_clone_dir "$BASE_CONSUMER" "$dir"
  write_json_stub "$dir/tools/json-stub" "$cli_log" '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.3","bump":null}'
  local out
  out="$(qa_run_gradle "$dir" inspectContract -PgitSemver.binary="tools/json-stub")"
  echo "$out" | grep -q '^CONTRACT_SURFACE_OK=true$' || { echo "$out"; exit 1; }
}

case1a_semver_next_bumps() {
  local work="$TMP_DIR/cases/case1a"
  local dir="$work/consumer"
  local cli_log="$work/cli.log"
  local stub="$dir/tools/json-stub"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  : >"$cli_log"
  write_json_stub "$stub" "$cli_log" $'  {"version":"1.2.3","git_sha":"abc123"} \n' $'\n{"current":"1.2.3","next":"1.3.0","bump":"minor","extra":{"nested":true}}  '
  local out
  out="$(qa_run_gradle "$dir" semver nextSemver -PgitSemver.binary="tools/json-stub" -PdslStable=false)"
  echo "$out" | grep -q '^SEMVER_PROP_CURRENT=1\.2\.3$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^NEXT_PROP_CURRENT=1\.2\.3$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^NEXT_PROP_NEXT=1\.3\.0$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^NEXT_PROP_BUMP=minor$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^NEXT_PROP_BUMP_PRESENT=true$' || { echo "$out"; exit 1; }
  grep -q "^current --repo $dir --json$" "$cli_log" || { cat "$cli_log"; exit 1; }
  grep -q "^next --repo $dir --json$" "$cli_log" || { cat "$cli_log"; exit 1; }

  local bump_val
  for bump_val in major patch; do
    write_json_stub "$stub" "$cli_log" '{"version":"1.2.3"}' "{\"current\":\"1.2.3\",\"next\":\"2.0.0\",\"bump\":\"$bump_val\"}"
    out="$(qa_run_gradle "$dir" nextSemver -PgitSemver.binary="tools/json-stub")"
    echo "$out" | grep -q "^NEXT_PROP_BUMP=$bump_val$" || { echo "$out"; exit 1; }
    echo "$out" | grep -q '^NEXT_PROP_BUMP_PRESENT=true$' || { echo "$out"; exit 1; }
  done

  write_json_stub "$stub" "$cli_log" '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.3","bump":null}'
  out="$(qa_run_gradle "$dir" nextSemver -PgitSemver.binary="tools/json-stub")"
  echo "$out" | grep -q '^NEXT_PROP_CURRENT=1\.2\.3$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^NEXT_PROP_NEXT=1\.2\.3$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^NEXT_PROP_BUMP_PRESENT=false$' || { echo "$out"; exit 1; }
}

case1b_non_git_and_empty_git() {
  local work="$TMP_DIR/cases/case1b"
  local non_git="$work/non-git"
  local empty_git="$work/empty-git"
  local stub="$work/json-stub"
  local cli_log="$work/cli.log"
  mkdir -p "$non_git" "$empty_git"
  write_json_stub "$stub" "$cli_log" '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.3","bump":null}'

  write_consumer_files "$non_git"
  local out
  out="$(qa_run_gradle "$non_git" printVersion nextSemver -PgitSemver.binary="$stub" -PqaDefaultVersion=9.9.9 -PdslDefaultVersion=9.9.9)"
  echo "$out" | grep -q '^COMPUTED_VERSION=9\.9\.9$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^NEXT_PROP_NEXT=9\.9\.9$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^NEXT_PROP_BUMP_PRESENT=false$' || { echo "$out"; exit 1; }

  qa_init_git_repo "$empty_git"
  write_consumer_files "$empty_git"
  out="$(qa_run_gradle "$empty_git" printVersion nextSemver -PgitSemver.binary="$stub" -PdslDefaultVersion=8.8.8)"
  echo "$out" | grep -q '^COMPUTED_VERSION=8\.8\.8$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^NEXT_PROP_NEXT=8\.8\.8$' || { echo "$out"; exit 1; }
}

case2_computed_version_single_call() {
  local work="$TMP_DIR/cases/case2"
  local dir="$work/consumer"
  local cli_log="$work/cli.log"
  local stub="$dir/tools/json-stub"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  : >"$cli_log"
  write_json_stub "$stub" "$cli_log" '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.3","bump":null}'
  local out line_count
  out="$(qa_run_gradle "$dir" printVersion -PgitSemver.binary="tools/json-stub")"
  echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.3$' || { echo "$out"; exit 1; }
  line_count="$(wc -l < "$cli_log" | tr -d '[:space:]')"
  if [[ "$line_count" -ne 1 ]]; then
    echo "[acceptance] FAIL: Expected exactly 1 subprocess call for computedVersion, got $line_count:" >&2
    cat "$cli_log" >&2
    exit 1
  fi
  grep -q "^next --repo $dir --json$" "$cli_log" || { cat "$cli_log"; exit 1; }
  if grep -q "current" "$cli_log"; then
    echo "[acceptance] FAIL: computedVersion must NOT invoke current in Rust mode:" >&2
    cat "$cli_log" >&2
    exit 1
  fi

  write_json_stub "$stub" "$cli_log" '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.3","bump":"patch"}'
  out="$(qa_run_gradle "$dir" printVersion -PgitSemver.binary="tools/json-stub")"
  echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.3-SNAPSHOT$' || { echo "$out"; exit 1; }

  write_json_stub "$stub" "$cli_log" '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.4","bump":null}'
  out="$(qa_run_gradle "$dir" printVersion -PgitSemver.binary="tools/json-stub")"
  echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out"; exit 1; }

  write_json_stub "$stub" "$cli_log" '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.3","bump":null}'
  echo "dirty" >"$dir/untracked.txt"
  out="$(qa_run_gradle "$dir" printVersion -PgitSemver.binary="tools/json-stub" -PdslSnapshotSuffix=-DEV)"
  echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.3-DEV$' || { echo "$out"; exit 1; }
}

case3a_tag_semver_happy() {
  local work="$TMP_DIR/cases/case3a"
  local dir="$work/consumer"
  local cli_log="$work/cli.log"
  local stub="$dir/tools/json-stub"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  : >"$cli_log"
  write_json_stub "$stub" "$cli_log" '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.4","bump":"patch"}' "annotated"
  local out tag_obj_type
  out="$(qa_run_gradle "$dir" tagSemver -PgitSemver.binary="tools/json-stub")"
  echo "$out" | grep -q 'Tagged repository with:' || { echo "$out"; exit 1; }
  echo "$out" | grep -q 'v1\.2\.4' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^TAG_PROP_CREATED=v1\.2\.4$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^TAG_PROP_VERSION=1\.2\.4$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^TAG_PROP_KIND=annotated$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^TAG_PROP_DRY_RUN=false$' || { echo "$out"; exit 1; }
  grep -q "^tag --repo $dir --prefix v --json$" "$cli_log" || { cat "$cli_log"; exit 1; }
  tag_obj_type="$(git -C "$dir" cat-file -t refs/tags/v1.2.4)"
  if [[ "$tag_obj_type" != "tag" ]]; then
    echo "[acceptance] FAIL: Expected annotated tag object type 'tag', got '$tag_obj_type'" >&2
    exit 1
  fi

  : >"$cli_log"
  out="$(qa_run_gradle "$dir" tagSemver -PgitSemver.binary="tools/json-stub" -PdslPrefix=release-)"
  echo "$out" | grep -q '^TAG_PROP_CREATED=release-1\.2\.4$' || { echo "$out"; exit 1; }
  grep -q "^tag --repo $dir --prefix release- --json$" "$cli_log" || { cat "$cli_log"; exit 1; }
  [[ "$(git -C "$dir" cat-file -t refs/tags/release-1.2.4)" == "tag" ]] || exit 1

  : >"$cli_log"
  out="$(qa_run_gradle "$dir" tagSemver -PgitSemver.binary="tools/json-stub" -PdslPrefix=)"
  echo "$out" | grep -q '^TAG_PROP_CREATED=1\.2\.4$' || { echo "$out"; exit 1; }
  grep -q "^tag --repo $dir --prefix  --json$" "$cli_log" || { cat "$cli_log"; exit 1; }
  [[ "$(git -C "$dir" cat-file -t refs/tags/1.2.4)" == "tag" ]] || exit 1

  write_json_stub "$stub" "$cli_log" '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.4","bump":"patch"}' "lightweight" 0 0 0 "" "true" '{"tag":"dry-1.2.4","version":"1.2.4","dry_run":true,"kind":"lightweight"}'
  out="$(qa_run_gradle "$dir" tagSemver -PgitSemver.binary="tools/json-stub" -PdslPrefix=dry-)"
  echo "$out" | grep -q '^TAG_PROP_CREATED=dry-1\.2\.4$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^TAG_PROP_KIND=lightweight$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^TAG_PROP_DRY_RUN=true$' || { echo "$out"; exit 1; }
}

case3b_tag_semver_guardrails() {
  local work="$TMP_DIR/cases/case3b"
  local dir="$work/consumer"
  local cli_log="$work/cli.log"
  local stub="$dir/tools/json-stub"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  echo "dirty" >"$dir/dirty-tag.txt"
  : >"$cli_log"
  write_json_stub "$stub" "$cli_log" '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.4","bump":"patch"}' "annotated" 0 0 1 "error: working tree has uncommitted changes"
  if qa_run_gradle "$dir" tagSemver -PgitSemver.binary="tools/json-stub" -PdslPrefix=dirty- >"$work/guard-dirty.log" 2>&1; then
    cat "$work/guard-dirty.log"
    echo "[acceptance] FAIL: tagSemver should fail when git-semver tag rejects dirty tree" >&2
    exit 1
  fi
  grep -q 'Unable to tag repository' "$work/guard-dirty.log" || { cat "$work/guard-dirty.log"; exit 1; }
  grep -q "^tag --repo $dir --prefix dirty- --json$" "$cli_log" || { cat "$cli_log"; exit 1; }
  if git -C "$dir" rev-parse -q --verify refs/tags/dirty-1.2.4 >/dev/null 2>&1; then
    echo "[acceptance] FAIL: Tag dirty-1.2.4 should not exist" >&2
    exit 1
  fi
  rm -f "$dir/dirty-tag.txt"

  local guardrail_case name msg
  for guardrail_case in \
    "no-bump|error: no releasable commits found" \
    "dup-tag|error: tag v1.2.4 already exists" \
    "bad-prefix|error: invalid tag prefix"; do
    name="${guardrail_case%%|*}"
    msg="${guardrail_case#*|}"
    write_json_stub "$stub" "$cli_log" '{"version":"1.2.3"}' '{"current":"1.2.3","next":"1.2.3","bump":null}' "annotated" 0 0 1 "$msg"
    if qa_run_gradle "$dir" tagSemver -PgitSemver.binary="tools/json-stub" -PdslPrefix="guard-$name-" >"$work/guard-$name.log" 2>&1; then
      cat "$work/guard-$name.log"
      echo "[acceptance] FAIL: Guardrail $name should fail" >&2
      exit 1
    fi
    grep -q 'Unable to tag repository' "$work/guard-$name.log" || { cat "$work/guard-$name.log"; exit 1; }
    if git -C "$dir" rev-parse -q --verify "refs/tags/guard-$name-1.2.3" >/dev/null 2>&1; then
      echo "[acceptance] FAIL: Tag guard-$name-1.2.3 should not exist" >&2
      exit 1
    fi
  done
}

case4_assert_strict_json_rejection() {
  local label="$1"
  local cur_payload="$2"
  local nxt_payload="$3"
  local tag_payload="$4"
  local cur_rc="${5:-0}"
  local nxt_rc="${6:-0}"
  local tag_rc="${7:-0}"

  local work="$TMP_DIR/cases/case4-$label"
  local dir="$work/consumer"
  local cli_log="$work/cli.log"
  local stub="$dir/tools/json-stub"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  write_json_stub "$stub" "$cli_log" "$cur_payload" "$nxt_payload" "annotated" "$cur_rc" "$nxt_rc" "$tag_rc" "error: simulated failure" "false" "$tag_payload" "1"

  if qa_run_gradle "$dir" semver -PgitSemver.binary="tools/json-stub" >"$work/err-cur.log" 2>&1; then
    cat "$work/err-cur.log"
    echo "[acceptance] FAIL ($label): semver unexpectedly succeeded" >&2
    exit 1
  fi
  grep -q 'Unable to run git-semver' "$work/err-cur.log" || {
    cat "$work/err-cur.log"
    echo "[acceptance] FAIL ($label): semver missing 'Unable to run git-semver'" >&2
    exit 1
  }

  if qa_run_gradle "$dir" nextSemver -PgitSemver.binary="tools/json-stub" >"$work/err-nxt.log" 2>&1; then
    cat "$work/err-nxt.log"
    echo "[acceptance] FAIL ($label): nextSemver unexpectedly succeeded" >&2
    exit 1
  fi
  grep -q 'Unable to run git-semver' "$work/err-nxt.log" || {
    cat "$work/err-nxt.log"
    echo "[acceptance] FAIL ($label): nextSemver missing 'Unable to run git-semver'" >&2
    exit 1
  }

  local out
  out="$(qa_run_gradle "$dir" printVersion -PgitSemver.binary="tools/json-stub")"
  echo "$out" | grep -q '^COMPUTED_VERSION=0\.0\.0-LATEST-FAILED$' || {
    echo "$out"
    echo "[acceptance] FAIL ($label): computedVersion did not return 0.0.0-LATEST-FAILED" >&2
    exit 1
  }

  if qa_run_gradle "$dir" tagSemver -PgitSemver.binary="tools/json-stub" -PdslPrefix="bad-$label-" >"$work/err-tag.log" 2>&1; then
    cat "$work/err-tag.log"
    echo "[acceptance] FAIL ($label): tagSemver unexpectedly succeeded" >&2
    exit 1
  fi
  grep -q 'Unable to tag repository' "$work/err-tag.log" || {
    cat "$work/err-tag.log"
    echo "[acceptance] FAIL ($label): tagSemver missing 'Unable to tag repository'" >&2
    exit 1
  }
}

case5_legacy_repository_rejected() {
  local work="$TMP_DIR/cases/case5"
  local dir="$work/consumer"
  local loc_main="$work/loc-main"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  local legacy_local="$dir/tools/legacy-local"
  cat >"$legacy_local" <<EOF
#!/usr/bin/env bash
touch "$work/legacy_local_executed"
if [[ "\${1:-}" == "latest" ]]; then
  printf '6.10.0'
elif [[ "\${1:-}" == "next" ]]; then
  printf '6.10.2'
fi
EOF
  chmod +x "$legacy_local"

  local out
  if out="$(GIT_SEMVER_REPOSITORY="PSanetra/git-semver" qa_run_gradle "$dir" printVersion -PgitSemver.location="$loc_main" -PgitSemver.apiBaseUrl="$MOCK_URL" 2>&1)"; then
    echo "$out"
    echo "[acceptance] FAIL: PSanetra/git-semver should fail fast in computedVersion" >&2
    exit 1
  fi
  echo "$out" | grep -q 'PSanetra/git-semver' || { echo "$out"; exit 1; }
  echo "$out" | grep -q 'boxheed/git-semver' || { echo "$out"; exit 1; }

  local task
  for task in semver nextSemver tagSemver; do
    if out="$(qa_run_gradle "$dir" "$task" -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.binary="tools/legacy-local" -PdslPrefix=leg- 2>&1)"; then
      echo "$out"
      echo "[acceptance] FAIL: $task should fail fast for PSanetra/git-semver even with binary override" >&2
      exit 1
    fi
    echo "$out" | grep -q 'PSanetra/git-semver' || { echo "$out"; exit 1; }
  done
  [[ ! -e "$work/legacy_local_executed" ]] || {
    echo "[acceptance] FAIL: legacy-local binary was executed despite PSanetra/git-semver rejection" >&2
    exit 1
  }
  if git -C "$dir" rev-parse -q --verify refs/tags/leg-6.10.2 >/dev/null 2>&1; then
    echo "[acceptance] FAIL: Lightweight tag leg-6.10.2 must not be created" >&2
    exit 1
  fi
}

case6_configuration_cache() {
  local work="$TMP_DIR/cases/case6"
  local cc_dir="$work/cc-consumer"
  local cc_guh="$work/gradle-home"
  qa_init_slot_gradle_home "$cc_guh" "$QA_BASE_GRADLE_USER_HOME"
  export QA_PINNED_GRADLE_USER_HOME="$cc_guh"
  mkdir -p "$cc_dir"
  qa_init_git_repo "$cc_dir"
  write_consumer_files "$cc_dir"
  printf '.gradle/\n.git-semver/\nbuild/\n' >"$cc_dir/.gitignore"
  echo "cc" >"$cc_dir/README.md"
  git -C "$cc_dir" add .gitignore settings.gradle build.gradle README.md
  git -C "$cc_dir" commit -q -m "chore: initial commit"
  git -C "$cc_dir" tag v1.0.0

  local cc_loc="$work/cc-loc"
  local cc_loc_alt="$work/cc-loc-alt"
  local cc_bin_1="$work/cc-bin-1"
  local cc_bin_2="$work/cc-bin-2"
  printf '#!/usr/bin/env bash\nif [[ "${1:-}" == "current" ]]; then printf '\''{"version":"5.0.0"}'\''; else printf '\''{"current":"5.0.0","next":"5.0.0","bump":null}'\''; fi\n' >"$cc_bin_1"
  printf '#!/usr/bin/env bash\nif [[ "${1:-}" == "current" ]]; then printf '\''{"version":"6.0.0"}'\''; else printf '\''{"current":"6.0.0","next":"6.1.0","bump":"minor"}'\''; fi\n' >"$cc_bin_2"
  chmod +x "$cc_bin_1" "$cc_bin_2"

  local out1 out2 out3 out4 out5 out6 out7
  out1="$(qa_run_gradle "$cc_dir" printVersion semver nextSemver --configuration-cache -PgitSemver.location="$cc_loc" -PgitSemver.apiBaseUrl="$MOCK_URL")"
  echo "$out1" | grep -q '^COMPUTED_VERSION=1\.3\.0-SNAPSHOT$' || { echo "$out1"; exit 1; }
  echo "$out1" | grep -q '^SEMVER_PROP_CURRENT=1\.2\.3$' || { echo "$out1"; exit 1; }
  echo "$out1" | grep -q '^NEXT_PROP_BUMP=minor$' || { echo "$out1"; exit 1; }
  echo "$out1" | grep -q 'Configuration cache entry stored\.' || { echo "$out1"; exit 1; }

  out2="$(qa_run_gradle "$cc_dir" printVersion semver nextSemver --configuration-cache -PgitSemver.location="$cc_loc" -PgitSemver.apiBaseUrl="$MOCK_URL")"
  echo "$out2" | grep -q '^COMPUTED_VERSION=1\.3\.0-SNAPSHOT$' || { echo "$out2"; exit 1; }
  echo "$out2" | grep -q 'Reusing configuration cache\.' || { echo "$out2"; exit 1; }

  out3="$(qa_run_gradle "$cc_dir" printVersion --configuration-cache -PgitSemver.location="$cc_loc" -PgitSemver.apiBaseUrl="$MOCK_URL" -PgitSemver.repository="acme/custom-semver")"
  echo "$out3" | grep -q '^COMPUTED_VERSION=7\.1\.0-SNAPSHOT$' || { echo "$out3"; exit 1; }
  echo "$out3" | grep -q 'Configuration cache entry stored\.' || { echo "$out3"; exit 1; }

  out4="$(qa_run_gradle "$cc_dir" printVersion --configuration-cache -PgitSemver.location="$cc_loc" -PgitSemver.apiBaseUrl="$MOCK_URL" -PgitSemver.version=v0.2.0)"
  echo "$out4" | grep -q '^COMPUTED_VERSION=1\.3\.0-SNAPSHOT$' || { echo "$out4"; exit 1; }
  echo "$out4" | grep -q 'Configuration cache entry stored\.' || { echo "$out4"; exit 1; }

  out5="$(GIT_SEMVER_API_BASE_URL="$MOCK_URL/alt" qa_run_gradle "$cc_dir" printVersion --configuration-cache -PgitSemver.location="$cc_loc_alt")"
  echo "$out5" | grep -q '^COMPUTED_VERSION=44\.0\.0$' || { echo "$out5"; exit 1; }
  echo "$out5" | grep -q 'Configuration cache entry stored\.' || { echo "$out5"; exit 1; }

  out6="$(qa_run_gradle "$cc_dir" printVersion nextSemver --configuration-cache -PgitSemver.binary="$cc_bin_1")"
  echo "$out6" | grep -q '^COMPUTED_VERSION=5\.0\.0$' || { echo "$out6"; exit 1; }
  echo "$out6" | grep -q 'Configuration cache entry stored\.' || { echo "$out6"; exit 1; }

  out7="$(qa_run_gradle "$cc_dir" printVersion nextSemver --configuration-cache -PdslBinary="$cc_bin_2")"
  echo "$out7" | grep -q '^COMPUTED_VERSION=6\.1\.0-SNAPSHOT$' || { echo "$out7"; exit 1; }
  echo "$out7" | grep -q '^NEXT_PROP_BUMP=minor$' || { echo "$out7"; exit 1; }
  echo "$out7" | grep -q 'Configuration cache entry stored\.' || { echo "$out7"; exit 1; }
}

echo "[acceptance] Running wo004_semver_json_contract cases in parallel..."
qa_batch_init "$TMP_DIR/batch-logs"
qa_batch_submit "case0-contract-surface"      case0_contract_surface
qa_batch_submit "case1a-semver-next-bumps"    case1a_semver_next_bumps
qa_batch_submit "case1b-non-git-empty-git"    case1b_non_git_and_empty_git
qa_batch_submit "case2-computed-single-call"  case2_computed_version_single_call
qa_batch_submit "case3a-tag-semver-happy"     case3a_tag_semver_happy
qa_batch_submit "case3b-tag-semver-guardrails" case3b_tag_semver_guardrails
qa_batch_submit "case4-plain-text"            case4_assert_strict_json_rejection "plain-text"       "1.2.3"                        "1.2.4"                                             "v1.2.4"
qa_batch_submit "case4-malformed-json"        case4_assert_strict_json_rejection "malformed-json"   "{bad-json"                    "{bad-json"                                         "{bad-json"
qa_batch_submit "case4-empty-stdout"          case4_assert_strict_json_rejection "empty-stdout"     ""                             ""                                                  ""
qa_batch_submit "case4-whitespace-only"       case4_assert_strict_json_rejection "whitespace-only"  $'   \n\t '                    $'   \n\t '                                         $'   \n\t '
qa_batch_submit "case4-array-root"            case4_assert_strict_json_rejection "array-root"       '["1.2.3"]'                    '["1.2.4"]'                                         '["v1.2.4"]'
qa_batch_submit "case4-string-root"           case4_assert_strict_json_rejection "string-root"      '"1.2.3"'                      '"1.2.4"'                                           '"v1.2.4"'
qa_batch_submit "case4-missing-key"           case4_assert_strict_json_rejection "missing-key"      '{"ver":"1.2.3"}'              '{"current":"1.2.3","next":"1.2.4"}'                '{"tag":"v1.2.4","version":"1.2.4","dry_run":false}'
qa_batch_submit "case4-blank-field"           case4_assert_strict_json_rejection "blank-field"      '{"version":"   "}'            '{"current":"","next":"1.2.4","bump":"patch"}'      '{"tag":"v1.2.4","version":" ","dry_run":false,"kind":"annotated"}'
qa_batch_submit "case4-invalid-enum"          case4_assert_strict_json_rejection "invalid-enum"     '{"version":123}'              '{"current":"1.2.3","next":"1.2.4","bump":"pre"}'   '{"tag":"v1.2.4","version":"1.2.4","dry_run":false,"kind":"signed"}'
qa_batch_submit "case4-wrong-type"            case4_assert_strict_json_rejection "wrong-type"       '{"version":true}'             '{"current":"1.2.3","next":"1.2.4","bump":42}'      '{"tag":"v1.2.4","version":"1.2.4","dry_run":"false","kind":"annotated"}'
qa_batch_submit "case4-trailing-garbage"      case4_assert_strict_json_rejection "trailing-garbage" '{"version":"1.2.3"}garbage'   '{"current":"1.2.3","next":"1.2.4","bump":null}xyz' '{"tag":"v1.2.4","version":"1.2.4","dry_run":false,"kind":"annotated"}{}'
qa_batch_submit "case4-nonzero-exit"          case4_assert_strict_json_rejection "nonzero-exit"     '{"version":"1.2.3"}'          '{"current":"1.2.3","next":"1.2.4","bump":"patch"}' '{"tag":"v1.2.4","version":"1.2.4","dry_run":false,"kind":"annotated"}' 2 2 2
qa_batch_submit "case5-legacy-rejected"       case5_legacy_repository_rejected
qa_batch_submit "case6-configuration-cache"   case6_configuration_cache
qa_batch_wait

echo "[acceptance] wo004_semver_json_contract passed"
