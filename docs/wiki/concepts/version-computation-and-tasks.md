---
title: >-
    Version Computation and Plugin Tasks
category: concepts
tags: [git-semver, gradle-plugin, valuesource, tasks, configuration-cache, rust-semver, json-contract, wo-001, wo-002, wo-003, wo-004, wo-005]
relationships:
  - target: "[[concepts/binary-resolution-and-caching]]"
    type: uses
  - target: "[[concepts/offline-parity-testing]]"
    type: related_to
  - target: "[[references/wo-001-legacy-binary-parity-tests]]"
    type: derived_from
  - target: "[[references/wo-002-cache-source-migration]]"
    type: derived_from
  - target: "[[references/wo-003-retarget-rust-semver]]"
    type: derived_from
  - target: "[[references/wo-004-semver-json-contract]]"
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
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-004-semver-json-contract.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/adrs/ADR-003-rust-git-semver-json-cli-contract.md"
  - "repo:boxheed/gradle-git-semver-plugin@d3f4b439c138ad55a08d9fbb368777618c8f2b6a"
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-005-legacy-semver-cleanup.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/adrs/ADR-004-remove-legacy-psanetra-semver-support.md"
  - "repo:boxheed/gradle-git-semver-plugin@038e8e5ec81053e6dc0cdf772465bfa082b8eccb"
summary: >-
    GitSemverPlugin extension DSL (boxheed/git-semver only, @Deprecated stable/flags/resolve warnings), single-call --json GitSemverValueSource, strict GitSemverJsonParser, and Gradle tasks.
provenance:
  extracted: 0.95
  inferred: 0.05
  ambiguous: 0.0
base_confidence: 0.54
lifecycle: draft
lifecycle_changed: 2026-12-29
tier: supporting
created: 2026-12-28T20:25:00Z
updated: 2026-12-29T23:46:05Z
---

# Version Computation and Plugin Tasks

`GitSemverPlugin` (`com.fizzpod.git-semver`) exposes the `gitSemver` extension (`GitSemverPluginExtension`), computes configuration-cache-friendly project versions via `GitSemverValueSource`, and registers six Gradle tasks under the `Git Semver` group.

## Extension DSL & Override Precedence (`GitSemverPluginExtension`)

WO-002 wired configuration-cache-safe conventions via Gradle's `ProviderFactory` (`stringOverride`, which treats blank/whitespace-only values as unset via `NonBlankTransformer`) enforcing precedence **`gitSemver { ... }` DSL > Gradle property (`-P`) > environment variable > plugin default**, and WO-003 retargeted `DEFAULT_REPOSITORY` to `"boxheed/git-semver"` (documented in `README.md` alongside the override properties):

| Property | Gradle Property (`-P`) | Environment Variable | Default |
| --- | --- | --- | --- |
| `repository` | `gitSemver.repository` | `GIT_SEMVER_REPOSITORY` | `"boxheed/git-semver"` |
| `version` | `gitSemver.version` | `GIT_SEMVER_VERSION` | `"latest"` |
| `location` | `gitSemver.location` | `GIT_SEMVER_LOCATION` | `".git-semver"` |
| `binary` | `gitSemver.binary` | `GIT_SEMVER_BINARY` | unset |
| `apiBaseUrl` | `gitSemver.apiBaseUrl` | `GIT_SEMVER_API_BASE_URL` | unset (`GitHubClient.apiBaseUrl` / `https://api.github.com`) |
| `ttl` | — | — | `86_400_000L` (24 h) |
| `prefix` | — | — | `"v"` |
| `snapshotSuffix` | — | — | `"-SNAPSHOT"` |
| `defaultVersion` | — | — | `"0.0.0"` |
| `stable` | — | — | `true` (`@Deprecated`, unwired from tasks/`ValueSource`; warns in `afterEvaluate` if `false`) |
| `os` / `arch` | — | — | unset (`null`, resolves host OS/arch; accepts `macos`, `x86_64`, `aarch64` aliases) |
| `flags` | — | — | `""` (`@Deprecated`, unused; warns in `afterEvaluate` if non-blank) |

