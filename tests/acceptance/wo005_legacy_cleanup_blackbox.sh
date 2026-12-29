#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/tests/acceptance/lib/common.sh"

qa_unset_git_env
qa_detect_platform

TMP_DIR="$(mktemp -d /tmp/wo005-blackbox-XXXXXX)"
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

MOCK_LOG="$TMP_DIR/mock-requests.log"
MOCK_PORT_FILE="$TMP_DIR/mock-port"
: >"$MOCK_LOG"

echo "[acceptance] Starting local mock GitHub Releases server for WO-005"
cat >"$TMP_DIR/mock_wo005.py" <<'PY'
import hashlib
import io
import json
import sys
import tarfile
import threading
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

os_id, arch_id, log_path, port_file = sys.argv[1:5]
LOG_LOCK = threading.Lock()

def sha256_hex(data):
    return hashlib.sha256(data).hexdigest()

def rust_script(cur_ver, nxt_ver, bump="patch"):
    bump_json = "null" if bump is None else f'"{bump}"'
    return (
        "#!/usr/bin/env bash\n"
        'if [[ -n "${QA_CLI_LOG:-}" ]]; then printf \'%s\\n\' "$*" >> "$QA_CLI_LOG"; fi\n'
        "cmd=\"${1:-}\"\n"
        "shift || true\n"
        "has_json=0; repo_dir=\"\"; prefix=\"\"\n"
        "while [[ $# -gt 0 ]]; do\n"
        "  case \"$1\" in\n"
        "    -w|--stable=*|--legacy-flag) echo \"ERROR: forbidden flag $1\" >&2; exit 8 ;;\n"
        "    --json) has_json=1; shift ;;\n"
        "    --repo) repo_dir=\"${2:-}\"; shift 2 ;;\n"
        "    --prefix) prefix=\"${2:-}\"; shift 2 ;;\n"
        "    *) shift ;;\n"
        "  esac\n"
        "done\n"
        "if [[ \"$has_json\" -ne 1 ]]; then exit 9; fi\n"
        "if [[ \"$cmd\" == \"current\" ]]; then\n"
        f"  printf '{{\"version\":\"%s\"}}\\n' '{cur_ver}'\n"
        "elif [[ \"$cmd\" == \"next\" ]]; then\n"
        f"  printf '{{\"current\":\"%s\",\"next\":\"%s\",\"bump\":{bump_json}}}\\n' '{cur_ver}' '{nxt_ver}'\n"
        "elif [[ \"$cmd\" == \"tag\" ]]; then\n"
        f"  full_tag=\"${{prefix}}{nxt_ver}\"\n"
        "  git -C \"$repo_dir\" tag -a \"$full_tag\" -m \"Release $full_tag\"\n"
        f"  printf '{{\"tag\":\"%s\",\"version\":\"%s\",\"dry_run\":false,\"kind\":\"annotated\"}}\\n' \"$full_tag\" '{nxt_ver}'\n"
        "else\n"
        "  exit 9\n"
        "fi\n"
    ).encode("utf-8")

def make_targz(top_dir, script_bytes):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tf:
        path = f"{top_dir}/git-semver" if top_dir else "git-semver"
        ti = tarfile.TarInfo(path)
        ti.size = len(script_bytes)
        ti.mode = 0o755
        tf.addfile(ti, io.BytesIO(script_bytes))
    return buf.getvalue()

def make_zip(top_dir, exe_bytes):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, mode="w", compression=zipfile.ZIP_DEFLATED) as zf:
        zi = zipfile.ZipInfo(f"{top_dir}/git-semver.exe")
        zi.external_attr = 0o755 << 16
        zf.writestr(zi, exe_bytes)
    return buf.getvalue()

RUST_TARGET = {
    ("linux", "amd64"): "x86_64-unknown-linux-musl",
    ("linux", "arm64"): "aarch64-unknown-linux-gnu",
    ("darwin", "amd64"): "x86_64-apple-darwin",
    ("darwin", "arm64"): "aarch64-apple-darwin",
}[(os_id, arch_id)]

FILES = {}
def reg(dl_path, data):
    FILES[dl_path] = data
    return sha256_hex(data)

