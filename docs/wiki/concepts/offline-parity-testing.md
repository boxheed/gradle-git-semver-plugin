---
title: >-
    Offline Characterization and Parity Testing
category: concepts
tags: [testing, testkit, spock, offline, configuration-cache, rust-semver, json-contract, wo-001, wo-002, wo-003, wo-004]
relationships:
  - target: "[[concepts/binary-resolution-and-caching]]"
    type: related_to
  - target: "[[concepts/version-computation-and-tasks]]"
    type: related_to
  - target: "[[references/wo-001-legacy-binary-parity-tests]]"
    type: derived_from
  - target: "[[references/wo-002-cache-source-migration]]"
    type: derived_from
  - target: "[[references/wo-003-retarget-rust-semver]]"
    type: derived_from
  - target: "[[references/wo-004-semver-json-contract]]"
    type: derived_from
sources:
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-001-legacy-binary-parity-tests.md"
  - "repo:boxheed/gradle-git-semver-plugin@668c14b4faabf82975ef16e9a8e9ec02b38baf83"
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-002-cache-source-migration.md"
  - "repo:boxheed/gradle-git-semver-plugin@64e4e73e32748966621b0bc82e68d8c26e7e179f"
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-003-retarget-rust-semver.md"
  - "repo:boxheed/gradle-git-semver-plugin@0766d10ad7968e3f37045e01433f4345d332f51e"
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-004-semver-json-contract.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/adrs/ADR-003-rust-git-semver-json-cli-contract.md"
  - "repo:boxheed/gradle-git-semver-plugin@d3f4b439c138ad55a08d9fbb368777618c8f2b6a"
summary: >-
    Zero-network Spock unit, Gradle TestKit functional (overrides, Rust --json / legacy CLI, configuration-cache), and black-box acceptance test architecture built across WO-001 through WO-004.
provenance:
  extracted: 0.94
  inferred: 0.06
  ambiguous: 0.0
base_confidence: 0.54
lifecycle: draft
lifecycle_changed: 2026-12-29
tier: supporting
created: 2026-12-28T20:25:00Z
updated: 2026-12-29T17:33:56Z
---

# Offline Characterization and Parity Testing

WO-001 through WO-004 built a deterministic, 100%-offline test suite covering HTTP release resolution, Rust target-triple asset mapping, `SHA256SUMS` + `asset.digest` verification, traversal-safe `.zip`/`.tar.gz`/`.tgz` extraction, source-scoped `.meta.json` caching, legacy flat-cache migration, Gradle overrides, `--configuration-cache`, strict `--json` Rust CLI / legacy plain-text CLI invocation, delegated annotated `tagSemver`, and black-box acceptance scripts.

## Build & JVM Test Isolation (`buildSrc/build.gradle`)

- **Built-in TestKit:** Uses `testImplementation gradleTestKit()` without introducing external Maven dependencies.
- **Git Environment Stripping:** `Test` tasks strip `GIT_INDEX_FILE`, `GIT_DIR`, `GIT_WORK_TREE`, `GIT_COMMON_DIR`, and `GIT_PREFIX` so tests running inside git hooks or worktrees do not leak the parent repository's index/worktree into temporary fixture repositories.
- **Thread Capping:** Both `GroovyCompile` fork options and `Test` JVM args add `-XX:ActiveProcessorCount=2` to constrain forked JVM thread pools in container environments.

## Shared Offline Fixtures (`OfflineTestSupport` & `StubBinaryFactory`)

`OfflineTestSupport` (342 lines) and `StubBinaryFactory` (232 lines, extracted in WO-004 to keep every test helper under 500 lines) provide deterministic test primitives using only JDK built-ins and existing plugin dependencies:

- **Local HTTP Release Server (`OfflineGitHubServer`):** Uses `com.sun.net.httpserver.HttpServer` alongside `GitHubClient.apiBaseUrl` / `apiBaseUrl` overrides and `OfflineTestSupport.resetAllCaches()` (`GitHubClient.reset()` + `GitSemverInstallation.resetCaches()`). `stubReleaseForAssets` supports optional `digestsByName` maps, `stubReleaseRaw` supports non-JSON HTTP error payloads, and `stubRustRelease` serves Rust release payloads with generated or custom `SHA256SUMS` assets.
- **Archive, Traversal & Hash Fixtures:** Packages synthetic binaries into `.tgz`/`.tar.gz` via `jarchivelib` (`ArchiverFactory`), `.zip` via `ZipArchiveOutputStream` (`createZipBytes`), nested Rust release archives containing `RELEASE_NOTES.md` (`createRustArchiveBytes`), `SHA256SUMS` manifests (`buildSha256Sums`), and adversarial path-traversal / escaping-symlink `.tar.gz` and `.zip` archives (`createTarGzBytesWithRawEntry`, `createTarGzBytesWithSymlink`, `createZipBytesWithRawEntry`, `createZipBytesWithUnixSymlink`).
- **Source-Scoped & Legacy Stub Installers (`StubBinaryFactory`, delegated via `OfflineTestSupport`):**
  - `createExecutableStub` creates shell stubs logging CLI invocations to `stub-args.log`. In `'rust'` mode it enforces `current --repo <dir> --json`, `next --repo <dir> --json`, and `tag --repo <dir> --prefix <prefix> --json` (returning JSON payloads, supporting `currentRawOutput`/`nextRawOutput`/`tagRawOutput` adversarial payloads, `bump`, `tagKind`, `tagDryRun`, and realistic `git tag -a` / `git tag` creation with `enforceTagGuardrails` for missing HEAD, `bump == null`, dirty tree, invalid ref format, and duplicate tags). In `'legacy'` mode it enforces `latest -w <dir>` and `next --stable=<bool> -w <dir>` plain-text output.
  - `installStubBinary` defaults to `boxheed/git-semver` (`v0.2.0`, `rust` CLI mode, `targetTriple`, `checksumSource`) or `PSanetra/git-semver` (`v6.10.0`, `legacy` CLI mode) and writes `<location>/<owner>__<repo>/<os>_<arch>/git-semver_<version>_<os>_<arch>[.exe]` with `<binary>.meta.json`.
  - `installLegacyFlatStubBinary` writes unverified flat stubs directly into `<location>/` to test non-execution and non-destructive migration.
- **Isolated Git Repositories (`initGitRepo`):** Strips `GIT_*` env vars, sets `core.hooksPath` to an empty `.git/no-hooks` directory, disables GPG signing (`commit.gpgsign=false`, `tag.gpgSign=false`), and ignores `.git-semver/`, `.gradle/`, `build/`, `stub-args.log`, `userHome/`, `custom-cache/`, and `tools/`.

## Test Suite Coverage

- **Unit Specs:** `GitHubClientSpec`, `OsSpec`, `GitSemverInstallationSpec`, `GitSemverRustInstallationSpec`, `Sha256SumsVerifierSpec`, `GitSemverJsonParserSpec`, `GitSemverJsonTasksSpec`, `GitSemverPluginSpec`, and `GitSemverValueSourceSpec` enforce `normalizeRepository`, HTTP status-before-JSON errors, `OS` aliases (`macos`, `x86_64`, `aarch64`), Rust target-triple asset resolution and `-musl`/`-gnu` fallback, `SHA256SUMS` parsing/verification and `assetDigest` checks, `.zip`/`.tar.gz`/`.tgz` traversal/symlink rejection, source-scoped `.meta.json` verification, `psanetra__git-semver` and flat-cache isolation, strict RFC 8259 `--json` parsing and schema error rejection, single-call `computedVersion` (plus legacy 2-call fallback), `@Internal` task properties, delegated annotated `tagSemver` with prefixes/guardrails, `GitRepoStatus` fallbacks, and error sentinels.
- **Gradle TestKit (`GitSemverFunctionalSpec` & `GitSemverOverridesAndCacheFunctionalSpec`):**
  - `GitSemverFunctionalSpec` verifies `semver`, `nextSemver` (`--json` invocation, `@Internal` properties, and `stable = false` no-op vs legacy `PSanetra/git-semver` `--stable=false`), `gitStatus`, `tagSemver` (`tag --repo --prefix --json` delegation, custom/empty prefixes, annotated tag creation, and dirty-tree/guardrail failures), `computedVersion` wiring, and failure reporting using `sharedTestKitDir`.
  - `GitSemverOverridesAndCacheFunctionalSpec` verifies `DSL > -P > env > default` override precedence, offline `gitSemver.binary` execution (under `--json` contract) and adversarial invalid paths, Rust `.tar.gz`/`.zip` + `SHA256SUMS` caching, source-scoped cross-repo isolation, `.meta.json` integrity, legacy flat-cache non-execution/file preservation, and `--configuration-cache` reuse and invalidation on `repository`, `version`, `binary`, and `apiBaseUrl` changes.
