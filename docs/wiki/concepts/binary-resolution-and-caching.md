---
title: >-
    Binary Resolution and Caching
category: concepts
tags: [git-semver, github-client, caching, security, rust-semver, sha256sums, wo-001, wo-002, wo-003]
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
summary: >-
    Source-scoped binary resolution, Rust target-triple asset mapping, SHA256SUMS + asset.digest verification, path-traversal-safe extraction, .meta.json caching, and non-destructive legacy migration.
provenance:
  extracted: 0.93
  inferred: 0.07
  ambiguous: 0.0
base_confidence: 0.54
lifecycle: draft
lifecycle_changed: 2026-12-29
tier: supporting
created: 2026-12-28T20:25:00Z
updated: 2026-12-29T13:02:12Z
---

# Binary Resolution and Caching

`gradle-git-semver-plugin` resolves and caches `git-semver` binaries in a source-scoped, integrity-verified layout managed by `GitSemverCache`, `GitSemverInstallation`, `GitHubClient`, `GitSemverReleaseTarget`, `Sha256SumsVerifier`, and `SafeArchiveExtractor`. WO-002 replaced the flat legacy cache and unbounded `.memoize()` closures audited in WO-001, and WO-003 retargeted the default repository from `PSanetra/git-semver` to Rust `boxheed/git-semver` with target-triple asset mapping, strict `SHA256SUMS` verification, and traversal-safe archive extraction.

## Release & Asset Resolution (`GitHubClient`, `GitSemverReleaseTarget`)

- **Repository Normalization (`GitHubClient.normalizeRepository`):** Trims input, strips trailing `/` and `.git`, accepts `owner/repo` or `http`/`https` GitHub-style URLs, and rejects null/blank values, backslashes, non-HTTP(S) schemes, query strings, fragments, `..` traversal, non-2-segment paths, or segments outside `[A-Za-z0-9._-]+`. `GitSemverReleaseTarget` provides `isRustRepository` (`boxheed/git-semver`), `isLegacyRepository` (`PSanetra/git-semver`), and `requiresSha256Sums` (`true` for `boxheed/git-semver`, case-insensitive).
- **API Endpoint & Error Handling (`GitHubClient.getRelease`):** Defaults `apiBaseUrl` to `DEFAULT_API_BASE_URL` (`https://api.github.com`) and supports per-call `overrideApiBaseUrl` without mutating the static default. Requests `/repos/${repo}/releases/latest` or `/repos/${repo}/releases/tags/${version}` with `Accept: application/vnd.github+json` and `X-GitHub-Api-Version: 2022-11-28`. Checks `response.code() != 200` **before** parsing JSON, throwing an `IOException` with a sanitized up-to-200-char body snippet on non-JSON error responses (such as proxy 502 HTML).
- **Rust Target-Triple & Legacy Asset Selection (`GitSemverReleaseTarget.selectAsset`):** Filters out `SHA256SUMS` and `NON_BINARY_SUFFIXES` (`.sha256`, `.sha512`, `.sig`, `.asc`, `.txt`, `.json`), then runs a 3-pass selector:
  1. Exact Rust archive name `git-semver-<tag_name>-<target><ext>` (case-insensitive fallback) across ordered `(os, arch)` target triples and platform archive extensions (`.tar.gz`, `.tgz` for Linux/macOS; `.zip`, `.tar.gz`, `.tgz` for Windows).
  2. `<target><ext>` suffix match on non-sidecar archives when tag prefixes differ.
  3. Legacy `<os.id>`/`<arch.id>` substring fallback (`targetTriple = null`) for `PSanetra/git-semver` (`git-semver_<ver>_<os>_<arch>.tgz`).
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
  - `SHA256SUMS` is strictly required when `GitSemverReleaseTarget.requiresSha256Sums(canonicalRepo)` is true (`boxheed/git-semver`), and enforced whenever a `SHA256SUMS` asset is present on any release. Missing `SHA256SUMS` on `boxheed/git-semver` throws `IOException` before creating or promoting cache files.
  - Downloads `SHA256SUMS` into the isolated temp directory; if GitHub metadata provides `sha256SumsDigest`, verifies `SHA256SUMS` against it via `GitSemverCache.verifyAssetDigest` first.
  - `Sha256SumsVerifier.parse` requires at least one non-blank UTF-8 line matching `^([0-9a-fA-F]{64})[ \t]+[*]?(.+)$`, strips optional leading `./`, rejects empty/whitespace-padded/traversal/subdirectory/absolute filenames and conflicting duplicate entries, and `verifyArchive` checks the downloaded archive's SHA-256 against the entry for `assetName`.
  - When upstream `assetDigest` (`sha256:<hex>`) is present, `GitSemverCache.verifyAssetDigest` also verifies the archive against it (serving as fallback verification for non-`boxheed/git-semver` releases such as `PSanetra/git-semver` that omit `SHA256SUMS`).
