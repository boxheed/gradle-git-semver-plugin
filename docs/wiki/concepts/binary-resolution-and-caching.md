---
title: >-
    Binary Resolution and Caching
category: concepts
tags: [git-semver, github-client, caching, wo-001, wo-002]
relationships:
  - target: "[[concepts/version-computation-and-tasks]]"
    type: related_to
  - target: "[[concepts/offline-parity-testing]]"
    type: related_to
  - target: "[[references/wo-001-legacy-binary-parity-tests]]"
    type: derived_from
sources:
  - "repo:boxheed/gradle-git-semver-plugin#docs/architecture/legacy-binary-cache-audit.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-001-legacy-binary-parity-tests.md"
  - "repo:boxheed/gradle-git-semver-plugin@668c14b4faabf82975ef16e9a8e9ec02b38baf83"
summary: >-
    Legacy PSanetra/git-semver release resolution, .tgz extraction, 24h TTL caching, OS/arch mapping, and upgrade-safety gaps audited for WO-002.
provenance:
  extracted: 0.9
  inferred: 0.1
  ambiguous: 0.0
base_confidence: 0.54
lifecycle: draft
lifecycle_changed: 2026-12-28
tier: supporting
created: 2026-12-28T20:25:00Z
updated: 2026-12-28T20:25:00Z
---

# Binary Resolution and Caching

`gradle-git-semver-plugin` currently resolves and downloads prebuilt `PSanetra/git-semver` binaries on demand from GitHub Releases into a project-local cache directory. WO-001 locked down these mechanics with offline characterization tests and documented seven upgrade-safety gaps that WO-002 must address before retargeting the default binary source to the Rust rewrite.

## Release Resolution (`GitHubClient`)

- **API Endpoint & Headers:** `GitHubClient` defaults `apiBaseUrl` to `DEFAULT_API_BASE_URL` (`https://api.github.com`), requesting `/repos/${repo}/releases/latest` when `version == "latest"` or `/repos/${repo}/releases/tags/${version}` otherwise, with headers `Accept: application/vnd.github+json` and `X-GitHub-Api-Version: 2022-11-28`.
- **Repository Normalization:** When `repo` starts with `http`, `REPO_PATTERN` (`https?://[^/]+/([^/]+/[^/]+?)(?:\.git)?$`) extracts `owner/repo`.
- **Asset Matching:** `getUrl` picks the first release asset where `asset.name.contains(os.id) && asset.name.contains(arch.id)`.
- **Testability Seams (WO-001):** `apiBaseUrl` is a `volatile` field and static `.memoize()` closures (`resolve`, `getUrl`, `getRelease`) are backed by `*_IMPL` constants so tests can reset state via `GitHubClient.resetCaches()` or `GitHubClient.reset()` without altering production defaults.

## Platform Mapping (`OS`)

- **`OS.Family`:** Maps `WINDOWS` (`"windows"`), `LINUX` (`"linux"`), and `MAC` (`"darwin"`). `findByName` matches enum names or IDs case-insensitively after trimming; blank or `"current"` falls back to `OS.Family.resolve()` via `SystemUtils`.
- **`OS.Arch`:** Maps `AMD64` (`"amd64"`) and `ARM64` (`"arm64"`). `findByName` rejects aliases like `"x86_64"` and `"aarch64"` (`null`), whereas `OS.Arch.resolve()` maps `"x86_64"` / `"amd64"` to `AMD64` and defaults any other `SystemUtils.OS_ARCH` value to `ARM64`.

## Cache Layout, Extraction & TTL Reuse (`GitSemverInstallation`)