- **Black-Box Acceptance (`tests/acceptance/`):**
  - `wo001_verify_and_offline_suite.sh` runs `./scripts/verify.sh`, inspects JUnit XML reports for the 6 core specs (`failures=0`, `errors=0`, `skipped=0`), re-runs `./gradlew test --offline` with external proxies blackholed to `127.0.0.1:1`, and validates `docs/architecture/legacy-binary-cache-audit.md`.
  - `wo001_plugin_parity_blackbox.sh` tests a standalone consumer project via `includeBuild` with `boxheed/git-semver` defaults (`current --repo --json` / `next --repo --json` / `tag --repo --prefix --json`, `stable=false` no-op), explicit `PSanetra/git-semver` legacy CLI fallback, TTL newest-mtime selection, and source/pinned isolation.
  - `wo002_source_cache_and_migration.sh` tests source-scoped layout, `.meta.json`, legacy flat-cache preservation, override precedence, and `--configuration-cache` against a localhost mock server (using `--json` Rust stubs and passing explicit `PSanetra/git-semver` where testing legacy `.tgz` releases).
  - `wo003_rust_semver_blackbox.sh` publishes the plugin to a temporary Maven repo, verifies `README.md` documentation, and exercises 7 black-box cases against a localhost Rust/legacy mock GitHub server (with external proxies blackholed): default `boxheed/git-semver` resolution/metadata/`RELEASE_NOTES.md` cleanup and `--json` Rust CLI, `SHA256SUMS` failure and path-traversal rejection, `psanetra__git-semver` + flat-cache isolation, explicit `PSanetra/git-semver` fallback, local `gitSemver.binary` Rust `--json` CLI invocation, and Gradle 9.9.4 `--configuration-cache` reuse and invalidation across Rust/legacy overrides.
  - `wo004_semver_json_contract.sh` (Cases 0–6) verifies preserved DSL/task surface, `semver`/`nextSemver` `--json` schemas (`major`/`minor`/`patch`/`null` bump, extra fields, `stable=false` no-op), single-call `computedVersion` (verifying `current` is never invoked) and snapshot rules, `tagSemver` delegation (`v`/custom/empty prefixes, annotated tag object type, dirty-tree/no-bump/duplicate-tag guardrail failures), strict JSON error rejection without plain-text fallback, explicit `PSanetra/git-semver` parity (plain-text, 2-call fallback, lightweight tag), and `--configuration-cache` reuse/invalidation.

## History

- Rust-mode stubs in `OfflineTestSupport` and acceptance scripts (`wo001`, `wo002`, `wo003`) emitted plain-text stdout without `--json` and `tagSemver` created lightweight tags via `git tag` prior to WO-004 (valid 2026-12-29, updated in WO-004 on 2026-12-29).
- `OfflineTestSupport.installStubBinary` and `wo001_plugin_parity_blackbox.sh` defaulted to `PSanetra/git-semver` (`v6.10.0`, `latest -w` / `next --stable=` CLI) prior to WO-003 (valid 2026-12-29, updated in WO-003 on 2026-12-29).
- `OfflineTestSupport.installStubBinary` and `wo001_plugin_parity_blackbox.sh` initially wrote unverified flat stubs directly in `.git-semver/`, and unit specs characterized legacy cross-repo/version-bypass bugs rather than enforcing source-scoped isolation (valid through 2026-12-28, updated in WO-002 on 2026-12-29).

## Sources

- `buildSrc/build.gradle` — `gradleTestKit()`, `GIT_*` environment cleanup, and `-XX:ActiveProcessorCount=2`
- `buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/OfflineTestSupport.groovy` and `StubBinaryFactory.groovy` — offline HTTP server, `.tar.gz`/`.zip`/`SHA256SUMS`/traversal helpers, Rust `--json` / legacy stub installers, and Git repo helpers
- `buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverJsonParserSpec.groovy`, `GitSemverJsonTasksSpec.groovy`, `GitSemverRustInstallationSpec.groovy`, `Sha256SumsVerifierSpec.groovy`, `GitHubClientSpec.groovy`, `OsSpec.groovy`, `GitSemverPluginSpec.groovy`, and `GitSemverValueSourceSpec.groovy` — unit specs
- `buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverFunctionalSpec.groovy` and `GitSemverOverridesAndCacheFunctionalSpec.groovy` — Gradle TestKit end-to-end specs
- `tests/acceptance/wo001_verify_and_offline_suite.sh`, `wo001_plugin_parity_blackbox.sh`, `wo002_source_cache_and_migration.sh`, `wo003_rust_semver_blackbox.sh`, and `wo004_semver_json_contract.sh` — black-box acceptance suite
- `docs/work-orders/WO-004-semver-json-contract.md`, `docs/work-orders/WO-003-retarget-rust-semver.md`, and `docs/work-orders/WO-002-cache-source-migration.md` — testing and acceptance criteria
