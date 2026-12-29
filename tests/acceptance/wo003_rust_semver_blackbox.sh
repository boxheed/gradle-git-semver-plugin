#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/tests/acceptance/lib/common.sh"

qa_unset_git_env
qa_detect_platform

TMP_DIR="$(mktemp -d /tmp/wo003-blackbox-XXXXXX)"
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

echo "[acceptance] Verifying README.md documents boxheed/git-semver and override settings"
python3 - "$REPO_ROOT/README.md" <<'PY'
import sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    readme = fh.read()
for token in [
    "boxheed/git-semver",
    "PSanetra/git-semver",
    "SHA256SUMS",
    "-PgitSemver.repository",
    "GIT_SEMVER_REPOSITORY",
    "-PgitSemver.version",
    "GIT_SEMVER_VERSION",
    "-PgitSemver.location",
    "GIT_SEMVER_LOCATION",
    "-PgitSemver.binary",
    "GIT_SEMVER_BINARY",
    "-PgitSemver.apiBaseUrl",
    "GIT_SEMVER_API_BASE_URL",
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
rootProject.name = 'wo003-qa-consumer'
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
    if (providers.gradleProperty('dslOs').present) {
        os = providers.gradleProperty('dslOs').get()
    }
    if (providers.gradleProperty('dslArch').present) {
        arch = providers.gradleProperty('dslArch').get()
    }
    if (providers.gradleProperty('dslStable').present) {
        stable = providers.gradleProperty('dslStable').get().toBoolean()
    }
}

version = gitSemver.computedVersion.get()

tasks.register('printState') {
    def computedVer = gitSemver.computedVersion
    def extRepo = gitSemver.repository
    def extVer = gitSemver.version
    def extLoc = gitSemver.location
    def extBin = gitSemver.binary
    def extApi = gitSemver.apiBaseUrl
    def extStable = gitSemver.stable
    def projVer = project.version.toString()
    doLast {
        println "COMPUTED_VERSION=${computedVer.get()}"
        println "PROJECT_VERSION=${projVer}"
        println "EXT_REPO=${extRepo.getOrNull()}"
        println "EXT_VER=${extVer.getOrNull()}"
        println "EXT_LOC=${extLoc.getOrNull()}"
        println "EXT_BIN=${extBin.getOrNull()}"
        println "EXT_API=${extApi.getOrNull()}"
        println "EXT_STABLE=${extStable.getOrNull()}"
    }
}
EOF
}

echo "[acceptance] Starting local mock Rust + Legacy GitHub Releases server"
cat >"$TMP_DIR/mock_rust_github.py" <<'PY'
import hashlib
import io
import json
import sys
import tarfile
import threading
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

log_path, port_file = sys.argv[1:3]
LOG_LOCK = threading.Lock()

def sha256_hex(data):
    return hashlib.sha256(data).hexdigest()

def rust_script(current_out, next_out, tag_label):
    bump_json = "null" if current_out == next_out else '"patch"'
    return (
        "#!/usr/bin/env bash\n"
        f'if [[ -n "${{QA_CLI_LOG:-}}" ]]; then echo "RUST_BIN[{tag_label}] $*" >> "$QA_CLI_LOG"; fi\n'
        "cmd=\"${1:-}\"\n"
        "shift || true\n"
        "has_json=0\n"
        "repo_dir=\"\"\n"
        "prefix=\"\"\n"
        "while [[ $# -gt 0 ]]; do\n"
        "  case \"$1\" in\n"
        "    -w|--stable=*)\n"
        "      echo \"ERROR: unsupported legacy flag in rust git-semver: $1\" >&2\n"
        "      exit 2\n"
        "      ;;\n"
        "    --json)\n"
        "      has_json=1\n"
        "      shift\n"
        "      ;;\n"
        "    --repo)\n"
        "      repo_dir=\"${2:-}\"\n"
        "      shift 2\n"
        "      ;;\n"
        "    --prefix)\n"
        "      prefix=\"${2:-}\"\n"
        "      shift 2\n"
        "      ;;\n"
        "    *)\n"
        "      shift\n"
        "      ;;\n"
        "  esac\n"
        "done\n"
        "if [[ \"$has_json\" -ne 1 ]]; then\n"
        "  echo \"ERROR: missing --json flag\" >&2\n"
        "  exit 2\n"
        "fi\n"
        "if [[ \"$cmd\" == \"current\" && -n \"$repo_dir\" ]]; then\n"
        f"  printf '{{\"version\":\"%s\"}}\\n' '{current_out}'\n"
        "  exit 0\n"
        "elif [[ \"$cmd\" == \"next\" && -n \"$repo_dir\" ]]; then\n"
        f"  printf '{{\"current\":\"%s\",\"next\":\"%s\",\"bump\":{bump_json}}}\\n' '{current_out}' '{next_out}'\n"
        "  exit 0\n"
        "elif [[ \"$cmd\" == \"tag\" && -n \"$repo_dir\" ]]; then\n"
        f"  full_tag=\"${{prefix}}{next_out}\"\n"
        "  git -C \"$repo_dir\" tag -a \"$full_tag\" -m \"Release $full_tag\"\n"
        f"  printf '{{\"tag\":\"%s\",\"version\":\"%s\",\"dry_run\":false,\"kind\":\"annotated\"}}\\n' \"$full_tag\" '{next_out}'\n"
        "  exit 0\n"
        "fi\n"
        "echo \"ERROR: invalid args: $cmd\" >&2\n"
        "exit 2\n"
    ).encode("utf-8")

