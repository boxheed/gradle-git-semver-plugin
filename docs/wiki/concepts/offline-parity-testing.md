---
title: >-
    Offline Characterization and Parity Testing
category: concepts
tags: [testing, testkit, spock, offline, configuration-cache, rust-semver, json-contract, parallel-qa, wo-001, wo-002, wo-003, wo-004, wo-005]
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
  - target: "[[references/wo-005-legacy-semver-cleanup]]"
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
  - "repo:boxheed/gradle-git-semver-plugin@6bbcb91868d09574196854cc0e16c781a5632a7a"
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-005-legacy-semver-cleanup.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/adrs/ADR-004-remove-legacy-psanetra-semver-support.md"
  - "repo:boxheed/gradle-git-semver-plugin@038e8e5ec81053e6dc0cdf772465bfa082b8eccb"
summary: >-
    Zero-network Spock unit, Gradle TestKit functional, and parallel slot-isolated black-box acceptance test architecture (scripts/run-acceptance.sh) updated for WO-005 uniform Rust/SHA256SUMS testing.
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

# Offline Characterization and Parity Testing

WO-001 through WO-005 built and hardened a deterministic, 100%-offline test suite covering HTTP release resolution, fail-fast `PSanetra/git-semver` rejection, Rust target-triple asset mapping, mandatory `SHA256SUMS` + `asset.digest` verification, traversal-safe `.zip`/`.tar.gz`/`.tgz` extraction, source-scoped `.meta.json` caching, legacy flat-cache preservation, Gradle overrides, `--configuration-cache`, strict `--json` Rust CLI invocation, delegated annotated `tagSemver`, `@Deprecated` DSL warnings, and black-box acceptance scripts.

## Build & JVM Test Isolation (`buildSrc/build.gradle`)

- **Built-in TestKit & Pruned Dependencies:** Uses `testImplementation gradleTestKit()` without introducing external Maven dependencies. WO-005 removed unused `com.jayway.jsonpath:json-path` (along with the `net.minidev:json-smart` constraint) and `org.rauschig:jarchivelib`, promoting `org.apache.commons:commons-compress:1.26.2` and `org.apache.commons:commons-lang3:3.18.0` to direct `implementation` dependencies.
- **Git Environment Stripping:** `Test` tasks strip `GIT_INDEX_FILE`, `GIT_DIR`, `GIT_WORK_TREE`, `GIT_COMMON_DIR`, and `GIT_PREFIX` so tests running inside git hooks or worktrees do not leak the parent repository's index/worktree into temporary fixture repositories.
- **Thread Capping:** Both `GroovyCompile` fork options and `Test` JVM args add `-XX:ActiveProcessorCount=2` to constrain forked JVM thread pools in container environments.

## Shared Offline Fixtures (`OfflineTestSupport` & `StubBinaryFactory`)

`OfflineTestSupport` (345 lines) and `StubBinaryFactory` (190 lines, extracted in WO-004 and simplified in WO-005 to keep every test helper under 500 lines) provide deterministic test primitives using only JDK built-ins and direct plugin dependencies:

- **Local HTTP Release Server (`OfflineGitHubServer`):** Uses `com.sun.net.httpserver.HttpServer` alongside `GitHubClient.apiBaseUrl` / `apiBaseUrl` overrides and `OfflineTestSupport.resetAllCaches()` (`GitHubClient.reset()` + `GitSemverInstallation.resetCaches()`). `stubReleaseForAssets` supports optional `digestsByName` maps, `stubReleaseRaw` supports non-JSON HTTP error payloads, and `stubRustRelease` serves Rust release payloads with generated or custom `SHA256SUMS` assets.
- **Archive, Traversal & Hash Fixtures:** Packages synthetic binaries into `.tgz`/`.tar.gz` via Apache `commons-compress` `TarArchiveOutputStream` + `GZIPOutputStream` (migrated off `jarchivelib` in WO-005, preserving `0755` executable mode), `.zip` via `ZipArchiveOutputStream` (`createZipBytes`), nested Rust release archives containing `RELEASE_NOTES.md` (`createRustArchiveBytes`), `SHA256SUMS` manifests (`buildSha256Sums`), and adversarial path-traversal / escaping-symlink `.tar.gz` and `.zip` archives (`createTarGzBytesWithRawEntry`, `createTarGzBytesWithSymlink`, `createZipBytesWithRawEntry`, `createZipBytesWithUnixSymlink`).
- **Source-Scoped & Legacy Stub Installers (`StubBinaryFactory`, delegated via `OfflineTestSupport`):**
  - `createExecutableStub` creates shell stubs logging CLI invocations to `stub-args.log` and enforcing the Rust `--json` contract (`current --repo <dir> --json`, `next --repo <dir> --json`, and `tag --repo <dir> --prefix <prefix> --json` with realistic `git tag -a` / `git tag` creation and `enforceTagGuardrails` for missing HEAD, `bump == null`, dirty tree, invalid ref format, and duplicate tags); WO-005 removed `legacyStubScript` and `cliMode`.
  - `installStubBinary` defaults to `boxheed/git-semver` (`v0.2.0`, `targetTriple`, `checksumSource = 'SHA256SUMS'`) and writes `<location>/<owner>__<repo>/<os>_<arch>/git-semver_<version>_<os>_<arch>[.exe]` with `<binary>.meta.json`.
  - `installLegacyFlatStubBinary` writes unverified flat stubs directly into `<location>/` to test non-execution and non-destructive migration.
- **Isolated Git Repositories (`initGitRepo`):** Strips `GIT_*` env vars, sets `core.hooksPath` to an empty `.git/no-hooks` directory, disables GPG signing (`commit.gpgsign=false`, `tag.gpgSign=false`), and ignores `.git-semver/`, `.gradle/`, `build/`, `stub-args.log`, `userHome/`, `custom-cache/`, and `tools/`.

## Test Suite Coverage

- **Unit Specs:** `GitHubClientSpec`, `OsSpec`, `GitSemverInstallationSpec`, `GitSemverRustInstallationSpec`, `Sha256SumsVerifierSpec`, `GitSemverJsonParserSpec`, `GitSemverJsonTasksSpec`, `GitSemverPluginSpec`, `GitSemverValueSourceSpec`, and `GitSemverLegacyCleanupSpec` (266 lines, added in WO-005) enforce `normalizeRepository`, fail-fast `PSanetra/git-semver` rejection across all entrypoints (including case/URL variants, `binary` override, cached `psanetra__git-semver/`, and non-git/empty dirs, while `help` and `gitStatus` still pass), HTTP status-before-JSON errors, `OS` aliases (`macos`, `x86_64`, `aarch64`), Rust target-triple-only asset resolution (rejecting legacy `<os>_<arch>` names), mandatory `SHA256SUMS` for both `boxheed/git-semver` and custom forks alongside `assetDigest`, `.zip`/`.tar.gz`/`.tgz` traversal/symlink rejection, source-scoped `.meta.json` verification, `psanetra__git-semver` and flat-cache isolation, strict RFC 8259 `--json` parsing, single-call `computedVersion`, `@Internal` task properties, delegated annotated `tagSemver`, removal of `stable` task/`ValueSource` inputs, `@Deprecated` warnings for `stable = false` / non-blank `flags` / `resolve` (and zero warnings for `stable = true` / whitespace `flags`), and `GitRepoStatus` fallbacks.
- **Gradle TestKit (`GitSemverFunctionalSpec` & `GitSemverOverridesAndCacheFunctionalSpec`):**
  - `GitSemverFunctionalSpec` verifies `semver`, `nextSemver` (`--json` invocation, `@Internal` properties, and `stable = false` deprecation without passing `--stable`), `gitStatus`, `tagSemver` (`tag --repo --prefix --json` delegation, custom/empty prefixes, annotated tag creation, and dirty-tree/guardrail failures), `computedVersion` wiring, and failure reporting using `sharedTestKitDir`.
  - `GitSemverOverridesAndCacheFunctionalSpec` verifies `DSL > -P > env > default` override precedence, offline `gitSemver.binary` execution (under `--json` contract) and adversarial invalid paths, Rust `.tar.gz`/`.zip` + mandatory `SHA256SUMS` caching across `boxheed/git-semver` and custom forks (`acme/custom-semver`), source-scoped cross-repo isolation, `.meta.json` integrity, legacy flat-cache non-execution/file preservation, and `--configuration-cache` reuse and invalidation on `repository`, `version`, `binary`, and `apiBaseUrl` changes.
