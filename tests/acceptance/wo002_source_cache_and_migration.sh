#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/tests/acceptance/lib/common.sh"

qa_unset_git_env
qa_detect_platform

TMP_DIR="$(mktemp -d /tmp/wo002-blackbox-XXXXXX)"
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
rootProject.name = 'wo002-qa-consumer'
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
}

version = gitSemver.computedVersion.get()

tasks.register('printVersion') {
    def computedVer = gitSemver.computedVersion
    def extRepo = gitSemver.repository
    def extVer = gitSemver.version
    def extLoc = gitSemver.location
    def extBin = gitSemver.binary
    def extApi = gitSemver.apiBaseUrl
    def projVer = project.version.toString()
    doLast {
        println "COMPUTED_VERSION=${computedVer.get()}"
        println "PROJECT_VERSION=${projVer}"
        println "EXT_REPO=${extRepo.getOrNull()}"
        println "EXT_VER=${extVer.getOrNull()}"
        println "EXT_LOC=${extLoc.getOrNull()}"
        println "EXT_BIN=${extBin.getOrNull()}"
        println "EXT_API=${extApi.getOrNull()}"
    }
}

tasks.register('verifyTasks') {
    doLast {
        def names = project.tasks.names
        ['semver', 'nextSemver', 'gitStatus', 'tagSemver', 'installSemver', 'installAllSemvers'].each { t ->
            if (!names.contains(t)) {
                throw new GradleException("Missing task: " + t)
            }
        }
        println "ALL_TASKS_PRESENT=true"
    }
}
EOF
}

echo "[acceptance] Starting local mock GitHub Releases server"
cat >"$TMP_DIR/mock_github.py" <<'PY'
import hashlib
import io
import json
import re
import sys
import tarfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

os_id, arch_id, log_path, port_file = sys.argv[1:5]
LOG_LOCK = threading.Lock()

def make_targz(latest_out, next_out):
    buf = io.BytesIO()
    script = (
        "#!/usr/bin/env bash\n"
        "cmd=\"${1:-}\"\n"
        "if [[ \"$*\" == *\"--json\"* ]]; then\n"
        "  if [[ \"$cmd\" == \"current\" ]]; then\n"
        f"    printf '{{\"version\":\"%s\"}}\\n' '{latest_out}'\n"
        "  elif [[ \"$cmd\" == \"next\" ]]; then\n"
        f"    printf '{{\"current\":\"%s\",\"next\":\"%s\",\"bump\":null}}\\n' '{latest_out}' '{next_out}'\n"
        "  else\n"
        "    exit 9\n"
        "  fi\n"
        "else\n"
        "  exit 9\n"
        "fi\n"
    ).encode("utf-8")
    with tarfile.open(fileobj=buf, mode="w:gz") as tf:
        ti = tarfile.TarInfo("git-semver")
        ti.size = len(script)
        ti.mode = 0o755
        tf.addfile(ti, io.BytesIO(script))
        for extra_name, extra_body in [("LICENSE", b"MIT License\n"), ("README.md", b"# Archive Readme\n")]:
            ei = tarfile.TarInfo(extra_name)
            ei.size = len(extra_body)
            ei.mode = 0o644
            tf.addfile(ei, io.BytesIO(extra_body))
    data = buf.getvalue()
    sha = hashlib.sha256(data).hexdigest()
    return data, sha

def rust_target_for(os_n, arch_n):
    return {
        ("linux", "amd64"): "x86_64-unknown-linux-musl",
        ("linux", "arm64"): "aarch64-unknown-linux-gnu",
        ("darwin", "amd64"): "x86_64-apple-darwin",
        ("darwin", "arm64"): "aarch64-apple-darwin",
    }[(os_n, arch_n)]

RUST_TARGET = rust_target_for(os_id, arch_id)

TGZ_ACME_020, SHA_ACME_020 = make_targz("1.2.3", "1.2.3")
TGZ_ACME_RC1, SHA_ACME_RC1 = make_targz("2.0.0-rc.1", "2.0.0-rc.1")
TGZ_OTHER_020, SHA_OTHER_020 = make_targz("99.0.0", "99.0.0")
TGZ_BAD_DIGEST, SHA_BAD_DIGEST = make_targz("55.0.0", "55.0.0")
TGZ_ALT_SERVER, SHA_ALT_SERVER = make_targz("44.0.0", "44.0.0")
TGZ_BOXHEED_020, SHA_BOXHEED_020 = make_targz("1.2.3", "1.2.3")

ASSET_ACME_020 = f"git-semver-v0.2.0-{RUST_TARGET}.tar.gz"
ASSET_ACME_RC1 = f"git-semver-v1.0.0-rc.1-{RUST_TARGET}.tar.gz"
ASSET_OTHER_020 = f"git-semver-v0.2.0-{RUST_TARGET}.tar.gz"
ASSET_BAD_DIGEST = f"git-semver-v1.0.0-{RUST_TARGET}.tar.gz"
ASSET_ALT_SERVER = f"git-semver-v0.2.0-{RUST_TARGET}.tar.gz"
ASSET_BOXHEED_020 = f"git-semver-v0.2.0-{RUST_TARGET}.tar.gz"