BOX_NAME = f"git-semver-v0.2.0-{RUST_TARGET}.tar.gz"
BOX_SHA = reg(f"/dl/box/{BOX_NAME}", make_targz("box", rust_script("1.2.3", "1.2.4", "patch")))
FILES["/dl/box/SHA256SUMS"] = f"{BOX_SHA}  {BOX_NAME}\n".encode("utf-8")

BOX_ALT_NAME = f"git-semver-v0.9.0-{RUST_TARGET}.tar.gz"
BOX_ALT_SHA = reg(f"/dl/box-alt/{BOX_ALT_NAME}", make_targz("box-alt", rust_script("9.0.0", "9.0.0", None)))
FILES["/dl/box-alt/SHA256SUMS"] = f"{BOX_ALT_SHA}  {BOX_ALT_NAME}\n".encode("utf-8")

ACME_TGZ_NAME = f"git-semver-v0.4.0-{RUST_TARGET}.tgz"
ACME_TGZ_SHA = reg(f"/dl/acme/{ACME_TGZ_NAME}", make_targz("acme", rust_script("4.0.0", "4.0.0", None)))
ACME_WIN_NAME = "git-semver-v0.4.0-x86_64-pc-windows-msvc.zip"
ACME_WIN_SHA = reg(f"/dl/acme/{ACME_WIN_NAME}", make_zip("acme-win", b"MZ-stub"))
FILES["/dl/acme/SHA256SUMS"] = (
    f"{ACME_TGZ_SHA}  {ACME_TGZ_NAME}\n"
    f"{ACME_WIN_SHA}  {ACME_WIN_NAME}\n"
).encode("utf-8")

NO_SUMS_NAME = f"git-semver-v0.5.0-{RUST_TARGET}.tar.gz"
NO_SUMS_SHA = reg(f"/dl/nosums/{NO_SUMS_NAME}", make_targz("nosums", rust_script("5.0.0", "5.0.0", None)))

BAD_SUMS_NAME = f"git-semver-v0.5.1-{RUST_TARGET}.tar.gz"
reg(f"/dl/badsums/{BAD_SUMS_NAME}", make_targz("badsums", rust_script("5.1.0", "5.1.0", None)))
FILES["/dl/badsums/SHA256SUMS"] = f"{'0'*64}  {BAD_SUMS_NAME}\n".encode("utf-8")

MAL_SUMS_NAME = f"git-semver-v0.5.2-{RUST_TARGET}.tar.gz"
reg(f"/dl/malsums/{MAL_SUMS_NAME}", make_targz("malsums", rust_script("5.2.0", "5.2.0", None)))
FILES["/dl/malsums/SHA256SUMS"] = b"corrupt-manifest-line\n"

LEG_ASSET_NAME = f"git-semver_v6.10.0_{os_id}_{arch_id}.tgz"
LEG_ASSET_SHA = reg(f"/dl/legasset/{LEG_ASSET_NAME}", make_targz("", rust_script("6.10.0", "6.10.0", None)))
FILES["/dl/legasset/SHA256SUMS"] = f"{LEG_ASSET_SHA}  {LEG_ASSET_NAME}\n".encode("utf-8")