- **Isolated Download & Traversal-Safe Extraction (`SafeArchiveExtractor`, `downloadAndInstall`):**
  - Downloads into `Files.createTempDirectory('git-semver-install-')` (always cleaned up in `finally`, with filename sanitization and temp-dir escape checks).
  - `SafeArchiveExtractor.extract` uses Apache `commons-compress` (`ZipFile` for `.zip`, `GZIPInputStream` + `TarArchiveInputStream` for `.tar.gz`/`.tgz`), rejecting null bytes, absolute/Windows-drive paths, `..` traversal, root-escaping entries, and symlinks or tar hard links whose target escapes the extraction root.
  - `SafeArchiveExtractor.findExecutable` locates `git-semver` (or `git-semver.exe`) whether at archive root or nested inside `git-semver-<tag>-<target>/`, ignoring symlinks (`LinkOption.NOFOLLOW_LINKS`) and preferring the shallowest regular file.
  - Stages a temp file in `targetDir`, sets executable permissions, moves atomically via `GitSemverCache.moveAtomically`, and writes `.meta.json` atomically via `writeMetadataAtomically`, leaving no `RELEASE_NOTES.md`, `SHA256SUMS`, or temp files in `<location>`.
- **Verified Cache Lookup (`resolveCachedBinary` / `resolveTtl`):**
  - Never uses a trailing `.*` regex; filenames are parsed strictly by `extractVersionFromBinaryName`, preventing sidecars (`.meta.json`, `.sha256`) from ever matching while supporting prerelease tags (e.g., `v1.0.0-rc.1`).
  - `verifyCachedBinary` requires a matching filename/platform/version, a valid `schemaVersion == 1` `.meta.json` matching `(sourceKey, os, arch, binaryName, version)`, and an on-disk `binarySha256` match. Missing/corrupt/tampered entries log a warning and are treated as cache misses.
  - **Pinned versions (`version != "latest"`):** Require an exact verified `(sourceKey, os, arch, version)` match (when `ttl > 0`); `ttl <= 0` forces re-fetch (`forceRefresh`).
  - **Mutable selector (`version == "latest"`):** Scans only verified entries inside `<location>/<owner>__<repo>/<os>_<arch>/` with `(now - file.lastModified()) < ttl`, selecting the newest `lastModified()`.
- **Local Binary Override (`validateOverrideBinary`):** When `gitSemver.binary` is configured, validates existence, regular-file type, and executable permission, bypassing cache lookup and network downloads.

## Legacy Isolation, Migration & Remaining Scope

- **Non-Destructive Migration & Cross-Repo Isolation:** Pre-existing `<location>/psanetra__git-semver/...` entries and flat `<location>/git-semver_*` files (`findLegacyFlatBinaries`) are never reused, collided with, executed, or deleted when running with default `boxheed/git-semver`, and unrelated user files (e.g., `LICENSE`, `README.md`) remain untouched. Explicit `repository = 'PSanetra/git-semver'` overrides isolate into `<location>/psanetra__git-semver/<os>_<arch>/`. When flat legacy files exist and no source-scoped entry is valid, `warnLegacyFlatBinariesIfPresent` logs a warning and fetches into the source-scoped directory; if offline, `buildInstallFailureMessage` reports why legacy entries were ignored and lists remediation options.
- **Remaining Unchanged Scope:** `GitSemverPluginExtension.flags` remains unused, and `GitSemverInstallAllTask` targets the 5 published `(os, arch)` pairs (`linux/amd64`, `linux/arm64`, `darwin/amd64`, `darwin/arm64`, `windows/amd64`), matching `boxheed/git-semver` `v0.2.0` (omitting `windows/arm64`).

## History

- Default repository `PSanetra/git-semver`, rejection of `"x86_64"` / `"aarch64"` / `"macos"` in `OS.findByName`, direct `jarchivelib` extraction without symlink/hardlink/path-traversal validation, and `asset.digest`-only verification without `SHA256SUMS` enforcement (valid 2026-12-29, superseded by WO-003 on 2026-12-29).
- Legacy flat cache layout (`<projectDir>/.git-semver/git-semver_<version>_<os.id>_<arch.id>[.exe]` with no `.meta.json`), unverified `.tgz` extraction into `.git-semver/`, `resolveTtl` trailing `.*` regex rejecting prereleases and matching across repositories/pinned versions, JSON-before-status parsing in `GitHubClient.getRelease`, and unbounded `.memoize()` closures on `GitHubClient` / `GitSemverInstallation` (valid through 2026-12-28, superseded by WO-002 on 2026-12-29).

## Open Questions

- Should `GitSemverInstallAllTask` add `windows/arm64` if `boxheed/git-semver` expands its release matrix, and when will WO-005 remove the legacy `PSanetra/git-semver` fallback? ^[inferred]

## Sources

- `docs/work-orders/WO-003-retarget-rust-semver.md` — WO-003 Rust retargeting, `SHA256SUMS`, and extraction safety contract
- `docs/adrs/ADR-002-rust-git-semver-release-contract.md` — ADR-002 Rust release contract and verification policy
- `docs/work-orders/WO-002-cache-source-migration.md` — WO-002 design contract and acceptance criteria
- `docs/adrs/ADR-001-source-scoped-binary-cache.md` — ADR-001 source-scoped cache layout and migration decision
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverReleaseTarget.groovy`, `Sha256SumsVerifier.groovy`, `SafeArchiveExtractor.groovy`, `OS.groovy` — Rust target mapping, `SHA256SUMS` parsing/verification, safe extraction, and OS/arch aliases
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverCache.groovy`, `GitSemverInstallation.groovy`, `GitHubClient.groovy` — source keys, `.meta.json` (`targetTriple`, `checksumSource`), SHA-256 verification, atomic moves, legacy warnings, and TTL `RELEASE_CACHE`
- `docs/architecture/legacy-binary-cache-audit.md` — historical WO-001 audit of legacy cache mechanics