ARCHIVES = {
    f"/dl/{ASSET_ACME_020}": TGZ_ACME_020,
    "/dl/acme_020_SHA256SUMS": f"{SHA_ACME_020}  {ASSET_ACME_020}\n".encode("utf-8"),
    f"/dl/rc1/{ASSET_ACME_RC1}": TGZ_ACME_RC1,
    "/dl/rc1/SHA256SUMS": f"{SHA_ACME_RC1}  {ASSET_ACME_RC1}\n".encode("utf-8"),
    f"/dl/other/{ASSET_OTHER_020}": TGZ_OTHER_020,
    "/dl/other/SHA256SUMS": f"{SHA_OTHER_020}  {ASSET_OTHER_020}\n".encode("utf-8"),
    f"/dl/bad/{ASSET_BAD_DIGEST}": TGZ_BAD_DIGEST,
    "/dl/bad/SHA256SUMS": f"{SHA_BAD_DIGEST}  {ASSET_BAD_DIGEST}\n".encode("utf-8"),
    f"/dl/alt/{ASSET_ALT_SERVER}": TGZ_ALT_SERVER,
    "/dl/alt/SHA256SUMS": f"{SHA_ALT_SERVER}  {ASSET_ALT_SERVER}\n".encode("utf-8"),
    f"/dl/boxheed/{ASSET_BOXHEED_020}": TGZ_BOXHEED_020,
    "/dl/boxheed/SHA256SUMS": f"{SHA_BOXHEED_020}  {ASSET_BOXHEED_020}\n".encode("utf-8"),
}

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
        path = re.sub(r"^/scope/[^/]+", "", self.path)

        if path in ARCHIVES:
            data = ARCHIVES[path]
            self.send_response(200)
            self.send_header("Content-Type", "application/gzip")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return

        if path in (
            "/repos/acme/custom-semver/releases/latest",
            "/repos/acme/custom-semver/releases/tags/v0.2.0",
        ):
            self.send_json(200, {
                "tag_name": "v0.2.0",
                "assets": [
                    {
                        "name": ASSET_ACME_020,
                        "browser_download_url": f"{base}/dl/{ASSET_ACME_020}",
                        "digest": f"sha256:{SHA_ACME_020}",
                    },
                    {
                        "name": "SHA256SUMS",
                        "browser_download_url": f"{base}/dl/acme_020_SHA256SUMS",
                    },
                ],
            })
            return

        if path == "/repos/acme/custom-semver/releases/tags/v1.0.0-rc.1":
            self.send_json(200, {
                "tag_name": "v1.0.0-rc.1",
                "assets": [
                    {
                        "name": ASSET_ACME_RC1,
                        "browser_download_url": f"{base}/dl/rc1/{ASSET_ACME_RC1}",
                    },
                    {
                        "name": "SHA256SUMS",
                        "browser_download_url": f"{base}/dl/rc1/SHA256SUMS",
                    },
                ],
            })
            return

        if path in (
            "/repos/boxheed/git-semver/releases/latest",
            "/repos/boxheed/git-semver/releases/tags/v0.2.0",
        ):
            self.send_json(200, {
                "tag_name": "v0.2.0",
                "assets": [
                    {
                        "name": ASSET_BOXHEED_020,
                        "browser_download_url": f"{base}/dl/boxheed/{ASSET_BOXHEED_020}",
                        "digest": f"sha256:{SHA_BOXHEED_020}",
                    },
                    {
                        "name": "SHA256SUMS",
                        "browser_download_url": f"{base}/dl/boxheed/SHA256SUMS",
                    },
                ],
            })
            return

        if path in (
            "/repos/other-org/git-semver/releases/latest",
            "/repos/other-org/git-semver/releases/tags/v0.2.0",
        ):
            self.send_json(200, {
                "tag_name": "v0.2.0",
                "assets": [
                    {
                        "name": ASSET_OTHER_020,
                        "browser_download_url": f"{base}/dl/other/{ASSET_OTHER_020}",
                        "digest": f"sha256:{SHA_OTHER_020}",
                    },
                    {
                        "name": "SHA256SUMS",
                        "browser_download_url": f"{base}/dl/other/SHA256SUMS",
                    },
                ],
            })
            return

        if path == "/repos/bad-digest/git-semver/releases/latest":
            self.send_json(200, {
                "tag_name": "v1.0.0",
                "assets": [
                    {
                        "name": ASSET_BAD_DIGEST,
                        "browser_download_url": f"{base}/dl/bad/{ASSET_BAD_DIGEST}",
                        "digest": "sha256:" + ("0" * 64),
                    },
                    {
                        "name": "SHA256SUMS",
                        "browser_download_url": f"{base}/dl/bad/SHA256SUMS",
                    },
                ],
            })
            return

        if path == "/repos/html-error/git-semver/releases/latest":
            html = b"<html><body><h1>502 Bad Gateway</h1></body></html>"
            self.send_response(502)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(html)))
            self.end_headers()
            self.wfile.write(html)
            return

        if path == "/alt/repos/acme/custom-semver/releases/latest":
            self.send_json(200, {
                "tag_name": "v0.2.0",
                "assets": [
                    {
                        "name": ASSET_ALT_SERVER,
                        "browser_download_url": f"{base}/dl/alt/{ASSET_ALT_SERVER}",
                        "digest": f"sha256:{SHA_ALT_SERVER}",
                    },
                    {
                        "name": "SHA256SUMS",
                        "browser_download_url": f"{base}/dl/alt/SHA256SUMS",
                    },
                ],
            })
            return

        self.send_json(404, {"message": "Not Found"})

