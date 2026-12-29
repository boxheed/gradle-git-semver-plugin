---
title: >-
    WO-002: Source-Aware Binary Cache and Safe Legacy Migration
category: references
tags: [wo-002, work-order, caching, security, gradle-plugin, git-semver]
relationships:
  - target: "[[concepts/binary-resolution-and-caching]]"
    type: related_to
  - target: "[[concepts/version-computation-and-tasks]]"
    type: related_to
  - target: "[[concepts/offline-parity-testing]]"
    type: related_to
  - target: "[[references/wo-001-legacy-binary-parity-tests]]"
    type: extends
sources:
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-002-cache-source-migration.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/adrs/ADR-001-source-scoped-binary-cache.md"
  - "repo:boxheed/gradle-git-semver-plugin@64e4e73e32748966621b0bc82e68d8c26e7e179f"
summary: >-
    Summary of merged Work Order WO-002 (commit 64e4e73): source-scoped binary cache layout, SHA-256 verification, non-destructive legacy migration, and configuration-cache-safe overrides.
provenance:
  extracted: 0.94
  inferred: 0.06
  ambiguous: 0.0
base_confidence: 0.54
lifecycle: draft
lifecycle_changed: 2026-12-29
tier: supporting
created: 2026-12-29T00:42:21Z
updated: 2026-12-29T00:42:21Z
---

# WO-002: Source-Aware Binary Cache and Safe Legacy Migration

- **Work Order:** `docs/work-orders/WO-002-cache-source-migration.md`
- **Architecture Decision Record:** `docs/adrs/ADR-001-source-scoped-binary-cache.md`
- **Merged Commit:** `64e4e73e32748966621b0bc82e68d8c26e7e179f` on `develop` (verified commit `04e8973`, 20 files changed: `+3345 / -1073`)
- **Verification Status (from merge commit `64e4e73`):** `./scripts/verify.sh` `PASS` (81s), `/factory-qa` `PASS`, `/factory-review` `APPROVE`.

## Goal & Constraints

WO-002 resolved the legacy binary/cache upgrade-safety gaps identified in [[references/wo-001-legacy-binary-parity-tests]] ahead of WO-003 retargeting the default release repository to the Rust `git-semver` rewrite:

- Preserved default release coordinates (`GitSemverPluginExtension.DEFAULT_REPOSITORY = "PSanetra/git-semver"`, `GitHubClient.DEFAULT_API_BASE_URL = "https://api.github.com"`) and all existing task and extension DSL names.
- Added zero new third-party Maven dependencies (using JDK `MessageDigest`, `java.nio.file.Files`, Groovy `JsonOutput`/`JsonSlurper`, and existing `OkHttpClient`/`jarchivelib` dependencies).
- Preserved all legacy SemVer, Git, and task classes while keeping every modified/new file under 500 lines (except the acceptance shell script `tests/acceptance/wo002_source_cache_and_migration.sh` at 653 lines).

## Key Deliverables Landed

- **Source-Scoped Cache & Integrity (`GitSemverCache`, `GitSemverInstallation`):**
  - Replaced flat `<location>/git-semver_*` storage with `<location>/<owner>__<repo>/<os>_<arch>/git-semver_<version>_<os>_<arch>[.exe]` plus sibling `.meta.json` (`schemaVersion: 1`, normalized `repository`, `sourceKey`, `version`, `os`, `arch`, `binaryName`, `binarySha256`, `assetDigest`, `assetName`, `downloadUrl`, `installedAt`).
  - Added isolated temp-directory download/extraction with `.zip` and `.tgz`/`.tar.gz` support, upstream `sha256:` `assetDigest` verification prior to extraction, atomic staging/moves, and SHA-256 + metadata re-verification before executing any cached binary. See [[concepts/binary-resolution-and-caching]].
- **HTTP & Normalization Hardening (`GitHubClient`):**
  - Added strict `normalizeRepository`, HTTP status check (`code != 200`) prior to JSON parsing, sidecar-aware asset selection (`NON_BINARY_SUFFIXES`), per-call `overrideApiBaseUrl`, and TTL-bounded `RELEASE_CACHE` replacing unbounded `.memoize()`.
- **Non-Destructive Legacy Flat-Cache Migration:**
  - Flat `git-semver_*` binaries directly in `<location>/` and unrelated user files are never deleted and never executed; WO-002 logs a warning and fetches into the source-scoped directory, or fails offline with an actionable remediation message.
- **Configuration-Cache-Safe Overrides (`GitSemverPluginExtension`, `GitSemverPlugin`, Tasks, `GitSemverValueSource`):**
  - Wired `ProviderFactory`-backed Gradle property (`-PgitSemver.*`) and environment variable (`GIT_SEMVER_*`) conventions for `repository`, `version`, `location`, `binary`, and `apiBaseUrl`, plus Gradle 9.9.4 task/ValueSource inputs and invalidation. See [[concepts/version-computation-and-tasks]].
- **Offline Unit, TestKit & Acceptance Expansion:**
  - Added `GitSemverOverridesAndCacheFunctionalSpec` and `tests/acceptance/wo002_source_cache_and_migration.sh`, and updated `OfflineTestSupport` and `wo001_plugin_parity_blackbox.sh` for source-scoped `.meta.json` fixtures. See [[concepts/offline-parity-testing]].

## Handoff to WO-003

With source-scoped cache isolation, integrity verification, non-destructive legacy migration, and `gitSemver.binary` / `gitSemver.apiBaseUrl` overrides in place, WO-003 can retarget the default `repository` coordinate without risking silent reuse of cached `PSanetra/git-semver` binaries. ^[inferred]

## Open Questions

- Which release tag/version naming and checksum/archive conventions will the target Rust `git-semver` repository publish in WO-003, and will `GitSemverPluginExtension.flags` or `windows/arm64` in `installAllSemvers` be addressed then? ^[inferred]

## Sources

- `docs/work-orders/WO-002-cache-source-migration.md` — Work Order specification and acceptance criteria
- `docs/adrs/ADR-001-source-scoped-binary-cache.md` — Source-scoped binary cache ADR
- Git merge commit `64e4e73e32748966621b0bc82e68d8c26e7e179f` (`git show --stat HEAD` / `git diff HEAD~1..HEAD`)
