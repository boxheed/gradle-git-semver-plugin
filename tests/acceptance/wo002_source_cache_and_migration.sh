#!/usr/bin/env bash
set -euo pipefail

unset GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP_DIR="$(mktemp -d /tmp/wo002-blackbox-XXXXXX)"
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
CC_DIR="$TMP_DIR/cc-consumer"
MOCK_DATA_DIR="$TMP_DIR/mock-data"
MOCK_LOG="$TMP_DIR/mock-requests.log"
MOCK_PORT_FILE="$TMP_DIR/mock-port"
mkdir -p "$PLUGIN_REPO" "$M2_REPO" "$CONSUMER_DIR" "$CC_DIR" "$MOCK_DATA_DIR"

tar -C "$REPO_ROOT" \
  --exclude='.gradle' \
  --exclude='build' \
  --exclude='buildSrc/.gradle' \
  --exclude='buildSrc/build' \
  --exclude='.git-semver' \
  -cf - . | tar -C "$PLUGIN_REPO" -xf -
chmod -R u+rwX "$PLUGIN_REPO"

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

run_gradle() {
  local dir="$1"
  shift
  (cd "$dir" && "$PLUGIN_REPO/gradlew" --offline --no-daemon --max-workers=1 "$@")
}

echo "[acceptance] Starting local mock GitHub Releases server"
cat >"$TMP_DIR/mock_github.py" <<'PY'
import hashlib
import io
import json
import os
import sys
import tarfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

os_id, arch_id, log_path, port_file = sys.argv[1:5]

def make_tgz(latest_out, next_out):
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
        "elif [[ \"$cmd\" == \"latest\" || \"$cmd\" == \"current\" ]]; then\n"
        f"  printf '%s' '{latest_out}'\n"
        "elif [[ \"$cmd\" == \"next\" ]]; then\n"
        f"  printf '%s' '{next_out}'\n"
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

TGZ_PSANETRA_610, SHA_PSANETRA_610 = make_tgz("1.2.3", "1.2.3")
TGZ_PSANETRA_RC1, SHA_PSANETRA_RC1 = make_tgz("2.0.0-rc.1", "2.0.0-rc.1")
TGZ_OTHER_610, SHA_OTHER_610 = make_tgz("99.0.0", "99.0.0")
TGZ_BAD_DIGEST, _ = make_tgz("55.0.0", "55.0.0")
TGZ_ALT_SERVER, SHA_ALT_SERVER = make_tgz("44.0.0", "44.0.0")

ARCHIVES = {
    "/dl/psanetra_v6.10.0.tgz": TGZ_PSANETRA_610,
    "/dl/psanetra_v1.0.0-rc.1.tgz": TGZ_PSANETRA_RC1,
    "/dl/other_v6.10.0.tgz": TGZ_OTHER_610,
    "/dl/bad_v1.0.0.tgz": TGZ_BAD_DIGEST,
    "/dl/alt_v6.10.0.tgz": TGZ_ALT_SERVER,
}