server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(port_file, "w", encoding="utf-8") as fh:
    fh.write(str(server.server_port))
server.serve_forever()
PY

python3 "$TMP_DIR/mock_github.py" "$OS_ID" "$ARCH_ID" "$MOCK_LOG" "$MOCK_PORT_FILE" &
MOCK_PID=$!
MOCK_PORT="$(qa_wait_for_port_file "$MOCK_PORT_FILE")"
MOCK_URL="http://127.0.0.1:${MOCK_PORT}"
echo "[acceptance] Mock GitHub server listening on $MOCK_URL"

# Build clean consumer template once
BASE_CONSUMER="$TMP_DIR/base-consumer"
mkdir -p "$BASE_CONSUMER"
qa_init_git_repo "$BASE_CONSUMER"
write_consumer_files "$BASE_CONSUMER"
printf '.gradle/\n.git-semver/\nbuild/\ntools/\n' >"$BASE_CONSUMER/.gitignore"
echo "hello" >"$BASE_CONSUMER/README.md"
git -C "$BASE_CONSUMER" add .gitignore settings.gradle build.gradle README.md
git -C "$BASE_CONSUMER" commit -q -m "chore: initial commit"
git -C "$BASE_CONSUMER" tag v1.2.3

case1_defaults_and_tasks() {
  local dir="$TMP_DIR/cases/case1/consumer"
  qa_clone_dir "$BASE_CONSUMER" "$dir"
  local out
  out="$(qa_run_gradle "$dir" printVersion verifyTasks)"
  echo "$out" | grep -q '^EXT_REPO=boxheed/git-semver$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^EXT_VER=latest$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^EXT_LOC=.git-semver$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^EXT_BIN=null$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^EXT_API=null$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^ALL_TASKS_PRESENT=true$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^COMPUTED_VERSION=0\.0\.0-INSTALL-FAILED$' || { echo "$out"; exit 1; }
}

