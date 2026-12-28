# ADR-001: Source-Scoped Binary Cache Layout, Integrity Metadata, and Override Precedence

- **Status:** Proposed
- **Date:** 2026-12-28
- **Related Work Order:** [WO-002](../work-orders/WO-002-cache-source-migration.md)

## Context

`gradle-git-semver-plugin` currently caches downloaded `git-semver` executables flat under `<projectDir>/<location>/git-semver_<version>_<os>_<arch>[.exe]` and resolves them via a TTL regex that omits both the upstream repository coordinate and pinned version. As audited in [legacy-binary-cache-audit.md](../architecture/legacy-binary-cache-audit.md), retargeting the default binary source from `PSanetra/git-semver` to the Rust `git-semver` repository (planned for WO-003) without source-aware cache isolation risks silently executing stale legacy binaries, bypassing version pinning, selecting sidecar files via `.*`, or executing corrupted/unverified downloads.

## Decision

1. **Source-Scoped Cache Layout:**
   Store cached binaries under `<location>/<owner>__<repo>/<os>_<arch>/git-semver_<version>_<os>_<arch>[.exe]` with a sibling `<binaryName>.meta.json` file, where `<owner>__<repo>` is derived by normalizing the upstream repository URL/coordinate to canonical `owner/repo`, lowercasing for cross-OS filesystem consistency, and replacing `/` with `__`.
2. **Integrity & Metadata Verification:**
   - Extract archives inside an isolated temporary directory (cleaned up in `finally`) and atomically move the validated executable and `.meta.json` into place.
   - Verify downloaded archive SHA-256 against the upstream GitHub release asset `digest` when present, record `binarySha256` and source/platform/version metadata in `.meta.json`, and re-verify metadata + binary SHA-256 before executing any cached binary.
   - Apply TTL reuse strictly within `(sourceKey, os, arch)` for mutable selectors (`version = "latest"`); require exact `(sourceKey, version, os, arch)` matches for pinned versions.
3. **Non-Destructive Legacy Cache Migration:**
   Ignore flat legacy binaries directly in `<location>/` (never execute and never delete them or unrelated user files). Emit an actionable warning and fetch into the source-scoped directory; if offline/unreachable, fail with an actionable error explaining remediation options.
4. **Configuration-Cache-Safe Overrides:**
   Support `ProviderFactory`-backed Gradle property and environment variable overrides (`gitSemver.{repository,version,location,binary,apiBaseUrl}` and `GIT_SEMVER_{REPOSITORY,VERSION,LOCATION,BINARY,API_BASE_URL}`) with precedence `DSL > Gradle property > env var > default`, wired into all relevant task inputs and `GitSemverValueSource.Params` for Gradle 9.9.4 configuration-cache correctness.

## Consequences

- **Positive:**
  - Switching between `PSanetra/git-semver` and the upcoming Rust `git-semver` repository (WO-003) cannot cause cross-source binary collisions or silent shadowing.
  - Pre-existing developer and CI workspaces upgrade safely without losing unrelated files in `.git-semver/`.
  - Offline and air-gapped builds have a first-class, configuration-cache-safe local override (`gitSemver.binary` / `-PgitSemver.binary` / `GIT_SEMVER_BINARY`) and local HTTP test seam (`gitSemver.apiBaseUrl` / `GIT_SEMVER_API_BASE_URL`).
- **Trade-offs:**
  - Workspaces with only legacy flat binaries in `.git-semver/` will perform a one-time re-fetch into `<location>/<owner>__<repo>/<os>_<arch>/` on first run after upgrading (or require `gitSemver.binary` when strictly offline).
  - Existing WO-001 test helpers (`OfflineTestSupport.installStubBinary`) and acceptance tests (updated in `/factory-qa`) must populate source-scoped metadata or use `gitSemver.binary` rather than flat unverified stubs.