class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        with LOG_LOCK:
            with open(log_path, "a", encoding="utf-8") as fh:
                fh.write(f"{self.command} {self.path}\n")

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
            self.send_json(200, {
                "tag_name": "v0.2.0",
                "assets": [
                    {"name": BOX_NAME, "browser_download_url": f"{base}/dl/box/{BOX_NAME}", "digest": f"sha256:{BOX_SHA}"},
                    {"name": "SHA256SUMS", "browser_download_url": f"{base}/dl/box/SHA256SUMS"},
                ],
            })
            return

        if self.path == "/alt/repos/boxheed/git-semver/releases/latest":
            self.send_json(200, {
                "tag_name": "v0.9.0",
                "assets": [
                    {"name": BOX_ALT_NAME, "browser_download_url": f"{base}/dl/box-alt/{BOX_ALT_NAME}"},
                    {"name": "SHA256SUMS", "browser_download_url": f"{base}/dl/box-alt/SHA256SUMS"},
                ],
            })
            return

        if self.path in ("/repos/acme/custom-semver/releases/latest", "/repos/acme/custom-semver/releases/tags/v0.4.0"):
            self.send_json(200, {
                "tag_name": "v0.4.0",
                "assets": [
                    {"name": ACME_TGZ_NAME, "browser_download_url": f"{base}/dl/acme/{ACME_TGZ_NAME}"},
                    {"name": ACME_WIN_NAME, "browser_download_url": f"{base}/dl/acme/{ACME_WIN_NAME}"},
                    {"name": "SHA256SUMS", "browser_download_url": f"{base}/dl/acme/SHA256SUMS"},
                ],
            })
            return

        if self.path == "/repos/acme/custom-semver/releases/tags/v0.5.0-nosums":
            self.send_json(200, {
                "tag_name": "v0.5.0-nosums",
                "assets": [
                    {"name": NO_SUMS_NAME, "browser_download_url": f"{base}/dl/nosums/{NO_SUMS_NAME}", "digest": f"sha256:{NO_SUMS_SHA}"},
                ],
            })
            return

        if self.path == "/repos/acme/custom-semver/releases/tags/v0.5.1-badsums":
            self.send_json(200, {
                "tag_name": "v0.5.1-badsums",
                "assets": [
                    {"name": BAD_SUMS_NAME, "browser_download_url": f"{base}/dl/badsums/{BAD_SUMS_NAME}"},
                    {"name": "SHA256SUMS", "browser_download_url": f"{base}/dl/badsums/SHA256SUMS"},
                ],
            })
            return

        if self.path == "/repos/acme/custom-semver/releases/tags/v0.5.2-malsums":
            self.send_json(200, {
                "tag_name": "v0.5.2-malsums",
                "assets": [
                    {"name": MAL_SUMS_NAME, "browser_download_url": f"{base}/dl/malsums/{MAL_SUMS_NAME}"},
                    {"name": "SHA256SUMS", "browser_download_url": f"{base}/dl/malsums/SHA256SUMS"},
                ],
            })
            return

        if self.path in (
            "/repos/acme/custom-semver/releases/tags/v6.10.0-legacy-asset",
            "/repos/boxheed/git-semver/releases/tags/v6.10.0-legacy-asset",
        ):
            self.send_json(200, {
                "tag_name": "v6.10.0-legacy-asset",
                "assets": [
                    {"name": LEG_ASSET_NAME, "browser_download_url": f"{base}/dl/legasset/{LEG_ASSET_NAME}", "digest": f"sha256:{LEG_ASSET_SHA}"},
                    {"name": "SHA256SUMS", "browser_download_url": f"{base}/dl/legasset/SHA256SUMS"},
                ],
            })
            return

        self.send_json(404, {"message": "Not Found"})

server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(port_file, "w", encoding="utf-8") as fh:
    fh.write(str(server.server_port))
server.serve_forever()
PY

python3 "$TMP_DIR/mock_wo005.py" "$OS_ID" "$ARCH_ID" "$MOCK_LOG" "$MOCK_PORT_FILE" &
MOCK_PID=$!
MOCK_PORT="$(qa_wait_for_port_file "$MOCK_PORT_FILE")"
MOCK_URL="http://127.0.0.1:${MOCK_PORT}"

write_consumer_files() {
  local dir="$1"
  local eval_mode="${2:-computed}"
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
rootProject.name = 'wo005-qa-consumer'
EOF
  cat >"$dir/build.gradle" <<EOF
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
    if (providers.gradleProperty('dslOs').present) {
        os = providers.gradleProperty('dslOs').get()
    }
    if (providers.gradleProperty('dslArch').present) {
        arch = providers.gradleProperty('dslArch').get()
    }
    if (providers.gradleProperty('dslDefaultVersion').present) {
        defaultVersion = providers.gradleProperty('dslDefaultVersion').get()
    }
    if (providers.gradleProperty('dslStable').present) {
        stable = providers.gradleProperty('dslStable').get().toBoolean()
    }
    if (providers.gradleProperty('dslFlags').present) {
        flags = providers.gradleProperty('dslFlags').get()
    }
}
EOF
  if [[ "$eval_mode" == "computed" ]]; then
    printf '\nversion = gitSemver.computedVersion.get()\n' >>"$dir/build.gradle"
  elif [[ "$eval_mode" == "resolve" ]]; then
    printf '\nversion = gitSemver.resolve\n' >>"$dir/build.gradle"
  fi
  cat >>"$dir/build.gradle" <<'EOF'