def legacy_script(latest_out, next_stable_out, next_unstable_out):
    return (
        "#!/usr/bin/env bash\n"
        'if [[ -n "${QA_CLI_LOG:-}" ]]; then echo "LEGACY_BIN $*" >> "$QA_CLI_LOG"; fi\n'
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

def make_targz_nested(top_dir, exe_name, exe_bytes, extra_entries=None):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tf:
        if exe_bytes is not None:
            path = f"{top_dir}/{exe_name}" if top_dir else exe_name
            ti = tarfile.TarInfo(path)
            ti.size = len(exe_bytes)
            ti.mode = 0o755
            tf.addfile(ti, io.BytesIO(exe_bytes))
        notes_path = f"{top_dir}/RELEASE_NOTES.md" if top_dir else "RELEASE_NOTES.md"
        notes = b"# Release Notes\n"
        ni = tarfile.TarInfo(notes_path)
        ni.size = len(notes)
        ni.mode = 0o644
        tf.addfile(ni, io.BytesIO(notes))
        for kind, name, payload in (extra_entries or []):
            if kind == "file":
                ei = tarfile.TarInfo(name)
                ei.size = len(payload)
                ei.mode = 0o644
                tf.addfile(ei, io.BytesIO(payload))
            elif kind == "symlink":
                si = tarfile.TarInfo(name)
                si.type = tarfile.SYMTYPE
                si.linkname = payload
                si.mode = 0o777
                tf.addfile(si)
            elif kind == "dir":
                di = tarfile.TarInfo(name)
                di.type = tarfile.DIRTYPE
                di.mode = 0o755
                tf.addfile(di)
    return buf.getvalue()

def make_zip_nested(top_dir, exe_name, exe_bytes, extra_files=None):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, mode="w", compression=zipfile.ZIP_DEFLATED) as zf:
        if exe_bytes is not None:
            path = f"{top_dir}/{exe_name}" if top_dir else exe_name
            zi = zipfile.ZipInfo(path)
            zi.external_attr = 0o755 << 16
            zf.writestr(zi, exe_bytes)
        notes_path = f"{top_dir}/RELEASE_NOTES.md" if top_dir else "RELEASE_NOTES.md"
        zf.writestr(notes_path, b"# Release Notes\n")
        for name, payload in (extra_files or []):
            zf.writestr(name, payload)
    return buf.getvalue()

def make_legacy_tgz(latest_out, next_stable_out, next_unstable_out):
    buf = io.BytesIO()
    script = legacy_script(latest_out, next_stable_out, next_unstable_out)
    with tarfile.open(fileobj=buf, mode="w:gz") as tf:
        ti = tarfile.TarInfo("git-semver")
        ti.size = len(script)
        ti.mode = 0o755
        tf.addfile(ti, io.BytesIO(script))
    return buf.getvalue()

TAG_V020 = "v0.2.0"
RUST_V020_TARGETS = [
    ("x86_64-unknown-linux-musl", "tar.gz", "git-semver", "1.2.3", "1.2.4", "musl"),
    ("x86_64-unknown-linux-gnu", "tar.gz", "git-semver", "1.2.3", "1.2.4", "gnu"),
    ("aarch64-unknown-linux-gnu", "tar.gz", "git-semver", "1.2.3", "1.2.4", "arm64-gnu"),
    ("x86_64-apple-darwin", "tar.gz", "git-semver", "1.2.3", "1.2.4", "darwin-amd64"),
    ("aarch64-apple-darwin", "tar.gz", "git-semver", "1.2.3", "1.2.4", "darwin-arm64"),
    ("x86_64-pc-windows-msvc", "zip", "git-semver.exe", "1.2.3", "1.2.4", "win-amd64"),
]

FILES = {}
V020_SUMS_LINES = []
V020_ASSETS_TEMPLATE = []

for target, ext, exe_name, cur_out, nxt_out, label in RUST_V020_TARGETS:
    fname = f"git-semver-{TAG_V020}-{target}.{ext}"
    top = f"git-semver-{TAG_V020}-{target}"
    script_bytes = rust_script(cur_out, nxt_out, label)
    if ext == "zip":
        blob = make_zip_nested(top, exe_name, script_bytes)
    else:
        blob = make_targz_nested(top, exe_name, script_bytes)
    dl_path = f"/dl/v020/{fname}"
    FILES[dl_path] = blob
    digest = sha256_hex(blob)
    V020_SUMS_LINES.append(f"{digest}  {fname}")
    V020_ASSETS_TEMPLATE.append((fname, dl_path, f"sha256:{digest}"))

for sidecar_name in [
    f"git-semver-{TAG_V020}-x86_64-unknown-linux-musl.tar.gz.sha256",
    f"git-semver-{TAG_V020}-x86_64-unknown-linux-musl.tar.gz.sig",
    f"git-semver-{TAG_V020}-x86_64-unknown-linux-musl.tar.gz.asc",
    f"git-semver-{TAG_V020}-x86_64-unknown-linux-musl.txt",
    f"git-semver-{TAG_V020}-x86_64-unknown-linux-musl.json",
]:
    FILES[f"/dl/v020/{sidecar_name}"] = b"sidecar\n"
    V020_ASSETS_TEMPLATE.append((sidecar_name, f"/dl/v020/{sidecar_name}", None))

V020_SUMS_BYTES = ("\n".join(V020_SUMS_LINES) + "\n").encode("utf-8")
FILES["/dl/v020/SHA256SUMS"] = V020_SUMS_BYTES
V020_SUMS_DIGEST = f"sha256:{sha256_hex(V020_SUMS_BYTES)}"

GNU_ONLY_NAME = "git-semver-v0.1.9-x86_64-unknown-linux-gnu.tar.gz"
GNU_ONLY_BLOB = make_targz_nested("git-semver-v0.1.9-x86_64-unknown-linux-gnu", "git-semver", rust_script("0.1.9", "0.1.9", "gnu-fallback"))
FILES[f"/dl/gnu-only/{GNU_ONLY_NAME}"] = GNU_ONLY_BLOB
FILES["/dl/gnu-only/SHA256SUMS"] = f"{sha256_hex(GNU_ONLY_BLOB)}  *{GNU_ONLY_NAME}\n".encode("utf-8")

