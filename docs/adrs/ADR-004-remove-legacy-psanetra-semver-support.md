# ADR-004: Remove Legacy `PSanetra/git-semver` Fallback, Enforce Uniform `SHA256SUMS`, and Prune Legacy Internals

- **Status:** Proposed
- **Date:** 2026-12-29
- **Related Work Order:** [WO-005](../work-orders/WO-005-legacy-semver-cleanup.md)
- **Supersedes:** Legacy `PSanetra/git-semver` fallback and non-`boxheed` `SHA256SUMS` exemption clauses of [ADR-002](./ADR-002-rust-git-semver-release-contract.md) and [ADR-003](./ADR-003-rust-git-semver-json-cli-contract.md)
- **Preserves:** [ADR-001](./ADR-001-source-scoped-binary-cache.md) source-scoped caching and non-destructive legacy flat-cache isolation

## Context

[ADR-002](./ADR-002-rust-git-semver-release-contract.md) (WO-003) and [ADR-003](./ADR-003-rust-git-semver-json-cli-contract.md) (WO-004) retargeted `gradle-git-semver-plugin` to Rust `boxheed/git-semver` releases with `SHA256SUMS` verification, traversal-safe extraction, strict `--json` CLI parsing, single-call `computedVersion`, and delegated annotated `tagSemver`, while temporarily retaining a dual-mode fallback whenever `repository` was explicitly set to `PSanetra/git-semver` and exempting non-`boxheed/git-semver` repositories from mandatory `SHA256SUMS` verification.

Maintaining that dual-mode fallback forces five production classes (`GitSemverReleaseTarget`, `GitSemverCurrentVersionTask`, `GitSemverNextVersionTask`, `GitSemverTagTask`, and `GitSemverValueSource`) plus the test and acceptance suites to carry parallel asset matching, plain-text CLI parsing, two-call version computation, manual lightweight `git tag` execution, `stable` task/`ValueSource` inputs, and a weaker checksum policy for non-default repositories. Because the cutover to `boxheed/git-semver` default behavior (annotated tags, required bump guardrails, strict `--json`, `SHA256SUMS`) is already a major breaking change for consumers, carrying legacy `PSanetra/git-semver` runtime code forward adds ongoing complexity without commensurate benefit and complicates upcoming `boxheed/git-semver` features (`--lightweight`, `--allow-dirty`, `--dry-run`, `--pre`, `changelog`).