case2_source_scoped_and_isolation() {
  local work="$TMP_DIR/cases/case2"
  local dir="$work/consumer"
  local loc_main="$work/loc-main"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  local out
  out="$(qa_run_gradle "$dir" installSemver semver -PgitSemver.repository="acme/custom-semver" -PgitSemver.location="$loc_main" -PgitSemver.apiBaseUrl="$MOCK_URL")"
  echo "$out" | grep -q '1\.2\.3' || { echo "$out"; exit 1; }

  local acme_bin="$loc_main/acme__custom-semver/${OS_ID}_${ARCH_ID}/git-semver_v0.2.0_${OS_ID}_${ARCH_ID}"
  local acme_meta="${acme_bin}.meta.json"
  [[ -x "$acme_bin" ]] || { echo "Missing expected binary: $acme_bin" >&2; exit 1; }
  [[ -f "$acme_meta" ]] || { echo "Missing expected metadata: $acme_meta" >&2; exit 1; }

  if find "$loc_main" -maxdepth 3 \( -name 'LICENSE' -o -name 'README.md' -o -name 'tmp_*' \) | grep -q .; then
    echo "[acceptance] FAIL: Leftover archive/temp files found in $loc_main" >&2
    find "$loc_main" -maxdepth 3 >&2
    exit 1
  fi

  python3 - "$acme_bin" "$acme_meta" "$OS_ID" "$ARCH_ID" "$MOCK_URL" <<'PY'
import hashlib, json, os, sys
bin_path, meta_path, os_id, arch_id, mock_url = sys.argv[1:]
rust_target = {
    ("linux", "amd64"): "x86_64-unknown-linux-musl",
    ("linux", "arm64"): "aarch64-unknown-linux-gnu",
    ("darwin", "amd64"): "x86_64-apple-darwin",
    ("darwin", "arm64"): "aarch64-apple-darwin",
}[(os_id, arch_id)]
with open(bin_path, "rb") as fh:
    actual_sha = hashlib.sha256(fh.read()).hexdigest()
with open(meta_path, "r", encoding="utf-8") as fh:
    m = json.load(fh)
assert m["schemaVersion"] == 1, m
assert m["repository"] == "acme/custom-semver", m
assert m["sourceKey"] == "acme__custom-semver", m
assert m["version"] == "v0.2.0", m
assert m["os"] == os_id, m
assert m["arch"] == arch_id, m
assert m["binaryName"] == os.path.basename(bin_path), m
assert m["binarySha256"] == actual_sha, m
assert isinstance(m["assetDigest"], str) and m["assetDigest"].startswith("sha256:"), m
assert m["assetName"] == f"git-semver-v0.2.0-{rust_target}.tar.gz", m
assert m["downloadUrl"] == f"{mock_url}/dl/git-semver-v0.2.0-{rust_target}.tar.gz", m
assert "SHA256SUMS" in (m.get("checksumSource") or ""), m
assert isinstance(m["installedAt"], int) and m["installedAt"] > 0, m
PY

  # URL variant maps to same cache key offline without hitting mock server (scoped route check)
  out="$(qa_run_gradle "$dir" semver -PgitSemver.location="$loc_main" -PgitSemver.repository="https://github.com/acme/custom-semver.git" -PgitSemver.version=v0.2.0 -PgitSemver.apiBaseUrl="$MOCK_URL/scope/c2-url-hit")"
  echo "$out" | grep -q '1\.2\.3' || { echo "$out"; exit 1; }
  if grep -q '/scope/c2-url-hit/' "$MOCK_LOG"; then
    echo "[acceptance] FAIL: Expected cache hit for URL variant without HTTP calls" >&2
    grep '/scope/c2-url-hit/' "$MOCK_LOG" >&2
    exit 1
  fi

  # Different repository with identical version tag v0.2.0 isolates completely
  out="$(qa_run_gradle "$dir" installSemver semver -PgitSemver.location="$loc_main" -PgitSemver.repository="other-org/git-semver" -PgitSemver.version=v0.2.0 -PgitSemver.apiBaseUrl="$MOCK_URL")"
  echo "$out" | grep -q '99\.0\.0' || { echo "$out"; exit 1; }
  local other_bin="$loc_main/other-org__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v0.2.0_${OS_ID}_${ARCH_ID}"
  [[ -x "$other_bin" ]] || { echo "Missing other-org binary: $other_bin" >&2; exit 1; }

  # Switch back to acme/custom-semver -> runs 1.2.3, not 99.0.0
  out="$(qa_run_gradle "$dir" semver -PgitSemver.location="$loc_main" -PgitSemver.repository="acme/custom-semver" -PgitSemver.version=v0.2.0)"
  echo "$out" | grep -q '1\.2\.3' || { echo "$out"; exit 1; }
}

case3_prerelease_and_sidecars() {
  local work="$TMP_DIR/cases/case3"
  local dir="$work/consumer"
  local loc="$work/loc-c3"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  local out
  out="$(qa_run_gradle "$dir" semver -PgitSemver.repository="acme/custom-semver" -PgitSemver.location="$loc" -PgitSemver.version=v1.0.0-rc.1 -PgitSemver.apiBaseUrl="$MOCK_URL")"
  echo "$out" | grep -q '2\.0\.0-rc\.1' || { echo "$out"; exit 1; }
  local rc1_meta="$loc/acme__custom-semver/${OS_ID}_${ARCH_ID}/git-semver_v1.0.0-rc.1_${OS_ID}_${ARCH_ID}.meta.json"
  python3 - "$rc1_meta" <<'PY'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    m = json.load(fh)
assert m["version"] == "v1.0.0-rc.1", m
assert isinstance(m["assetDigest"], str) and m["assetDigest"].startswith("sha256:"), m
assert "SHA256SUMS" in (m.get("checksumSource") or ""), m
PY

  if qa_run_gradle "$dir" semver -PgitSemver.repository="acme/custom-semver" -PgitSemver.location="$loc" -PgitSemver.version=v6.9.0 >/dev/null 2>&1; then
    echo "[acceptance] FAIL: Uncached pinned version v6.9.0 unexpectedly succeeded offline" >&2
    exit 1
  fi

  local sidecar_dir="$loc/acme__custom-semver/${OS_ID}_${ARCH_ID}"
  printf '{"fake":true}\n' >"$sidecar_dir/zzz_newer.meta.json"
  printf 'deadbeef\n' >"$sidecar_dir/git-semver_v9.9.9_${OS_ID}_${ARCH_ID}.sha256"
  printf 'garbage\n' >"$sidecar_dir/tmp_partial.tgz"
  chmod +x "$sidecar_dir/zzz_newer.meta.json" "$sidecar_dir/git-semver_v9.9.9_${OS_ID}_${ARCH_ID}.sha256" "$sidecar_dir/tmp_partial.tgz"
  touch -d '+5 minutes' "$sidecar_dir/zzz_newer.meta.json" "$sidecar_dir/git-semver_v9.9.9_${OS_ID}_${ARCH_ID}.sha256" "$sidecar_dir/tmp_partial.tgz"
  out="$(qa_run_gradle "$dir" semver -PgitSemver.repository="acme/custom-semver" -PgitSemver.location="$loc")"
  if ! echo "$out" | grep -qE '1\.2\.3|2\.0\.0-rc\.1'; then
    echo "[acceptance] FAIL: Expected valid cached binary output, got:" >&2
    echo "$out" >&2
    exit 1
  fi
}