RC1_NAME = "git-semver-v0.3.0-rc.1-x86_64-unknown-linux-musl.tar.gz"
RC1_BLOB = make_targz_nested("git-semver-v0.3.0-rc.1-x86_64-unknown-linux-musl", "git-semver", rust_script("0.3.0-rc.1", "0.3.0-rc.1", "rc1"))
FILES[f"/dl/rc1/{RC1_NAME}"] = RC1_BLOB
FILES["/dl/rc1/SHA256SUMS"] = f"{sha256_hex(RC1_BLOB)}  ./{RC1_NAME}\n".encode("utf-8")

ALT_NAME = "git-semver-v0.9.0-x86_64-unknown-linux-musl.tar.gz"
ALT_BLOB = make_targz_nested("git-semver-v0.9.0-x86_64-unknown-linux-musl", "git-semver", rust_script("44.0.0", "44.0.0", "alt"))
FILES[f"/dl/alt/{ALT_NAME}"] = ALT_BLOB
FILES["/dl/alt/SHA256SUMS"] = f"{sha256_hex(ALT_BLOB)}  {ALT_NAME}\n".encode("utf-8")

ACME_NAME = "git-semver-v0.5.0-x86_64-unknown-linux-musl.tar.gz"
ACME_BLOB = make_targz_nested("git-semver-v0.5.0-x86_64-unknown-linux-musl", "git-semver", rust_script("7.0.0", "7.0.0", "acme"))
FILES[f"/dl/acme/{ACME_NAME}"] = ACME_BLOB
FILES["/dl/acme/SHA256SUMS"] = f"{sha256_hex(ACME_BLOB)}  {ACME_NAME}\n".encode("utf-8")

for os_n in ["linux", "darwin"]:
    for arch_n in ["amd64", "arm64"]:
        leg_name = f"git-semver_v6.10.0_{os_n}_{arch_n}.tgz"
        leg_blob = make_legacy_tgz("6.10.0", "6.10.1", "6.10.1-rc.1")
        FILES[f"/dl/legacy/{leg_name}"] = leg_blob

def reg_bad(tag, fname, blob, sums_bytes, sums_digest=None, asset_digest=None, include_sums=True):
    FILES[f"/dl/bad/{tag}/{fname}"] = blob
    if include_sums:
        FILES[f"/dl/bad/{tag}/SHA256SUMS"] = sums_bytes
    return {
        "tag": tag,
        "fname": fname,
        "dl_path": f"/dl/bad/{tag}/{fname}",
        "sums_path": f"/dl/bad/{tag}/SHA256SUMS",
        "sums_digest": sums_digest,
        "asset_digest": asset_digest if asset_digest is not None else f"sha256:{sha256_hex(blob)}",
        "include_sums": include_sums,
    }

GOOD_TAR = make_targz_nested("git-semver-v9.0.0-x86_64-unknown-linux-musl", "git-semver", rust_script("9.0.0", "9.0.0", "bad"))
GOOD_TAR_SHA = sha256_hex(GOOD_TAR)