class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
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
        asset_name = f"git-semver_{{ver}}_{os_id}_{arch_id}.tgz"

        if self.path in ARCHIVES:
            data = ARCHIVES[self.path]
            self.send_response(200)
            self.send_header("Content-Type", "application/gzip")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return

        if self.path in (
            "/repos/PSanetra/git-semver/releases/latest",
            "/repos/PSanetra/git-semver/releases/tags/v6.10.0",
        ):
            self.send_json(200, {
                "tag_name": "v6.10.0",
                "assets": [{
                    "name": asset_name.format(ver="v6.10.0"),
                    "browser_download_url": f"{base}/dl/psanetra_v6.10.0.tgz",
                    "digest": f"sha256:{SHA_PSANETRA_610}",
                }],
            })
            return

        if self.path == "/repos/PSanetra/git-semver/releases/tags/v1.0.0-rc.1":
            # Omit digest intentionally to verify assetDigest: null handling
            self.send_json(200, {
                "tag_name": "v1.0.0-rc.1",
                "assets": [{
                    "name": asset_name.format(ver="v1.0.0-rc.1"),
                    "browser_download_url": f"{base}/dl/psanetra_v1.0.0-rc.1.tgz",
                }],
            })
            return

        if self.path in (
            "/repos/other-org/git-semver/releases/latest",
            "/repos/other-org/git-semver/releases/tags/v6.10.0",
        ):
            self.send_json(200, {
                "tag_name": "v6.10.0",
                "assets": [{
                    "name": asset_name.format(ver="v6.10.0"),
                    "browser_download_url": f"{base}/dl/other_v6.10.0.tgz",
                    "digest": f"sha256:{SHA_OTHER_610}",
                }],
            })
            return

        if self.path == "/repos/bad-digest/git-semver/releases/latest":
            self.send_json(200, {
                "tag_name": "v1.0.0",
                "assets": [{
                    "name": asset_name.format(ver="v1.0.0"),
                    "browser_download_url": f"{base}/dl/bad_v1.0.0.tgz",
                    "digest": "sha256:" + ("0" * 64),
                }],
            })
            return

        if self.path == "/repos/html-error/git-semver/releases/latest":
            html = b"<html><body><h1>502 Bad Gateway</h1></body></html>"
            self.send_response(502)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(html)))
            self.end_headers()
            self.wfile.write(html)
            return

        if self.path == "/alt/repos/PSanetra/git-semver/releases/latest":
            self.send_json(200, {
                "tag_name": "v6.10.0",
                "assets": [{
                    "name": asset_name.format(ver="v6.10.0"),
                    "browser_download_url": f"{base}/dl/alt_v6.10.0.tgz",
                    "digest": f"sha256:{SHA_ALT_SERVER}",
                }],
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
for _ in $(seq 1 50); do
  [[ -s "$MOCK_PORT_FILE" ]] && break
  sleep 0.1
done
MOCK_PORT="$(cat "$MOCK_PORT_FILE")"
MOCK_URL="http://127.0.0.1:${MOCK_PORT}"
echo "[acceptance] Mock GitHub server listening on $MOCK_URL"

init_git_repo "$CONSUMER_DIR"
write_consumer_files "$CONSUMER_DIR"
printf '.gradle/\n.git-semver/\nbuild/\ntools/\n' >"$CONSUMER_DIR/.gitignore"
echo "hello" >"$CONSUMER_DIR/README.md"
git -C "$CONSUMER_DIR" add .gitignore settings.gradle build.gradle README.md
git -C "$CONSUMER_DIR" commit -q -m "chore: initial commit"
git -C "$CONSUMER_DIR" tag v1.2.3

echo "[acceptance] Case 1: Defaults and task registration"
out="$(run_gradle "$CONSUMER_DIR" printVersion verifyTasks)"
echo "$out" | grep -q '^EXT_REPO=boxheed/git-semver$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^EXT_VER=latest$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^EXT_LOC=.git-semver$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^EXT_BIN=null$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^EXT_API=null$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^ALL_TASKS_PRESENT=true$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^COMPUTED_VERSION=0\.0\.0-INSTALL-FAILED$' || { echo "$out"; exit 1; }

echo "[acceptance] Case 2: Source-scoped install, .meta.json schema, archive cleanup, URL normalization, and cross-repo isolation"
LOC_MAIN="$TMP_DIR/loc-main"
: >"$MOCK_LOG"
out="$(run_gradle "$CONSUMER_DIR" installSemver semver -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.location="$LOC_MAIN" -PgitSemver.apiBaseUrl="$MOCK_URL")"
echo "$out" | grep -q '1\.2\.3' || { echo "$out"; exit 1; }

PSANETRA_BIN="$LOC_MAIN/psanetra__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v6.10.0_${OS_ID}_${ARCH_ID}"
PSANETRA_META="${PSANETRA_BIN}.meta.json"
[[ -x "$PSANETRA_BIN" ]] || { echo "Missing expected binary: $PSANETRA_BIN" >&2; exit 1; }
[[ -f "$PSANETRA_META" ]] || { echo "Missing expected metadata: $PSANETRA_META" >&2; exit 1; }

# Verify no loose LICENSE/README.md/tmp_*.tgz left in <location> or source-scoped dir
if find "$LOC_MAIN" -maxdepth 3 \( -name 'LICENSE' -o -name 'README.md' -o -name 'tmp_*' \) | grep -q .; then
  echo "[acceptance] FAIL: Leftover archive/temp files found in $LOC_MAIN" >&2
  find "$LOC_MAIN" -maxdepth 3 >&2
  exit 1
fi

python3 - "$PSANETRA_BIN" "$PSANETRA_META" "$OS_ID" "$ARCH_ID" "$MOCK_URL" <<'PY'
import hashlib, json, os, sys
bin_path, meta_path, os_id, arch_id, mock_url = sys.argv[1:]
with open(bin_path, "rb") as fh:
    actual_sha = hashlib.sha256(fh.read()).hexdigest()
with open(meta_path, "r", encoding="utf-8") as fh:
    m = json.load(fh)
assert m["schemaVersion"] == 1, m
assert m["repository"] == "PSanetra/git-semver", m
assert m["sourceKey"] == "psanetra__git-semver", m
assert m["version"] == "v6.10.0", m
assert m["os"] == os_id, m
assert m["arch"] == arch_id, m
assert m["binaryName"] == os.path.basename(bin_path), m
assert m["binarySha256"] == actual_sha, m
assert isinstance(m["assetDigest"], str) and m["assetDigest"].startswith("sha256:"), m
assert m["assetName"] == f"git-semver_v6.10.0_{os_id}_{arch_id}.tgz", m
assert m["downloadUrl"] == f"{mock_url}/dl/psanetra_v6.10.0.tgz", m
assert isinstance(m["installedAt"], int) and m["installedAt"] > 0, m
PY

# URL variant maps to same cache key offline without hitting mock server
: >"$MOCK_LOG"
out="$(run_gradle "$CONSUMER_DIR" semver -PgitSemver.location="$LOC_MAIN" -PgitSemver.repository="https://github.com/PSanetra/git-semver.git" -PgitSemver.version=v6.10.0 -PgitSemver.apiBaseUrl="$MOCK_URL")"
echo "$out" | grep -q '1\.2\.3' || { echo "$out"; exit 1; }
if [[ -s "$MOCK_LOG" ]]; then
  echo "[acceptance] FAIL: Expected cache hit for URL variant without HTTP calls" >&2
  cat "$MOCK_LOG" >&2
  exit 1
fi

# Different repository with identical version tag v6.10.0 isolates completely
out="$(run_gradle "$CONSUMER_DIR" installSemver semver -PgitSemver.location="$LOC_MAIN" -PgitSemver.repository="other-org/git-semver" -PgitSemver.version=v6.10.0 -PgitSemver.apiBaseUrl="$MOCK_URL")"
echo "$out" | grep -q '99\.0\.0' || { echo "$out"; exit 1; }
OTHER_BIN="$LOC_MAIN/other-org__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v6.10.0_${OS_ID}_${ARCH_ID}"
[[ -x "$OTHER_BIN" ]] || { echo "Missing other-org binary: $OTHER_BIN" >&2; exit 1; }

# Switch back to PSanetra/git-semver -> runs 1.2.3, not 99.0.0
out="$(run_gradle "$CONSUMER_DIR" semver -PgitSemver.location="$LOC_MAIN" -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.version=v6.10.0)"
echo "$out" | grep -q '1\.2\.3' || { echo "$out"; exit 1; }

echo "[acceptance] Case 3: Prerelease pinned tag, pinned miss isolation, and sidecar file rejection"
out="$(run_gradle "$CONSUMER_DIR" semver -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.location="$LOC_MAIN" -PgitSemver.version=v1.0.0-rc.1 -PgitSemver.apiBaseUrl="$MOCK_URL")"
echo "$out" | grep -q '2\.0\.0-rc\.1' || { echo "$out"; exit 1; }
RC1_META="$LOC_MAIN/psanetra__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v1.0.0-rc.1_${OS_ID}_${ARCH_ID}.meta.json"
python3 - "$RC1_META" <<'PY'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    m = json.load(fh)
assert m["version"] == "v1.0.0-rc.1", m
assert m["assetDigest"] is None, m
PY

# Uncached pinned version offline must NOT fall back to v6.10.0 or v1.0.0-rc.1
if run_gradle "$CONSUMER_DIR" semver -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.location="$LOC_MAIN" -PgitSemver.version=v6.9.0 >/dev/null 2>&1; then
  echo "[acceptance] FAIL: Uncached pinned version v6.9.0 unexpectedly succeeded offline" >&2
  exit 1
fi

# Sidecar files with newer mtime must never be selected for version=latest
SIDECAR_DIR="$LOC_MAIN/psanetra__git-semver/${OS_ID}_${ARCH_ID}"
printf '{"fake":true}\n' >"$SIDECAR_DIR/zzz_newer.meta.json"
printf 'deadbeef\n' >"$SIDECAR_DIR/git-semver_v9.9.9_${OS_ID}_${ARCH_ID}.sha256"
printf 'garbage\n' >"$SIDECAR_DIR/tmp_partial.tgz"
chmod +x "$SIDECAR_DIR/zzz_newer.meta.json" "$SIDECAR_DIR/git-semver_v9.9.9_${OS_ID}_${ARCH_ID}.sha256" "$SIDECAR_DIR/tmp_partial.tgz"
touch -d '+5 minutes' "$SIDECAR_DIR/zzz_newer.meta.json" "$SIDECAR_DIR/git-semver_v9.9.9_${OS_ID}_${ARCH_ID}.sha256" "$SIDECAR_DIR/tmp_partial.tgz"
out="$(run_gradle "$CONSUMER_DIR" semver -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.location="$LOC_MAIN")"
if ! echo "$out" | grep -qE '1\.2\.3|2\.0\.0-rc\.1'; then
  echo "[acceptance] FAIL: Expected valid cached binary output, got:" >&2
  echo "$out" >&2
  exit 1
fi
rm -f "$SIDECAR_DIR/zzz_newer.meta.json" "$SIDECAR_DIR/git-semver_v9.9.9_${OS_ID}_${ARCH_ID}.sha256" "$SIDECAR_DIR/tmp_partial.tgz"

echo "[acceptance] Case 4: Archive digest mismatch, HTTP 502 error handling, and tamper/corrupt meta recovery"
if run_gradle "$CONSUMER_DIR" installSemver --stacktrace -PgitSemver.location="$LOC_MAIN" -PgitSemver.repository="bad-digest/git-semver" -PgitSemver.apiBaseUrl="$MOCK_URL" >"$TMP_DIR/bad_digest.log" 2>&1; then
  cat "$TMP_DIR/bad_digest.log"
  echo "[acceptance] FAIL: Digest mismatch should fail installSemver" >&2
  exit 1
fi
if ! grep -qiE 'digest|checksum|sha-?256|integrity|mismatch' "$TMP_DIR/bad_digest.log"; then
  cat "$TMP_DIR/bad_digest.log"
  echo "[acceptance] FAIL: Expected actionable integrity/digest error details in output" >&2
  exit 1
fi
if find "$LOC_MAIN" -path '*bad-digest*' -type f | grep -q .; then
  echo "[acceptance] FAIL: Digest mismatch left files in cache" >&2
  find "$LOC_MAIN" -path '*bad-digest*' >&2
  exit 1
fi

if run_gradle "$CONSUMER_DIR" installSemver --stacktrace -PgitSemver.location="$LOC_MAIN" -PgitSemver.repository="html-error/git-semver" -PgitSemver.apiBaseUrl="$MOCK_URL" >"$TMP_DIR/html_err.log" 2>&1; then
  cat "$TMP_DIR/html_err.log"
  echo "[acceptance] FAIL: HTTP 502 HTML response should fail installSemver" >&2
  exit 1
fi
grep -q '502' "$TMP_DIR/html_err.log" || {
  cat "$TMP_DIR/html_err.log"
  echo "[acceptance] FAIL: Expected contextual HTTP 502 error message" >&2
  exit 1
}

# Tamper with cached binary on disk -> offline fails & computedVersion returns INSTALL-FAILED; online re-fetches cleanly
printf '#!/usr/bin/env bash\necho TAMPERED\n' >"$PSANETRA_BIN"
chmod +x "$PSANETRA_BIN"
if out="$(run_gradle "$CONSUMER_DIR" semver -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.location="$LOC_MAIN" -PgitSemver.version=v6.10.0 2>&1)"; then
  echo "$out"
  echo "[acceptance] FAIL: Tampered binary should NOT execute offline" >&2
  exit 1
fi
out="$(run_gradle "$CONSUMER_DIR" printVersion -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.location="$LOC_MAIN" -PgitSemver.version=v6.10.0)"
echo "$out" | grep -q '^COMPUTED_VERSION=0\.0\.0-INSTALL-FAILED$' || { echo "$out"; exit 1; }

out="$(run_gradle "$CONSUMER_DIR" semver -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.location="$LOC_MAIN" -PgitSemver.version=v6.10.0 -PgitSemver.apiBaseUrl="$MOCK_URL")"
echo "$out" | grep -q '1\.2\.3' || { echo "$out"; exit 1; }

# Corrupt .meta.json -> offline fails, online re-fetches cleanly
printf '{broken-json' >"$PSANETRA_META"
if run_gradle "$CONSUMER_DIR" semver -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.location="$LOC_MAIN" -PgitSemver.version=v6.10.0 >/dev/null 2>&1; then
  echo "[acceptance] FAIL: Corrupt .meta.json should NOT allow execution offline" >&2
  exit 1
fi
out="$(run_gradle "$CONSUMER_DIR" semver -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.location="$LOC_MAIN" -PgitSemver.version=v6.10.0 -PgitSemver.apiBaseUrl="$MOCK_URL")"
echo "$out" | grep -q '1\.2\.3' || { echo "$out"; exit 1; }

echo "[acceptance] Case 5: Legacy flat-cache migration warning, non-execution, and unrelated file preservation"
LOC_MIG="$TMP_DIR/loc-migration"
mkdir -p "$LOC_MIG"
LEGACY_BIN="$LOC_MIG/git-semver_v6.10.0_${OS_ID}_${ARCH_ID}"
cat >"$LEGACY_BIN" <<EOF
#!/usr/bin/env bash
touch "$TMP_DIR/legacy_executed"
echo "77.77.77"
EOF
chmod +x "$LEGACY_BIN"
printf 'Keep license\n' >"$LOC_MIG/LICENSE"
printf 'Keep readme\n' >"$LOC_MIG/README.md"
printf 'Custom user note\n' >"$LOC_MIG/custom-user-file.txt"

if out="$(run_gradle "$CONSUMER_DIR" semver -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.location="$LOC_MIG" 2>&1)"; then
  echo "$out"
  echo "[acceptance] FAIL: Legacy flat binary should not execute offline" >&2
  exit 1
fi
echo "$out" | grep -qi 'legacy' || { echo "$out"; exit 1; }
[[ ! -e "$TMP_DIR/legacy_executed" ]] || { echo "[acceptance] FAIL: Legacy binary was executed!" >&2; exit 1; }

out="$(run_gradle "$CONSUMER_DIR" printVersion -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.location="$LOC_MIG")"
echo "$out" | grep -q '^COMPUTED_VERSION=0\.0\.0-INSTALL-FAILED$' || { echo "$out"; exit 1; }

out="$(run_gradle "$CONSUMER_DIR" semver -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.location="$LOC_MIG" -PgitSemver.apiBaseUrl="$MOCK_URL")"
echo "$out" | grep -q '1\.2\.3' || { echo "$out"; exit 1; }
echo "$out" | grep -qi 'ignoring legacy flat' || { echo "$out"; exit 1; }
[[ ! -e "$TMP_DIR/legacy_executed" ]] || { echo "[acceptance] FAIL: Legacy binary was executed during online fallback!" >&2; exit 1; }
[[ -x "$LOC_MIG/psanetra__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v6.10.0_${OS_ID}_${ARCH_ID}" ]] || { echo "Expected migrated source-scoped binary" >&2; exit 1; }
[[ -f "$LEGACY_BIN" ]] || { echo "Legacy binary was unexpectedly deleted" >&2; exit 1; }
grep -q 'Keep license' "$LOC_MIG/LICENSE" || exit 1
grep -q 'Keep readme' "$LOC_MIG/README.md" || exit 1
grep -q 'Custom user note' "$LOC_MIG/custom-user-file.txt" || exit 1

echo "[acceptance] Case 6: Overrides & precedence (DSL > -P > env > default), local binary offline mode, and adversarial inputs"
LOCAL_BIN_A="$CONSUMER_DIR/tools/local-bin-a"
LOCAL_BIN_B="$CONSUMER_DIR/tools/local-bin-b"
LOCAL_BIN_C="$CONSUMER_DIR/tools/local-bin-c"
mkdir -p "$CONSUMER_DIR/tools"
cat >"$LOCAL_BIN_A" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "current" ]]; then printf '{"version":"10.1.0"}\n'; else printf '{"current":"10.1.0","next":"10.1.1","bump":"patch"}\n'; fi
EOF
cat >"$LOCAL_BIN_B" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "current" ]]; then printf '{"version":"20.2.0"}\n'; else printf '{"current":"20.2.0","next":"20.2.1","bump":"patch"}\n'; fi
EOF
cat >"$LOCAL_BIN_C" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "current" ]]; then printf '{"version":"30.3.0"}\n'; else printf '{"current":"30.3.0","next":"30.3.1","bump":"patch"}\n'; fi
EOF
chmod +x "$LOCAL_BIN_A" "$LOCAL_BIN_B" "$LOCAL_BIN_C"