tasks.register('printVersion') {
    def computedVer = gitSemver.computedVersion
    def projVer = project.version.toString()
    doLast {
        println "PROJECT_VERSION=${projVer}"
        println "COMPUTED_VERSION=${computedVer.get()}"
    }
}
EOF
}

BASE_CONSUMER="$TMP_DIR/base-consumer"
mkdir -p "$BASE_CONSUMER"
qa_init_git_repo "$BASE_CONSUMER"
write_consumer_files "$BASE_CONSUMER" "computed"
printf '.gradle/\n.git-semver/\nbuild/\ntools/\n' >"$BASE_CONSUMER/.gitignore"
echo "hello" >"$BASE_CONSUMER/README.md"
git -C "$BASE_CONSUMER" add .gitignore settings.gradle build.gradle README.md
git -C "$BASE_CONSUMER" commit -q -m "chore: initial commit"
git -C "$BASE_CONSUMER" tag v1.2.3

case0_readme_and_dependencies() {
  local work="$TMP_DIR/cases/case0"
  local repo_copy="$work/repo"
  qa_copy_repo "$REPO_ROOT" "$repo_copy"

  python3 - "$REPO_ROOT/README.md" "$M2_REPO/com/fizzpod/gradle-git-semver-plugin/9.9.9-qa-SNAPSHOT/gradle-git-semver-plugin-9.9.9-qa-SNAPSHOT.pom" <<'PY'
import sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    readme = fh.read()
for token in ["boxheed/git-semver", "PSanetra/git-semver", "SHA256SUMS", "stable", "flags", "resolve", "Deprecated"]:
    assert token in readme, f"README.md missing token: {token}"
for legacy_doc in ["latest -w", "--stable=false"]:
    assert legacy_doc not in readme, f"README.md still contains legacy fallback snippet: {legacy_doc}"

with open(sys.argv[2], "r", encoding="utf-8") as fh:
    pom = fh.read()
for forbidden in ["jarchivelib", "json-path", "json-smart"]:
    assert forbidden not in pom, f"Published POM still references removed dependency: {forbidden}"
for required in ["commons-compress", "commons-lang3"]:
    assert required in pom, f"Published POM missing required dependency: {required}"
PY

  local deps_rt deps_test
  deps_rt="$(qa_run_gradle_base "$repo_copy" :buildSrc:dependencies --configuration runtimeClasspath)"
  deps_test="$(qa_run_gradle_base "$repo_copy" :buildSrc:dependencies --configuration testRuntimeClasspath)"
  for forbidden in "org.rauschig:jarchivelib" "com.jayway.jsonpath:json-path" "net.minidev:json-smart"; do
    if echo "$deps_rt" | grep -q "$forbidden" || echo "$deps_test" | grep -q "$forbidden"; then
      echo "[acceptance] FAIL: Resolved classpath still contains removed dependency: $forbidden" >&2
      exit 1
    fi
  done
  for required in "org.apache.commons:commons-compress" "org.apache.commons:commons-lang3"; do
    echo "$deps_rt" | grep -q "$required" || { echo "$deps_rt"; echo "Missing $required in runtimeClasspath" >&2; exit 1; }
    echo "$deps_test" | grep -q "$required" || { echo "$deps_test"; echo "Missing $required in testRuntimeClasspath" >&2; exit 1; }
  done
}

