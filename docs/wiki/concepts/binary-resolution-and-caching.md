---
title: >-
    Binary Resolution and Caching
category: concepts
tags: [git-semver, github-client, caching, security, rust-semver, sha256sums, wo-001, wo-002, wo-003, wo-005]
relationships:
  - target: "[[concepts/version-computation-and-tasks]]"
    type: related_to
  - target: "[[concepts/offline-parity-testing]]"
    type: related_to
  - target: "[[references/wo-001-legacy-binary-parity-tests]]"
    type: derived_from
  - target: "[[references/wo-002-cache-source-migration]]"
    type: derived_from
  - target: "[[references/wo-003-retarget-rust-semver]]"
    type: derived_from
  - target: "[[references/wo-005-legacy-semver-cleanup]]"
    type: derived_from
sources:
  - "repo:boxheed/gradle-git-semver-plugin#docs/architecture/legacy-binary-cache-audit.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-001-legacy-binary-parity-tests.md"
  - "repo:boxheed/gradle-git-semver-plugin@668c14b4faabf82975ef16e9a8e9ec02b38baf83"
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-002-cache-source-migration.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/adrs/ADR-001-source-scoped-binary-cache.md"
  - "repo:boxheed/gradle-git-semver-plugin@64e4e73e32748966621b0bc82e68d8c26e7e179f"
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-003-retarget-rust-semver.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/adrs/ADR-002-rust-git-semver-release-contract.md"
  - "repo:boxheed/gradle-git-semver-plugin@0766d10ad7968e3f37045e01433f4345d332f51e"
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-005-legacy-semver-cleanup.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/adrs/ADR-004-remove-legacy-psanetra-semver-support.md"
  - "repo:boxheed/gradle-git-semver-plugin@038e8e5ec81053e6dc0cdf772465bfa082b8eccb"
summary: >-
    Source-scoped binary resolution, fail-fast PSanetra rejection, Rust target-triple asset mapping, mandatory SHA256SUMS + asset.digest verification, safe extraction, and ADR-001 legacy isolation.
provenance:
  extracted: 0.94
  inferred: 0.06
  ambiguous: 0.0
base_confidence: 0.54
lifecycle: draft
lifecycle_changed: 2026-12-29
tier: supporting
created: 2026-12-28T20:25:00Z
updated: 2026-12-29T23:46:05Z
---

# Binary Resolution and Caching

`gradle-git-semver-plugin` resolves and caches `git-semver` binaries in a source-scoped, integrity-verified layout managed by `GitSemverCache`, `GitSemverInstallation`, `GitHubClient`, `GitSemverReleaseTarget`, `Sha256SumsVerifier`, and `SafeArchiveExtractor`. WO-002 replaced the flat legacy cache and unbounded `.memoize()` closures audited in WO-001, WO-003 retargeted the default repository from `PSanetra/git-semver` to Rust `boxheed/git-semver`, and WO-005 removed all `PSanetra/git-semver` fallback paths, enforced mandatory `SHA256SUMS` and Rust target-triple matching uniformly across all repositories, and pruned unused legacy internals and dependencies (`jarchivelib`).

## Release & Asset Resolution (`GitHubClient`, `GitSemverReleaseTarget`)