EMPTY_LOC="$TMP_DIR/never-created-cache"
# Env var works completely offline without creating cache
out="$(GIT_SEMVER_BINARY="tools/local-bin-a" GIT_SEMVER_LOCATION="$EMPTY_LOC" GIT_SEMVER_REPOSITORY="env/repo" GIT_SEMVER_VERSION="v1.0.0" GIT_SEMVER_API_BASE_URL="http://127.0.0.1:1/env" \
  run_gradle "$CONSUMER_DIR" printVersion semver nextSemver)"
echo "$out" | grep -q '^EXT_REPO=env/repo$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^EXT_VER=v1\.0\.0$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^COMPUTED_VERSION=10\.1\.1-SNAPSHOT$' || { echo "$out"; exit 1; }
[[ ! -e "$EMPTY_LOC" ]] || { echo "[acceptance] FAIL: Local binary mode touched cache dir $EMPTY_LOC" >&2; exit 1; }

# -P overrides env var
out="$(GIT_SEMVER_BINARY="tools/local-bin-a" GIT_SEMVER_REPOSITORY="env/repo" GIT_SEMVER_VERSION="v1.0.0" \
  run_gradle "$CONSUMER_DIR" printVersion -PgitSemver.binary="tools/local-bin-b" -PgitSemver.repository="prop/repo" -PgitSemver.version="v2.0.0")"
