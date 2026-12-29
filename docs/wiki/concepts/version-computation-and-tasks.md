---
title: >-
    Version Computation and Plugin Tasks
category: concepts
tags: [git-semver, gradle-plugin, valuesource, tasks, configuration-cache, rust-semver, wo-001, wo-002, wo-003]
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
    GitSemverPlugin extension DSL (default boxheed/git-semver) with ProviderFactory overrides, GitSemverValueSource configuration-cache resolution, and dual-mode Rust/legacy plain-text CLI tasks.
provenance:
  extracted: 0.94
  inferred: 0.06
  ambiguous: 0.0
base_confidence: 0.54
lifecycle: draft
lifecycle_changed: 2026-12-29
tier: supporting
created: 2026-12-28T20:25:00Z
updated: 2026-12-29T13:02:12Z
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
| `stable` | — | — | `true` (passed to legacy `PSanetra/git-semver`; accepted as a no-op for `boxheed/git-semver`) |
| `os` / `arch` | — | — | unset (`null`, resolves host OS/arch; accepts `macos`, `x86_64`, `aarch64` aliases) |
| `flags` | — | — | `""` (declared on DSL; still unused) |

Relative `binary` paths from `-P`, environment variables, or DSL are resolved against `projectDir` via `ResolvePathToFileTransformer` / `ResolveRelativeFileTransformer`. The deprecated `resolve` (`GitSemverVersionResolver`) continues to delegate `toString()` to `computedVersion.get()`.

## Configuration-Cache Version Computation (`GitSemverValueSource`)

`GitSemverValueSource.Params` declares `projectDir`, `semverDir`, `repository`, `toolVersion`, `arch`, `os`, `ttl`, `stable`, `snapshotSuffix`, `defaultVersion`, `binary`, and `apiBaseUrl` so Gradle 9.9.4 `--configuration-cache` reuses cached entries when inputs are unchanged and invalidates whenever `repository`, `version`, `binary`, or `apiBaseUrl` changes. `obtain()` resolves `computedVersion` through an ordered chain:

1. **Missing Project Dir:** Returns `"0.0.0-NO-PROJECT-DIR"` if `projectDir` is absent.
2. **Git Repository Check:** Calls `GitRepoStatus.inspect(execOperations, projectDir)`. Any state other than `GitRepoStatus.State.VALID` (`NOT_A_GIT_REPO`, `NO_COMMITS`, `WORKTREE`) logs a warning and returns `defaultVersion`.
3. **Binary Resolution:**
   - If `params.getBinary().isPresent()`, validates the local override via `GitSemverCache.validateOverrideBinary(projectDir, ...)` and executes it directly without touching the cache or network.
   - Otherwise resolves `location` via `GitSemverCache.resolveLocation`, calls `GitSemverInstallation.resolveCachedBinary` (source-scoped + `.meta.json` + SHA-256 verified), and falls back to `GitSemverInstallation.install` (passing `apiBaseUrl` and `forceRefresh = ttl <= 0L`); returns `"0.0.0-INSTALL-FAILED"` if installation yields `null`.
4. **Current & Next Versions (Dual-Mode Plain-Text CLI):** Selects `currentMode = GitSemverReleaseTarget.isLegacyRepository(context.repository) ? 'latest' : 'current'`, runs `GitSemverCurrentVersionTask.run` (returning `"0.0.0-LATEST-FAILED"` if `null`), then runs `GitSemverNextVersionTask.run(..., 'next')` (falling back to `currentVersion` if `next` fails). Plain-text `sout.trim()` remains the parsing contract ahead of WO-004 `--json` adoption.
5. **Dirty / Ahead Snapshot Check:** Uses `Command.runInDir(execOperations, ["git", "status", "--porcelain=v1"], projectDir)`. Appends `snapshotSuffix` to `nextVersion` when the working tree has changes or `!nextVersion.equals(currentVersion)`.

## Registered Gradle Tasks

