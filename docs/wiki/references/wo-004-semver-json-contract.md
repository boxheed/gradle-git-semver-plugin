---
title: >-
    WO-004: Adopt boxheed/git-semver --json CLI Contract
category: references
tags: [wo-004, work-order, json-contract, rust-semver, gradle-plugin, configuration-cache]
relationships:
  - target: "[[concepts/version-computation-and-tasks]]"
    type: related_to
  - target: "[[concepts/offline-parity-testing]]"
    type: related_to
  - target: "[[concepts/binary-resolution-and-caching]]"
    type: related_to
  - target: "[[references/wo-003-retarget-rust-semver]]"
    type: extends
sources:
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-004-semver-json-contract.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/adrs/ADR-003-rust-git-semver-json-cli-contract.md"
  - "repo:boxheed/gradle-git-semver-plugin@d3f4b439c138ad55a08d9fbb368777618c8f2b6a"
summary: >-
    Summary of merged Work Order WO-004 (commit d3f4b43): strict --json parsing via GitSemverJsonParser, single-call computedVersion, delegated annotated tagSemver, and legacy PSanetra fallback.
provenance:
  extracted: 0.94
  inferred: 0.06
  ambiguous: 0.0
base_confidence: 0.54
lifecycle: draft
lifecycle_changed: 2026-12-29
tier: supporting
created: 2026-12-29T17:33:56Z
updated: 2026-12-29T17:33:56Z
---

# WO-004: Adopt `boxheed/git-semver` `--json` CLI Contract

- **Work Order:** `docs/work-orders/WO-004-semver-json-contract.md`
- **Architecture Decision Record:** `docs/adrs/ADR-003-rust-git-semver-json-cli-contract.md`
- **Merged Commit:** `d3f4b439c138ad55a08d9fbb368777618c8f2b6a` on `develop` (verified commit `52a1023`, 18 files changed: `+2356 / -260`)
- **Verification Status (from merge commit `d3f4b43`):** `./scripts/verify.sh` `PASS` (8s), `/factory-qa` `PASS`, `/factory-review` `APPROVE`.

## Goal & Constraints

WO-004 built on [[references/wo-003-retarget-rust-semver]] to replace plain-text `stdout` parsing and manual `git tag` creation in default `boxheed/git-semver` mode with strict `--json` CLI invocation and schema validation across `semver`, `nextSemver`, `computedVersion`, and `tagSemver`:

- Preserved the public `gitSemver` extension DSL surface and all six task names unchanged, deferring new CLI options (`--pre`, `--build`, `--lightweight`, `--allow-dirty`, `--dry-run`, `changelog`) and legacy cleanup (`flags`, `stable`, `PSanetra/git-semver` deprecation) to **WO-005** or later.
- Retained explicit `PSanetra/git-semver` fallback behavior (plain-text `latest -w` / `next --stable=`, two-call `computedVersion` with `next`-failure fallback, and manual lightweight `git tag`).
- Left source-scoped caching, target-triple resolution, `SHA256SUMS` verification, and traversal-safe archive extraction untouched (see [[concepts/binary-resolution-and-caching]]).
- Added zero new third-party Maven dependencies by using Groovy's built-in `groovy.json.JsonSlurper` (`JsonParserType.CHAR_BUFFER`), and kept every production and test Groovy file strictly under 500 lines (`GitSemverJsonParser.groovy` 270 lines, `GitSemverTagTask.groovy` 224 lines, `StubBinaryFactory.groovy` 232 lines; acceptance script `tests/acceptance/wo004_semver_json_contract.sh` is 812 lines).

## Key Deliverables Landed

