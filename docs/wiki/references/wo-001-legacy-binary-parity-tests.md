---
title: >-
    WO-001: Legacy Binary Parity Tests and Cache-Keying Audit
category: references
tags: [wo-001, work-order, audit, git-semver, wo-002]
relationships:
  - target: "[[concepts/binary-resolution-and-caching]]"
    type: related_to
  - target: "[[concepts/version-computation-and-tasks]]"
    type: related_to
  - target: "[[concepts/offline-parity-testing]]"
    type: related_to
sources:
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-001-legacy-binary-parity-tests.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/architecture/legacy-binary-cache-audit.md"
  - "repo:boxheed/gradle-git-semver-plugin@668c14b4faabf82975ef16e9a8e9ec02b38baf83"
summary: >-
    Summary of merged Work Order WO-001 (commit 668c14b): offline parity suite, minimal testability seams, and cache-keying audit ahead of WO-002.
provenance:
  extracted: 0.95
  inferred: 0.05
  ambiguous: 0.0
base_confidence: 0.54
lifecycle: draft
lifecycle_changed: 2026-12-28
tier: supporting
created: 2026-12-28T20:25:00Z
updated: 2026-12-28T20:25:00Z
---

# WO-001: Legacy Binary Parity Tests and Cache-Keying Audit

- **Work Order:** `docs/work-orders/WO-001-legacy-binary-parity-tests.md`
- **Merged Commit:** `668c14b4faabf82975ef16e9a8e9ec02b38baf83` on `develop` (verified commit `55b4ee3`, 14 files changed: `+2006 / -485`)
- **Verification Status (from merge commit `668c14b`):** `./scripts/verify.sh` `PASS`, `/factory-qa` `PASS`, `/factory-review` `APPROVE`.

## Goal & Constraints

WO-001 established a deterministic, 100%-offline characterization and parity test suite for the legacy `PSanetra/git-semver` integration and audited cache-keying/upgrade risks prior to WO-002 retargeting the plugin to the Rust binary:

- Kept `GitSemverPluginExtension.repository` defaulted to `PSanetra/git-semver` and `GitHubClient.DEFAULT_API_BASE_URL` at `https://api.github.com`.
- Added zero external Maven dependencies (using Gradle's built-in `gradleTestKit()`, JDK `HttpServer`, `jarchivelib`, and local shell stubs).
- Preserved all legacy SemVer, Git, downloader, and task production classes while keeping every modified/new source and test file under 500 lines.

## Key Deliverables Landed

- **Minimal Production Test Seams:**
  - `GitHubClient`: `DEFAULT_API_BASE_URL`, `volatile String apiBaseUrl`, and `resetCaches()` / `reset()` over `RESOLVE_IMPL`, `GET_URL_IMPL`, and `GET_RELEASE_IMPL`.
  - `GitSemverInstallation`: `resetCaches()` over `BINARY_IMPL`, `GET_BINARY_NAME_IMPL`, `RESOLVE_ARTIFACT_IMPL`, `OS_IMPL`, and `ARCH_IMPL`.
  - `GitSemverValueSource`: `checkGitStatus` refactored to use `Command.runInDir(getExecOperations(), ["git", "status", "--porcelain=v1"], projectDir)`.
- **Offline Unit, TestKit & Acceptance Suite:** See [[concepts/offline-parity-testing]] for `OfflineTestSupport`, the updated Spock specs, `GitSemverFunctionalSpec`, and `tests/acceptance/wo001_*.sh`.
- **Cache-Keying & Upgrade Audit (`docs/architecture/legacy-binary-cache-audit.md`):** See [[concepts/binary-resolution-and-caching]] for the seven documented upgrade gaps and WO-002 recommendations (source-scoped cache paths, exact pinned-version hits, SHA-256 verification without `.*` sidecar matching, atomic temp-dir extraction, TTL-scoped memoization, and HTTP status checks before JSON parsing).

## Handoff to WO-002

WO-002 should preserve the CLI/task/ValueSource parity captured in [[concepts/version-computation-and-tasks]] and [[concepts/offline-parity-testing]] while addressing the seven cache/downloader gaps in `docs/architecture/legacy-binary-cache-audit.md`.

## Open Questions

- Exact release naming, archive format, and checksum manifest conventions of the target Rust `git-semver` repository for WO-002. ^[inferred]

## Sources

- `docs/work-orders/WO-001-legacy-binary-parity-tests.md` — Work Order specification and acceptance criteria
- `docs/architecture/legacy-binary-cache-audit.md` — cache-keying and upgrade-safety audit
- Git merge commit `668c14b4faabf82975ef16e9a8e9ec02b38baf83` (`git show --stat HEAD` / `git diff HEAD~1..HEAD`)