case1_clean_default_no_warnings() {
  local work="$TMP_DIR/cases/case1"
  local dir="$work/consumer"
  local loc="$work/loc"
  local cli_log="$work/cli.log"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  # Pre-populate psanetra__git-semver cache; must be ignored and untouched
  local ps_bin="$loc/psanetra__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v6.10.0_${OS_ID}_${ARCH_ID}"
  mkdir -p "$(dirname "$ps_bin")"
  printf '#!/usr/bin/env bash\ntouch "%s/ps_exec"\necho "99.99.99"\n' "$work" >"$ps_bin"
  chmod +x "$ps_bin"
  printf '{"schemaVersion":1,"repository":"PSanetra/git-semver","sourceKey":"psanetra__git-semver","version":"v6.10.0","os":"%s","arch":"%s","binaryName":"%s","binarySha256":"0000"}\n' \
    "$OS_ID" "$ARCH_ID" "$(basename "$ps_bin")" >"${ps_bin}.meta.json"

  local out
  out="$(QA_CLI_LOG="$cli_log" qa_run_gradle "$dir" installSemver semver nextSemver tagSemver printVersion -PgitSemver.location="$loc" -PgitSemver.apiBaseUrl="$MOCK_URL" 2>&1)"
  echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out"; exit 1; }
  if echo "$out" | grep -qiE 'deprecated|gitSemver\.stable|gitSemver\.flags|gitSemver\.resolve'; then
    echo "[acceptance] FAIL: Clean default build emitted unexpected deprecation warning:" >&2
    echo "$out" >&2
    exit 1
  fi
  [[ ! -e "$work/ps_exec" ]] || { echo "[acceptance] FAIL: Pre-existing psanetra cache executed!" >&2; exit 1; }
  [[ -f "$ps_bin" ]] || { echo "[acceptance] FAIL: Pre-existing psanetra cache deleted!" >&2; exit 1; }
  [[ -x "$loc/boxheed__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v0.2.0_${OS_ID}_${ARCH_ID}" ]] || { echo "Missing boxheed cache" >&2; exit 1; }
  [[ "$(git -C "$dir" cat-file -t refs/tags/v1.2.4)" == "tag" ]] || { echo "Expected annotated tag v1.2.4" >&2; exit 1; }
}

case2_psanetra_rejection_all_entrypoints() {
  local work="$TMP_DIR/cases/case2"
  local dir="$work/consumer"
  local loc="$work/loc"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  local stub="$work/stub-bin"
  printf '#!/usr/bin/env bash\ntouch "%s/stub_exec"\nprintf '\''{"version":"1.2.3"}'\''\n' "$work" >"$stub"
  chmod +x "$stub"

  local ps_bin="$loc/psanetra__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v6.10.0_${OS_ID}_${ARCH_ID}"
  mkdir -p "$(dirname "$ps_bin")"
  printf '#!/usr/bin/env bash\ntouch "%s/ps_exec"\necho "6.10.0"\n' "$work" >"$ps_bin"
  chmod +x "$ps_bin"

  local variant out task
  for variant in \
    "PSanetra/git-semver" \
    "psanetra/git-semver" \
    "PSANETRA/GIT-SEMVER" \
    "https://github.com/PSanetra/git-semver.git" \
    "https://github.com/psanetra/git-semver"; do
    for task in installSemver installAllSemvers semver nextSemver tagSemver printVersion; do
      if out="$(qa_run_gradle "$dir" "$task" -PgitSemver.repository="$variant" -PgitSemver.location="$loc" -PgitSemver.apiBaseUrl="$MOCK_URL" 2>&1)"; then
        echo "$out"
        echo "[acceptance] FAIL: $task unexpectedly succeeded for '$variant'" >&2
        exit 1
      fi
      echo "$out" | grep -q 'PSanetra/git-semver' || { echo "$out"; exit 1; }
      echo "$out" | grep -q 'boxheed/git-semver' || { echo "$out"; exit 1; }
    done
  done

  # Override channels + binary override + non-git + empty-git adversarial checks
  if out="$(GIT_SEMVER_REPOSITORY="https://github.com/PSanetra/git-semver.git" qa_run_gradle "$dir" semver -PgitSemver.binary="$stub" 2>&1)"; then
    echo "$out"; exit 1
  fi
  echo "$out" | grep -q 'PSanetra/git-semver' || { echo "$out"; exit 1; }

  if out="$(qa_run_gradle "$dir" printVersion -PdslRepo="PSanetra/git-semver" -PdslBinary="$stub" 2>&1)"; then
    echo "$out"; exit 1
  fi
  echo "$out" | grep -q 'PSanetra/git-semver' || { echo "$out"; exit 1; }

  local non_git="$work/non-git" empty_git="$work/empty-git"
  mkdir -p "$non_git" "$empty_git"
  write_consumer_files "$non_git" "computed"
  qa_init_git_repo "$empty_git"
  write_consumer_files "$empty_git" "computed"

  if out="$(qa_run_gradle "$non_git" printVersion -PgitSemver.repository="PSanetra/git-semver" -PdslDefaultVersion=9.9.9 2>&1)"; then
    echo "$out"; echo "[acceptance] FAIL: non-git dir should fail fast for PSanetra/git-semver" >&2; exit 1
  fi
  echo "$out" | grep -q 'PSanetra/git-semver' || { echo "$out"; exit 1; }

  if out="$(qa_run_gradle "$empty_git" printVersion -PgitSemver.repository="PSanetra/git-semver" -PdslDefaultVersion=8.8.8 2>&1)"; then
    echo "$out"; echo "[acceptance] FAIL: empty-git dir should fail fast for PSanetra/git-semver" >&2; exit 1
  fi
  echo "$out" | grep -q 'PSanetra/git-semver' || { echo "$out"; exit 1; }

  [[ ! -e "$work/stub_exec" && ! -e "$work/ps_exec" ]] || { echo "FAIL: Forbidden binary execution occurred" >&2; exit 1; }
  if grep -qi 'psanetra' "$MOCK_LOG"; then
    echo "[acceptance] FAIL: HTTP calls made for rejected PSanetra/git-semver" >&2
    grep -i 'psanetra' "$MOCK_LOG" >&2
    exit 1
  fi
}