echo "$out" | grep -q '^EXT_REPO=prop/repo$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^EXT_VER=v2\.0\.0$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^COMPUTED_VERSION=20\.2\.1-SNAPSHOT$' || { echo "$out"; exit 1; }

# DSL overrides -P and env var
out="$(GIT_SEMVER_BINARY="tools/local-bin-a" GIT_SEMVER_REPOSITORY="env/repo" \
  run_gradle "$CONSUMER_DIR" printVersion -PgitSemver.binary="tools/local-bin-b" -PgitSemver.repository="prop/repo" \
  -PdslBinary="tools/local-bin-c" -PdslRepo="dsl/repo" -PdslVersion="v3.0.0" -PdslLocation="$EMPTY_LOC" -PdslApiBaseUrl="$MOCK_URL/alt")"
echo "$out" | grep -q '^EXT_REPO=dsl/repo$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^EXT_VER=v3\.0\.0$' || { echo "$out"; exit 1; }
echo "$out" | grep -q '^COMPUTED_VERSION=30\.3\.1-SNAPSHOT$' || { echo "$out"; exit 1; }

# Verify tagSemver works with local binary offline
cat >"$LOCAL_BIN_A" <<'EOF'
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
run_gradle "$CONSUMER_DIR" tagSemver -PgitSemver.binary="tools/local-bin-a" >/dev/null
git -C "$CONSUMER_DIR" rev-parse -q --verify refs/tags/v1.2.4 >/dev/null || {
  echo "[acceptance] FAIL: tagSemver did not create tag v1.2.4 with local binary" >&2
  exit 1
}