case4a_bad_digest() {
  local work="$TMP_DIR/cases/case4a"
  local dir="$work/consumer"
  local loc="$work/loc-bad-digest"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  if qa_run_gradle "$dir" installSemver --stacktrace -PgitSemver.location="$loc" -PgitSemver.repository="bad-digest/git-semver" -PgitSemver.apiBaseUrl="$MOCK_URL" >"$work/bad_digest.log" 2>&1; then
    cat "$work/bad_digest.log"
    echo "[acceptance] FAIL: Digest mismatch should fail installSemver" >&2
    exit 1
  fi
  if ! grep -qiE 'digest|checksum|sha-?256|integrity|mismatch' "$work/bad_digest.log"; then
    cat "$work/bad_digest.log"
    echo "[acceptance] FAIL: Expected actionable integrity/digest error details in output" >&2
    exit 1
  fi
  if [[ -d "$loc" ]] && find "$loc" -path '*bad-digest*' -type f | grep -q .; then
    echo "[acceptance] FAIL: Digest mismatch left files in cache" >&2
    find "$loc" -path '*bad-digest*' >&2
    exit 1
  fi
}

case4b_http_502() {
  local work="$TMP_DIR/cases/case4b"
  local dir="$work/consumer"
  local loc="$work/loc-html"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  if qa_run_gradle "$dir" installSemver --stacktrace -PgitSemver.location="$loc" -PgitSemver.repository="html-error/git-semver" -PgitSemver.apiBaseUrl="$MOCK_URL" >"$work/html_err.log" 2>&1; then
    cat "$work/html_err.log"
    echo "[acceptance] FAIL: HTTP 502 HTML response should fail installSemver" >&2
    exit 1
  fi
  grep -q '502' "$work/html_err.log" || {
    cat "$work/html_err.log"
    echo "[acceptance] FAIL: Expected contextual HTTP 502 error message" >&2
    exit 1
  }
}

case4c_tamper_and_corrupt_meta() {
  local work="$TMP_DIR/cases/case4c"
  local dir="$work/consumer"
  local loc="$work/loc-tamper"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  local out
  out="$(qa_run_gradle "$dir" installSemver -PgitSemver.repository="acme/custom-semver" -PgitSemver.location="$loc" -PgitSemver.version=v0.2.0 -PgitSemver.apiBaseUrl="$MOCK_URL")"
  local acme_bin="$loc/acme__custom-semver/${OS_ID}_${ARCH_ID}/git-semver_v0.2.0_${OS_ID}_${ARCH_ID}"
  local acme_meta="${acme_bin}.meta.json"

  printf '#!/usr/bin/env bash\necho TAMPERED\n' >"$acme_bin"
  chmod +x "$acme_bin"
  if out="$(qa_run_gradle "$dir" semver -PgitSemver.repository="acme/custom-semver" -PgitSemver.location="$loc" -PgitSemver.version=v0.2.0 2>&1)"; then
    echo "$out"
    echo "[acceptance] FAIL: Tampered binary should NOT execute offline" >&2
    exit 1
  fi
  out="$(qa_run_gradle "$dir" printVersion -PgitSemver.repository="acme/custom-semver" -PgitSemver.location="$loc" -PgitSemver.version=v0.2.0)"
  echo "$out" | grep -q '^COMPUTED_VERSION=0\.0\.0-INSTALL-FAILED$' || { echo "$out"; exit 1; }

  out="$(qa_run_gradle "$dir" semver -PgitSemver.repository="acme/custom-semver" -PgitSemver.location="$loc" -PgitSemver.version=v0.2.0 -PgitSemver.apiBaseUrl="$MOCK_URL")"
  echo "$out" | grep -q '1\.2\.3' || { echo "$out"; exit 1; }

  printf '{broken-json' >"$acme_meta"
  if qa_run_gradle "$dir" semver -PgitSemver.repository="acme/custom-semver" -PgitSemver.location="$loc" -PgitSemver.version=v0.2.0 >/dev/null 2>&1; then
    echo "[acceptance] FAIL: Corrupt .meta.json should NOT allow execution offline" >&2
    exit 1
  fi
  out="$(qa_run_gradle "$dir" semver -PgitSemver.repository="acme/custom-semver" -PgitSemver.location="$loc" -PgitSemver.version=v0.2.0 -PgitSemver.apiBaseUrl="$MOCK_URL")"
  echo "$out" | grep -q '1\.2\.3' || { echo "$out"; exit 1; }
}