case3_unrelated_tasks_succeed_with_psanetra() {
  local work="$TMP_DIR/cases/case3"
  local dir="$work/consumer"
  mkdir -p "$dir"
  qa_init_git_repo "$dir"
  write_consumer_files "$dir" "none"
  printf '.gradle/\n.git-semver/\nbuild/\n' >"$dir/.gitignore"
  git -C "$dir" add .gitignore settings.gradle build.gradle
  git -C "$dir" commit -q -m "chore: init"

  local out
  out="$(qa_run_gradle "$dir" help gitStatus -PdslRepo="PSanetra/git-semver")"
  echo "$out" | grep -q 'No Changes' || { echo "$out"; exit 1; }

  if out="$(qa_run_gradle "$dir" semver -PdslRepo="PSanetra/git-semver" 2>&1)"; then
    echo "$out"
    echo "[acceptance] FAIL: semver should fail when dslRepo=PSanetra/git-semver" >&2
    exit 1
  fi
  echo "$out" | grep -q 'PSanetra/git-semver' || { echo "$out"; exit 1; }
}

case4_uniform_sha256sums_and_no_legacy_assets() {
  local work="$TMP_DIR/cases/case4"
  local dir="$work/consumer"
  local loc="$work/loc"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  # .tgz extension + mandatory SHA256SUMS on custom fork succeeds
  local out
  out="$(qa_run_gradle "$dir" installSemver semver -PgitSemver.repository="acme/custom-semver" -PgitSemver.version=v0.4.0 -PgitSemver.location="$loc" -PgitSemver.apiBaseUrl="$MOCK_URL")"
  echo "$out" | grep -q '4\.0\.0' || { echo "$out"; exit 1; }

  # .zip Windows Rust target-triple on custom fork succeeds
  qa_run_gradle "$dir" installSemver -PgitSemver.repository="acme/custom-semver" -PgitSemver.version=v0.4.0 -PgitSemver.location="$loc" -PgitSemver.apiBaseUrl="$MOCK_URL" -PdslOs=windows -PdslArch=x86_64 >/dev/null
  [[ -f "$loc/acme__custom-semver/windows_amd64/git-semver_v0.4.0_windows_amd64.exe" ]] || { echo "Missing Windows exe" >&2; exit 1; }

  # Custom fork failures: missing SHA256SUMS (with asset.digest!), bad hash, malformed SHA256SUMS, legacy asset
  local fail_tag fail_loc
  for fail_tag in v0.5.0-nosums v0.5.1-badsums v0.5.2-malsums v6.10.0-legacy-asset; do
    fail_loc="$work/fail-$fail_tag"
    if out="$(qa_run_gradle "$dir" installSemver -PgitSemver.repository="acme/custom-semver" -PgitSemver.version="$fail_tag" -PgitSemver.location="$fail_loc" -PgitSemver.apiBaseUrl="$MOCK_URL" 2>&1)"; then
      echo "$out"
      echo "[acceptance] FAIL: acme/custom-semver $fail_tag should have failed" >&2
      exit 1
    fi
    if [[ -d "$fail_loc" ]] && find "$fail_loc" -type f | grep -q .; then
      echo "[acceptance] FAIL: $fail_tag left files in cache" >&2
      exit 1
    fi
  done

  # boxheed/git-semver also rejects legacy <os>_<arch> asset even with valid SHA256SUMS + asset.digest
  if out="$(qa_run_gradle "$dir" installSemver -PgitSemver.version=v6.10.0-legacy-asset -PgitSemver.location="$work/fail-box-leg" -PgitSemver.apiBaseUrl="$MOCK_URL" 2>&1)"; then
    echo "$out"
    echo "[acceptance] FAIL: boxheed/git-semver should reject legacy <os>_<arch> asset" >&2
    exit 1
  fi
}