- **Black-Box Acceptance (`tests/acceptance/` via `./scripts/run-acceptance.sh`):**
  - `wo001_verify_and_offline_suite.sh` runs `./scripts/verify.sh`, inspects JUnit XML reports (`failures=0`, `errors=0`, `skipped=0`), re-runs `./gradlew test --offline` with external proxies blackholed to `127.0.0.1:1`, and validates `docs/architecture/legacy-binary-cache-audit.md` (acquiring `qa_with_base_gradle_slot` to run concurrently with consumer scripts).
  - `wo001_plugin_parity_blackbox.sh` tests standalone consumer projects in parallel across Cases 1–9 (`includeBuild` defaults in Case 1; pre-published read-only temp Maven repo in Cases 2–9) verifying `current --repo --json` / `next --repo --json` / `tag --repo --prefix --json`, `PSanetra/git-semver` fail-fast rejection, TTL newest-mtime selection, and source/pinned isolation.
  - `wo002_source_cache_and_migration.sh` runs Cases 1–7 in parallel (migrated in WO-005 to Rust target-triple + mandatory `SHA256SUMS` releases for `boxheed/git-semver` and `acme/custom-semver`: source-scoped layout, `.meta.json`, route-scoped `/scope/<id>/...` cache-hit assertions, independent prerelease/sidecar checks, tamper/corrupt recovery, legacy flat-cache preservation, override precedence, and pinned-home `--configuration-cache`).
  - `wo003_rust_semver_blackbox.sh` verifies `README.md` documentation and executes parallel cases against a localhost mock GitHub server (external proxies blackholed): default `boxheed/git-semver` resolution/metadata/`RELEASE_NOTES.md` cleanup and `--json` Rust CLI, target-triple/alias/`.zip` installs, `installAllSemvers`, `SHA256SUMS`/path-traversal/platform failure checks, `psanetra__git-semver` + flat-cache isolation, fail-fast `PSanetra/git-semver` rejection, local `gitSemver.binary` Rust `--json` CLI invocation, and Gradle 9.9.4 `--configuration-cache` reuse and invalidation.
  - `wo004_semver_json_contract.sh` executes parallel cases (Cases 0–6): preserved DSL/task surface, `semver`/`nextSemver` `--json` schemas (`major`/`minor`/`patch`/`null` bump, extra fields, `stable=false` deprecation), single-call `computedVersion` (verifying `current` is never invoked) and snapshot rules, `tagSemver` delegation (`v`/custom/empty prefixes, annotated tag object type, dirty-tree/no-bump/duplicate-tag guardrail failures), strict JSON error rejection without plain-text fallback, `PSanetra/git-semver` fail-fast rejection, and `--configuration-cache` reuse/invalidation.
  - `wo005_legacy_cleanup_blackbox.sh` (639 lines, added in WO-005) executes Cases 0–6 in parallel: `README.md` & dependency graph verification (absence of `jarchivelib`, `json-path`, and `json-smart`), clean default `boxheed/git-semver` execution with zero deprecation warnings even with pre-existing `psanetra__git-semver/`, fail-fast `PSanetra/git-semver` rejection across all entrypoints (case/URL/`-P`/env/`binary`/non-git), `help` & `gitStatus` continuing to pass, uniform mandatory `SHA256SUMS` & legacy `<os>_<arch>` rejection on both `boxheed/git-semver` and `acme/custom-semver`, `@Deprecated` warnings for `stable = false` / non-blank `flags` / `resolve` (with zero warnings for `stable = true` + whitespace `flags` + `computedVersion`), and `--configuration-cache` reuse/invalidation + ADR-001 preservation.