case5_legacy_flat_migration() {
  local work="$TMP_DIR/cases/case5"
  local dir="$work/consumer"
  local loc_mig="$work/loc-migration"
  qa_clone_dir "$BASE_CONSUMER" "$dir"
  mkdir -p "$loc_mig"

  local legacy_bin="$loc_mig/git-semver_v6.10.0_${OS_ID}_${ARCH_ID}"
  cat >"$legacy_bin" <<EOF
#!/usr/bin/env bash
touch "$work/legacy_executed"
echo "77.77.77"
EOF
  chmod +x "$legacy_bin"
  printf 'Keep license\n' >"$loc_mig/LICENSE"
  printf 'Keep readme\n' >"$loc_mig/README.md"
  printf 'Custom user note\n' >"$loc_mig/custom-user-file.txt"

  local out
  if out="$(qa_run_gradle "$dir" semver -PgitSemver.location="$loc_mig" 2>&1)"; then
    echo "$out"
    echo "[acceptance] FAIL: Legacy flat binary should not execute offline" >&2
    exit 1
  fi
  echo "$out" | grep -qi 'legacy' || { echo "$out"; exit 1; }
  [[ ! -e "$work/legacy_executed" ]] || { echo "[acceptance] FAIL: Legacy binary was executed!" >&2; exit 1; }

  out="$(qa_run_gradle "$dir" printVersion -PgitSemver.location="$loc_mig")"
  echo "$out" | grep -q '^COMPUTED_VERSION=0\.0\.0-INSTALL-FAILED$' || { echo "$out"; exit 1; }

  out="$(qa_run_gradle "$dir" semver -PgitSemver.location="$loc_mig" -PgitSemver.apiBaseUrl="$MOCK_URL")"
  echo "$out" | grep -q '1\.2\.3' || { echo "$out"; exit 1; }
  echo "$out" | grep -qi 'ignoring legacy flat' || { echo "$out"; exit 1; }
  [[ ! -e "$work/legacy_executed" ]] || { echo "[acceptance] FAIL: Legacy binary was executed during online fallback!" >&2; exit 1; }
  [[ -x "$loc_mig/boxheed__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v0.2.0_${OS_ID}_${ARCH_ID}" ]] || { echo "Expected migrated source-scoped binary" >&2; exit 1; }
  [[ -f "$legacy_bin" ]] || { echo "Legacy binary was unexpectedly deleted" >&2; exit 1; }
  grep -q 'Keep license' "$loc_mig/LICENSE" || exit 1
  grep -q 'Keep readme' "$loc_mig/README.md" || exit 1
  grep -q 'Custom user note' "$loc_mig/custom-user-file.txt" || exit 1
}

case6a_precedence_local_and_alt() {
  local work="$TMP_DIR/cases/case6a"
  local dir="$work/consumer"
  qa_clone_dir "$BASE_CONSUMER" "$dir"
  mkdir -p "$dir/tools"

  local local_a="$dir/tools/local-bin-a"
  local local_b="$dir/tools/local-bin-b"
  local local_c="$dir/tools/local-bin-c"
  cat >"$local_a" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "current" ]]; then printf '{"version":"10.1.0"}\n'; else printf '{"current":"10.1.0","next":"10.1.1","bump":"patch"}\n'; fi
EOF
  cat >"$local_b" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "current" ]]; then printf '{"version":"20.2.0"}\n'; else printf '{"current":"20.2.0","next":"20.2.1","bump":"patch"}\n'; fi
EOF
  cat >"$local_c" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "current" ]]; then printf '{"version":"30.3.0"}\n'; else printf '{"current":"30.3.0","next":"30.3.1","bump":"patch"}\n'; fi