# Verify apiBaseUrl -P and env var override end-to-end against /alt endpoint
ALT_LOC="$TMP_DIR/loc-alt"
out="$(GIT_SEMVER_API_BASE_URL="$MOCK_URL/alt" run_gradle "$CONSUMER_DIR" semver -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.location="$ALT_LOC")"
echo "$out" | grep -q '44\.0\.0' || { echo "$out"; exit 1; }

# Adversarial invalid repository inputs
for bad_repo in "../evil/repo" "single-segment"; do
  if run_gradle "$CONSUMER_DIR" installSemver -PgitSemver.repository="$bad_repo" -PgitSemver.apiBaseUrl="$MOCK_URL" >/dev/null 2>&1; then
    echo "[acceptance] FAIL: Invalid repository '$bad_repo' should fail" >&2
    exit 1
  fi
done

# Adversarial invalid local binary paths: missing, directory, non-executable
if run_gradle "$CONSUMER_DIR" semver -PgitSemver.binary="$TMP_DIR/does-not-exist" >/dev/null 2>&1; then
  echo "[acceptance] FAIL: Missing binary path should fail" >&2
  exit 1
fi
if run_gradle "$CONSUMER_DIR" semver -PgitSemver.binary="$CONSUMER_DIR/tools" >/dev/null 2>&1; then
  echo "[acceptance] FAIL: Directory binary path should fail" >&2
  exit 1