Relative `binary` paths from `-P`, environment variables, or DSL are resolved against `projectDir` via `ResolvePathToFileTransformer` / `ResolveRelativeFileTransformer`. In WO-005, `stable`, `flags`, and `resolve` (`GitSemverVersionResolver`) remain `@Deprecated` on `GitSemverPluginExtension` so `com.fizzpod.pater-build` (`gradle-plugin-opinion`) and existing consumer `build.gradle` scripts still compile cleanly: `GitSemverPlugin`'s `project.afterEvaluate` emits `WARN` logs if `flags` is non-blank or `stable` is `false`, and `GitSemverVersionResolver.toString()` emits a `WARN` before delegating to `computedVersion.get()`. Clean consumer builds emit zero deprecation warnings, and root `build.gradle` removed its two duplicate `gitSemver { stable = false }` blocks. `project.afterEvaluate` deliberately does **not** reject `PSanetra/git-semver` so unrelated tasks (`help`, `gitStatus`) still run and task-level overrides remain honored.

## Strict `--json` CLI Contract & Validation (`GitSemverJsonParser`)

WO-004 (`GitSemverJsonParser`) enforces RFC 8259 JSON parsing via Groovy's built-in `groovy.json.JsonSlurper` (`JsonParserType.CHAR_BUFFER`, zero external dependencies), and WO-005 made this the **sole** CLI execution path for all supported repositories (`boxheed/git-semver`, custom forks, and local `gitSemver.binary` overrides):

- **Root & Trailing-Content Checks (`parseObject`):** Trims stdout, rejects null/blank stdout, checks `ensureNoTrailingTokensAfterObject` (so concatenated objects like `{...}{...}` or trailing tokens fail), and requires a JSON object (`Map`) root. Unknown extra keys are ignored for forward compatibility.
- **Schemas & Typed Results:**
  - `parseCurrent` → `CurrentResult(version)`: requires non-blank `String` field `version` (`current --repo <dir> --json`).
  - `parseNext` → `NextResult(current, next, bump)`: requires non-blank `String` fields `current` and `next`, plus required `bump` key whose value is either `null` or in `VALID_BUMPS` (`'major'`, `'minor'`, `'patch'`) (`next --repo <dir> --json`).
  - `parseTag` → `TagResult(tag, version, dryRun, kind)`: requires non-blank `String` fields `tag` and `version`, `Boolean` `dry_run`, and `kind` in `VALID_TAG_KINDS` (`'annotated'`, `'lightweight'`) (`tag --repo <dir> --prefix <prefix> --json`).
- **No Silent Plain-Text Fallback:** Invalid JSON, plain-text stdout, empty stdout on exit `0`, or schema violations throw `IllegalArgumentException`, wrapped as `RuntimeException('Unable to run git-semver: ...')` in `semver`/`nextSemver`, `RuntimeException('Unable to tag repository: ...')` in `tagSemver`, and `'0.0.0-LATEST-FAILED'` in `GitSemverValueSource`.

## Configuration-Cache Version Computation (`GitSemverValueSource`)

`GitSemverValueSource.Params` declares `projectDir`, `semverDir`, `repository`, `toolVersion`, `arch`, `os`, `ttl`, `snapshotSuffix`, `defaultVersion`, `binary`, and `apiBaseUrl` (`stable` was removed in WO-005) so Gradle 9.9.4 `--configuration-cache` reuses cached entries when inputs are unchanged and invalidates whenever `repository`, `version`, `location`, `binary`, or `apiBaseUrl` changes. `obtain()` resolves `computedVersion` through an ordered chain:

1. **Fail-Fast Legacy Repository Check:** Calls `GitSemverReleaseTarget.assertSupportedRepository(repo)` at the very top — **before** `GitRepoStatus.inspect`, before `binaryOverride`, and outside any `try/catch` — so `PSanetra/git-semver` propagates `IllegalArgumentException` directly instead of returning `'0.0.0'`, `'0.0.0-INSTALL-FAILED'`, or `'0.0.0-LATEST-FAILED'`.
2. **Missing Project Dir:** Returns `"0.0.0-NO-PROJECT-DIR"` if `projectDir` is absent.
3. **Git Repository Check:** Calls `GitRepoStatus.inspect(execOperations, projectDir)`. Any state other than `GitRepoStatus.State.VALID` (`NOT_A_GIT_REPO`, `NO_COMMITS`, `WORKTREE`) logs a warning and returns `defaultVersion`.
4. **Binary Resolution:**
   - If `params.getBinary().isPresent()`, validates the local override via `GitSemverCache.validateOverrideBinary(projectDir, ...)` and executes it directly without touching the cache or network.
   - Otherwise resolves `location` via `GitSemverCache.resolveLocation`, calls `GitSemverInstallation.resolveCachedBinary` (source-scoped + `.meta.json` + SHA-256 verified), and falls back to `GitSemverInstallation.install` (passing `apiBaseUrl` and `forceRefresh = ttl <= 0L`); returns `"0.0.0-INSTALL-FAILED"` if installation yields `null`.