Meanwhile, two unused third-party dependencies (`org.rauschig:jarchivelib`, replaced by `SafeArchiveExtractor` + `commons-compress`, and `com.jayway.jsonpath:json-path`, unused in favor of Groovy's `JsonSlurper`) and unused internal methods (`Command.execute(Map)`, `Command.runInDir(String, File)`, `GitSemverInstallation.resolveTtl`, `GitSemverInstallation.binary`, and unused `os`/`arch`/`artifact` closures) remain in the codebase.

## Decision

1. **Remove Legacy `PSanetra/git-semver` Runtime Support (Breaking Change):**
   - Remove all `PSanetra/git-semver` fallback execution paths: Pass 3 `<os.id>`/`<arch.id>` substring asset matching in `GitSemverReleaseTarget.selectAsset`, legacy plain-text `latest -w` / `next --stable=<bool> -w` CLI invocations, legacy two-call `GitSemverValueSource` resolution, and manual lightweight `git tag` execution (`runLegacy` / `isClean` / `command`) in `GitSemverTagTask`.
   - Enforce `GitSemverReleaseTarget.assertSupportedRepository(repository)` at the top (before `GitRepoStatus.inspect`, before `binaryOverride`, before cache lookups, and outside install-failure/sentinel `try/catch` wrappers) of `GitHubClient.resolve`, `GitSemverInstallation.install`, `GitSemverInstallation.resolveCachedBinary`, `GitSemverInstallTask`, `GitSemverInstallAllTask`, `GitSemverCurrentVersionTask`, `GitSemverNextVersionTask`, `GitSemverTagTask`, and `GitSemverValueSource.obtain`, throwing `IllegalArgumentException` with an actionable migration message pointing to `boxheed/git-semver`. Do not reject in `project.afterEvaluate` so unrelated tasks (`help`, `gitStatus`) remain unaffected.

2. **Enforce Mandatory `SHA256SUMS` Uniformly for All Repositories:**
   - Require a valid `SHA256SUMS` release asset for **every** repository (`boxheed/git-semver` and any custom fork), failing loudly without installing any file when `SHA256SUMS` is missing, malformed, or mismatched, while continuing to verify GitHub `asset.digest` alongside `SHA256SUMS` when present.

3. **Unwire `stable` from Tasks/`ValueSource` While Keeping `@Deprecated` Extension DSL Warnings:**
   - Remove `stable` inputs from `GitSemverCurrentVersionTask`, `GitSemverNextVersionTask`, `GitSemverTagTask`, and `GitSemverValueSource.Params`, and remove both duplicate `gitSemver { stable = false }` blocks from root `build.gradle`.
   - Keep `stable`, `flags`, and `resolve` on `GitSemverPluginExtension` annotated `@Deprecated` so `com.fizzpod.pater-build` (`gradle-plugin-opinion`) and existing consumer `build.gradle` scripts do not fail DSL compilation upon upgrading, emitting `WARN`-level deprecation messages when `flags` is non-blank (`afterEvaluate`), `stable` is `false` (`afterEvaluate`), or `resolve.toString()` is invoked.

4. **Prune Unused Legacy Internals and Dependencies, Preserve ADR-001 Cache Safety:**
   - Remove unused `@Deprecated` `Command.execute(Map)` / `Command.runInDir(String, File)` and unused `GitSemverInstallation` legacy helpers (`resolveTtl`, flat-path `binary`, `os`, `arch`, `artifact`) plus duplicate `GitSemverInstallTask.GITSEMVER_INSTALL_DIR`.
   - Remove `org.rauschig:jarchivelib` and `com.jayway.jsonpath:json-path` (and its `net.minidev:json-smart` constraint if absent from resolved configurations) from `buildSrc/build.gradle`, declaring `org.apache.commons:commons-compress:1.26.2` and `org.apache.commons:commons-lang3:3.18.0` directly and migrating `OfflineTestSupport.createTgzBytes` to `commons-compress`.
   - Retain [ADR-001](./ADR-001-source-scoped-binary-cache.md)'s non-destructive legacy flat-cache detection, warning, and offline remediation guidance (`GitSemverCache`) so pre-existing developer and CI workspaces upgrade safely without losing files.

## Consequences

- **Positive:**
  - Collapses the plugin to a single, uniform, high-assurance Rust `boxheed/git-semver` (`--json` + target-triple + mandatory `SHA256SUMS`) architecture across both the default repository and custom forks, simplifying maintenance and future `boxheed/git-semver` feature work.
  - Eliminates two unused third-party dependencies (`jarchivelib` and `json-path`) and their transitive vulnerability surface (`json-smart`).
  - Protects downstream `build.gradle` files and `com.fizzpod.pater-build` from immediate DSL compilation breaks while emitting clear deprecation warnings and failing fast if `PSanetra/git-semver` is explicitly configured.
- **Trade-offs:**
  - Breaking change requiring a major version bump (via breaking Conventional Commit); teams that still need legacy `PSanetra/git-semver` behavior must remain pinned to the previous plugin major version, and any custom fork must publish a valid `SHA256SUMS` release asset alongside Rust target-triple archives.
  - Existing unit/TestKit specs (`GitHubClientSpec`, `GitSemverInstallationSpec`, `GitSemverRustInstallationSpec`, `GitSemverOverridesAndCacheFunctionalSpec`) and acceptance tests (`wo001`–`wo004`, notably `wo002_source_cache_and_migration.sh`) must migrate their legacy `PSanetra/git-semver` / `SHA256SUMS`-less fixtures to Rust target-triple + `SHA256SUMS` releases.