BAD_CASES = {}
BAD_CASES["v-missing-sums"] = reg_bad("v-missing-sums", "git-semver-v-missing-sums-x86_64-unknown-linux-musl.tar.gz", GOOD_TAR, b"", include_sums=False)
BAD_CASES["v-malformed-sums"] = reg_bad("v-malformed-sums", "git-semver-v-malformed-sums-x86_64-unknown-linux-musl.tar.gz", GOOD_TAR, b"not-a-valid-sha256-line\n")
BAD_CASES["v-missing-entry"] = reg_bad("v-missing-entry", "git-semver-v-missing-entry-x86_64-unknown-linux-musl.tar.gz", GOOD_TAR, f"{GOOD_TAR_SHA}  some-other-file.tar.gz\n".encode("utf-8"))
BAD_CASES["v-hash-mismatch"] = reg_bad("v-hash-mismatch", "git-semver-v-hash-mismatch-x86_64-unknown-linux-musl.tar.gz", GOOD_TAR, f"{'0'*64}  git-semver-v-hash-mismatch-x86_64-unknown-linux-musl.tar.gz\n".encode("utf-8"))
TRAV_TAR = make_targz_nested("git-semver-v-trav-tar-x86_64-unknown-linux-musl", "git-semver", rust_script("1.0.0", "1.0.0", "trav"), extra_entries=[("file", "../../evil.txt", b"pwned\n")])
BAD_CASES["v-trav-tar"] = reg_bad("v-trav-tar", "git-semver-v-trav-tar-x86_64-unknown-linux-musl.tar.gz", TRAV_TAR, f"{sha256_hex(TRAV_TAR)}  git-semver-v-trav-tar-x86_64-unknown-linux-musl.tar.gz\n".encode("utf-8"))
TRAV_ZIP = make_zip_nested("git-semver-v-trav-zip-x86_64-pc-windows-msvc", "git-semver.exe", b"exe", extra_files=[("../escape.txt", b"pwned\n")])
BAD_CASES["v-trav-zip"] = reg_bad("v-trav-zip", "git-semver-v-trav-zip-x86_64-pc-windows-msvc.zip", TRAV_ZIP, f"{sha256_hex(TRAV_ZIP)}  git-semver-v-trav-zip-x86_64-pc-windows-msvc.zip\n".encode("utf-8"))
BAD_CASES["v-empty-sums"] = reg_bad("v-empty-sums", "git-semver-v-empty-sums-x86_64-unknown-linux-musl.tar.gz", GOOD_TAR, b"   \n\n")
DUP_NAME = "git-semver-v-dup-sums-x86_64-unknown-linux-musl.tar.gz"
BAD_CASES["v-dup-sums"] = reg_bad("v-dup-sums", DUP_NAME, GOOD_TAR, f"{GOOD_TAR_SHA}  {DUP_NAME}\n{'a'*64}  {DUP_NAME}\n".encode("utf-8"))
BAD_CASES["v-sums-trav"] = reg_bad("v-sums-trav", "git-semver-v-sums-trav-x86_64-unknown-linux-musl.tar.gz", GOOD_TAR, f"{GOOD_TAR_SHA}  ../git-semver-v-sums-trav-x86_64-unknown-linux-musl.tar.gz\n".encode("utf-8"))
SYMLINK_TAR = make_targz_nested("git-semver-v-symlink-x86_64-unknown-linux-musl", "git-semver", rust_script("1.0.0", "1.0.0", "sym"), extra_entries=[("symlink", "git-semver-v-symlink-x86_64-unknown-linux-musl/escape-link", "/etc/passwd")])
BAD_CASES["v-symlink"] = reg_bad("v-symlink", "git-semver-v-symlink-x86_64-unknown-linux-musl.tar.gz", SYMLINK_TAR, f"{sha256_hex(SYMLINK_TAR)}  git-semver-v-symlink-x86_64-unknown-linux-musl.tar.gz\n".encode("utf-8"))
SUMS_BAD_DIGEST_NAME = "git-semver-v-sums-digest-x86_64-unknown-linux-musl.tar.gz"
BAD_CASES["v-sums-digest"] = reg_bad("v-sums-digest", SUMS_BAD_DIGEST_NAME, GOOD_TAR, f"{GOOD_TAR_SHA}  {SUMS_BAD_DIGEST_NAME}\n".encode("utf-8"), sums_digest=f"sha256:{'f'*64}")
ASSET_BAD_DIGEST_NAME = "git-semver-v-asset-digest-x86_64-unknown-linux-musl.tar.gz"
BAD_CASES["v-asset-digest"] = reg_bad("v-asset-digest", ASSET_BAD_DIGEST_NAME, GOOD_TAR, f"{GOOD_TAR_SHA}  {ASSET_BAD_DIGEST_NAME}\n".encode("utf-8"), asset_digest=f"sha256:{'e'*64}")
NO_BIN_TAR = make_targz_nested("git-semver-v-no-bin-x86_64-unknown-linux-musl", "git-semver", None)
BAD_CASES["v-no-bin"] = reg_bad("v-no-bin", "git-semver-v-no-bin-x86_64-unknown-linux-musl.tar.gz", NO_BIN_TAR, f"{sha256_hex(NO_BIN_TAR)}  git-semver-v-no-bin-x86_64-unknown-linux-musl.tar.gz\n".encode("utf-8"))
ABS_ZIP = make_zip_nested("git-semver-v-abs-zip-x86_64-pc-windows-msvc", "git-semver.exe", b"exe", extra_files=[("/tmp/evil.txt", b"pwned\n")])
BAD_CASES["v-abs-zip"] = reg_bad("v-abs-zip", "git-semver-v-abs-zip-x86_64-pc-windows-msvc.zip", ABS_ZIP, f"{sha256_hex(ABS_ZIP)}  git-semver-v-abs-zip-x86_64-pc-windows-msvc.zip\n".encode("utf-8"))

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

        if self.path in (
            "/repos/boxheed/git-semver/releases/latest",
            "/repos/boxheed/git-semver/releases/tags/v0.2.0",
        ):
            assets = [
                {"name": name, "browser_download_url": f"{base}{dl}", **({"digest": dig} if dig else {})}
                for name, dl, dig in V020_ASSETS_TEMPLATE
            ]
            assets.append({
                "name": "SHA256SUMS",
                "browser_download_url": f"{base}/dl/v020/SHA256SUMS",
                "digest": V020_SUMS_DIGEST,
            })
            self.send_json(200, {"tag_name": TAG_V020, "assets": assets})
            return

        if self.path == "/repos/boxheed/git-semver/releases/tags/v0.1.9":
            self.send_json(200, {
                "tag_name": "v0.1.9",
                "assets": [
                    {"name": GNU_ONLY_NAME, "browser_download_url": f"{base}/dl/gnu-only/{GNU_ONLY_NAME}"},
                    {"name": "SHA256SUMS", "browser_download_url": f"{base}/dl/gnu-only/SHA256SUMS"},
                ],
            })
            return

        if self.path == "/repos/boxheed/git-semver/releases/tags/v0.3.0-rc.1":
            self.send_json(200, {
                "tag_name": "v0.3.0-rc.1",
                "assets": [
                    {"name": RC1_NAME, "browser_download_url": f"{base}/dl/rc1/{RC1_NAME}"},
                    {"name": "SHA256SUMS", "browser_download_url": f"{base}/dl/rc1/SHA256SUMS"},
                ],
            })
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

        if self.path in (
            "/repos/PSanetra/git-semver/releases/latest",
            "/repos/PSanetra/git-semver/releases/tags/v6.10.0",
        ):
            assets = []
            for os_n in ["linux", "darwin"]:
                for arch_n in ["amd64", "arm64"]:
                    leg_name = f"git-semver_v6.10.0_{os_n}_{arch_n}.tgz"
                    dig = sha256_hex(FILES[f"/dl/legacy/{leg_name}"])
                    assets.append({
                        "name": leg_name,
                        "browser_download_url": f"{base}/dl/legacy/{leg_name}",
                        "digest": f"sha256:{dig}",
                    })
            self.send_json(200, {"tag_name": "v6.10.0", "assets": assets})
            return

        prefix = "/repos/boxheed/git-semver/releases/tags/"
        if self.path.startswith(prefix):
            tag = self.path[len(prefix):]
            if tag in BAD_CASES:
                bc = BAD_CASES[tag]
                assets = [{
                    "name": bc["fname"],
                    "browser_download_url": f"{base}{bc['dl_path']}",
                    "digest": bc["asset_digest"],
                }]
                if bc["include_sums"]:
                    sums_entry = {
                        "name": "SHA256SUMS",
                        "browser_download_url": f"{base}{bc['sums_path']}",
                    }
                    if bc["sums_digest"]:
                        sums_entry["digest"] = bc["sums_digest"]
                    assets.append(sums_entry)
                self.send_json(200, {"tag_name": tag, "assets": assets})
                return

        self.send_json(404, {"message": "Not Found"})

