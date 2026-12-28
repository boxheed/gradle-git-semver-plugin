---
title: >-
    Version Computation and Plugin Tasks
category: concepts
tags: [git-semver, gradle-plugin, valuesource, tasks, wo-001]
relationships:
  - target: "[[concepts/binary-resolution-and-caching]]"
    type: uses
  - target: "[[concepts/offline-parity-testing]]"
    type: related_to
  - target: "[[references/wo-001-legacy-binary-parity-tests]]"
    type: derived_from
sources:
  - "repo:boxheed/gradle-git-semver-plugin#docs/architecture/legacy-binary-cache-audit.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-001-legacy-binary-parity-tests.md"
  - "repo:boxheed/gradle-git-semver-plugin@668c14b4faabf82975ef16e9a8e9ec02b38baf83"
summary: >-
    GitSemverPlugin extension defaults, configuration-cache-friendly GitSemverValueSource computation, and Gradle task CLI contracts characterized in WO-001.
provenance:
  extracted: 0.92
  inferred: 0.08
  ambiguous: 0.0
base_confidence: 0.54
lifecycle: draft
lifecycle_changed: 2026-12-28
tier: supporting
created: 2026-12-28T20:25:00Z
updated: 2026-12-28T20:25:00Z
---

# Version Computation and Plugin Tasks

`GitSemverPlugin` (`com.fizzpod.git-semver`) exposes the `gitSemver` extension (`GitSemverPluginExtension`), computes configuration-cache-friendly project versions via `GitSemverValueSource`, and registers six Gradle tasks under the `Git Semver` group.

## Extension DSL & Defaults (`GitSemverPluginExtension`)

| Property | Default | Purpose |
| --- | --- | --- |
| `repository` | `"PSanetra/git-semver"` | Upstream GitHub repository (`owner/repo` or URL) |
| `version` | `"latest"` | Release tag selector or `"latest"` |
| `location` | `".git-semver"` | Cache directory relative to `project.layout.projectDirectory` |
| `ttl` | `86_400_000L` (24 h) | Cache reuse window in milliseconds |
| `prefix` | `"v"` | Tag prefix prepended by `tagSemver` |
| `snapshotSuffix` | `"-SNAPSHOT"` | Suffix appended when dirty or ahead of tag |
| `defaultVersion` | `"0.0.0"` | Fallback when `GitRepoStatus != VALID` |
| `stable` | `true` | Passed as `--stable=<boolean>` to `next` |
| `os` / `arch` | unset (`null`) | Overrides `OS.Family.resolve()` / `OS.Arch.resolve()` |
| `flags` / `binary` | `""` / unset | Declared on DSL but currently ignored by tasks and `ValueSource` |

The deprecated `resolve` (`GitSemverVersionResolver`) delegates `toString()` to `computedVersion.get()`.

## Configuration-Cache Version Computation (`GitSemverValueSource`)

`GitSemverValueSource.obtain()` resolves `computedVersion` through an ordered fallback chain:

1. **Missing Project Dir:** Returns `"0.0.0-NO-PROJECT-DIR"` if `projectDir` is absent.
2. **Git Repository Check:** Calls `GitRepoStatus.inspect(execOperations, projectDir)`. Any state other than `GitRepoStatus.State.VALID` (`NOT_A_GIT_REPO`, `NO_COMMITS`, `WORKTREE`) logs a warning and returns `defaultVersion`.
3. **Binary Resolution:** Calls `GitSemverInstallation.resolveTtl`, falling back to `GitSemverInstallation.install`; returns `"0.0.0-INSTALL-FAILED"` if installation yields `null`.
4. **Current & Next Versions:** Runs `GitSemverCurrentVersionTask.run(..., "latest")` (returning `"0.0.0-LATEST-FAILED"` if `null`), then `GitSemverNextVersionTask.run(..., "next")` (falling back to `currentVersion` if `next` fails).
5. **Dirty / Ahead Snapshot Check:** Uses `Command.runInDir(execOperations, ["git", "status", "--porcelain=v1"], projectDir)` (refactored in WO-001 to share `Command.runInDir` rather than raw `ExecOperations.exec`). Appends `snapshotSuffix` to `nextVersion` when the working tree has changes or `!nextVersion.equals(currentVersion)`.

## Registered Gradle Tasks

- **`semver` (`GitSemverCurrentVersionTask`):** Invokes `<binary> latest -w <projectDir>`, trims stdout, sets `currentVersion`, and throws on non-zero exit (or returns `defaultVersion` when `GitRepoStatus != VALID`).
- **`nextSemver` (`GitSemverNextVersionTask`):** Invokes `<binary> next --stable=<stable> -w <projectDir>`, trims stdout, and throws on non-zero exit (or returns `defaultVersion` when `GitRepoStatus != VALID`).
- **`gitStatus` (`GitSemverStatusTask`):** Runs `git status --porcelain=v1`, logging `No Changes` when clean or the porcelain output/error without failing on non-zero exit.
- **`tagSemver` (`GitSemverTagTask`):** Verifies a clean working tree via `git status --porcelain=v1`, computes the next version, runs `git -C <projectDir> tag <prefix><nextVersion>`, and throws without tagging if dirty or if `git tag` fails.
- **`installSemver` (`GitSemverInstallTask`):** Resolves via TTL cache or downloads the target platform binary into `location`.
- **`installAllSemvers` (`GitSemverInstallAllTask`):** Installs 5 configured `(os, arch)` pairs (`linux/amd64`, `linux/arm64`, `darwin/amd64`, `darwin/arm64`, `windows/amd64`).

## Open Questions

- Will WO-002 wire `GitSemverPluginExtension.flags` and `GitSemverPluginExtension.binary` into task/ValueSource execution or deprecate them? ^[inferred]

## Sources

- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverPlugin.groovy` — task registration and extension wiring
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverPluginExtension.groovy` — extension defaults and `computedVersion` setup
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverValueSource.groovy` — version computation flow and `Command.runInDir` refactor
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverCurrentVersionTask.groovy`, `GitSemverNextVersionTask.groovy`, `GitSemverStatusTask.groovy`, `GitSemverTagTask.groovy`, `GitSemverInstallAllTask.groovy` — task CLI contracts
- `docs/architecture/legacy-binary-cache-audit.md` — extension defaults and parity summary