5. **Version & Snapshot Computation (Single-Call `--json`):**
   - Invokes `GitSemverNextVersionTask.runStructured` **once** (`next --repo <projectDir> --json`, the sole flow after WO-005 removed `runGitSemver` and the legacy two-call fallback), returning `"0.0.0-LATEST-FAILED"` if `next --json` exits non-zero or fails JSON/schema validation. Checks `git status --porcelain=v1` via `Command.runInDir`, computes `snapshot = hasChanges || (nextResult.bump != null) || !nextResult.next.equals(nextResult.current)`, and returns `snapshot ? nextResult.next + snapshotSuffix : nextResult.next`.

## Registered Gradle Tasks

All binary-consuming tasks (`installSemver`, `installAllSemvers`, `semver`, `nextSemver`, `tagSemver`) remain `@UntrackedTask` and declare Gradle task input annotations for `repository`, `version`/`toolVersion`, `location`/`semverDir`, `os`, `arch`, `ttl`, optional `binary` (`@InputFile @PathSensitive(PathSensitivity.NONE) @Optional`), and optional `apiBaseUrl` (`@Input @Optional`), passing `validatePlugins` (WO-005 removed `@Input Property<Boolean> getStable()` and `it.stable.set(extension.stable)` wiring from all tasks, as well as unused `@Deprecated Command.execute(Map)` / `Command.runInDir(String, File)` and duplicate `GitSemverInstallTask.GITSEMVER_INSTALL_DIR`). All result output properties added in WO-004 are annotated `@Internal`:

- **`semver` (`GitSemverCurrentVersionTask`):** Calls `assertSupportedRepository` before `GitRepoStatus.inspect`, invokes `<binary> current --repo <projectDir> --json`, validates via `GitSemverJsonParser.parseCurrent`, sets `@Internal Property<String> currentVersion`, logs `version`, and throws `Unable to run git-semver` on non-zero exit or invalid JSON (or returns `defaultVersion` when `GitRepoStatus != VALID`).
- **`nextSemver` (`GitSemverNextVersionTask`):** Calls `assertSupportedRepository` before `GitRepoStatus.inspect`, invokes `<binary> next --repo <projectDir> --json`, validates via `GitSemverJsonParser.parseNext`, populates `@Internal` properties `currentVersion`, `nextVersion`, and `bump` (`null` leaves `bump` unset), logs plain `result.next`, and throws `Unable to run git-semver` on non-zero exit or invalid JSON. Exposes `runStructured` returning `NextResult` alongside `run` (`NextResult.next`). Non-valid `GitRepoStatus` sets `nextVersion` to `defaultVersion` with `currentVersion` and `bump` unset.
- **`gitStatus` (`GitSemverStatusTask`):** Runs `git status --porcelain=v1`, logging `No Changes` when clean or the porcelain output/error without failing on non-zero exit (unaffected by `PSanetra/git-semver` rejection).
- **`tagSemver` (`GitSemverTagTask`):** Calls `assertSupportedRepository` first, then delegates directly to `[binary, 'tag', '--repo', projectDir, '--prefix', prefix, '--json']` (passing `''` when `prefix` is empty/null) without pre-running `GitRepoStatus` or `git status`, making `boxheed/git-semver`'s five pre-flight guardrails (valid repo/HEAD, required bump `bump != null`, clean working tree, valid ref name, and duplicate-tag rejection) and default annotated tag creation the single source of truth. Validates stdout via `GitSemverJsonParser.parseTag`, populates `@Internal` properties `createdTag`, `taggedVersion`, `tagKind`, and `dryRun`, logs `Tagged repository with: \n<createdTag>`, and throws `Unable to tag repository: ...` on non-zero exit or invalid JSON.
- **`installSemver` (`GitSemverInstallTask`):** Calls `assertSupportedRepository` at the start of `run(...)`, then validates `binary` override if set, or resolves via verified source-scoped cache (`resolveCachedBinary`) / downloads into `<location>/<owner>__<repo>/<os>_<arch>/`.
- **`installAllSemvers` (`GitSemverInstallAllTask`):** Calls `assertSupportedRepository` first, then validates and logs the local `binary` override without downloading when set; otherwise installs the 5 published `(os, arch)` pairs (`linux/amd64`, `linux/arm64`, `darwin/amd64`, `darwin/arm64`, `windows/amd64`).

