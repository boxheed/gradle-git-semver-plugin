---
title: >-
    Binary Resolution and Caching
category: concepts
tags: [git-semver, github-client, caching, security, wo-001, wo-002]
relationships:
  - target: "[[concepts/version-computation-and-tasks]]"
    type: related_to
  - target: "[[concepts/offline-parity-testing]]"
    type: related_to
  - target: "[[references/wo-001-legacy-binary-parity-tests]]"
    type: derived_from
  - target: "[[references/wo-002-cache-source-migration]]"
    type: derived_from
sources:
  - "repo:boxheed/gradle-git-semver-plugin#docs/architecture/legacy-binary-cache-audit.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-001-legacy-binary-parity-tests.md"
  - "repo:boxheed/gradle-git-semver-plugin@668c14b4faabf82975ef16e9a8e9ec02b38baf83"
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-002-cache-source-migration.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/adrs/ADR-001-source-scoped-binary-cache.md"
  - "repo:boxheed/gradle-git-semver-plugin@64e4e73e32748966621b0bc82e68d8c26e7e179f"
summary: >-
    Source-scoped binary resolution, SHA-256 integrity verification, .meta.json cache lookup, non-destructive legacy migration, and GitHubClient release caching introduced in WO-002.
provenance:
  extracted: 0.92
  inferred: 0.08
  ambiguous: 0.0
base_confidence: 0.54
lifecycle: draft
lifecycle_changed: 2026-12-29
tier: supporting
created: 2026-12-28T20:25:00Z
updated: 2026-12-29T00:42:21Z
---

# Binary Resolution and Caching

`gradle-git-semver-plugin` resolves and caches `git-semver` binaries in a source-scoped, SHA-256-verified layout managed by `GitSemverCache`, `GitSemverInstallation`, and `GitHubClient`. WO-002 replaced the flat legacy cache and unbounded `.memoize()` closures audited in WO-001 while keeping default coordinates at `PSanetra/git-semver` and `https://api.github.com` ahead of WO-003.

## Release Resolution (`GitHubClient`)

- **Repository Normalization (`normalizeRepository`):** Trims input, strips trailing `/` and `.git`, accepts `owner/repo` or `http`/`https` GitHub-style URLs, and rejects null/blank values, backslashes, non-HTTP(S) schemes, query strings, fragments, `..` traversal, non-2-segment paths, or segments outside `[A-Za-z0-9._-]+`.
- **API Endpoint & Error Handling (`getRelease`):** Defaults `apiBaseUrl` to `DEFAULT_API_BASE_URL` (`https://api.github.com`) and supports per-call `overrideApiBaseUrl` without mutating the static default. Requests `/repos/${repo}/releases/latest` or `/repos/${repo}/releases/tags/${version}` with `Accept: application/vnd.github+json` and `X-GitHub-Api-Version: 2022-11-28`. Checks `response.code() != 200` **before** parsing JSON, throwing an `IOException` with a sanitized up-to-200-char body snippet on non-JSON error responses (such as proxy 502 HTML).
- **Asset Selection & Digest Extraction (`findAsset`, `url`):** Filters release assets matching `os.id` and `arch.id`, preferring assets that do not end with `NON_BINARY_SUFFIXES` (`.sha256`, `.sha512`, `.sig`, `.asc`, `.txt`, `.json`). Captures `assetName` and optional `assetDigest` (e.g., `sha256:<hex>`).
- **Daemon-Safe Bounded Release Cache:** Replaces unbounded `.memoize()` with `RELEASE_CACHE` (`ConcurrentHashMap`, `MAX_CACHE_ENTRIES = 64`, `DEFAULT_CACHE_TTL_MS = 60_000L` via volatile `releaseCacheTtlMs`), keyed by `${effectiveBaseUrl}|${normalizedRepo}|${version}`. Tests and callers can still reset state with `GitHubClient.resetCaches()` or `GitHubClient.reset()`.

## Platform Mapping (`OS`)

- **`OS.Family`:** Maps `WINDOWS` (`"windows"`), `LINUX` (`"linux"`), and `MAC` (`"darwin"`). `findByName` matches enum names or IDs case-insensitively after trimming; blank or `"current"` falls back to `OS.Family.resolve()` via `SystemUtils`.
- **`OS.Arch`:** Maps `AMD64` (`"amd64"`) and `ARM64` (`"arm64"`). `findByName` rejects aliases like `"x86_64"` and `"aarch64"` (`null`), whereas `OS.Arch.resolve()` maps `"x86_64"` / `"amd64"` to `AMD64` and defaults any other `SystemUtils.OS_ARCH` value to `ARM64`.

## Source-Scoped Cache Layout & Metadata (`GitSemverCache`)

- **Source Key (`toSourceKey`):** Normalizes `repository` via `GitHubClient.normalizeRepository`, lowercases both segments, sanitizes characters outside `[a-z0-9._-]` to `_`, and joins as `<owner>__<repo>` (e.g., `PSanetra/git-semver` and `https://github.com/psanetra/git-semver.git` both map to `psanetra__git-semver`).
- **Path Layout:**
  - Target directory: `<location>/<owner>__<repo>/<os.id>_<arch.id>/` (relative `location` values resolve against `projectDir` via `resolveLocation`).
  - Binary path: `<targetDir>/git-semver_<version>_<os.id>_<arch.id>[.exe]` (`.exe` only when `os == OS.Family.WINDOWS`).
  - Sibling metadata path: `<binaryPath>.meta.json`.