server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(port_file, "w", encoding="utf-8") as fh:
    fh.write(str(server.server_port))
server.serve_forever()
PY

python3 "$TMP_DIR/mock_rust_github.py" "$MOCK_LOG" "$MOCK_PORT_FILE" &
MOCK_PID=$!
MOCK_PORT="$(qa_wait_for_port_file "$MOCK_PORT_FILE")"
MOCK_URL="http://127.0.0.1:${MOCK_PORT}"
echo "[acceptance] Mock server listening on $MOCK_URL"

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

case1_default_rust_cli() {
  local work="$TMP_DIR/cases/case1"
  local dir="$work/consumer"
  local loc_main="$work/loc-main"
  local cli_log="$work/cli.log"
  qa_clone_dir "$BASE_CONSUMER" "$dir"
  : >"$cli_log"

  local out
  out="$(QA_CLI_LOG="$cli_log" qa_run_gradle "$dir" installSemver semver nextSemver printState -PgitSemver.location="$loc_main" -PgitSemver.apiBaseUrl="$MOCK_URL")"
  echo "$out" | grep -q '^EXT_REPO=boxheed/git-semver$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^EXT_VER=latest$' || { echo "$out"; exit 1; }
  echo "$out" | grep -q '^COMPUTED_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out"; exit 1; }

  local expected_bin="$loc_main/boxheed__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v0.2.0_${OS_ID}_${ARCH_ID}"
  local expected_meta="${expected_bin}.meta.json"
  [[ -x "$expected_bin" ]] || { echo "Missing expected Rust binary: $expected_bin" >&2; exit 1; }
  [[ -f "$expected_meta" ]] || { echo "Missing expected metadata: $expected_meta" >&2; exit 1; }

  if find "$loc_main" \( -name 'RELEASE_NOTES.md' -o -name 'SHA256SUMS' -o -name 'tmp_*' \) | grep -q .; then
    echo "[acceptance] FAIL: Leftover release/temp files found in $loc_main" >&2
    find "$loc_main" >&2
    exit 1
  fi

  python3 - "$expected_bin" "$expected_meta" "$OS_ID" "$ARCH_ID" <<'PY'
import hashlib, json, os, sys
bin_path, meta_path, os_id, arch_id = sys.argv[1:]
with open(bin_path, "rb") as fh:
    sha = hashlib.sha256(fh.read()).hexdigest()
with open(meta_path, "r", encoding="utf-8") as fh:
    m = json.load(fh)
assert m["schemaVersion"] == 1, m
assert m["repository"] == "boxheed/git-semver", m
assert m["sourceKey"] == "boxheed__git-semver", m
assert m["version"] == "v0.2.0", m
assert m["os"] == os_id, m
assert m["arch"] == arch_id, m
assert m["binaryName"] == os.path.basename(bin_path), m
assert m["binarySha256"] == sha, m
if os_id == "linux" and arch_id == "amd64":
    assert "x86_64-unknown-linux-musl" in m["assetName"], m
    assert m.get("targetTriple") == "x86_64-unknown-linux-musl", m
assert "SHA256SUMS" in (m.get("checksumSource") or ""), m
PY

  grep -q "RUST_BIN\[musl\] current --repo $dir --json" "$cli_log" || grep -q "current --repo $dir --json" "$cli_log" || { cat "$cli_log"; exit 1; }
  grep -q "next --repo $dir --json" "$cli_log" || { cat "$cli_log"; exit 1; }
  if grep -qE '(-w|--stable=)' "$cli_log"; then
    echo "[acceptance] FAIL: Unexpected legacy flag passed in Rust mode:" >&2
    cat "$cli_log" >&2
    exit 1
  fi

  : >"$cli_log"
  out="$(QA_CLI_LOG="$cli_log" qa_run_gradle "$dir" nextSemver tagSemver -PgitSemver.location="$loc_main" -PdslStable=false)"
  echo "$out" | grep -q '1\.2\.4' || { echo "$out"; exit 1; }
  git -C "$dir" rev-parse -q --verify refs/tags/v1.2.4 >/dev/null || {
    echo "[acceptance] FAIL: tagSemver did not create tag v1.2.4" >&2
    exit 1
  }
  if grep -q -- '--stable' "$cli_log"; then
    echo "[acceptance] FAIL: --stable flag must not be passed in Rust mode" >&2
    cat "$cli_log" >&2
    exit 1
  fi
}

case2_target_install() {
  local label="$1"
  local ver="$2"
  local dsl_os="$3"
  local dsl_arch="$4"
  local rel_expected="$5"
  local require_exec="$6"
  local work="$TMP_DIR/cases/case2-$label"
  local dir="$work/consumer"
  local loc="$work/loc"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  qa_run_gradle "$dir" installSemver -PgitSemver.location="$loc" -PgitSemver.version="$ver" -PgitSemver.apiBaseUrl="$MOCK_URL" -PdslOs="$dsl_os" -PdslArch="$dsl_arch" >/dev/null
  local full="$loc/$rel_expected"
  if [[ "$require_exec" == "1" ]]; then
    [[ -x "$full" ]] || { echo "Missing executable target binary: $full" >&2; exit 1; }
  else
    [[ -f "$full" ]] || { echo "Missing target binary: $full" >&2; exit 1; }
  fi
  [[ -f "${full}.meta.json" ]] || { echo "Missing metadata: ${full}.meta.json" >&2; exit 1; }
  if find "$loc" \( -name 'RELEASE_NOTES.md' -o -name 'SHA256SUMS' -o -name 'tmp_*' \) | grep -q .; then
    echo "[acceptance] FAIL: Leftover files found in $loc" >&2
    exit 1
  fi
}