fi
NON_EXEC="$TMP_DIR/non-exec-bin"
printf '#!/usr/bin/env bash\necho 1.0.0\n' >"$NON_EXEC"
chmod 644 "$NON_EXEC"
if run_gradle "$CONSUMER_DIR" semver -PgitSemver.binary="$NON_EXEC" >/dev/null 2>&1; then
  echo "[acceptance] FAIL: Non-executable binary path should fail" >&2
  exit 1
fi

echo "[acceptance] Case 7: Gradle 9.9.4 --configuration-cache hit and input invalidation"
init_git_repo "$CC_DIR"
write_consumer_files "$CC_DIR"
printf '.gradle/\n.git-semver/\nbuild/\n' >"$CC_DIR/.gitignore"
echo "cc" >"$CC_DIR/README.md"
git -C "$CC_DIR" add .gitignore settings.gradle build.gradle README.md
git -C "$CC_DIR" commit -q -m "chore: initial commit"
git -C "$CC_DIR" tag v1.0.0

CC_LOC="$TMP_DIR/cc-loc"
# Seed two repositories in CC_LOC via mock server first, plus two local binaries
CC_BIN_1="$TMP_DIR/cc-bin-1"
CC_BIN_2="$TMP_DIR/cc-bin-2"
printf '#!/usr/bin/env bash\nif [[ "${1:-}" == "current" ]]; then printf '\''{"version":"1.0.0"}'\''; else printf '\''{"current":"1.0.0","next":"1.0.0","bump":null}'\''; fi\n' >"$CC_BIN_1"
printf '#!/usr/bin/env bash\nif [[ "${1:-}" == "current" ]]; then printf '\''{"version":"2.0.0"}'\''; else printf '\''{"current":"2.0.0","next":"2.0.0","bump":null}'\''; fi\n' >"$CC_BIN_2"
chmod +x "$CC_BIN_1" "$CC_BIN_2"