EOF
  chmod +x "$local_a" "$local_b" "$local_c"

  local empty_loc="$work/never-created-cache"
  local out
  out="$(GIT_SEMVER_BINARY="tools/local-bin-a" GIT_SEMVER_LOCATION="$empty_loc" GIT_SEMVER_REPOSITORY="env/repo" GIT_SEMVER_VERSION="v1.0.0" GIT_SEMVER_API_BASE_URL="http://127.0.0.1:1/env" \
    qa_run_gradle "$dir" printVersion semver nextSemver)"
  echo "$out" | grep -q '^EXT_REPO=env/repo$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^EXT_VER=v1\.0\.0$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^COMPUTED_VERSION=10\.1\.1-SNAPSHOT$' || { echo "$out"; exit 1; }
  [[ ! -e "$empty_loc" ]] || { echo "[acceptance] FAIL: Local binary mode touched cache dir $empty_loc" >&2; exit 1; }

  out="$(GIT_SEMVER_BINARY="tools/local-bin-a" GIT_SEMVER_REPOSITORY="env/repo" GIT_SEMVER_VERSION="v1.0.0" \
    qa_run_gradle "$dir" printVersion -PgitSemver.binary="tools/local-bin-b" -PgitSemver.repository="prop/repo" -PgitSemver.version="v2.0.0")"
  echo "$out" | grep -q '^EXT_REPO=prop/repo$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^EXT_VER=v2\.0\.0$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^COMPUTED_VERSION=20\.2\.1-SNAPSHOT$' || { echo "$out"; exit 1; }

  out="$(GIT_SEMVER_BINARY="tools/local-bin-a" GIT_SEMVER_REPOSITORY="env/repo" \
    qa_run_gradle "$dir" printVersion -PgitSemver.binary="tools/local-bin-b" -PgitSemver.repository="prop/repo" \
    -PdslBinary="tools/local-bin-c" -PdslRepo="dsl/repo" -PdslVersion="v3.0.0" -PdslLocation="$empty_loc" -PdslApiBaseUrl="$MOCK_URL/alt")"
  echo "$out" | grep -q '^EXT_REPO=dsl/repo$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^EXT_VER=v3\.0\.0$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^COMPUTED_VERSION=30\.3\.1-SNAPSHOT$' || { echo "$out"; exit 1; }

  cat >"$local_a" <<'EOF'
#!/usr/bin/env bash
cmd="${1:-}"; shift || true
repo_dir=""; prefix=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) repo_dir="${2:-}"; shift 2 ;;
    --prefix) prefix="${2:-}"; shift 2 ;;
    *) shift ;;
  esac
done
if [[ "$cmd" == "current" ]]; then
  printf '{"version":"1.2.3"}\n'
elif [[ "$cmd" == "next" ]]; then
  printf '{"current":"1.2.3","next":"1.2.4","bump":"patch"}\n'
elif [[ "$cmd" == "tag" ]]; then
  git -C "$repo_dir" tag -a "${prefix}1.2.4" -m "Release ${prefix}1.2.4"
  printf '{"tag":"%s1.2.4","version":"1.2.4","dry_run":false,"kind":"annotated"}\n' "$prefix"
else
  exit 9
fi
EOF
  qa_run_gradle "$dir" tagSemver -PgitSemver.binary="tools/local-bin-a" >/dev/null
  git -C "$dir" rev-parse -q --verify refs/tags/v1.2.4 >/dev/null || {
    echo "[acceptance] FAIL: tagSemver did not create tag v1.2.4 with local binary" >&2
    exit 1
  }

  local alt_loc="$work/loc-alt"
  out="$(GIT_SEMVER_API_BASE_URL="$MOCK_URL/alt" qa_run_gradle "$dir" semver -PgitSemver.repository="acme/custom-semver" -PgitSemver.location="$alt_loc")"
  echo "$out" | grep -q '44\.0\.0' || { echo "$out"; exit 1; }
}

case6b_adversarial_invalid_inputs() {
  local work="$TMP_DIR/cases/case6b"
  local dir="$work/consumer"
  qa_clone_dir "$BASE_CONSUMER" "$dir"
  mkdir -p "$dir/tools"

  local bad_repo
  for bad_repo in "../evil/repo" "single-segment"; do
    if qa_run_gradle "$dir" installSemver -PgitSemver.repository="$bad_repo" -PgitSemver.apiBaseUrl="$MOCK_URL" >/dev/null 2>&1; then
      echo "[acceptance] FAIL: Invalid repository '$bad_repo' should fail" >&2
      exit 1
    fi
  done

  if qa_run_gradle "$dir" semver -PgitSemver.binary="$work/does-not-exist" >/dev/null 2>&1; then
    echo "[acceptance] FAIL: Missing binary path should fail" >&2
    exit 1
  fi
  if qa_run_gradle "$dir" semver -PgitSemver.binary="$dir/tools" >/dev/null 2>&1; then
    echo "[acceptance] FAIL: Directory binary path should fail" >&2
    exit 1
  fi
  local non_exec="$work/non-exec-bin"
  printf '#!/usr/bin/env bash\necho 1.0.0\n' >"$non_exec"
  chmod 644 "$non_exec"
  if qa_run_gradle "$dir" semver -PgitSemver.binary="$non_exec" >/dev/null 2>&1; then
    echo "[acceptance] FAIL: Non-executable binary path should fail" >&2
    exit 1
  fi
}