case3_install_all_semvers() {
  local work="$TMP_DIR/cases/case3"
  local dir="$work/consumer"
  local loc_all="$work/loc-all"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  qa_run_gradle "$dir" installAllSemvers -PgitSemver.location="$loc_all" -PgitSemver.apiBaseUrl="$MOCK_URL" >/dev/null
  local rel
  for rel in \
    "boxheed__git-semver/linux_amd64/git-semver_v0.2.0_linux_amd64" \
    "boxheed__git-semver/linux_arm64/git-semver_v0.2.0_linux_arm64" \
    "boxheed__git-semver/darwin_amd64/git-semver_v0.2.0_darwin_amd64" \
    "boxheed__git-semver/darwin_arm64/git-semver_v0.2.0_darwin_arm64" \
    "boxheed__git-semver/windows_amd64/git-semver_v0.2.0_windows_amd64.exe"; do
    [[ -f "$loc_all/$rel" ]] || { echo "[acceptance] FAIL: installAllSemvers missing $rel" >&2; exit 1; }
    [[ -f "$loc_all/${rel}.meta.json" ]] || { echo "[acceptance] FAIL: installAllSemvers missing ${rel}.meta.json" >&2; exit 1; }
  done
  if find "$loc_all" \( -name 'RELEASE_NOTES.md' -o -name 'SHA256SUMS' -o -name 'tmp_*' \) | grep -q .; then
    echo "[acceptance] FAIL: installAllSemvers left temp/release files in $loc_all" >&2
    exit 1
  fi
}

case4_assert_install_fails() {
  local tag="$1"
  local os_override="$2"
  local arch_override="$3"
  local expected_regex="$4"
  local work="$TMP_DIR/cases/case4-$tag"
  local dir="$work/consumer"
  local bad_loc="$work/bad-loc"
  local log_f="$work/bad.log"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  if qa_run_gradle "$dir" installSemver --stacktrace \
      -PgitSemver.location="$bad_loc" \
      -PgitSemver.version="$tag" \
      -PgitSemver.apiBaseUrl="$MOCK_URL" \
      -PdslOs="$os_override" \
      -PdslArch="$arch_override" >"$log_f" 2>&1; then
    cat "$log_f"
    echo "[acceptance] FAIL: Expected failure for $tag, but installSemver succeeded" >&2
    exit 1
  fi
  if ! grep -qiE "$expected_regex" "$log_f"; then
    cat "$log_f"
    echo "[acceptance] FAIL: Missing expected error pattern '$expected_regex' for $tag" >&2
    exit 1
  fi
  if [[ -d "$bad_loc" ]] && find "$bad_loc" -type f | grep -q .; then
    echo "[acceptance] FAIL: Failure for $tag left files in cache $bad_loc" >&2
    find "$bad_loc" >&2
    exit 1
  fi
}

case4_invalid_platform() {
  local label="$1"
  local dsl_os="$2"
  local dsl_arch="$3"
  local work="$TMP_DIR/cases/case4-plat-$label"
  local dir="$work/consumer"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  if qa_run_gradle "$dir" installSemver -PgitSemver.location="$work/bad-loc" -PdslOs="$dsl_os" -PdslArch="$dsl_arch" >/dev/null 2>&1; then
    echo "[acceptance] FAIL: Invalid platform ($dsl_os/$dsl_arch) should fail" >&2
    exit 1
  fi
}

case5_isolation_and_legacy_rejection() {
  local work="$TMP_DIR/cases/case5"
  local dir="$work/consumer"
  local loc_iso="$work/loc-isolation"
  local loc_leg="$work/loc-legacy"
  qa_clone_dir "$BASE_CONSUMER" "$dir"

  local psanetra_cached="$loc_iso/psanetra__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v6.10.0_${OS_ID}_${ARCH_ID}"
  local flat_legacy="$loc_iso/git-semver_v6.10.0_${OS_ID}_${ARCH_ID}"
  mkdir -p "$(dirname "$psanetra_cached")"
  cat >"$psanetra_cached" <<EOF
#!/usr/bin/env bash
touch "$work/psanetra_cached_executed"
printf '77.0.0'
EOF
  cat >"$flat_legacy" <<EOF
#!/usr/bin/env bash
touch "$work/flat_legacy_executed"
printf '88.0.0'
EOF
  chmod +x "$psanetra_cached" "$flat_legacy"
  python3 - "$psanetra_cached" "$OS_ID" "$ARCH_ID" <<'PY'
import hashlib, json, os, sys, time
path, os_id, arch_id = sys.argv[1:]
with open(path, "rb") as fh:
    sha = hashlib.sha256(fh.read()).hexdigest()
meta = {
    "schemaVersion": 1, "repository": "PSanetra/git-semver", "sourceKey": "psanetra__git-semver",
    "version": "v6.10.0", "os": os_id, "arch": arch_id, "binaryName": os.path.basename(path),
    "binarySha256": sha, "assetDigest": None, "assetName": "legacy.tgz",
    "downloadUrl": "https://example.invalid/legacy.tgz", "installedAt": int(time.time() * 1000),
}
with open(path + ".meta.json", "w", encoding="utf-8") as fh:
    json.dump(meta, fh)
PY
  touch -d '+10 minutes' "$psanetra_cached" "$flat_legacy"

  if qa_run_gradle "$dir" semver -PgitSemver.location="$loc_iso" >/dev/null 2>&1; then
    echo "[acceptance] FAIL: Default boxheed/git-semver reused non-boxheed cache offline" >&2
    exit 1
  fi
  [[ ! -e "$work/psanetra_cached_executed" ]] || { echo "FAIL: psanetra cached binary executed for boxheed!" >&2; exit 1; }
  [[ ! -e "$work/flat_legacy_executed" ]] || { echo "FAIL: flat legacy binary executed for boxheed!" >&2; exit 1; }

  local out
  out="$(qa_run_gradle "$dir" installSemver semver -PgitSemver.location="$loc_iso" -PgitSemver.apiBaseUrl="$MOCK_URL")"
  echo "$out" | grep -q '1\.2\.3' || { echo "$out"; exit 1; }
  [[ -x "$loc_iso/boxheed__git-semver/${OS_ID}_${ARCH_ID}/git-semver_v0.2.0_${OS_ID}_${ARCH_ID}" ]] || { echo "Missing boxheed binary" >&2; exit 1; }
  [[ -f "$psanetra_cached" ]] || { echo "Pre-existing psanetra binary was deleted!" >&2; exit 1; }
  [[ -f "$flat_legacy" ]] || { echo "Pre-existing flat legacy binary was deleted!" >&2; exit 1; }

  if out="$(GIT_SEMVER_REPOSITORY="PSanetra/git-semver" qa_run_gradle "$dir" semver -PgitSemver.location="$loc_leg" -PgitSemver.apiBaseUrl="$MOCK_URL" -PdslStable=false 2>&1)"; then
    echo "$out"
    echo "[acceptance] FAIL: GIT_SEMVER_REPOSITORY=PSanetra/git-semver should fail fast" >&2
    exit 1
  fi
  echo "$out" | grep -q 'PSanetra/git-semver' || { echo "$out"; exit 1; }
  echo "$out" | grep -q 'boxheed/git-semver' || { echo "$out"; exit 1; }

  if out="$(qa_run_gradle "$dir" nextSemver -PgitSemver.repository="psanetra/git-semver" -PgitSemver.location="$loc_iso" -PgitSemver.apiBaseUrl="$MOCK_URL" 2>&1)"; then
    echo "$out"
    echo "[acceptance] FAIL: -PgitSemver.repository=psanetra/git-semver should fail fast even with psanetra__git-semver cache" >&2
    exit 1
  fi
  echo "$out" | grep -q 'PSanetra/git-semver' || { echo "$out"; exit 1; }
  [[ ! -e "$work/psanetra_cached_executed" ]] || { echo "FAIL: psanetra cached binary executed on rejection!" >&2; exit 1; }

  if out="$(qa_run_gradle "$dir" nextSemver -PdslRepo="PSanetra/git-semver" -PgitSemver.location="$loc_leg" -PgitSemver.apiBaseUrl="$MOCK_URL" 2>&1)"; then
    echo "$out"
    echo "[acceptance] FAIL: dslRepo=PSanetra/git-semver should fail fast" >&2
    exit 1
  fi
  echo "$out" | grep -q 'PSanetra/git-semver' || { echo "$out"; exit 1; }

  if grep -q '/repos/PSanetra/git-semver/' "$MOCK_LOG"; then
    echo "[acceptance] FAIL: PSanetra/git-semver must fail fast before any HTTP call" >&2
    grep '/repos/PSanetra/git-semver/' "$MOCK_LOG" >&2
    exit 1
  fi
}