- **Repository Normalization & Fail-Fast Rejection (`GitHubClient.normalizeRepository`, `GitSemverReleaseTarget.assertSupportedRepository`):** `normalizeRepository` trims input, strips trailing `/` and `.git`, accepts `owner/repo` or `http`/`https` GitHub-style URLs, and rejects null/blank values, backslashes, non-HTTP(S) schemes, query strings, fragments, `..` traversal, non-2-segment paths, or segments outside `[A-Za-z0-9._-]+`. `GitSemverReleaseTarget.assertSupportedRepository(String)` normalizes the repository and throws an `IllegalArgumentException` whenever it equals `PSanetra/git-semver` (case-insensitive, including GitHub URL forms), advising migration to `boxheed/git-semver`. It is enforced at the top of `GitHubClient.resolve` and `GitHubClient.getRelease` before any HTTP call, as well as at the top of `GitSemverInstallation.install` and `resolveCachedBinary` before `binaryOverride` or cache lookups. `requiresSha256Sums(String)` unconditionally returns `true`.
- **API Endpoint & Error Handling (`GitHubClient.getRelease`):** Defaults `apiBaseUrl` to `DEFAULT_API_BASE_URL` (`https://api.github.com`) and supports per-call `overrideApiBaseUrl` without mutating the static default. Requests `/repos/${repo}/releases/latest` or `/repos/${repo}/releases/tags/${version}` with `Accept: application/vnd.github+json` and `X-GitHub-Api-Version: 2022-11-28`. Checks `response.code() != 200` **before** parsing JSON, throwing an `IOException` with a sanitized up-to-200-char body snippet on non-JSON error responses (such as proxy 502 HTML).
- **Rust Target-Triple Asset Selection (`GitSemverReleaseTarget.selectAsset`):** Filters out `SHA256SUMS` and `NON_BINARY_SUFFIXES` (`.sha256`, `.sha512`, `.sig`, `.asc`, `.txt`, `.json`), then runs a 2-pass Rust target-triple selector (rejecting legacy `<os>_<arch>` names):
  1. Exact Rust archive name `git-semver-<tag_name>-<target><ext>` (case-insensitive fallback) across ordered `(os, arch)` target triples and platform archive extensions (`.tar.gz`, `.tgz` for Linux/macOS; `.zip`, `.tar.gz`, `.tgz` for Windows).
  2. `<target><ext>` suffix match on non-sidecar archives when tag prefixes differ.
  - Ordered target triples: `linux/amd64` → `x86_64-unknown-linux-musl`, `x86_64-unknown-linux-gnu` (preferring static `-musl` for glibc/Alpine portability); `linux/arm64` → `aarch64-unknown-linux-musl`, `aarch64-unknown-linux-gnu`; `mac/amd64` → `x86_64-apple-darwin`; `mac/arm64` → `aarch64-apple-darwin`; `windows/amd64` → `x86_64-pc-windows-msvc`, `x86_64-pc-windows-gnu`; `windows/arm64` → `aarch64-pc-windows-msvc`.
- **Checksums & Provenance Extraction (`GitHubClient.url`):** Populates `asset`, `assetName`, `targetTriple`, `assetDigest`, `url`, `sha256SumsAsset`, `sha256SumsUrl`, and `sha256SumsDigest` (`findSha256SumsAsset` looks for an exact `SHA256SUMS` asset).
- **Daemon-Safe Bounded Release Cache:** Replaces unbounded `.memoize()` with `RELEASE_CACHE` (`ConcurrentHashMap`, `MAX_CACHE_ENTRIES = 64`, `DEFAULT_CACHE_TTL_MS = 60_000L` via volatile `releaseCacheTtlMs`), keyed by `${effectiveBaseUrl}|${normalizedRepo}|${version}`. Tests and callers reset state with `GitHubClient.resetCaches()` or `GitHubClient.reset()`.

## Platform Mapping (`OS`)

- **`OS.Family`:** Maps `WINDOWS` (`"windows"`), `LINUX` (`"linux"`), and `MAC` (`"darwin"`). `findByName` matches enum names, canonical IDs, and the `'macos'` alias (`MAC`) case-insensitively after trimming; blank or `"current"` falls back to `OS.Family.resolve()` via `SystemUtils`.
- **`OS.Arch`:** Maps `AMD64` (`"amd64"`) and `ARM64` (`"arm64"`). `findByName` accepts `'x86_64'` (`AMD64`) and `'aarch64'` (`ARM64`) case-insensitively alongside canonical enum/ID names; `OS.Arch.resolve()` maps `"x86_64"` / `"amd64"` to `AMD64` and defaults other `SystemUtils.OS_ARCH` values to `ARM64`.

## Source-Scoped Cache Layout & Metadata (`GitSemverCache`)

- **Source Key (`toSourceKey`):** Normalizes `repository` via `GitHubClient.normalizeRepository`, lowercases both segments, sanitizes characters outside `[a-z0-9._-]` to `_`, and joins as `<owner>__<repo>` (e.g., `boxheed/git-semver` → `boxheed__git-semver`; `PSanetra/git-semver` → `psanetra__git-semver`).
- **Path Layout:**
  - Target directory: `<location>/<owner>__<repo>/<os.id>_<arch.id>/` (relative `location` values resolve against `projectDir` via `resolveLocation`).
  - Binary path: `<targetDir>/git-semver_<version>_<os.id>_<arch.id>[.exe]` (`.exe` only when `os == OS.Family.WINDOWS`).
  - Sibling metadata path: `<binaryPath>.meta.json`.