All binary-consuming tasks (`installSemver`, `installAllSemvers`, `semver`, `nextSemver`, `tagSemver`) remain `@UntrackedTask` and declare Gradle task input annotations for `repository`, `version`/`toolVersion`, `location`/`semverDir`, `os`, `arch`, `ttl`, optional `binary` (`@InputFile @PathSensitive(PathSensitivity.NONE) @Optional`), and optional `apiBaseUrl` (`@Input @Optional`), passing `validatePlugins`:

- **`semver` (`GitSemverCurrentVersionTask`):** Invokes `<binary> current --repo <projectDir>` for `boxheed/git-semver` and all non-legacy repositories (or `<binary> latest -w <projectDir>` when normalized `repository` equals `PSanetra/git-semver`), trims stdout, sets `currentVersion`, and throws on non-zero exit (or returns `defaultVersion` when `GitRepoStatus != VALID`).
- **`nextSemver` (`GitSemverNextVersionTask`):** Invokes `<binary> next --repo <projectDir>` by default (ignoring `stable` without error, and without passing `--stable=` or `--json`), or `<binary> next --stable=<stable> -w <projectDir>` when normalized `repository` equals `PSanetra/git-semver`; trims stdout and throws on non-zero exit (or returns `defaultVersion` when `GitRepoStatus != VALID`).
- **`gitStatus` (`GitSemverStatusTask`):** Runs `git status --porcelain=v1`, logging `No Changes` when clean or the porcelain output/error without failing on non-zero exit.
- **`tagSemver` (`GitSemverTagTask`):** Verifies a clean working tree via `git status --porcelain=v1`, computes the next version via `GitSemverNextVersionTask.run`, runs `git -C <projectDir> tag <prefix><nextVersion>`, and throws without tagging if dirty or if `git tag` fails.
- **`installSemver` (`GitSemverInstallTask`):** Validates `binary` override if set, or resolves via verified source-scoped cache (`resolveCachedBinary`) / downloads into `<location>/<owner>__<repo>/<os>_<arch>/`.
- **`installAllSemvers` (`GitSemverInstallAllTask`):** Validates and logs the local `binary` override without downloading when set; otherwise installs the 5 published `(os, arch)` pairs (`linux/amd64`, `linux/arm64`, `darwin/amd64`, `darwin/arm64`, `windows/amd64`).

## History

- Default `repository = "PSanetra/git-semver"` and unconditional legacy CLI invocation (`latest -w <projectDir>`, `next --stable=<stable> -w <projectDir>`) for all repositories (valid 2026-12-29, superseded by WO-003 on 2026-12-29).
- `binary` and `apiBaseUrl` were previously unwired (`binary` declared unused on `GitSemverPluginExtension`, `apiBaseUrl` only a static `GitHubClient` field) and extension conventions did not read `-PgitSemver.*` or `GIT_SEMVER_*` providers (valid through 2026-12-28, superseded by WO-002 on 2026-12-29).

## Open Questions

- How will WO-004 adopt `--json` CLI output parsing alongside `PSanetra/git-semver` fallback compatibility, and will WO-005 remove or deprecate `GitSemverPluginExtension.flags` and legacy `PSanetra/git-semver` handling? ^[inferred]

## Sources

- `docs/work-orders/WO-003-retarget-rust-semver.md` and `docs/adrs/ADR-002-rust-git-semver-release-contract.md` — Rust default repository and dual-mode plain-text CLI contract
- `docs/work-orders/WO-002-cache-source-migration.md` — override table, precedence rules, and Gradle 9.9.4 configuration-cache contract
- `README.md` — documented DSL options, `boxheed/git-semver` defaults, and `PSanetra/git-semver` fallback overrides
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverPlugin.groovy` — task registration and input wiring
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverPluginExtension.groovy` — `ProviderFactory` override conventions (`DEFAULT_REPOSITORY = 'boxheed/git-semver'`) and `computedVersion` setup
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverValueSource.groovy`, `GitSemverCurrentVersionTask.groovy`, `GitSemverNextVersionTask.groovy` — `Params`, override validation, dual-mode CLI command construction, and version computation flow
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverInstallTask.groovy`, `GitSemverInstallAllTask.groovy`, `GitSemverTagTask.groovy` — task input annotations and override/cache pipelines
