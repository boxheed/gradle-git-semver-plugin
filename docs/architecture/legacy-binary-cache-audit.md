# Legacy Binary Cache-Keying and Upgrade Audit

This audit documents the current `PSanetra/git-semver` resolution, download, caching, and invocation mechanics captured by WO-001 before WO-002 retargets the plugin to the new Rust binary.

## 1. Current Architecture & Defaults

### Extension Defaults (`GitSemverPluginExtension`)

| Property | Default | Notes |
| --- | --- | --- |
| `repository` | `"PSanetra/git-semver"` | Upstream GitHub repo (`owner/repo` or URL) |
| `version` | `"latest"` | GitHub release tag or `"latest"` |
| `location` | `".git-semver"` | Relative to `project.layout.projectDirectory` |
| `ttl` | `86_400_000L` (24 h) | Cache reuse window in milliseconds |
| `prefix` | `"v"` | Prefix prepended by `tagSemver` |
| `snapshotSuffix` | `"-SNAPSHOT"` | Appended by `GitSemverValueSource` when ahead or dirty |
| `defaultVersion` | `"0.0.0"` | Static fallback when `GitRepoStatus != VALID` |
| `stable` | `true` | Passed as `--stable=<boolean>` to `next` |
| `os` / `arch` | unset (`null`) | Falls back to `OS.Family.resolve()` / `OS.Arch.resolve()` |
| `flags` | `""` | Declared on extension, never read by tasks or `ValueSource` |
| `binary` | unset (`Property<File>`) | Declared on extension, never read by tasks or `ValueSource` |

### Release Locator (`GitHubClient`)

- **Base URL:** `DEFAULT_API_BASE_URL = "https://api.github.com"` (mutable test seam `apiBaseUrl`, reset via `GitHubClient.reset()`).
- **Endpoints:**
  - `version == "latest"`: `GET ${baseUrl}/repos/${repo}/releases/latest`
  - Otherwise: `GET ${baseUrl}/repos/${repo}/releases/tags/${version}`
- **Headers:** `Accept: application/vnd.github+json`, `X-GitHub-Api-Version: 2022-11-28`.
- **Repo normalization:** If `repo.startsWith("http")`, applies `Pattern.compile("https?://[^/]+/([^/]+/[^/]+?)(?:\\.git)?$")` and extracts group 1.
- **Asset matching:** First asset in `release.assets` where `asset.name.contains(os.id) && asset.name.contains(arch.id)`.
- **Memoization:** `resolve`, `getUrl`, and `getRelease` are static `.memoize()` closures (resettable in tests via `GitHubClient.resetCaches()`).

### Cache Directory, Naming & TTL Reuse (`GitSemverInstallation`)

- **Directory:** `<projectDir>/<location>` (default `<projectDir>/.git-semver`).
- **Binary filename:** `git-semver_<version>_<os.id>_<arch.id>[.exe]` (`.exe` only when `os == OS.Family.WINDOWS`).
- **Download & extraction (`downloadAndInstall`):**
  1. Writes `tmp_<binaryName>.tgz` inside `binary.getParentFile()` using `FileUtils.copyURLToFile(new URL(url), tmp, 120000, 120000)`.
  2. Extracts using `ArchiverFactory.createArchiver(ArchiveFormat.TAR, CompressionType.GZIP)` directly into `binary.getParentFile()`.
  3. Renames `<parent>/git-semver` (or `<parent>/git-semver.exe` on Windows) to `binary`.
  4. Calls `binary.setExecutable(true)` and `tmp.delete()`.
  5. Skips download if `binary.exists()` already.
- **TTL resolution (`resolveTtl`):**
  - Regex: `GitSemverInstallation.getBinaryName("v?(\\d+\\.\\d+\\.\\d+)", os, arch) + ".*"`
    - Linux amd64 example: `git-semver_v?(\d+\.\d+\.\d+)_linux_amd64.*`
    - Windows amd64 example: `git-semver_v?(\d+\.\d+\.\d+)_windows_amd64.exe.*`
  - Matches every file in `location` where `(file.name =~ binaryPatternRegex)`.
  - Considers a file valid when `(System.currentTimeMillis() - file.lastModified()) < ttl`.
  - Selects the matching unexpired file with the greatest `lastModified()`.
- **Memoization:** `binary`, `getBinaryName`, `resolveArtifact`, `os`, and `arch` are static `.memoize()` closures (resettable in tests via `GitSemverInstallation.resetCaches()`).

## 2. Upgrade-Safety Gaps for WO-002

### Gap 1: Missing Upstream Source Identity (`owner/repo`) in Cache Keys
The cache path (`.git-semver/git-semver_<version>_<os>_<arch>[.exe]`) encodes no repository/source identity. When WO-002 retargets `repository` from `PSanetra/git-semver` to the new Rust repository, an existing developer or CI workspace containing an unexpired `PSanetra/git-semver` binary will silently reuse the legacy binary for up to 24 hours.