- **Metadata Schema (`.meta.json`, `METADATA_SCHEMA_VERSION = 1`):** JSON object containing `schemaVersion`, `repository` (canonical `owner/repo`), `sourceKey`, `version` (concrete tag), `os`, `arch`, `binaryName`, `binarySha256` (lowercase hex SHA-256 of the installed binary), `assetDigest` (nullable; falls back to `sha256:<sha256SumsHash>` when GitHub `asset.digest` is absent), `assetName` (nullable), `downloadUrl` (nullable), `installedAt` (epoch ms), `targetTriple` (nullable Rust target triple), and `checksumSource` (`'SHA256SUMS+github-digest'`, `'SHA256SUMS'`, `'github-digest'`, or `'none'`).

## Integrity Verification, Safe Extraction & Lookup (`Sha256SumsVerifier`, `SafeArchiveExtractor`, `GitSemverInstallation`)

- **`SHA256SUMS` Policy & Verification (`Sha256SumsVerifier`, `GitSemverInstallation.downloadAndInstall`):**
  - `SHA256SUMS` is **mandatory for every repository** (`boxheed/git-semver` and custom forks; `downloadAndInstall` defaults `requireSha256Sums = true`). Missing, malformed, or mismatched `SHA256SUMS` throws `IOException` before creating or promoting any cache files.
  - Downloads `SHA256SUMS` into the isolated temp directory; if GitHub metadata provides `sha256SumsDigest`, verifies `SHA256SUMS` against it via `GitSemverCache.verifyAssetDigest` first.
  - `Sha256SumsVerifier.parse` requires at least one non-blank UTF-8 line matching `^([0-9a-fA-F]{64})[ \t]+[*]?(.+)$`, strips optional leading `./`, rejects empty/whitespace-padded/traversal/subdirectory/absolute filenames and conflicting duplicate entries, and `verifyArchive` checks the downloaded archive's SHA-256 against the entry for `assetName`.
  - When upstream `assetDigest` (`sha256:<hex>`) is present, `GitSemverCache.verifyAssetDigest` verifies the archive against it alongside `SHA256SUMS`.
- **Isolated Download & Traversal-Safe Extraction (`SafeArchiveExtractor`, `downloadAndInstall`):**
  - Downloads into `Files.createTempDirectory('git-semver-install-')` (always cleaned up in `finally`, with filename sanitization and temp-dir escape checks).
  - `SafeArchiveExtractor.extract` uses Apache `commons-compress` (`ZipFile` for `.zip`, `GZIPInputStream` + `TarArchiveInputStream` for `.tar.gz`/`.tgz`), rejecting null bytes, absolute/Windows-drive paths, `..` traversal, root-escaping entries, and symlinks or tar hard links whose target escapes the extraction root.
  - `SafeArchiveExtractor.findExecutable` locates `git-semver` (or `git-semver.exe`) whether at archive root or nested inside `git-semver-<tag>-<target>/`, ignoring symlinks (`LinkOption.NOFOLLOW_LINKS`) and preferring the shallowest regular file.
  - Stages a temp file in `targetDir`, sets executable permissions, moves atomically via `GitSemverCache.moveAtomically`, and writes `.meta.json` atomically via `writeMetadataAtomically`, leaving no `RELEASE_NOTES.md`, `SHA256SUMS`, or temp files in `<location>`.
- **Verified Cache Lookup (`resolveCachedBinary`):**
  - Never uses a trailing `.*` regex; filenames are parsed strictly by `extractVersionFromBinaryName`, preventing sidecars (`.meta.json`, `.sha256`) from ever matching while supporting prerelease tags (e.g., `v1.0.0-rc.1`).
  - `verifyCachedBinary` requires a matching filename/platform/version, a valid `schemaVersion == 1` `.meta.json` matching `(sourceKey, os, arch, binaryName, version)`, and an on-disk `binarySha256` match. Missing/corrupt/tampered entries log a warning and are treated as cache misses.
  - **Pinned versions (`version != "latest"`):** Require an exact verified `(sourceKey, os, arch, version)` match (when `ttl > 0`); `ttl <= 0` forces re-fetch (`forceRefresh`).
  - **Mutable selector (`version == "latest"`):** Scans only verified entries inside `<location>/<owner>__<repo>/<os>_<arch>/` with `(now - file.lastModified()) < ttl`, selecting the newest `lastModified()`.
