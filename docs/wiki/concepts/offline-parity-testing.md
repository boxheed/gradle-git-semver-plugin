---
title: >-
    Offline Characterization and Parity Testing
category: concepts
tags: [testing, testkit, spock, offline, wo-001]
relationships:
  - target: "[[concepts/binary-resolution-and-caching]]"
    type: related_to
  - target: "[[concepts/version-computation-and-tasks]]"
    type: related_to
  - target: "[[references/wo-001-legacy-binary-parity-tests]]"
    type: derived_from
sources:
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-001-legacy-binary-parity-tests.md"
  - "repo:boxheed/gradle-git-semver-plugin@668c14b4faabf82975ef16e9a8e9ec02b38baf83"
summary: >-
    Zero-network Spock unit, Gradle TestKit functional, and black-box acceptance test architecture built in WO-001 using local HTTP, archive, and CLI stubs.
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

# Offline Characterization and Parity Testing

WO-001 replaced all live GitHub network calls in the test suite with deterministic, 100%-offline fixtures covering HTTP release resolution, archive extraction, TTL caching, CLI invocation, Gradle TestKit builds, and black-box acceptance scripts.

## Build & JVM Test Isolation (`buildSrc/build.gradle`)

- **Built-in TestKit:** Added `testImplementation gradleTestKit()` without introducing external Maven dependencies.
- **Git Environment Stripping:** `Test` tasks strip `GIT_INDEX_FILE`, `GIT_DIR`, `GIT_WORK_TREE`, `GIT_COMMON_DIR`, and `GIT_PREFIX` so tests running inside git hooks or worktrees do not leak the parent repository's index/worktree into temporary fixture repositories.
- **Thread Capping:** Both `GroovyCompile` fork options and `Test` JVM args add `-XX:ActiveProcessorCount=2` to constrain forked JVM thread pools in container environments.

## Shared Offline Fixtures (`OfflineTestSupport`)

`OfflineTestSupport` provides deterministic test primitives using only JDK built-ins and existing plugin dependencies:

- **Local HTTP Release Server:** Uses `com.sun.net.httpserver.HttpServer` alongside `GitHubClient.apiBaseUrl` and `OfflineTestSupport.resetAllCaches()` (`GitHubClient.reset()` + `GitSemverInstallation.resetCaches()`).
- **Archive Fixtures (`createTgzBytes`):** Packages synthetic binaries into `.tgz` archives in memory/temp dirs via `org.rauschig.jarchivelib.ArchiverFactory` (`TAR` + `GZIP`).
- **Stub Executables (`installStubBinary`):** Writes executable shell scripts into `.git-semver/git-semver_<version>_<os>_<arch>[.exe]` that record CLI arguments to `stub-args.log` and emit configurable stdout/stderr/exit codes for `latest` and `next`.
- **Isolated Git Repositories (`initGitRepo`):** Strips `GIT_*` env vars, sets `core.hooksPath` to an empty `.git/no-hooks` directory, disables GPG signing (`commit.gpgsign=false`, `tag.gpgSign=false`), and ignores `.git-semver/`, `.gradle/`, `build/`, and `stub-args.log`.

## Test Suite Coverage

- **Unit Specs:** `GitHubClientSpec`, `OsSpec`, `GitSemverInstallationSpec`, `GitSemverPluginSpec`, and `GitSemverValueSourceSpec` characterize release URLs, error status codes, OS/arch mapping, TTL hit/miss/sidecar/prerelease behaviors, all six tasks, `GitRepoStatus` fallbacks, and error sentinels.
- **Gradle TestKit (`GitSemverFunctionalSpec`):** Executes real Gradle builds against `com.fizzpod.git-semver` using a shared `@TempDir` `sharedTestKitDir`, `--console=plain`, and local stub binaries to verify `semver`, `nextSemver` (`stable = true`/`false`), `gitStatus`, `tagSemver`, `computedVersion` wiring, and failure reporting.
- **Black-Box Acceptance (`tests/acceptance/`):**
  - `wo001_verify_and_offline_suite.sh` runs `./scripts/verify.sh`, inspects JUnit XML reports for all 6 specs (`failures=0`, `errors=0`, `skipped=0`), re-runs `./gradlew test --offline` with `http.proxyHost`/`https.proxyHost` blackholed to `127.0.0.1:1`, and validates `docs/architecture/legacy-binary-cache-audit.md`.
  - `wo001_plugin_parity_blackbox.sh` tests a standalone consumer project via `includeBuild` with network proxies blackholed.

## Open Questions

- When WO-002 introduces `.zip` or multi-platform Rust binary releases, `OfflineTestSupport` will need matching archive and checksum fixture helpers to keep parity tests offline. ^[inferred]

## Sources

- `buildSrc/build.gradle` — `gradleTestKit()`, `GIT_*` environment cleanup, and `-XX:ActiveProcessorCount=2`
- `buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/OfflineTestSupport.groovy` — shared offline HTTP, `.tgz`, stub binary, and Git repo helpers
- `buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/GitSemverFunctionalSpec.groovy` — Gradle TestKit end-to-end spec
- `tests/acceptance/wo001_verify_and_offline_suite.sh` and `tests/acceptance/wo001_plugin_parity_blackbox.sh` — black-box acceptance suite
- `docs/work-orders/WO-001-legacy-binary-parity-tests.md` — testability and offline constraints