### Gap 2: `resolveTtl` Ignores Pinned `toolVersion` and `repository`
`GitSemverInstallTask.ttl` calls `GitSemverInstallation.resolveTtl(location, arch, os, ttl)` without passing `version` or `repository`. Any unexpired binary matching `(os, arch)` satisfies a cache hit, even when a build explicitly pins a different `toolVersion` or switches `repository`.

### Gap 3: Missing Checksum/Integrity Verification and Sidecar Regex Hazard
Downloaded archives are not verified against a SHA-256 digest or GitHub release attestation, and no integrity metadata is stored alongside cached binaries. Furthermore, `resolveTtl`'s trailing `.*` causes sidecar files such as `git-semver_v6.10.0_linux_amd64.sha256` to match the binary regex and be selected as the executable when their `lastModified` is newer than the binary.

### Gap 4: Regex Misses Prerelease SemVer Tags and Unescaped Extension Dot
The pattern `v?(\d+\.\d+\.\d+)` rejects prerelease tags such as `v1.0.0-rc.1`, causing repeated cache misses and re-downloads for prerelease versions. On Windows, the literal `.` in `.exe` is also unescaped inside the regex.

### Gap 5: Hardcoded Archive Format, Binary Name, Non-Atomic Extraction, and Status Ordering
- `downloadAndInstall` hardcodes `.tgz` (`TAR` + `GZIP`) and cannot handle `.zip` (common for Windows releases) or raw executables.
- Inner executable name is hardcoded to `git-semver` / `git-semver.exe` at archive root (fails if an archive wraps files in a versioned subdirectory or renames the binary).
- `File.renameTo(binary)` return value is ignored, and extraction happens directly in `.git-semver/` without a temp subdirectory or cleanup in a `finally` block (failed extracts leave `tmp_*.tgz` or partial files behind).
- `GitHubClient.getRelease` parses the response body as JSON before checking `response.code == 200`, so non-JSON error responses (e.g., proxy HTML 502/503) throw a JSON parse error instead of the contextual `IOException`.

### Gap 6: JVM-Lifetime Static `.memoize()` Caches
Both `GitHubClient` (`resolve`, `getUrl`, `getRelease`) and `GitSemverInstallation` (`resolveArtifact`, `binary`, `getBinaryName`, `os`, `arch`) use unbounded static `.memoize()` closures. Under a persistent Gradle Daemon, a `"latest"` resolution is pinned for the lifetime of the daemon regardless of TTL expiry or new upstream releases.

### Gap 7: Unused Extension Properties and Incomplete Platform Matrix
- `GitSemverPluginExtension.flags` and `GitSemverPluginExtension.binary` are declared on the public extension DSL but ignored by all tasks and `GitSemverValueSource`.
- `GitSemverInstallAllTask` lists 5 targets (`linux/amd64`, `linux/arm64`, `darwin/amd64`, `darwin/arm64`, `windows/amd64`) and omits `windows/arm64`.
- `OS.Arch.findByName` rejects common aliases `"x86_64"` and `"aarch64"` (though `OS.Arch.resolve()` recognizes `"x86_64"`), and `OS.Arch.resolve()` defaults unrecognized architectures to `ARM64`.

## 3. Characterization Test Coverage (WO-001)

| Area | Spec File |
| --- | --- |
| Offline HTTP release resolution, URL normalization, asset matching, HTTP errors, memoization | `GitHubClientSpec` |
| OS/Arch name lookup, aliases, invalid inputs, fallback resolution | `OsSpec` |
| `.tgz` extraction, cleanup, TTL hit/miss/newest-mtime, legacy repo/version bypass, `.*` sidecar hazard, prerelease regex miss | `GitSemverInstallationSpec` |
| Plugin defaults, 5-target `installAllSemvers`, `installSemver`, `semver`, `nextSemver`, `gitStatus`, `tagSemver`, `GitRepoStatus` fallbacks | `GitSemverPluginSpec` |
| `computedVersion` clean/ahead/dirty/suffix/unstable states, `GitRepoStatus` fallbacks, error sentinels (`NO-PROJECT-DIR`, `INSTALL-FAILED`, `LATEST-FAILED`, `next` fallback) | `GitSemverValueSourceSpec` |
| End-to-end Gradle TestKit execution with local stub binaries | `GitSemverFunctionalSpec` |

## 4. Recommendations for WO-002

1. Scope cache paths by normalized source identity (e.g., `<location>/<owner>/<repo>/<version>/<os>-<arch>/...`) and match exact pinned `version` (only applying TTL to mutable selectors like `"latest"`).
2. Replace the loose `.*` regex with exact filename matching (or a dedicated manifest/lock file outside the binary scan glob) and verify SHA-256 digests before promoting binaries into place.
3. Extract into a temp directory and atomically move the validated binary into place inside a `try/finally` block that always removes temp files and checks move/rename results.
4. Scope memoization to a build/TTL window rather than JVM daemon lifetime, and check HTTP status before JSON parsing in `GitHubClient`.
