---
title: >-
    Offline Characterization and Parity Testing
category: concepts
tags: [testing, testkit, spock, offline, configuration-cache, wo-001, wo-002]
relationships:
  - target: "[[concepts/binary-resolution-and-caching]]"
    type: related_to
  - target: "[[concepts/version-computation-and-tasks]]"
    type: related_to
  - target: "[[references/wo-001-legacy-binary-parity-tests]]"
    type: derived_from
  - target: "[[references/wo-002-cache-source-migration]]"
    type: derived_from
sources:
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-001-legacy-binary-parity-tests.md"
  - "repo:boxheed/gradle-git-semver-plugin@668c14b4faabf82975ef16e9a8e9ec02b38baf83"
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-002-cache-source-migration.md"
  - "repo:boxheed/gradle-git-semver-plugin@64e4e73e32748966621b0bc82e68d8c26e7e179f"
summary: >-
    Zero-network Spock unit, Gradle TestKit functional (including overrides and configuration-cache), and black-box acceptance test architecture built across WO-001 and WO-002.
provenance:
  extracted: 0.93
  inferred: 0.07
  ambiguous: 0.0
base_confidence: 0.54
lifecycle: draft
lifecycle_changed: 2026-12-29
tier: supporting
created: 2026-12-28T20:25:00Z
updated: 2026-12-29T00:42:21Z
---

# Offline Characterization and Parity Testing

WO-001 and WO-002 built a deterministic, 100%-offline test suite covering HTTP release resolution, `.zip`/`.tgz` extraction, SHA-256 verification, source-scoped `.meta.json` caching, legacy flat-cache migration, Gradle overrides, `--configuration-cache`, CLI invocation, and black-box acceptance scripts.

## Build & JVM Test Isolation (`buildSrc/build.gradle`)

- **Built-in TestKit:** Uses `testImplementation gradleTestKit()` without introducing external Maven dependencies.
- **Git Environment Stripping:** `Test` tasks strip `GIT_INDEX_FILE`, `GIT_DIR`, `GIT_WORK_TREE`, `GIT_COMMON_DIR`, and `GIT_PREFIX` so tests running inside git hooks or worktrees do not leak the parent repository's index/worktree into temporary fixture repositories.
- **Thread Capping:** Both `GroovyCompile` fork options and `Test` JVM args add `-XX:ActiveProcessorCount=2` to constrain forked JVM thread pools in container environments.

## Shared Offline Fixtures (`OfflineTestSupport`)

`OfflineTestSupport` provides deterministic test primitives using only JDK built-ins and existing plugin dependencies:

- **Local HTTP Release Server (`OfflineGitHubServer`):** Uses `com.sun.net.httpserver.HttpServer` alongside `GitHubClient.apiBaseUrl` / `apiBaseUrl` overrides and `OfflineTestSupport.resetAllCaches()` (`GitHubClient.reset()` + `GitSemverInstallation.resetCaches()`). `stubReleaseForAssets` supports an optional `digestsByName` map to populate upstream `asset.digest` values and `stubReleaseRaw` supports non-JSON HTTP error payloads.
- **Archive & Hash Fixtures:** `createTgzBytes` packages synthetic binaries into `.tgz` archives via `org.rauschig.jarchivelib.ArchiverFactory` (`TAR` + `GZIP`), and `sha256Hex` computes archive/binary digests.
- **Source-Scoped & Legacy Stub Installers:**
  - `createExecutableStub` creates shell stubs logging CLI invocations to `stub-args.log` and emitting configurable `latest`/`next` stdout, stderr, and exit codes.
  - `installStubBinary` writes stubs into the source-scoped path `<location>/<owner>__<repo>/<os>_<arch>/git-semver_<version>_<os>_<arch>[.exe]` alongside a valid `<binary>.meta.json` (`GitSemverCache.buildMetadata` + `writeMetadataAtomically`).
  - `installLegacyFlatStubBinary` writes unverified flat stubs directly into `<location>/` to test non-execution and non-destructive migration.