- **Local Binary Override (`validateOverrideBinary`):** When `gitSemver.binary` is configured, validates existence, regular-file type, and executable permission, bypassing cache lookup and network downloads (still subject to `assertSupportedRepository` before override checks).

## Legacy Isolation, Migration & Remaining Scope

- **Non-Destructive Migration & Cross-Repo Isolation:** Pre-existing `<location>/psanetra__git-semver/...` entries and flat `<location>/git-semver_*` files (`findLegacyFlatBinaries`) are never reused, collided with, executed, or deleted when running with `boxheed/git-semver` or custom forks, and unrelated user files (e.g., `LICENSE`, `README.md`) remain untouched. Explicit `repository = 'PSanetra/git-semver'` configurations fail fast even when `<location>/psanetra__git-semver/` or `gitSemver.binary` exists. When flat legacy files exist and no source-scoped entry is valid, `warnLegacyFlatBinariesIfPresent` logs a warning and fetches into the source-scoped directory; if offline, `buildInstallFailureMessage` reports why legacy entries were ignored and lists remediation options.
- **Remaining Unchanged Scope:** `GitSemverInstallAllTask` targets the 5 published `(os, arch)` pairs (`linux/amd64`, `linux/arm64`, `darwin/amd64`, `darwin/arm64`, `windows/amd64`), matching `boxheed/git-semver` `v0.2.0` (omitting `windows/arm64`).

## History

- `GitSemverReleaseTarget.isRustRepository` / `isLegacyRepository` dual-mode branching, Pass 3 legacy `<os.id>`/`<arch.id>` substring asset matching, exemption of non-`boxheed/git-semver` repositories from mandatory `SHA256SUMS` (`requireSha256Sums = false`), `PSanetra/git-semver` cache downloads into `psanetra__git-semver/`, and unused `GitSemverInstallation` legacy helpers (`resolveTtl`, flat `binary(...)`, `os`/`arch`/`artifact` closures) (valid 2026-12-29, removed by WO-005 on 2026-12-29).
- Default repository `PSanetra/git-semver`, rejection of `"x86_64"` / `"aarch64"` / `"macos"` in `OS.findByName`, direct `jarchivelib` extraction without symlink/hardlink/path-traversal validation, and `asset.digest`-only verification without `SHA256SUMS` enforcement (valid 2026-12-29, superseded by WO-003 on 2026-12-29).
- Legacy flat cache layout (`<projectDir>/.git-semver/git-semver_<version>_<os.id>_<arch.id>[.exe]` with no `.meta.json`), unverified `.tgz` extraction into `.git-semver/`, `resolveTtl` trailing `.*` regex rejecting prereleases and matching across repositories/pinned versions, JSON-before-status parsing in `GitHubClient.getRelease`, and unbounded `.memoize()` closures on `GitHubClient` / `GitSemverInstallation` (valid through 2026-12-28, superseded by WO-002 on 2026-12-29).

## Open Questions

- Should `GitSemverInstallAllTask` add `windows/arm64` if `boxheed/git-semver` expands its release matrix? ^[inferred]

## Sources

- `docs/work-orders/WO-005-legacy-semver-cleanup.md` and `docs/adrs/ADR-004-remove-legacy-psanetra-semver-support.md` — breaking cutover, fail-fast `PSanetra/git-semver` rejection, uniform mandatory `SHA256SUMS`, and helper pruning
- `docs/work-orders/WO-003-retarget-rust-semver.md` and `docs/adrs/ADR-002-rust-git-semver-release-contract.md` — Rust retargeting, `SHA256SUMS`, and extraction safety contract
- `docs/work-orders/WO-002-cache-source-migration.md` and `docs/adrs/ADR-001-source-scoped-binary-cache.md` — source-scoped cache layout and non-destructive migration decision
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverReleaseTarget.groovy`, `Sha256SumsVerifier.groovy`, `SafeArchiveExtractor.groovy`, `OS.groovy` — Rust target mapping, `SHA256SUMS` parsing/verification, safe extraction, and OS/arch aliases
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverCache.groovy`, `GitSemverInstallation.groovy`, `GitHubClient.groovy` — source keys, `.meta.json` (`targetTriple`, `checksumSource`), SHA-256 verification, atomic moves, legacy warnings, and TTL `RELEASE_CACHE`
- `docs/architecture/legacy-binary-cache-audit.md` — historical WO-001 audit of legacy cache mechanics
