# Wiki Index

## Project Overview

- **Repository:** `gradle-git-semver-plugin` (Gradle plugin ID `com.fizzpod.git-semver`, Apache-2.0)
- **Language & Build:** Groovy on JVM (Gradle 9.9.4 wrapper; CircleCI uses OpenJDK 17, devcontainer provides OpenJDK 21)
- **Purpose:** Integrates `PSanetra/git-semver` (with source-aware caching ahead of WO-003 Rust retargeting) into Gradle builds to compute current/next semantic versions from Git history and tags, check repository status, install the `git-semver` binary, and tag releases.

## Architecture & Layout

- **Self-Applying Plugin Structure:** Production sources (`buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/`) and Spock unit/TestKit specs (`buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/`) live in `buildSrc/` and are mapped into root `sourceSets` in `build.gradle`, allowing the project to apply `com.fizzpod.git-semver` to itself.
- **Dependencies & Build Conventions:** Core dependencies, Spock/JUnit/Gradle TestKit test dependencies (`gradleTestKit()`), and transitive security constraints live in `buildSrc/build.gradle` (applied from root `build.gradle`). Root `build.gradle` also applies `com.fizzpod.pater-build` (from `com.fizzpod:gradle-plugin-opinion`) for Spotless, JaCoCo, Lefthook, OSV, and publishing conventions.
- **Plugin Entrypoint, Cache & Tasks:** `GitSemverPlugin` registers the `gitSemver` extension (`GitSemverPluginExtension`, with `ProviderFactory`-backed `-P`/env overrides and `GitSemverValueSource` for Gradle 9.9.4 configuration-cache version resolution), source-scoped cache/integrity management (`GitSemverCache`, `GitSemverInstallation`, `GitHubClient`), and tasks `semver`, `nextSemver`, `gitStatus`, `tagSemver`, `installSemver`, and `installAllSemvers`.
- **Architecture Decisions & Audits:** `docs/adrs/ADR-001-source-scoped-binary-cache.md` defines the `<location>/<owner>__<repo>/<os>_<arch>/` cache layout, `.meta.json` + SHA-256 verification, non-destructive legacy migration, and override precedence, building on `docs/architecture/legacy-binary-cache-audit.md`.

## Verification & Workflow

- **Deterministic Check (`./scripts/verify.sh`):** Runs `./gradlew check --console=plain` (Groovy compilation, Spotless formatting checks, plugin descriptor generation, Spock unit + TestKit suite, JaCoCo coverage verification, and `validatePlugins`). `build.gradle` automatically falls back Spotless `ratchetFrom` from `origin/develop` to `host/develop` (or `develop`) when `origin/develop` is absent, and supports `-PspotlessRatchet=false` or `-PspotlessRatchetFrom=<ref>` overrides.
- **Black-Box Acceptance Tests:** `tests/acceptance/wo001_verify_and_offline_suite.sh`, `tests/acceptance/wo001_plugin_parity_blackbox.sh`, and `tests/acceptance/wo002_source_cache_and_migration.sh` verify offline execution with external HTTP/HTTPS blackholed, XML test reports, `includeBuild` / `publishToMavenLocal` consumer builds, source-scoped cache migration, and `--configuration-cache` invalidation.
- **Branching & Releases:** Development work and PRs target `develop`. CircleCI builds (`./gradlew clean build`), runs OSV security scans (`osvInstall`/`osvScan`), tags releases on `main`/`master`, and publishes on `v*.*.*` tags.

## Concepts

- [[concepts/binary-resolution-and-caching]] — Source-scoped `<owner>__<repo>/<os>_<arch>/` binary resolution, `.meta.json` + SHA-256 verification, `.zip`/`.tgz` extraction, non-destructive legacy flat-cache migration, and `GitHubClient` TTL caching ( #git-semver #github-client #caching #security #wo-001 #wo-002)
- [[concepts/version-computation-and-tasks]] — `GitSemverPluginExtension` `ProviderFactory` override precedence (`DSL > -P > env > default`), Gradle 9.9.4 configuration-cache `GitSemverValueSource` parameters, and CLI/task contracts ( #git-semver #gradle-plugin #valuesource #tasks #configuration-cache #wo-001 #wo-002)
- [[concepts/offline-parity-testing]] — Zero-network Spock unit, Gradle TestKit (`GitSemverFunctionalSpec`, `GitSemverOverridesAndCacheFunctionalSpec`), `OfflineTestSupport`, and black-box acceptance test architecture ( #testing #testkit #spock #offline #configuration-cache #wo-001 #wo-002)

## References

- [[references/wo-001-legacy-binary-parity-tests]] — Distilled summary of `WO-001` (`668c14b`), testability seams, cache-keying audit, and WO-002 handoff recommendations ( #wo-001 #work-order #audit #git-semver #wo-002)
- [[references/wo-002-cache-source-migration]] — Distilled summary of `WO-002` (`64e4e73`) and `ADR-001`: source-scoped binary cache, SHA-256 integrity, safe legacy migration, and configuration-cache overrides ( #wo-002 #work-order #caching #security #gradle-plugin #git-semver)