case6_local_rust_binary() {
  local work="$TMP_DIR/cases/case6"
  local dir="$work/consumer"
  local cli_log="$work/cli.log"
  qa_clone_dir "$BASE_CONSUMER" "$dir"
  mkdir -p "$dir/tools"

  local local_rust="$dir/tools/rust-local"
  cat >"$local_rust" <<EOF
#!/usr/bin/env bash
echo "LOCAL_RUST \$*" >> "$cli_log"
for arg in "\$@"; do
  case "\$arg" in
    -w|--stable=*)
      exit 8
      ;;
  esac
done
if [[ "\${1:-}" == "current" && "\${2:-}" == "--repo" && "\${4:-}" == "--json" ]]; then
  printf '{"version":"2.0.0"}\n'
elif [[ "\${1:-}" == "next" && "\${2:-}" == "--repo" && "\${4:-}" == "--json" ]]; then
  printf '{"current":"2.0.0","next":"2.1.0","bump":"minor"}\n'
else
  exit 9
fi
EOF
  chmod +x "$local_rust"
  : >"$cli_log"

  local out
  out="$(qa_run_gradle "$dir" printState semver -PgitSemver.binary="tools/rust-local" -PdslStable=false)"
  echo "$out" | grep -q '^COMPUTED_VERSION=2\.1\.0-SNAPSHOT$' || { echo "$out"; exit 1; }
  grep -q "LOCAL_RUST current --repo $dir --json" "$cli_log" || { cat "$cli_log"; exit 1; }
  grep -q "LOCAL_RUST next --repo $dir --json" "$cli_log" || { cat "$cli_log"; exit 1; }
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
  local cc_loc_2="$work/cc-loc-2"
  local cc_bin="$work/cc-rust-bin"
  printf '#!/usr/bin/env bash\nif [[ "${1:-}" == "current" ]]; then printf '\''{"version":"5.0.0"}'\''; else printf '\''{"current":"5.0.0","next":"5.0.0","bump":null}'\''; fi\n' >"$cc_bin"
  chmod +x "$cc_bin"

  local out1 out2 out3 out4 out5 out6
  out1="$(qa_run_gradle "$cc_dir" printState semver --configuration-cache -PgitSemver.location="$cc_loc" -PgitSemver.apiBaseUrl="$MOCK_URL")"
  echo "$out1" | grep -q '^COMPUTED_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out1"; exit 1; }
  echo "$out1" | grep -q 'Configuration cache entry stored\.' || { echo "$out1"; exit 1; }

  out2="$(qa_run_gradle "$cc_dir" printState semver --configuration-cache -PgitSemver.location="$cc_loc" -PgitSemver.apiBaseUrl="$MOCK_URL")"
  echo "$out2" | grep -q '^COMPUTED_VERSION=1\.2\.4-SNAPSHOT$' || { echo "$out2"; exit 1; }
  echo "$out2" | grep -q 'Reusing configuration cache\.' || { echo "$out2"; exit 1; }

  out3="$(qa_run_gradle "$cc_dir" printState --configuration-cache -PgitSemver.location="$cc_loc" -PgitSemver.apiBaseUrl="$MOCK_URL" -PgitSemver.version=v0.3.0-rc.1)"
  echo "$out3" | grep -q '^COMPUTED_VERSION=0\.3\.0-rc\.1$' || { echo "$out3"; exit 1; }
  echo "$out3" | grep -q 'Configuration cache entry stored\.' || { echo "$out3"; exit 1; }

  out4="$(qa_run_gradle "$cc_dir" printState --configuration-cache -PgitSemver.location="$cc_loc" -PgitSemver.apiBaseUrl="$MOCK_URL" -PgitSemver.repository=acme/custom-semver)"
  echo "$out4" | grep -q '^COMPUTED_VERSION=7\.0\.0$' || { echo "$out4"; exit 1; }
  echo "$out4" | grep -q 'Configuration cache entry stored\.' || { echo "$out4"; exit 1; }

  out5="$(GIT_SEMVER_API_BASE_URL="$MOCK_URL/alt" qa_run_gradle "$cc_dir" printState --configuration-cache -PgitSemver.location="$cc_loc_2")"
  echo "$out5" | grep -q '^COMPUTED_VERSION=44\.0\.0$' || { echo "$out5"; exit 1; }
  echo "$out5" | grep -q 'Configuration cache entry stored\.' || { echo "$out5"; exit 1; }

  out6="$(qa_run_gradle "$cc_dir" printState --configuration-cache -PgitSemver.binary="$cc_bin")"
  echo "$out6" | grep -q '^COMPUTED_VERSION=5\.0\.0$' || { echo "$out6"; exit 1; }
  echo "$out6" | grep -q 'Configuration cache entry stored\.' || { echo "$out6"; exit 1; }
}