case5_deprecated_dsl_warnings_and_blank_flags() {
  local work="$TMP_DIR/cases/case5"
  local dir_dep="$work/consumer-dep"
  local dir_clean="$work/consumer-clean"
  local cli_log="$work/cli.log"
  local stub="$work/rust-stub"

  mkdir -p "$dir_dep" "$dir_clean"

  cat >"$stub" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$cli_log"
for arg in "\$@"; do
  case "\$arg" in
    -w|--stable=*|--legacy-flag) echo "FORBIDDEN FLAG: \$arg" >&2; exit 8 ;;
  esac
done
cmd="\${1:-}"
if [[ "\$cmd" == "current" ]]; then printf '{"version":"1.2.3"}\n'
elif [[ "\$cmd" == "next" ]]; then printf '{"current":"1.2.3","next":"1.2.4","bump":"patch"}\n'
elif [[ "\$cmd" == "tag" ]]; then
  repo_dir=""; prefix=""
  shift
  while [[ \$# -gt 0 ]]; do
    case "\$1" in --repo) repo_dir="\${2:-}"; shift 2 ;; --prefix) prefix="\${2:-}"; shift 2 ;; *) shift ;; esac
  done
  git -C "\$repo_dir" tag -a "\${prefix}1.2.4" -m "Release"
  printf '{"tag":"%s1.2.4","version":"1.2.4","dry_run":false,"kind":"annotated"}\n' "\$prefix"
fi
EOF
  chmod +x "$stub"

  qa_init_git_repo "$dir_dep"
  write_consumer_files "$dir_dep" "resolve"
  git -C "$dir_dep" add settings.gradle build.gradle && git -C "$dir_dep" commit -q -m "init"

  local out
  out="$(qa_run_gradle "$dir_dep" printVersion semver nextSemver tagSemver -PgitSemver.binary="$stub" -PdslStable=false -PdslFlags="--legacy-flag" 2>&1)"
  echo "$out" | grep -q '^PROJECT_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out"; exit 1; }
  echo "$out" | grep -qi 'gitSemver\.stable' || { echo "$out"; exit 1; }
  echo "$out" | grep -qi 'gitSemver\.flags' || { echo "$out"; exit 1; }
  echo "$out" | grep -qi 'gitSemver\.resolve' || { echo "$out"; exit 1; }
  if grep -qE '(--stable|--legacy-flag|-w)' "$cli_log"; then
    echo "[acceptance] FAIL: Legacy flag forwarded to binary" >&2; exit 1
  fi

  # Adversarial: stable=true + whitespace-only flags + computedVersion -> zero deprecation warnings
  qa_init_git_repo "$dir_clean"
  write_consumer_files "$dir_clean" "computed"
  git -C "$dir_clean" add settings.gradle build.gradle && git -C "$dir_clean" commit -q -m "init"
  out="$(qa_run_gradle "$dir_clean" printVersion -PgitSemver.binary="$stub" -PdslStable=true -PdslFlags="   " 2>&1)"
  echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out"; exit 1; }
  if echo "$out" | grep -qiE 'deprecated|gitSemver\.stable|gitSemver\.flags|gitSemver\.resolve'; then
    echo "[acceptance] FAIL: Whitespace flags / stable=true should NOT emit deprecation warnings:" >&2
    echo "$out" >&2
    exit 1
  fi
}