- **Isolated Git Repositories (`initGitRepo`):** Strips `GIT_*` env vars, sets `core.hooksPath` to an empty `.git/no-hooks` directory, disables GPG signing (`commit.gpgsign=false`, `tag.gpgSign=false`), and ignores `.git-semver/`, `.gradle/`, `build/`, `stub-args.log`, `userHome/`, `custom-cache/`, and `tools/`.

## Test Suite Coverage

- **Unit Specs:** `GitHubClientSpec`, `OsSpec`, `GitSemverInstallationSpec`, `GitSemverPluginSpec`, and `GitSemverValueSourceSpec` enforce `normalizeRepository`, HTTP status-before-JSON errors, `assetDigest` verification, `.zip`/`.tgz` extraction, source-scoped `.meta.json` verification, tamper/corrupt recovery, legacy flat-cache warnings, local `binary` overrides, all six tasks, `GitRepoStatus` fallbacks, and error sentinels.
- **Gradle TestKit (`GitSemverFunctionalSpec` & `GitSemverOverridesAndCacheFunctionalSpec`):**
  - `GitSemverFunctionalSpec` verifies `semver`, `nextSemver` (`stable = true`/`false`), `gitStatus`, `tagSemver`, `computedVersion` wiring, and failure reporting using `sharedTestKitDir` and source-scoped stub binaries.
  - `GitSemverOverridesAndCacheFunctionalSpec` verifies `DSL > -P > env > default` override precedence, offline `gitSemver.binary` execution and adversarial invalid paths, source-scoped cross-repo isolation, `.meta.json` integrity, legacy flat-cache non-execution/file preservation, and `--configuration-cache` reuse and invalidation on `repository`, `version`, `binary`, and `apiBaseUrl` changes.
- **Black-Box Acceptance (`tests/acceptance/`):**
  - `wo001_verify_and_offline_suite.sh` runs `./scripts/verify.sh`, inspects JUnit XML reports for the 6 core specs (`failures=0`, `errors=0`, `skipped=0`), re-runs `./gradlew test --offline` with external proxies blackholed to `127.0.0.1:1`, and validates `docs/architecture/legacy-binary-cache-audit.md`.
  - `wo001_plugin_parity_blackbox.sh` tests a standalone consumer project via `includeBuild` with source-scoped `.meta.json` stubs, TTL newest-mtime selection, and source/pinned isolation.
  - `wo002_source_cache_and_migration.sh` publishes the plugin via `publishToMavenLocal` to a temporary Maven repo, runs a localhost mock GitHub HTTP server (with external proxies blackholed), and verifies 7 black-box cases: defaults/tasks, source-scoped layout + `.meta.json` + temp cleanup + URL normalization + cross-repo isolation, prerelease pinned tags + sidecar rejection, digest mismatch + HTTP 502 + tamper recovery, legacy flat-cache preservation, override precedence + adversarial inputs, and Gradle 9.9.4 `--configuration-cache` hit/invalidation.

## History

- `OfflineTestSupport.installStubBinary` and `wo001_plugin_parity_blackbox.sh` initially wrote unverified flat stubs directly in `.git-semver/`, and unit specs characterized legacy cross-repo/version-bypass bugs rather than enforcing source-scoped isolation (valid through 2026-12-28, updated in WO-002 on 2026-12-29).

## Sources

- `buildSrc/build.gradle` — `gradleTestKit()`, `GIT_*` environment cleanup, and `-XX:ActiveProcessorCount=2`
- `buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/OfflineTestSupport.groovy` — offline HTTP server, `.tgz`/SHA-256 helpers, source-scoped and legacy stub installers, and Git repo helpers
- `buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverFunctionalSpec.groovy` and `GitSemverOverridesAndCacheFunctionalSpec.groovy` — Gradle TestKit end-to-end specs
- `tests/acceptance/wo001_verify_and_offline_suite.sh`, `wo001_plugin_parity_blackbox.sh`, and `wo002_source_cache_and_migration.sh` — black-box acceptance suite
- `docs/work-orders/WO-002-cache-source-migration.md` — WO-002 testing and acceptance criteria
