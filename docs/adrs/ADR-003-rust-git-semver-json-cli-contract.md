# ADR-003: Strict `--json` CLI Contract for `boxheed/git-semver` (`current`, `next`, `tag`)

- **Status:** Proposed
- **Date:** 2026-12-29
- **Related Work Order:** [WO-004](../work-orders/WO-004-semver-json-contract.md)
- **Extends:** [ADR-002](./ADR-002-rust-git-semver-release-contract.md)

## Context

[ADR-002](./ADR-002-rust-git-semver-release-contract.md) (WO-003) retargeted `gradle-git-semver-plugin` to `boxheed/git-semver` releases using plain-text CLI output (`current --repo <dir>` and `next --repo <dir>`) while keeping `GitSemverValueSource` running two separate subprocesses (`current`, then `next`) and keeping `GitSemverTagTask` running a manual `git status` + `git tag` sequence.

`boxheed/git-semver` (`v0.2.0`+) ships a deterministic, zero-dependency RFC 8259 `--json` contract across its subcommands:

- `current --repo <path> --json` → `{"version":"<str>"}`
- `next --repo <path> --json` → `{"current":"<str>","next":"<str>","bump":"major"|"minor"|"patch"|null}`
- `tag --repo <path> [--prefix <str>] [--lightweight] [--allow-dirty] [--dry-run] --json` → `{"tag":"<str>","version":"<str>","dry_run":<bool>,"kind":"annotated"|"lightweight"}`
- Error contract: non-zero exit code, `0` bytes on `stdout`, and `error: ...` on `stderr` (never JSON error payloads).

Plain-text parsing leaves the plugin unable to read structured fields such as `bump` (to distinguish no-op releases from releasable bumps), forces two subprocesses during configuration-time `computedVersion` resolution, and duplicates tag validation and creation logic already enforced by `git-semver tag`.

## Decision

1. **Strict `--json` Parsing for Rust / Default Mode (No Plain-Text Fallback):**
   - For `boxheed/git-semver` and all non-legacy repositories (everything except normalized `PSanetra/git-semver`), always pass the bare `--json` flag and parse stdout strictly with Groovy's built-in `groovy.json.JsonSlurper` (zero new Maven dependencies).
   - Validate root object type, required non-blank strings (`version`, `current`, `next`, `tag`), nullable enum (`bump` in `{"major","minor","patch",null}` with key required), `dry_run` boolean, and `kind` enum (`"annotated"` or `"lightweight"`), while ignoring unknown extra fields for forward compatibility.
   - Never silently fall back to plain-text stdout trimming in Rust mode: invalid JSON, empty stdout on exit `0`, or schema violations fail loudly in `semver`, `nextSemver`, and `tagSemver`, and yield `'0.0.0-LATEST-FAILED'` in `GitSemverValueSource`.

2. **Single-Invocation `computedVersion` with Structured `bump` Snapshot Detection:**
   - In Rust/default mode, `GitSemverValueSource` executes a single `next --repo <projectDir> --json` call instead of calling `current` followed by `next`.
   - Snapshot detection evaluates `hasChanges || (bump != null) || !next.equals(current)` (where `hasChanges` comes from `git status --porcelain=v1`), preserving clean/ahead/dirty parity while leveraging the structured `bump` signal.

3. **Delegate `tagSemver` to `git-semver tag --json`:**
   - In Rust/default mode, `GitSemverTagTask` invokes `[binary, 'tag', '--repo', projectDir, '--prefix', prefix, '--json']` and parses the structured `TagResult` instead of shelling out to `git status` and `git tag` directly.
   - This makes `boxheed/git-semver`'s five pre-flight guardrails (valid repo/HEAD, required Conventional Commit bump, clean working tree, valid ref name, and non-overwrite check) and default annotated tag creation (`kind: "annotated"`) the single source of truth for `tagSemver`.

4. **Preserve Backwards-Compatible DSL & Explicit `PSanetra/git-semver` Fallback:**
   - Keep the `gitSemver` extension DSL surface and all task names unchanged; expose structured fields only via `@Internal` task properties (`currentVersion`, `nextVersion`, `bump` on `nextSemver`; `createdTag`, `taggedVersion`, `tagKind`, `dryRun` on `tagSemver`).
   - Retain legacy plain-text CLI (`latest -w <dir>`, `next --stable=<bool> -w <dir>`) and manual lightweight `git tag` execution strictly when normalized `repository` equals `PSanetra/git-semver`.

## Consequences

- **Positive:**
  - Eliminates fragile whitespace/plain-text parsing in favor of a validated machine-readable contract that catches binary/output mismatches immediately.
  - Cuts configuration-time `git-semver` subprocess execution in half during `computedVersion` resolution (1 process instead of 2).
  - Unifies `tagSemver` with `boxheed/git-semver`'s annotated tag creation and pre-flight safety guardrails (preventing accidental re-tagging when no Conventional Commit bump exists).
- **Trade-offs:**
  - `tagSemver` in default (`boxheed/git-semver`) mode now creates annotated tags by default (requiring Git committer identity in environments that run `tagSemver`) and fails when `bump == null`, which differs from legacy lightweight `git tag` behavior; teams needing legacy behavior can temporarily override `repository = 'PSanetra/git-semver'`.
  - Local `gitSemver.binary` overrides used with the default repository must support the `boxheed/git-semver` `--json` contract (or explicitly set `repository = 'PSanetra/git-semver'` when pointing at a legacy binary).
  - Existing acceptance tests (`wo001_plugin_parity_blackbox.sh`, `wo002_source_cache_and_migration.sh`, and `wo003_rust_semver_blackbox.sh`) assert plain-text Rust CLI and lightweight `git tag`; they must be updated in `/factory-qa` alongside new WO-004 acceptance coverage.