out1="$(run_gradle "$CC_DIR" printVersion semver --configuration-cache -PgitSemver.location="$CC_LOC" -PgitSemver.apiBaseUrl="$MOCK_URL" -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.version="v6.10.0")"
echo "$out1" | grep -q '^COMPUTED_VERSION=1\.2\.3$' || { echo "$out1"; exit 1; }
echo "$out1" | grep -q 'Configuration cache entry stored\.' || { echo "$out1"; exit 1; }

out2="$(run_gradle "$CC_DIR" printVersion semver --configuration-cache -PgitSemver.location="$CC_LOC" -PgitSemver.apiBaseUrl="$MOCK_URL" -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.version="v6.10.0")"
echo "$out2" | grep -q '^COMPUTED_VERSION=1\.2\.3$' || { echo "$out2"; exit 1; }
echo "$out2" | grep -q 'Reusing configuration cache\.' || { echo "$out2"; exit 1; }

# Invalidate by repository change
out3="$(run_gradle "$CC_DIR" printVersion --configuration-cache -PgitSemver.location="$CC_LOC" -PgitSemver.apiBaseUrl="$MOCK_URL" -PgitSemver.repository="other-org/git-semver" -PgitSemver.version="v6.10.0")"
echo "$out3" | grep -q '^COMPUTED_VERSION=99\.0\.0$' || { echo "$out3"; exit 1; }
echo "$out3" | grep -q 'Configuration cache entry stored\.' || { echo "$out3"; exit 1; }