## Parallel Isolated Acceptance Harness (`scripts/run-acceptance.sh` & `tests/acceptance/lib/`)

To cut full acceptance suite wall time from ~75–83 minutes to ~10m 42s (642s at `QA_MAX_JOBS=6`) without weakening `--no-daemon` or `/tmp` folder isolation, the acceptance harness enforces four architectural invariants:

- **Global Blocking FIFO Slot Pool (`tests/acceptance/lib/parallel.sh`):** `qa_pool_init` initializes a kernel-blocking FIFO (`$QA_POOL_DIR/slots.fifo`) seeded with `1..QA_MAX_JOBS` (default `clamp(nproc / 2, 2, 6)`, overridable via `QA_MAX_JOBS`). Both top-level scripts launched by `scripts/run-acceptance.sh` and inner parallel cases (`qa_batch_submit` / `qa_batch_wait`, bounded to `QA_MAX_JOBS` single-subshell workers per script) acquire a slot only while running Gradle (`qa_with_slot`). Blocking in the kernel avoids polling fork storms, prevents nested `N × M` process explosions, and keeps peak usage well within the container's `--pids-limit=2048` and 13 GiB RAM budget. ^[extracted]
- **Slot-Isolated `GRADLE_USER_HOME` & Read-Only Dependency Cache:** Each worker slot `1..QA_MAX_JOBS` gets its own lightweight `GRADLE_USER_HOME` (`gradle-home-slot-N`, ~1.2 MB) symlinking `wrapper/` and `jdks/` from `$QA_BASE_GRADLE_USER_HOME` and pointing `GRADLE_RO_DEP_CACHE` at `$QA_BASE_GRADLE_USER_HOME/caches`. Consumer builds run via `qa_run_gradle` with `--offline --no-daemon --max-workers=1` and `-Xms128m -Xmx512m`, eliminating `GRADLE_USER_HOME` cache lock contention. Full plugin/TestKit/`includeBuild` runs (`wo001_verify_and_offline_suite.sh`, `wo001_plugin_parity_blackbox.sh` Case 1) use `qa_with_base_gradle_slot` (`base-guh.lock`) to reuse `$QA_BASE_GRADLE_USER_HOME` (and its pre-generated `gradle-api-9.9.4.jar`) exclusively.
- **Single Upfront Read-Only Plugin Publish (`tests/acceptance/lib/common.sh`):** `scripts/run-acceptance.sh` copies the repository and runs `publishToMavenLocal` once into `$RUN_TMP/m2`, locks it read-only (`chmod -R a-w`), and exports `QA_SHARED_M2_REPO` / `QA_SHARED_GRADLEW`. Individual scripts call `qa_ensure_published_plugin`, reusing the shared artifact during suite runs and automatically falling back to a private `$TMP_DIR/m2` publish when executed standalone.
- **Parallel-Safe Case Authoring Rules:** New acceptance scripts must source `tests/acceptance/lib/common.sh` and clone a clean consumer Git template per case (`qa_clone_dir`) so Gradle project locks (`.gradle/`), stub binaries, and caches never collide. Stub scripts should log to per-case `${QA_CLI_LOG:-}` instead of a single shared path; HTTP-absence assertions against a shared `ThreadingHTTPServer` should use route-scoped URL prefixes (`/scope/<case>/...`); and multi-call `--configuration-cache` sequences must set `QA_PINNED_GRADLE_USER_HOME` to a private per-case Gradle home (via `qa_init_slot_gradle_home`) because Gradle hashes `GRADLE_USER_HOME` into the configuration-cache key.

## History