echo "[acceptance] Running wo003_rust_semver_blackbox cases in parallel..."
qa_batch_init "$TMP_DIR/batch-logs"
qa_batch_submit "case1-default-rust-cli"      case1_default_rust_cli
qa_batch_submit "case2-gnu-fallback"          case2_target_install "gnu-fallback" "v0.1.9"     "linux"   "x86_64"  "boxheed__git-semver/linux_amd64/git-semver_v0.1.9_linux_amd64" "1"
qa_batch_submit "case2-prerelease"            case2_target_install "prerelease"   "v0.3.0-rc.1" "linux"  "amd64"   "boxheed__git-semver/linux_amd64/git-semver_v0.3.0-rc.1_linux_amd64" "1"
qa_batch_submit "case2-macos-x86_64"          case2_target_install "macos-x64"    "v0.2.0"     "macos"   "x86_64"  "boxheed__git-semver/darwin_amd64/git-semver_v0.2.0_darwin_amd64" "1"
qa_batch_submit "case2-linux-aarch64"         case2_target_install "linux-arm64"  "v0.2.0"     "linux"   "aarch64" "boxheed__git-semver/linux_arm64/git-semver_v0.2.0_linux_arm64" "1"
qa_batch_submit "case2-windows-zip"           case2_target_install "windows-zip"  "v0.2.0"     "windows" "x86_64"  "boxheed__git-semver/windows_amd64/git-semver_v0.2.0_windows_amd64.exe" "0"
qa_batch_submit "case3-install-all-semvers"   case3_install_all_semvers
qa_batch_submit "case4-v-missing-sums"        case4_assert_install_fails "v-missing-sums"   "linux"   "amd64" "SHA256SUMS"
qa_batch_submit "case4-v-malformed-sums"      case4_assert_install_fails "v-malformed-sums" "linux"   "amd64" "SHA256SUMS|malformed|invalid"
qa_batch_submit "case4-v-missing-entry"       case4_assert_install_fails "v-missing-entry"  "linux"   "amd64" "SHA256SUMS|missing|entry"
qa_batch_submit "case4-v-hash-mismatch"       case4_assert_install_fails "v-hash-mismatch"  "linux"   "amd64" "SHA-?256|checksum|digest|mismatch"
qa_batch_submit "case4-v-trav-tar"            case4_assert_install_fails "v-trav-tar"       "linux"   "amd64" "traversal|escape|path|\.\."
qa_batch_submit "case4-v-trav-zip"            case4_assert_install_fails "v-trav-zip"       "windows" "amd64" "traversal|escape|path|\.\."
qa_batch_submit "case4-v-empty-sums"          case4_assert_install_fails "v-empty-sums"     "linux"   "amd64" "SHA256SUMS|empty|missing"
qa_batch_submit "case4-v-dup-sums"            case4_assert_install_fails "v-dup-sums"       "linux"   "amd64" "duplicate|conflict|SHA256SUMS"
qa_batch_submit "case4-v-sums-trav"           case4_assert_install_fails "v-sums-trav"      "linux"   "amd64" "SHA256SUMS|traversal|invalid|\.\."
qa_batch_submit "case4-v-symlink"             case4_assert_install_fails "v-symlink"        "linux"   "amd64" "symlink|escape|traversal"
qa_batch_submit "case4-v-sums-digest"         case4_assert_install_fails "v-sums-digest"    "linux"   "amd64" "digest|SHA256SUMS|mismatch|checksum"
qa_batch_submit "case4-v-asset-digest"        case4_assert_install_fails "v-asset-digest"   "linux"   "amd64" "digest|mismatch|checksum|SHA-?256"
qa_batch_submit "case4-v-no-bin"              case4_assert_install_fails "v-no-bin"         "linux"   "amd64" "git-semver|executable|missing|not found"
qa_batch_submit "case4-v-abs-zip"             case4_assert_install_fails "v-abs-zip"        "windows" "amd64" "absolute|escape|traversal|path"
qa_batch_submit "case4-bad-os"                case4_invalid_platform "solaris" "solaris" "amd64"
qa_batch_submit "case4-bad-arch"              case4_invalid_platform "sparc64" "linux"   "sparc64"
qa_batch_submit "case5-isolation-and-rejection" case5_isolation_and_legacy_rejection
qa_batch_submit "case6-local-rust-binary"     case6_local_rust_binary
qa_batch_submit "case7-configuration-cache"   case7_configuration_cache
qa_batch_wait

echo "[acceptance] wo003_rust_semver_blackbox passed"