- **Metadata Schema (`.meta.json`, `METADATA_SCHEMA_VERSION = 1`):** JSON object containing `schemaVersion`, `repository` (canonical `owner/repo`), `sourceKey`, `version` (concrete tag), `os`, `arch`, `binaryName`, `binarySha256` (lowercase hex SHA-256 of the installed binary), `assetDigest` (nullable), `assetName` (nullable), `downloadUrl` (nullable), and `installedAt` (epoch ms).

## Integrity Verification, Extraction & Lookup (`GitSemverInstallation`)

- **Isolated Download & Atomic Install (`downloadAndInstall`):**
  - Downloads inside an isolated `Files.createTempDirectory('git-semver-install-')` cleaned up in a `finally` block (with path-traversal guards on the archive filename and extracted paths).
  - Verifies archive SHA-256 via `GitSemverCache.verifyAssetDigest` when upstream `assetDigest` begins with `sha256:`, failing with `IOException` on mismatch before extraction.
  - Supports `.zip` (`ArchiveFormat.ZIP`) and `.tgz`/`.tar.gz` (`ArchiveFormat.TAR`, `CompressionType.GZIP`) archives, locates `git-semver` (or `git-semver.exe`) recursively inside the temp extract dir, stages a temp file in the target directory, sets executable permissions, moves atomically via `GitSemverCache.moveAtomically`, and writes `.meta.json` atomically via `writeMetadataAtomically`.
- **Verified Cache Lookup (`resolveCachedBinary` / `resolveTtl`):**
  - Never uses a trailing `.*` regex; filenames are parsed strictly by `extractVersionFromBinaryName`, preventing sidecars (`.meta.json`, `.sha256`) from ever matching while supporting prerelease tags (e.g., `v1.0.0-rc.1`).
  - `verifyCachedBinary` requires a matching filename/platform/version, a valid `schemaVersion == 1` `.meta.json` matching `(sourceKey, os, arch, binaryName, version)`, and an on-disk `binarySha256` match. Missing/corrupt/tampered entries log a warning and are treated as cache misses.
  - **Pinned versions (`version != "latest"`):** Require an exact verified `(sourceKey, os, arch, version)` match (when `ttl > 0`); `ttl <= 0` forces re-fetch (`forceRefresh`).
  - **Mutable selector (`version == "latest"`):** Scans only verified entries inside `<location>/<owner>__<repo>/<os>_<arch>/` with `(now - file.lastModified()) < ttl`, selecting the newest `lastModified()`.
- **Local Binary Override (`validateOverrideBinary`):** When `gitSemver.binary` is configured, validates existence, regular-file type, and executable permission, bypassing cache lookup and network downloads.

## Legacy Flat-Cache Migration & Remaining Gaps

- **Non-Destructive Migration:** Pre-existing flat `git-semver_*` files directly under `<location>/` (`findLegacyFlatBinaries`) are never executed and never deleted, and unrelated user files (e.g., `LICENSE`, `README.md`) are preserved untouched. When legacy files exist and no source-scoped entry is valid, `warnLegacyFlatBinariesIfPresent` logs a warning and fetches into `<location>/<owner>__<repo>/<os>_<arch>/`; if offline, `buildInstallFailureMessage` reports why legacy entries were ignored and lists remediation options (network, source-scoped cache, or `gitSemver.binary` / `-PgitSemver.binary` / `GIT_SEMVER_BINARY`).
- **Remaining Unchanged Scope from WO-001:** `GitSemverPluginExtension.flags` remains unused, and `GitSemverInstallAllTask` continues to target 5 `(os, arch)` pairs (`linux/amd64`, `linux/arm64`, `darwin/amd64`, `darwin/arm64`, `windows/amd64`), omitting `windows/arm64`.

## History

- Legacy flat cache layout (`<projectDir>/.git-semver/git-semver_<version>_<os.id>_<arch.id>[.exe]` with no `.meta.json`), unverified `.tgz` extraction into `.git-semver/`, `resolveTtl` trailing `.*` regex rejecting prereleases and matching across repositories/pinned versions, JSON-before-status parsing in `GitHubClient.getRelease`, and unbounded `.memoize()` closures on `GitHubClient` / `GitSemverInstallation` (valid through 2026-12-28, superseded by WO-002 on 2026-12-29).

## Open Questions

- Which release archive/checksum formats and CLI flags will the target Rust `git-semver` repository publish when WO-003 retargets the default `repository`? ^[inferred]

## Sources

- `docs/work-orders/WO-002-cache-source-migration.md` — WO-002 design contract and acceptance criteria
- `docs/adrs/ADR-001-source-scoped-binary-cache.md` — ADR-001 source-scoped cache layout and migration decision
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverCache.groovy` — source keys, `.meta.json`, SHA-256 verification, atomic moves, legacy warnings, and override validation
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverInstallation.groovy` — isolated temp extraction, `.zip`/`.tgz` support, and verified `resolveCachedBinary`
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitHubClient.groovy` — `normalizeRepository`, HTTP status check, `findAsset`, and TTL `RELEASE_CACHE`
- `docs/architecture/legacy-binary-cache-audit.md` — historical WO-001 audit of legacy cache mechanics
