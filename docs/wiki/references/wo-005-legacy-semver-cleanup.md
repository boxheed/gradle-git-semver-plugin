---
title: >-
    WO-005: Remove Legacy PSanetra/git-semver Support and Enforce Uniform SHA256SUMS
category: references
tags: [wo-005, work-order, breaking-change, rust-semver, sha256sums, gradle-plugin]
relationships:
  - target: "[[concepts/binary-resolution-and-caching]]"
    type: related_to
  - target: "[[concepts/version-computation-and-tasks]]"
    type: related_to
  - target: "[[concepts/offline-parity-testing]]"
    type: related_to
  - target: "[[references/wo-004-semver-json-contract]]"
    type: extends
  - target: "[[references/wo-003-retarget-rust-semver]]"
    type: extends
sources:
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-005-legacy-semver-cleanup.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/adrs/ADR-004-remove-legacy-psanetra-semver-support.md"
  - "repo:boxheed/gradle-git-semver-plugin@038e8e5ec81053e6dc0cdf772465bfa082b8eccb"
summary: >-
    Summary of WO-005 (commit 038e8e5): breaking cutover to boxheed/git-semver, fail-fast PSanetra rejection, mandatory SHA256SUMS for all repos, @Deprecated DSL warnings, and dependency pruning.
provenance:
  extracted: 0.95
  inferred: 0.05
  ambiguous: 0.0
base_confidence: 0.54
lifecycle: draft
lifecycle_changed: 2026-12-29
tier: supporting
created: 2026-12-29T23:46:05Z
updated: 2026-12-29T23:46:05Z
---

# WO-005: Remove Legacy `PSanetra/git-semver` Support & Enforce Uniform `SHA256SUMS`

- **Work Order:** `docs/work-orders/WO-005-legacy-semver-cleanup.md`
- **Architecture Decision Record:** `docs/adrs/ADR-004-remove-legacy-psanetra-semver-support.md` (supersedes the legacy fallback and non-`boxheed` `SHA256SUMS` exemption clauses of `ADR-002` and `ADR-003`, while preserving `ADR-001`)
- **Merged Commit:** `038e8e5ec81053e6dc0cdf772465bfa082b8eccb` on `develop` (verified commits `cb0b232` `feat!: remove legacy PSanetra/git-semver support` and `d4957c8`, 32 files changed: `+1611 / -809`)
- **Verification Status (from merge commit `038e8e5`):** `./scripts/verify.sh` `PASS` (8s), `/factory-qa` `PASS`, `/factory-review` `APPROVE`.

## Goal & Constraints

WO-005 built on [[references/wo-003-retarget-rust-semver]] and [[references/wo-004-semver-json-contract]] to execute a clean breaking cutover to the Rust `boxheed/git-semver` contract (`--json` CLI, Rust target-triple archives, and mandatory `SHA256SUMS` for every repository):

- Removed all `PSanetra/git-semver` runtime fallback paths while preserving [[references/wo-002-cache-source-migration]] / `ADR-001` non-destructive cache isolation for pre-existing `<location>/psanetra__git-semver/` directories and flat `<location>/git-semver_*` files.
- Kept `@Deprecated` `stable`, `flags`, and `resolve` members on `GitSemverPluginExtension` (with `WARN`-level deprecation notices) so `com.fizzpod.pater-build` (`gradle-plugin-opinion`) and existing consumer `build.gradle` scripts do not fail DSL compilation on upgrade.
- Added zero new third-party dependencies, instead removing unused `com.jayway.jsonpath:json-path` (and its `net.minidev:json-smart` constraint) and `org.rauschig:jarchivelib` while promoting already-used `org.apache.commons:commons-compress:1.26.2` and `org.apache.commons:commons-lang3:3.18.0` to direct `implementation` dependencies.
- Kept new `boxheed/git-semver` options (`--pre`, `--build`, `--lightweight`, `--allow-dirty`, `--dry-run`, `changelog`) out of scope, and kept all modified and new Groovy files strictly under 500 lines (`GitSemverLegacyCleanupSpec.groovy` is 266 lines; acceptance script `tests/acceptance/wo005_legacy_cleanup_blackbox.sh` is 639 lines).

## Key Deliverables Landed