## History

- `PSanetra/git-semver` dual-mode fallback paths (`latest -w <dir>`, `next --stable=<stable> -w <dir>`, two-call `GitSemverValueSource` `runGitSemver`, manual `git status` + lightweight `git tag` in `GitSemverTagTask`), `stable` task and `ValueSource.Params` inputs, duplicate `gitSemver { stable = false }` blocks in root `build.gradle`, unused `Command.execute(Map)` / `Command.runInDir(String, File)`, and duplicate `GitSemverInstallTask.GITSEMVER_INSTALL_DIR` (valid 2026-12-29, removed by WO-005 on 2026-12-29).
- Rust-mode plain-text `sout.trim()` parsing in `semver`, `nextSemver`, and `GitSemverValueSource`, two-call `current` + `next` subprocess flow in `GitSemverValueSource`, and manual `git status` + lightweight `git tag` execution in `GitSemverTagTask` (valid 2026-12-29, superseded by WO-004 `--json` contract and `tag --json` delegation on 2026-12-29).
- Default `repository = "PSanetra/git-semver"` and unconditional legacy CLI invocation (`latest -w <projectDir>`, `next --stable=<stable> -w <projectDir>`) for all repositories (valid 2026-12-29, superseded by WO-003 on 2026-12-29).
- `binary` and `apiBaseUrl` were previously unwired (`binary` declared unused on `GitSemverPluginExtension`, `apiBaseUrl` only a static `GitHubClient` field) and extension conventions did not read `-PgitSemver.*` or `GIT_SEMVER_*` providers (valid through 2026-12-28, superseded by WO-002 on 2026-12-29).

## Open Questions

- Which new `boxheed/git-semver` options (`--pre`, `--build`, `--lightweight`, `--allow-dirty`, `--dry-run`, or `changelog` task) will future work expose on `gitSemver`, and when will `@Deprecated` `stable`, `flags`, and `resolve` be hard-removed? ^[inferred]

## Sources

- `docs/work-orders/WO-005-legacy-semver-cleanup.md` and `docs/adrs/ADR-004-remove-legacy-psanetra-semver-support.md` — breaking cutover, fail-fast `PSanetra/git-semver` rejection, `stable` unwiring, and `@Deprecated` DSL warnings
- `docs/work-orders/WO-004-semver-json-contract.md` and `docs/adrs/ADR-003-rust-git-semver-json-cli-contract.md` — strict `--json` CLI contract, single-call `computedVersion`, and `tagSemver` delegation
- `docs/work-orders/WO-003-retarget-rust-semver.md` and `docs/adrs/ADR-002-rust-git-semver-release-contract.md` — Rust default repository contract
- `docs/work-orders/WO-002-cache-source-migration.md` — override table, precedence rules, and Gradle 9.9.4 configuration-cache contract
- `README.md` and `build.gradle` — documented breaking cutover, `@Deprecated` members, and removal of `stable = false` blocks
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverJsonParser.groovy` and `Command.groovy` — RFC 8259 `JsonSlurper` parsing, schema validation, and `ExecOperations` command execution
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverPlugin.groovy` and `GitSemverPluginExtension.groovy` — task registration, `afterEvaluate` deprecation warnings, `ProviderFactory` override conventions, and `computedVersion` wiring
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverValueSource.groovy`, `GitSemverCurrentVersionTask.groovy`, `GitSemverNextVersionTask.groovy`, and `GitSemverTagTask.groovy` — fail-fast `PSanetra/git-semver` rejection, single-path `--json` CLI invocation, `@Internal` task properties, single-call `computedVersion`, and `tag --json` delegation
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverInstallTask.groovy` and `GitSemverInstallAllTask.groovy` — task input annotations, fail-fast checks, and override/cache pipelines