case7_configuration_cache() {
  local work="$TMP_DIR/cases/case7"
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
  printf '#!/usr/bin/env bash\nif [[ "${1:-}" == "current" ]]; then printf '\''{"version":"1.0.0"}'\''; else printf '\''{"current":"1.0.0","next":"1.0.0","bump":null}'\''; fi\n' >"$cc_bin_1"
  printf '#!/usr/bin/env bash\nif [[ "${1:-}" == "current" ]]; then printf '\''{"version":"2.0.0"}'\''; else printf '\''{"current":"2.0.0","next":"2.0.0","bump":null}'\''; fi\n' >"$cc_bin_2"
  chmod +x "$cc_bin_1" "$cc_bin_2"

  local out1 out2 out3 out4 out5 out6 out7
  out1="$(qa_run_gradle "$cc_dir" printVersion semver --configuration-cache -PgitSemver.location="$cc_loc" -PgitSemver.apiBaseUrl="$MOCK_URL" -PgitSemver.repository="acme/custom-semver" -PgitSemver.version="v0.2.0")"
  echo "$out1" | grep -q '^COMPUTED_VERSION=1\.2\.3$' || { echo "$out1"; exit 1; }
  echo "$out1" | grep -q 'Configuration cache entry stored\.' || { echo "$out1"; exit 1; }

  out2="$(qa_run_gradle "$cc_dir" printVersion semver --configuration-cache -PgitSemver.location="$cc_loc" -PgitSemver.apiBaseUrl="$MOCK_URL" -PgitSemver.repository="acme/custom-semver" -PgitSemver.version="v0.2.0")"
  echo "$out2" | grep -q '^COMPUTED_VERSION=1\.2\.3$' || { echo "$out2"; exit 1; }
  echo "$out2" | grep -q 'Reusing configuration cache\.' || { echo "$out2"; exit 1; }

  out3="$(qa_run_gradle "$cc_dir" printVersion --configuration-cache -PgitSemver.location="$cc_loc" -PgitSemver.apiBaseUrl="$MOCK_URL" -PgitSemver.repository="other-org/git-semver" -PgitSemver.version="v0.2.0")"
  echo "$out3" | grep -q '^COMPUTED_VERSION=99\.0\.0$' || { echo "$out3"; exit 1; }
  echo "$out3" | grep -q 'Configuration cache entry stored\.' || { echo "$out3"; exit 1; }

  out4="$(qa_run_gradle "$cc_dir" printVersion --configuration-cache -PgitSemver.location="$cc_loc" -PgitSemver.apiBaseUrl="$MOCK_URL" -PgitSemver.repository="acme/custom-semver" -PgitSemver.version="v1.0.0-rc.1")"
  echo "$out4" | grep -q '^COMPUTED_VERSION=2\.0\.0-rc\.1$' || { echo "$out4"; exit 1; }
  echo "$out4" | grep -q 'Configuration cache entry stored\.' || { echo "$out4"; exit 1; }

  out5="$(qa_run_gradle "$cc_dir" printVersion --configuration-cache -PgitSemver.location="$cc_loc_alt" -PgitSemver.apiBaseUrl="$MOCK_URL/alt" -PgitSemver.repository="acme/custom-semver" -PgitSemver.version="latest")"
  echo "$out5" | grep -q '^COMPUTED_VERSION=44\.0\.0$' || { echo "$out5"; exit 1; }
  echo "$out5" | grep -q 'Configuration cache entry stored\.' || { echo "$out5"; exit 1; }

  out6="$(qa_run_gradle "$cc_dir" printVersion --configuration-cache -PgitSemver.binary="$cc_bin_1")"
  echo "$out6" | grep -q '^COMPUTED_VERSION=1\.0\.0$' || { echo "$out6"; exit 1; }
  echo "$out6" | grep -q 'Configuration cache entry stored\.' || { echo "$out6"; exit 1; }

  out7="$(qa_run_gradle "$cc_dir" printVersion --configuration-cache -PgitSemver.binary="$cc_bin_2")"
  echo "$out7" | grep -q '^COMPUTED_VERSION=2\.0\.0$' || { echo "$out7"; exit 1; }
  echo "$out7" | grep -q 'Configuration cache entry stored\.' || { echo "$out7"; exit 1; }
}

echo "[acceptance] Running wo002_source_cache_and_migration cases in parallel..."
qa_batch_init "$TMP_DIR/batch-logs"
qa_batch_submit "case1-defaults-and-tasks"         case1_defaults_and_tasks
qa_batch_submit "case2-source-scoped-isolation"    case2_source_scoped_and_isolation
qa_batch_submit "case3-prerelease-and-sidecars"    case3_prerelease_and_sidecars
qa_batch_submit "case4a-bad-digest"                case4a_bad_digest
qa_batch_submit "case4b-http-502"                  case4b_http_502
qa_batch_submit "case4c-tamper-and-corrupt-meta"   case4c_tamper_and_corrupt_meta
qa_batch_submit "case5-legacy-flat-migration"      case5_legacy_flat_migration
qa_batch_submit "case6a-precedence-local-and-alt"  case6a_precedence_local_and_alt
qa_batch_submit "case6b-adversarial-invalid"       case6b_adversarial_invalid_inputs
qa_batch_submit "case7-configuration-cache"        case7_configuration_cache
qa_batch_wait

echo "[acceptance] wo002_source_cache_and_migration passed"
