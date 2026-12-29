# Wiki Index

## Project Overview

- **Repository:** `gradle-git-semver-plugin` (Gradle plugin ID `com.fizzpod.git-semver`, Apache-2.0)
- **Language & Build:** Groovy on JVM (Gradle 9.9.4 wrapper; CircleCI uses OpenJDK 17, devcontainer provides OpenJDK 21)
- **Purpose:** Integrates Rust `boxheed/git-semver` (retaining explicit `PSanetra/git-semver` fallback) into Gradle builds to compute current/next semantic versions from Git history and tags, check repository status, install verified `git-semver` binaries, and tag releases.

## Architecture & Layout

- **Self-Applying Plugin Structure:** Production sources (`buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/`) and Spock unit/TestKit specs (`buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/`) live in `buildSrc/` and are mapped into root `sourceSets` in `build.gradle`, allowing the project to apply `com.fizzpod.git-semver` to itself.
- **Dependencies & Build Conventions:** Core dependencies, Spock/JUnit/Gradle TestKit test dependencies (`gradleTestKit()`), and transitive security constraints live in `buildSrc/build.gradle` (applied from root `build.gradle`). Root `build.gradle` also applies `com.fizzpod.pater-build` (from `com.fizzpod:gradle-plugin-opinion`) for Spotless, JaCoCo, Lefthook, OSV, and publishing conventions.
- **Plugin Entrypoint, Cache & Tasks:** `GitSemverPlugin` registers the `gitSemver` extension (`GitSemverPluginExtension`, defaulting to `boxheed/git-semver` with `ProviderFactory`-backed `-P`/env overrides and single-call `--json` `GitSemverValueSource` for Gradle 9.9.4 configuration-cache version resolution), source-scoped cache/integrity/extraction components (`GitSemverCache`, `GitSemverInstallation`, `GitHubClient`, `GitSemverReleaseTarget`, `Sha256SumsVerifier`, `SafeArchiveExtractor`), strict RFC 8259 `--json` parser (`GitSemverJsonParser`), and tasks `semver`, `nextSemver`, `gitStatus`, `tagSemver`, `installSemver`, and `installAllSemvers`.
- **Architecture Decisions & Audits:** `docs/adrs/ADR-001-source-scoped-binary-cache.md` defines the `<location>/<owner>__<repo>/<os>_<arch>/` cache layout, `.meta.json` + SHA-256 verification, non-destructive legacy migration, and override precedence (building on `docs/architecture/legacy-binary-cache-audit.md`), `docs/adrs/ADR-002-rust-git-semver-release-contract.md` defines Rust target-triple asset mapping and `SHA256SUMS` verification, and `docs/adrs/ADR-003-rust-git-semver-json-cli-contract.md` defines strict `--json` CLI parsing, single-call `computedVersion`, and delegated annotated `tagSemver` (with `PSanetra/git-semver` fallback).

## Verification & Workflow

- **Deterministic Check (`./scripts/verify.sh`):** Runs `./gradlew check --console=plain` (Groovy compilation, Spotless formatting checks, plugin descriptor generation, Spock unit + TestKit suite, JaCoCo coverage verification, and `validatePlugins`). `build.gradle` automatically falls back Spotless `ratchetFrom` from `origin/develop` to `host/develop` (or `develop`) when `origin/develop` is absent, and supports `-PspotlessRatchet=false` or `-PspotlessRatchetFrom=<ref>` overrides.
- **Black-Box Acceptance Tests:** `tests/acceptance/wo001_verify_and_offline_suite.sh`, `tests/acceptance/wo001_plugin_parity_blackbox.sh`, `tests/acceptance/wo002_source_cache_and_migration.sh`, `tests/acceptance/wo003_rust_semver_blackbox.sh`, and `tests/acceptance/wo004_semver_json_contract.sh` verify offline execution with external HTTP/HTTPS blackholed, XML test reports, `includeBuild` / `publishToMavenLocal` consumer builds, Rust target-triple + `SHA256SUMS` installation, source-scoped cache migration, strict `--json` CLI + delegated `tagSemver` + `PSanetra/git-semver` fallback, and `--configuration-cache` invalidation.
- **Branching & Releases:** Development work and PRs target `develop`. CircleCI builds (`./gradlew clean build`), runs OSV security scans (`osvInstall`/`osvScan`), tags releases on `main`/`master`, and publishes on `v*.*.*` tags.

## Concepts

- [[concepts/binary-resolution-and-caching]] — Source-scoped `<owner>__<repo>/<os>_<arch>/` caching, Rust target-triple mapping, `SHA256SUMS` + `asset.digest` verification, traversal-safe extraction, and legacy isolation ( #git-semver #github-client #caching #security #rust-semver #sha256sums #wo-001 #wo-002 #wo-003)
- [[concepts/version-computation-and-tasks]] — `GitSemverPluginExtension` defaults (`boxheed/git-semver`) and `ProviderFactory` overrides, single-call `--json` `GitSemverValueSource`, strict `GitSemverJsonParser`, and delegated `tagSemver` ( #git-semver #gradle-plugin #valuesource #tasks #configuration-cache #rust-semver #json-contract #wo-001 #wo-002 #wo-003 #wo-004)
- [[concepts/offline-parity-testing]] — Zero-network Spock unit, Gradle TestKit (`GitSemverFunctionalSpec`, `GitSemverOverridesAndCacheFunctionalSpec`), `OfflineTestSupport`/`StubBinaryFactory`, and black-box acceptance test architecture ( #testing #testkit #spock #offline #configuration-cache #rust-semver #json-contract #wo-001 #wo-002 #wo-003 #wo-004)

## References

- [[references/wo-001-legacy-binary-parity-tests]] — Distilled summary of `WO-001` (`668c14b`), testability seams, cache-keying audit, and WO-002 handoff recommendations ( #wo-001 #work-order #audit #git-semver #wo-002)
- [[references/wo-002-cache-source-migration]] — Distilled summary of `WO-002` (`64e4e73`) and `ADR-001`: source-scoped binary cache, SHA-256 integrity, safe legacy migration, and configuration-cache overrides ( #wo-002 #work-order #caching #security #gradle-plugin #git-semver)
- [[references/wo-003-retarget-rust-semver]] — Distilled summary of `WO-003` (`0766d10`) and `ADR-002`: Rust `boxheed/git-semver` retargeting, `SHA256SUMS` verification, safe archive extraction, and dual-mode plain-text CLI ( #wo-003 #work-order #rust-semver #sha256sums #archive-security #gradle-plugin)
- [[references/wo-004-semver-json-contract]] — Distilled summary of `WO-004` (`d3f4b43`) and `ADR-003`: strict `--json` CLI parsing (`GitSemverJsonParser`), single-call `computedVersion`, delegated annotated `tagSemver`, and `PSanetra/git-semver` fallback ( #wo-004 #work-order #json-contract #rust-semver #gradle-plugin #configuration-cache)