- `jarchivelib` usage in `OfflineTestSupport.createTgzBytes`, `legacyStubScript` / `cliMode` in `StubBinaryFactory`, and `PSanetra/git-semver` / `<os>_<arch>.tgz` / `SHA256SUMS`-less fixtures in Spock/TestKit specs and `wo001`–`wo004` acceptance scripts (valid 2026-12-29, migrated/removed in WO-005 on 2026-12-29).
- Acceptance scripts previously ran sequentially via `for t in tests/acceptance/*.sh; do bash "$t"; done`, with each of `wo002`/`wo003`/`wo004` publishing the plugin separately, `wo001_plugin_parity_blackbox.sh` re-evaluating `includeBuild` on all 22 calls, and inner cases sharing a single `$CONSUMER_DIR` and log file, causing ~175 sequential cold JVMs (~75–83 min per QA pass) (valid through 2026-12-29, parallelized in `6bbcb91` on 2026-12-29).

- Rust-mode stubs in `OfflineTestSupport` and acceptance scripts (`wo001`, `wo002`, `wo003`) emitted plain-text stdout without `--json` and `tagSemver` created lightweight tags via `git tag` prior to WO-004 (valid 2026-12-29, updated in WO-004 on 2026-12-29).
- `OfflineTestSupport.installStubBinary` and `wo001_plugin_parity_blackbox.sh` defaulted to `PSanetra/git-semver` (`v6.10.0`, `latest -w` / `next --stable=` CLI) prior to WO-003 (valid 2026-12-29, updated in WO-003 on 2026-12-29).
- `OfflineTestSupport.installStubBinary` and `wo001_plugin_parity_blackbox.sh` initially wrote unverified flat stubs directly in `.git-semver/`, and unit specs characterized legacy cross-repo/version-bypass bugs rather than enforcing source-scoped isolation (valid through 2026-12-28, updated in WO-002 on 2026-12-29).

## Sources

- `buildSrc/build.gradle` — `gradleTestKit()`, `commons-compress:1.26.2` / `commons-lang3:3.18.0`, `GIT_*` environment cleanup, and `-XX:ActiveProcessorCount=2`
- `buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/OfflineTestSupport.groovy` and `StubBinaryFactory.groovy` — offline HTTP server, `commons-compress` `.tar.gz`/`.zip`/`SHA256SUMS`/traversal helpers, Rust `--json` stub installers, and Git repo helpers
- `buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverLegacyCleanupSpec.groovy`, `GitSemverJsonParserSpec.groovy`, `GitSemverJsonTasksSpec.groovy`, `GitSemverRustInstallationSpec.groovy`, `Sha256SumsVerifierSpec.groovy`, `GitHubClientSpec.groovy`, `OsSpec.groovy`, `GitSemverPluginSpec.groovy`, and `GitSemverValueSourceSpec.groovy` — unit specs
- `buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverFunctionalSpec.groovy` and `GitSemverOverridesAndCacheFunctionalSpec.groovy` — Gradle TestKit end-to-end specs
- `scripts/run-acceptance.sh`, `tests/acceptance/lib/parallel.sh`, and `tests/acceptance/lib/common.sh` — parallel acceptance runner, blocking FIFO slot pool, slot-isolated `GRADLE_USER_HOME`, and shared read-only plugin publish helpers
- `tests/acceptance/wo001_verify_and_offline_suite.sh`, `wo001_plugin_parity_blackbox.sh`, `wo002_source_cache_and_migration.sh`, `wo003_rust_semver_blackbox.sh`, `wo004_semver_json_contract.sh`, and `wo005_legacy_cleanup_blackbox.sh` — black-box acceptance suite
- `docs/work-orders/WO-005-legacy-semver-cleanup.md`, `docs/work-orders/WO-004-semver-json-contract.md`, `docs/work-orders/WO-003-retarget-rust-semver.md`, and `docs/work-orders/WO-002-cache-source-migration.md` — testing and acceptance criteria