# Invalidate by version change
out4="$(run_gradle "$CC_DIR" printVersion --configuration-cache -PgitSemver.location="$CC_LOC" -PgitSemver.apiBaseUrl="$MOCK_URL" -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.version="v1.0.0-rc.1")"
echo "$out4" | grep -q '^COMPUTED_VERSION=2\.0\.0-rc\.1$' || { echo "$out4"; exit 1; }
echo "$out4" | grep -q 'Configuration cache entry stored\.' || { echo "$out4"; exit 1; }

# Invalidate by apiBaseUrl change (even with clean uncached location)
CC_LOC_ALT="$TMP_DIR/cc-loc-alt"
out5="$(run_gradle "$CC_DIR" printVersion --configuration-cache -PgitSemver.location="$CC_LOC_ALT" -PgitSemver.apiBaseUrl="$MOCK_URL/alt" -PgitSemver.repository="PSanetra/git-semver" -PgitSemver.version="latest")"
echo "$out5" | grep -q '^COMPUTED_VERSION=44\.0\.0$' || { echo "$out5"; exit 1; }
echo "$out5" | grep -q 'Configuration cache entry stored\.' || { echo "$out5"; exit 1; }

# Invalidate by binary change (and hit when binary unchanged)
out6="$(run_gradle "$CC_DIR" printVersion --configuration-cache -PgitSemver.binary="$CC_BIN_1")"
echo "$out6" | grep -q '^COMPUTED_VERSION=1\.0\.0$' || { echo "$out6"; exit 1; }
echo "$out6" | grep -q 'Configuration cache entry stored\.' || { echo "$out6"; exit 1; }

out7="$(run_gradle "$CC_DIR" printVersion --configuration-cache -PgitSemver.binary="$CC_BIN_2")"
echo "$out7" | grep -q '^COMPUTED_VERSION=2\.0\.0$' || { echo "$out7"; exit 1; }
echo "$out7" | grep -q 'Configuration cache entry stored\.' || { echo "$out7"; exit 1; }

echo "[acceptance] wo002_source_cache_and_migration passed"