- **Strict RFC 8259 JSON Parser & Schema Validator (`GitSemverJsonParser`):**
  - Parses and validates `current --json` (`CurrentResult`: non-blank `version`), `next --json` (`NextResult`: non-blank `current`/`next`, required `bump` in `{"major","minor","patch",null}`), and `tag --json` (`TagResult`: non-blank `tag`/`version`, boolean `dry_run`, `kind` in `{"annotated","lightweight"}`).
  - Rejects empty stdout, non-object roots, trailing tokens after the root object (`ensureNoTrailingTokensAfterObject`), missing/blank/wrong-type fields, and invalid enum values, while ignoring unknown extra fields for forward compatibility. See [[concepts/version-computation-and-tasks]].
- **Strict `--json` Tasks & Single-Call `computedVersion` (`GitSemverCurrentVersionTask`, `GitSemverNextVersionTask`, `GitSemverValueSource`):**
  - `semver` invokes `current --repo <dir> --json`, logs `version`, and populates `@Internal currentVersion`.
  - `nextSemver` invokes `next --repo <dir> --json`, logs plain `next`, populates `@Internal currentVersion`, `nextVersion`, and `bump` (unset when `null`), accepts `stable` as a no-op, and exposes `runStructured` returning `NextResult`.
  - `GitSemverValueSource` collapses Rust-mode `computedVersion` evaluation to a single `next --repo <dir> --json` invocation, checks `hasChanges || (nextResult.bump != null) || !nextResult.next.equals(nextResult.current)` for `snapshotSuffix`, and returns `'0.0.0-LATEST-FAILED'` on non-zero exit or invalid JSON.
  - No silent plain-text fallback occurs in Rust/default mode (including `gitSemver.binary` overrides without `repository = 'PSanetra/git-semver'`).
- **Delegated Annotated `tagSemver` (`GitSemverTagTask`):**
  - In Rust/default mode, delegates directly to `git-semver tag --repo <dir> --prefix <prefix> --json` (making `boxheed/git-semver`'s five pre-flight guardrails and default annotated tag creation the single source of truth) and populates `@Internal createdTag`, `taggedVersion`, `tagKind`, and `dryRun`.
  - Updated `README.md` with the `--json` contract, single-call `computedVersion`, annotated `tagSemver` guardrails, and `PSanetra/git-semver` fallback notes.
- **Offline Unit, TestKit & Black-Box Acceptance Expansion:**
  - Extracted `StubBinaryFactory` from `OfflineTestSupport`, added `GitSemverJsonParserSpec` and `GitSemverJsonTasksSpec`, expanded `GitSemverPluginSpec`, `GitSemverValueSourceSpec`, `GitSemverFunctionalSpec`, and `GitSemverOverridesAndCacheFunctionalSpec`, updated `wo001_plugin_parity_blackbox.sh`, `wo002_source_cache_and_migration.sh`, and `wo003_rust_semver_blackbox.sh` for `--json` Rust stubs, and added `tests/acceptance/wo004_semver_json_contract.sh`. See [[concepts/offline-parity-testing]].

## Handoff to WO-005

With `--json` parsing, single-call `computedVersion`, and delegated `tagSemver` in place for `boxheed/git-semver`, WO-005 can evaluate new CLI/task capabilities (`--pre`, `--build`, `--lightweight`, `--allow-dirty`, `--dry-run`, `changelog`) and deprecate or remove legacy `PSanetra/git-semver`, `flags`, and `stable` compatibility. ^[inferred]

## Open Questions

- Which new `boxheed/git-semver` flags (`--pre`, `--build`, `--lightweight`, `--allow-dirty`, `--dry-run`) or tasks (`changelog`) will WO-005 expose on the `gitSemver` DSL, and when will `PSanetra/git-semver` fallback and `flags` be retired? ^[inferred]

## Sources

- `docs/work-orders/WO-004-semver-json-contract.md` — Work Order specification, schemas, and acceptance criteria
- `docs/adrs/ADR-003-rust-git-semver-json-cli-contract.md` — Strict `--json` CLI contract and `tagSemver` delegation ADR
- Git merge commit `d3f4b439c138ad55a08d9fbb368777618c8f2b6a` (`git show --stat HEAD` / `git diff HEAD~1..HEAD`)