case6_configuration_cache_and_adr001() {
  local work="$TMP_DIR/cases/case6"
  local cc_dir="$work/cc-consumer"
  local cc_guh="$work/gradle-home"
  qa_init_slot_gradle_home "$cc_guh" "$QA_BASE_GRADLE_USER_HOME"
  export QA_PINNED_GRADLE_USER_HOME="$cc_guh"
  qa_clone_dir "$BASE_CONSUMER" "$cc_dir"

  local cc_loc="$work/cc-loc" cc_loc2="$work/cc-loc-2" cc_bin="$work/cc-bin"
  printf '#!/usr/bin/env bash\nif [[ "${1:-}" == "current" ]]; then printf '\''{"version":"5.0.0"}'\''; else printf '\''{"current":"5.0.0","next":"5.0.0","bump":null}'\''; fi\n' >"$cc_bin"
  chmod +x "$cc_bin"

  local out
  out="$(qa_run_gradle "$cc_dir" printVersion semver --configuration-cache -PgitSemver.location="$cc_loc" -PgitSemver.apiBaseUrl="$MOCK_URL")"
  echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q 'Configuration cache entry stored\.' || { echo "$out"; exit 1; }

  out="$(qa_run_gradle "$cc_dir" printVersion semver --configuration-cache -PgitSemver.location="$cc_loc" -PgitSemver.apiBaseUrl="$MOCK_URL")"
  echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q 'Reusing configuration cache\.' || { echo "$out"; exit 1; }

  out="$(qa_run_gradle "$cc_dir" printVersion --configuration-cache -PgitSemver.location="$cc_loc" -PgitSemver.apiBaseUrl="$MOCK_URL" -PgitSemver.repository="acme/custom-semver" -PgitSemver.version="v0.4.0")"
  echo "$out" | grep -q '^COMPUTED_VERSION=4\.0\.0$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q 'Configuration cache entry stored\.' || { echo "$out"; exit 1; }

  out="$(GIT_SEMVER_API_BASE_URL="$MOCK_URL/alt" qa_run_gradle "$cc_dir" printVersion --configuration-cache -PgitSemver.location="$cc_loc2")"
  echo "$out" | grep -q '^COMPUTED_VERSION=9\.0\.0$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q 'Configuration cache entry stored\.' || { echo "$out"; exit 1; }

  out="$(qa_run_gradle "$cc_dir" printVersion --configuration-cache -PgitSemver.binary="$cc_bin")"
  echo "$out" | grep -q '^COMPUTED_VERSION=5\.0\.0$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q 'Configuration cache entry stored\.' || { echo "$out"; exit 1; }
}

echo "[acceptance] Running wo005_legacy_cleanup_blackbox cases in parallel..."
qa_batch_init "$TMP_DIR/batch-logs"
qa_batch_submit "case0-readme-and-deps"         case0_readme_and_dependencies
qa_batch_submit "case1-clean-no-warnings"       case1_clean_default_no_warnings
qa_batch_submit "case2-psanetra-fail-fast"      case2_psanetra_rejection_all_entrypoints
qa_batch_submit "case3-unrelated-tasks"         case3_unrelated_tasks_succeed_with_psanetra
qa_batch_submit "case4-uniform-sha256sums"      case4_uniform_sha256sums_and_no_legacy_assets
qa_batch_submit "case5-deprecated-warnings"     case5_deprecated_dsl_warnings_and_blank_flags
qa_batch_submit "case6-config-cache-adr001"     case6_configuration_cache_and_adr001
qa_batch_wait

echo "[acceptance] wo005_legacy_cleanup_blackbox passed"
