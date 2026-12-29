# WO-004: Adopt `boxheed/git-semver` `--json` CLI Contract for `current`, `next`, `computedVersion`, and `tag`

- **Status:** Done
- **Branch:** `feat/wo-004-semver-json-contract`

## Goal
Replace plain-text stdout parsing and manual `git tag` creation for `boxheed/git-semver` with strict `--json` CLI invocation and schema validation across `semver` (`current --json`), `nextSemver` (`next --json`), `computedVersion` (`GitSemverValueSource` collapsed to a single `next --json` call), and `tagSemver` (`tag --json`), while keeping the `gitSemver` extension DSL backwards-compatible, preserving explicit `PSanetra/git-semver` plain-text/legacy fallback, and maintaining Gradle 9.9.4 configuration-cache and offline test guarantees.

## Affected Boundaries
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/`
  - New focused parser/model helper(s) (e.g., `GitSemverJsonParser.groovy`, keeping every source file strictly under **500 lines**) implementing strict RFC 8259 JSON parsing and schema validation (using Groovy's built-in `groovy.json.JsonSlurper`) for `current --json`, `next --json`, and `tag --json` payloads plus typed result objects (`CurrentResult`, `NextResult`, `TagResult`).
  - `GitSemverCurrentVersionTask.groovy` (invoke `[binary, 'current', '--repo', projectDir, '--json']` in Rust/default mode and parse via strict JSON contract; retain `[binary, 'latest', '-w', projectDir]` plain-text mode only for explicit `PSanetra/git-semver`).
  - `GitSemverNextVersionTask.groovy` (invoke `[binary, 'next', '--repo', projectDir, '--json']` in Rust/default mode, parse via strict JSON contract, expose `@Internal` `currentVersion`, `nextVersion`, and `bump` properties, and log plain `next` version; retain `[binary, 'next', '--stable=' + stable, '-w', projectDir]` plain-text mode only for explicit `PSanetra/git-semver`).
  - `GitSemverValueSource.groovy` (in Rust/default mode, collapse `current` + `next` into a single `next --repo <dir> --json` invocation, compute snapshot state from `hasChanges || bump != null || !next.equals(current)`, and return `'0.0.0-LATEST-FAILED'` on non-zero exit or invalid JSON; retain legacy two-call `latest` + `next` fallback for explicit `PSanetra/git-semver`).
  - `GitSemverTagTask.groovy` (in Rust/default mode, delegate tagging to `[binary, 'tag', '--repo', projectDir, '--prefix', prefix, '--json']`, parse via strict JSON contract, expose `@Internal` `createdTag`, `taggedVersion`, `tagKind`, and `dryRun` properties, and log the created tag; retain clean-tree check + `GitSemverNextVersionTask` + `git -C <dir> tag <prefix><next>` only for explicit `PSanetra/git-semver`).
- `buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/`
  - Focused unit tests for the JSON parser/validator (e.g., `GitSemverJsonParserSpec.groovy`) covering valid payloads, `bump: null`, `annotated`/`lightweight` tag kinds, `dry_run` booleans, trailing whitespace/newlines, malformed JSON, non-object roots, missing/blank/wrong-type fields, invalid `bump`/`kind` enum values, and empty stdout.
  - `OfflineTestSupport.groovy` (and an extracted helper such as `StubBinaryFactory.groovy` so every test file stays strictly under **500 lines**) updated so Rust stubs implement strict `current --repo <dir> --json`, `next --repo <dir> --json`, and `tag --repo <dir> --prefix <prefix> --json` (including realistic annotated tag creation and guardrail failures such as dirty working tree, no bump, or duplicate tag) while legacy stubs retain plain-text CLI behavior.
  - `GitSemverPluginSpec.groovy`, `GitSemverValueSourceSpec.groovy`, `GitSemverFunctionalSpec.groovy`, and `GitSemverOverridesAndCacheFunctionalSpec.groovy` updated and expanded for `--json` command verification, single-call `computedVersion`, `@Internal` task properties, strict JSON error handling, `tagSemver` delegation to `git-semver tag --json`, legacy `PSanetra/git-semver` parity, and `--configuration-cache` verification.
- `README.md` (document the `--json` CLI contract for `boxheed/git-semver`, single-call `computedVersion` behavior, annotated `tagSemver` behavior including bump/clean-tree/duplicate-tag guardrails, and explicit `PSanetra/git-semver` fallback behavior).
- `docs/adrs/ADR-003-rust-git-semver-json-cli-contract.md` (drafted alongside this Work Order).

## Non-Goals and Constraints
- **Do NOT change the public `gitSemver` extension DSL surface:** Keep all existing `gitSemver` DSL properties (`version`, `location`, `repository`, `prefix`, `os`, `arch`, `flags`, `binary`, `apiBaseUrl`, `snapshotSuffix`, `defaultVersion`, `ttl`, `stable`, `computedVersion`, deprecated `resolve`) and task names (`semver`, `nextSemver`, `gitStatus`, `tagSemver`, `installSemver`, `installAllSemvers`) unchanged. Defer any new DSL options (such as `--pre`, `--build`, `--lightweight`, `--allow-dirty`, `--dry-run`, or `changelog` task) and legacy cleanup (`flags`, `stable`, `PSanetra/git-semver` deprecation) to **WO-005** or later.
- **Do NOT fall back silently to plain-text parsing in Rust mode:** When running against `boxheed/git-semver` or any non-legacy repository (including `gitSemver.binary` overrides with default repository), `--json` is mandatory and non-JSON or schema-invalid stdout MUST fail strictly.
- **Do NOT alter source-scoped caching, target-triple resolution, `SHA256SUMS` verification, or safe archive extraction** established in WO-002 and WO-003.
- **Do NOT add new third-party Maven dependencies:** Use Groovy's built-in `groovy.json.JsonSlurper` (already on classpath via `localGroovy()`) and existing dependencies in `buildSrc/build.gradle`.
- **Keep all modified and newly created source and test files strictly under 500 lines**, following `.editorconfig` and passing Spotless (`./gradlew spotlessApply`).
- **Do not modify protected paths during `/factory-build`:** `AGENTS.md`, `docs/work-orders/`, `docs/adrs/`, `scripts/`, `tests/acceptance/`, `.github/`, `docs/wiki/`, `.githooks/`, `.agents/`, `.devcontainer/`, `metrics/`, `.gitattributes`, `.gitmodules`. *(Note: existing acceptance scripts under `tests/acceptance/` that assert plain-text Rust CLI or lightweight `git tag` will be updated during `/factory-qa`.)*
- Pull Request targets `develop` (never `main` or `master`).

## Architecture & Design Contract

### 1. Upstream `boxheed/git-semver` (`v0.2.0`) `--json` Schemas & Strict Validation
All Rust-mode invocations pass bare `--json` (never `--json=true` and never duplicated) and validate stdout with strict schema checks before extracting values:

| Command | CLI Invocation (Rust / Default Mode) | Required JSON Schema | Validation Rules |
| --- | --- | --- | --- |
| `semver` (`current`) | `[binary, 'current', '--repo', projectDir, '--json']` | `{"version":"<str>"}` | Root must be a JSON object (`Map`); `version` must be a non-blank `String`. |
| `nextSemver` & `computedVersion` (`next`) | `[binary, 'next', '--repo', projectDir, '--json']` | `{"current":"<str>","next":"<str>","bump":"major"\|"minor"\|"patch"\|null}` | Root must be a JSON object (`Map`); `current` and `next` must be non-blank `String`s; `bump` key must be present and either `null` or one of `"major"`, `"minor"`, `"patch"`. |
| `tagSemver` (`tag`) | `[binary, 'tag', '--repo', projectDir, '--prefix', prefix, '--json']` | `{"tag":"<str>","version":"<str>","dry_run":<bool>,"kind":"annotated"\|"lightweight"}` | Root must be a JSON object (`Map`); `tag` and `version` must be non-blank `String`s; `dry_run` must be a `Boolean`; `kind` must be `"annotated"` or `"lightweight"`. |

- **Error contract:** `boxheed/git-semver` emits empty `stdout`, writes `error: ...` to `stderr`, and exits non-zero on failure. If exit code is non-zero, stdout is blank, stdout is not valid JSON, or any schema validation rule fails:
  - `semver` and `nextSemver` log the stderr/parse diagnostic and throw a `RuntimeException` whose message starts with `'Unable to run git-semver'` (including actionable failure details).
  - `tagSemver` logs the stderr/parse diagnostic and throws a `RuntimeException` whose message starts with `'Unable to tag repository'` (including actionable failure details).
  - `GitSemverValueSource` (`computedVersion`) logs the error and returns the existing `'0.0.0-LATEST-FAILED'` sentinel (preserving backwards-compatible configuration-time resilience).
- **Unknown extra fields:** Forward-compatible — additional JSON keys added by future `boxheed/git-semver` releases are ignored as long as all required fields satisfy their types and constraints.

### 2. Task & ValueSource Behavior (Rust Mode vs. Legacy `PSanetra/git-semver`)
Mode selection continues to use `GitSemverReleaseTarget.isLegacyRepository(repository)` (case-insensitive match on normalized `'PSanetra/git-semver'`):

- **`semver` (`GitSemverCurrentVersionTask`):**
  - *Rust/default mode:* Runs `current --repo <projectDir> --json`, parses `version`, stores it in `@Internal Property<String> currentVersion`, and logs `version` at `lifecycle` level.
  - *Legacy mode (`PSanetra/git-semver`):* Unchanged (`latest -w <projectDir>`, `sout.trim()`).
  - Non-valid `GitRepoStatus` (`NOT_A_GIT_REPO`, `NO_COMMITS`, `WORKTREE`) continues to warn and return `defaultVersion`.
- **`nextSemver` (`GitSemverNextVersionTask`):**
  - *Rust/default mode:* Runs `next --repo <projectDir> --json`, parses `{current, next, bump}`, populates `@Internal` properties `currentVersion` (`Property<String>`), `nextVersion` (`Property<String>`), and `bump` (`Property<String>`, unset when `bump == null`), and logs plain `next` at `lifecycle` level. `gitSemver.stable` continues to be accepted as a no-op.
  - *Legacy mode (`PSanetra/git-semver`):* Unchanged (`next --stable=<stable> -w <projectDir>`, `sout.trim()`, populating `nextVersion` and leaving `currentVersion`/`bump` unset).
  - Non-valid `GitRepoStatus` continues to warn and return `defaultVersion` (populating `nextVersion` with `defaultVersion` and leaving `currentVersion`/`bump` unset).
- **`computedVersion` (`GitSemverValueSource`):**
  - *Rust/default mode:* Performs a **single** subprocess invocation (`next --repo <projectDir> --json`) after `GitRepoStatus.VALID` and binary resolution (eliminating the redundant `current` subprocess).
  - Computes snapshot status as:
    `boolean snapshot = hasChanges || (nextResult.bump != null) || !nextResult.next.equals(nextResult.current)`
    where `hasChanges` comes from `git status --porcelain=v1`, returning `snapshot ? nextResult.next + snapshotSuffix : nextResult.next`.
  - Returns `'0.0.0-LATEST-FAILED'` if `next --json` exits non-zero or emits invalid/schema-failing JSON.
  - *Legacy mode (`PSanetra/git-semver`):* Preserves existing two-call flow (`latest -w <dir>` then `next --stable=<stable> -w <dir>` with fallback to `currentVersion` if `next` fails).
- **`tagSemver` (`GitSemverTagTask`):**
  - *Rust/default mode:* Resolves the binary via the standard install/cache/`binaryOverride` pipeline and invokes `[binary, 'tag', '--repo', projectDir, '--prefix', prefix, '--json']` (passing empty string `''` when `prefix` is empty so bare version tags work). Delegates dirty-tree checks, required-bump checks, ref validation, duplicate-tag checks, and annotated tag creation directly to `git-semver tag`. Parses `{tag, version, dry_run, kind}`, populates `@Internal` properties `createdTag` (`Property<String>`), `taggedVersion` (`Property<String>`), `tagKind` (`Property<String>`), and `dryRun` (`Property<Boolean>`), and logs `Tagged repository with: \n<tag>`.
  - *Legacy mode (`PSanetra/git-semver`):* Preserves existing clean-tree check (`git status --porcelain=v1`) + `GitSemverNextVersionTask.run` + `git -C <projectDir> tag <prefix><next>` (populating `createdTag` and `tagKind = 'lightweight'`).
- **Gradle 9.9.4 task metadata & configuration cache:** All newly added task result properties (`currentVersion`, `nextVersion`, `bump` on `nextSemver`; `createdTag`, `taggedVersion`, `tagKind`, `dryRun` on `tagSemver`) MUST be annotated `@Internal` so `validatePlugins` passes with zero errors/warnings and `--configuration-cache` reuse/invalidation remains intact.

### 3. Assumed Defaults (Reversible in One Pass)
- `tagSemver` in Rust mode delegates directly to `git-semver tag --repo <projectDir> --prefix <prefix> --json` without pre-running `GitRepoStatus.inspect` or manual `git status`, so `git-semver tag`'s own five pre-flight guardrails are the single source of truth for tag creation.
- `GitSemverNextVersionTask.run(...)` continues returning `String` (`next`) for backwards compatibility with any caller invoking the static method, alongside a structured static method (e.g., `runStructured(...)` returning `NextResult`) consumed by `GitSemverValueSource` and `GitSemverNextVersionTask.runTask()`.

## Acceptance Criteria
- [x] Running `./scripts/verify.sh` passes end-to-end (Groovy compilation, Spotless formatting, all Spock unit and Gradle TestKit tests, JaCoCo verification, and `validatePlugins`) with exit code `0`, and running `./gradlew test --offline --rerun-tasks` with external HTTP/HTTPS blackholed succeeds with zero external network calls.
- [x] In default (`boxheed/git-semver`) mode, running `./gradlew semver` invokes `current --repo <projectDir> --json`, parses `{"version":"<str>"}`, outputs the plain version string, and populates `semver.currentVersion`; running `./gradlew nextSemver` invokes `next --repo <projectDir> --json`, parses `{"current":"<str>","next":"<str>","bump":"major"|"minor"|"patch"|null}`, outputs the plain next version string, and populates `nextSemver`'s `currentVersion`, `nextVersion`, and `bump` properties (with `bump` unset when JSON `bump` is `null`), accepting `gitSemver { stable = false }` without error.
- [x] In default (`boxheed/git-semver`) mode, evaluating `gitSemver.computedVersion` executes `git-semver` **once** (`next --repo <projectDir> --json`, without invoking `current`), returns bare `<next>` when clean with `bump == null` and `next == current`, and appends `snapshotSuffix` when dirty, when `bump != null`, or when `next != current`.
- [x] In default (`boxheed/git-semver`) mode, running `./gradlew tagSemver` invokes `tag --repo <projectDir> --prefix <prefix> --json` (supporting default `'v'`, custom prefixes like `'release-'`, and empty prefix `''`), creates the Git tag via the `git-semver` binary (annotated by default, verifiable via `git cat-file -t`), parses `{"tag","version","dry_run","kind"}`, populates `tagSemver`'s internal result properties, and fails loudly without creating a tag when `git-semver tag` rejects a dirty working tree, missing bump (`bump == null`), duplicate tag, or invalid prefix.
- [x] Strict JSON error handling rejects malformed JSON, plain-text non-JSON stdout, empty stdout on exit `0`, non-object JSON roots, missing/blank required string fields, invalid `bump` or `kind` values, and wrong field types: `semver`, `nextSemver`, and `tagSemver` fail loudly with actionable diagnostics (no silent plain-text fallback), and `computedVersion` returns `'0.0.0-LATEST-FAILED'` on non-zero exit or invalid JSON.
- [x] Explicitly overriding `repository` to `PSanetra/git-semver` (via DSL, `-PgitSemver.repository`, or `GIT_SEMVER_REPOSITORY`) continues to invoke legacy plain-text CLI commands (`latest -w <dir>`, `next --stable=<bool> -w <dir>`) for `semver`, `nextSemver`, and `computedVersion` (preserving legacy `next`-failure fallback to `currentVersion`) and continues creating lightweight tags via `git tag` in `tagSemver`.
- [x] Consumer Gradle 9.9.4 builds with `--configuration-cache` achieve configuration-cache reuse on repeated runs under the `--json` contract and invalidate properly when `repository`, `version`, `location`, `binary`, or `apiBaseUrl` changes via DSL, `-P`, or environment variables.
- [x] Existing `gitSemver` extension DSL properties and task names remain unchanged, no external Maven dependencies are added, no protected paths are modified, `README.md` documents the `--json` contract and `tagSemver` annotated/guardrail semantics, and all modified/added source and test files are strictly under 500 lines.

## Verification
- **`./scripts/verify.sh`:** PASS (8s) (commit `52a1023`)
- **`/factory-qa` Verdict:** PASS (model: `gemini-4-hydrogen-high`)
- **`/factory-review` Verdict:** APPROVE (model: `claude-sonnet-5-5-medium`)