- **Cache Location & Naming:** Defaults to `<projectDir>/.git-semver` (`GITSEMVER_INSTALL_DIR`). Binaries are named `git-semver_<version>_<os.id>_<arch.id>[.exe]` (`.exe` appended only when `os == OS.Family.WINDOWS`).
- **Download & Extraction (`downloadAndInstall`):** Downloads `tmp_<binaryName>.tgz` with 120s timeouts via `FileUtils.copyURLToFile`, extracts with `ArchiverFactory` (`ArchiveFormat.TAR`, `CompressionType.GZIP`) into the cache directory, renames `git-semver` (or `git-semver.exe`) to the target name, calls `setExecutable(true)`, and deletes the temp archive. Existing target binaries skip re-download.
- **TTL Cache Lookup (`resolveTtl`):** Scans `<location>` with regex `git-semver_v?(\d+\.\d+\.\d+)_<os.id>_<arch.id>[.exe].*`, accepts files where `(System.currentTimeMillis() - file.lastModified()) < ttl` (default `86_400_000L`, 24h), and returns the newest matching `lastModified` file.
- **Testability Seams (WO-001):** Static `.memoize()` closures (`binary`, `getBinaryName`, `resolveArtifact`, `os`, `arch`) are resettable via `GitSemverInstallation.resetCaches()`.

## Upgrade-Safety Gaps for WO-002

WO-001's audit identified seven concrete risks when retargeting away from `PSanetra/git-semver`:

1. **Missing Upstream Identity (`owner/repo`):** Cache filenames encode only `<version>_<os>_<arch>`, so switching `repository` can silently reuse a cached `PSanetra/git-semver` binary for up to 24 hours.
2. **TTL Bypasses Version & Repo Pinning:** `GitSemverInstallTask.ttl` invokes `resolveTtl(location, arch, os, ttl)` without `version` or `repository`, causing any unexpired `(os, arch)` binary to satisfy a hit even when a build pins a specific `toolVersion`.
3. **No Digest Verification & `.*` Sidecar Hazard:** Archives lack SHA-256 verification, and `resolveTtl`'s trailing `.*` matches sidecar files (such as `.sha256`) and would select a newer sidecar as the executable.
4. **Prerelease Regex & Unescaped Dot:** `v?(\d+\.\d+\.\d+)` rejects prerelease tags (e.g., `v1.0.0-rc.1`), forcing repeated re-downloads, and `.exe` is unescaped in the Windows regex.
5. **Hardcoded Archive/Binary & Status Ordering:** `downloadAndInstall` assumes `.tgz` archives containing root-level `git-semver[.exe]`, ignores `File.renameTo` return values, extracts directly in `.git-semver/` without `try/finally` cleanup, and `GitHubClient.getRelease` parses JSON before checking `code == 200`.
6. **Daemon-Lifetime Memoization:** Unbounded `.memoize()` closures pin `"latest"` resolution for the lifetime of a persistent Gradle Daemon regardless of TTL expiry. ^[extracted] A Gradle Daemon restart is currently required to observe upstream releases once memoized. ^[inferred]
7. **Unused DSL Properties & Incomplete Matrix:** `GitSemverPluginExtension.flags` and `binary` are unused, and `GitSemverInstallAllTask` installs 5 targets (`linux/amd64`, `linux/arm64`, `darwin/amd64`, `darwin/arm64`, `windows/amd64`), omitting `windows/arm64`.

## Open Questions

- Which archive formats (`.zip`, `.tar.gz`, raw binaries) and checksum assets will the WO-002 Rust binary release pipeline publish?
- Should WO-002 scope cache directories by `<owner>/<repo>/<version>/<os>-<arch>/` and restrict TTL reuse strictly to mutable selectors such as `"latest"`?

## Sources

- `docs/architecture/legacy-binary-cache-audit.md` — WO-001 binary locator, cache layout, and WO-002 upgrade-gap audit
- `docs/work-orders/WO-001-legacy-binary-parity-tests.md` — WO-001 specification and constraints
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitHubClient.groovy` — release locator and test seams
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverInstallation.groovy` — downloader, extractor, and `resolveTtl`
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/OS.groovy` — `OS.Family` and `OS.Arch` mapping