- **Fail-Fast `PSanetra/git-semver` Rejection & Uniform Rust Target-Triple Matching (`GitSemverReleaseTarget`, `GitHubClient`, `GitSemverInstallation`):**
  - Replaced `isRustRepository` / `isLegacyRepository` branching with `GitSemverReleaseTarget.assertSupportedRepository(String)` (throwing `IllegalArgumentException` for any case or GitHub URL variant of `PSanetra/git-semver` with migration guidance to `boxheed/git-semver`), enforced at the top of `GitHubClient.resolve` / `getRelease`, `GitSemverInstallation.install` / `resolveCachedBinary`, `GitSemverInstallTask.run`, `GitSemverInstallAllTask.runTask`, `GitSemverCurrentVersionTask.run`, `GitSemverNextVersionTask.runStructured`, `GitSemverTagTask.run`, and `GitSemverValueSource.obtain` — before `GitRepoStatus.inspect`, `binaryOverride`, cache lookups, or error-wrapping `try/catch` blocks, while leaving `project.afterEvaluate` free so `help` and `gitStatus` still succeed.
  - Removed Pass 3 legacy `<os.id>`/`<arch.id>` substring asset matching from `GitSemverReleaseTarget.selectAsset` and made `requiresSha256Sums` unconditionally `true` (`GitSemverInstallation.downloadAndInstall` defaults `requireSha256Sums = true`), enforcing `SHA256SUMS` on custom forks as well as `boxheed/git-semver`. See [[concepts/binary-resolution-and-caching]].
- **Single-Path `--json` Tasks, Unwired `stable`, & `@Deprecated` DSL Warnings (`GitSemverPlugin`, `GitSemverPluginExtension`, `GitSemverValueSource`, Tasks):**
  - Removed `stable` task/`Params` inputs from `GitSemverPlugin`, `GitSemverCurrentVersionTask`, `GitSemverNextVersionTask`, `GitSemverTagTask`, and `GitSemverValueSource`, removed legacy plain-text `latest -w` / `next --stable=` / two-call `ValueSource` / manual `git tag` (`runLegacy`, `isClean`) fallbacks, and removed both duplicate `gitSemver { stable = false }` blocks from root `build.gradle`.
  - Annotated `stable`, `flags`, and `resolve` as `@Deprecated` on `GitSemverPluginExtension`, emitting `WARN` logs in `project.afterEvaluate` (when `flags` is non-blank or `stable` is `false`) and `GitSemverVersionResolver.toString()` (when `resolve` is evaluated), with zero warnings for clean default builds. See [[concepts/version-computation-and-tasks]].
- **Internal Helper & Dependency Pruning (`buildSrc/build.gradle`, `Command`, `GitSemverInstallation`, `GitSemverInstallTask`, `README.md`):**
  - Removed unused `@Deprecated Command.execute(Map)` / `Command.runInDir(String, File)`, unused `GitSemverInstallation` helpers (`resolveTtl`, flat `binary`, `os`/`arch`/`artifact` closures), and duplicate `GitSemverInstallTask.GITSEMVER_INSTALL_DIR`.
  - Pruned `jarchivelib` and `json-path` (plus `net.minidev:json-smart` constraint) from `buildSrc/build.gradle`, declared `commons-compress:1.26.2` and `commons-lang3:3.18.0` directly, migrated `OfflineTestSupport.createTgzBytes` to `TarArchiveOutputStream` + `GZIPOutputStream`, and updated `README.md` for the breaking `boxheed/git-semver`-only contract.
- **Test & Acceptance Suite Migration (`GitSemverLegacyCleanupSpec`, `StubBinaryFactory`, `wo001`–`wo005`):**
  - Removed `legacyStubScript` from `StubBinaryFactory`, migrated existing Spock/TestKit specs and acceptance scripts (`wo001`–`wo004`) off `PSanetra/git-semver` / `<os>_<arch>.tgz` / `SHA256SUMS`-less fixtures, and added `GitSemverLegacyCleanupSpec` plus `tests/acceptance/wo005_legacy_cleanup_blackbox.sh`. See [[concepts/offline-parity-testing]].

## Open Questions

- Which new `boxheed/git-semver` CLI capabilities (`--pre`, `--build`, `--lightweight`, `--allow-dirty`, `--dry-run`, `changelog`) will follow this cleanup, and in which future major release will `@Deprecated` `stable`, `flags`, and `resolve` be hard-removed? ^[inferred]

## Sources

- `docs/work-orders/WO-005-legacy-semver-cleanup.md` — Work Order specification, design contract, and acceptance criteria
- `docs/adrs/ADR-004-remove-legacy-psanetra-semver-support.md` — Breaking cutover, mandatory `SHA256SUMS`, `@Deprecated` DSL, and dependency-pruning ADR
- Git merge commit `038e8e5ec81053e6dc0cdf772465bfa082b8eccb` (`git show --stat HEAD` / `git diff HEAD~1..HEAD`)
