# Wiki Index

## Project Overview

- **Repository:** `gradle-git-semver-plugin` (Gradle plugin ID `com.fizzpod.git-semver`, Apache-2.0)
- **Language & Build:** Groovy on JVM (Gradle 9.9.4 wrapper; CircleCI uses OpenJDK 17, devcontainer provides OpenJDK 21)
- **Purpose:** Integrates `PSanetra/git-semver` into Gradle builds to compute current/next semantic versions from Git history and tags, check repository status, install the `git-semver` binary, and tag releases.

## Architecture & Layout

- **Self-Applying Plugin Structure:** Production sources (`buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/`) and Spock unit/TestKit specs (`buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/`) live in `buildSrc/` and are mapped into root `sourceSets` in `build.gradle`, allowing the project to apply `com.fizzpod.git-semver` to itself.
- **Dependencies & Build Conventions:** Core dependencies, Spock/JUnit/Gradle TestKit test dependencies (`gradleTestKit()`), and transitive security constraints live in `buildSrc/build.gradle` (applied from root `build.gradle`). Root `build.gradle` also applies `com.fizzpod.pater-build` (from `com.fizzpod:gradle-plugin-opinion`) for Spotless, JaCoCo, Lefthook, OSV, and publishing conventions.
- **Plugin Entrypoint & Tasks:** `GitSemverPlugin` registers the `gitSemver` extension (`GitSemverPluginExtension`, backed by `GitSemverValueSource` for configuration-cache-friendly version resolution) and tasks `semver`, `nextSemver`, `gitStatus`, `tagSemver`, `installSemver`, and `installAllSemvers`.
- **Architecture Audits:** `docs/architecture/legacy-binary-cache-audit.md` records current `PSanetra/git-semver` locator/cache mechanics and upgrade-safety gaps for WO-002.

## Verification & Workflow

- **Deterministic Check (`./scripts/verify.sh`):** Runs `./gradlew check --console=plain` (Groovy compilation, Spotless formatting checks, plugin descriptor generation, Spock unit + TestKit suite, JaCoCo coverage verification, and `validatePlugins`). `build.gradle` automatically falls back Spotless `ratchetFrom` from `origin/develop` to `host/develop` (or `develop`) when `origin/develop` is absent, and supports `-PspotlessRatchet=false` or `-PspotlessRatchetFrom=<ref>` overrides.
- **Black-Box Acceptance Tests:** `tests/acceptance/wo001_verify_and_offline_suite.sh` and `tests/acceptance/wo001_plugin_parity_blackbox.sh` verify offline execution with external HTTP/HTTPS blackholed, XML test reports, and consumer builds via `includeBuild`.
- **Branching & Releases:** Development work and PRs target `develop`. CircleCI builds (`./gradlew clean build`), runs OSV security scans (`osvInstall`/`osvScan`), tags releases on `main`/`master`, and publishes on `v*.*.*` tags.

## Concepts

- [[concepts/binary-resolution-and-caching]] — Legacy `PSanetra/git-semver` GitHub release resolution, `.tgz` extraction, 24h TTL cache reuse, `OS` mapping, and seven WO-002 upgrade-safety gaps ( #git-semver #github-client #caching #wo-001 #wo-002)
- [[concepts/version-computation-and-tasks]] — `GitSemverPluginExtension` defaults, `GitSemverValueSource` computation and fallback sentinels, and CLI contracts for all six Gradle tasks ( #git-semver #gradle-plugin #valuesource #tasks #wo-001)
- [[concepts/offline-parity-testing]] — Zero-network Spock unit, Gradle TestKit (`GitSemverFunctionalSpec`), `OfflineTestSupport`, and black-box acceptance test architecture ( #testing #testkit #spock #offline #wo-001)

## References

- [[references/wo-001-legacy-binary-parity-tests]] — Distilled summary of `WO-001` (`668c14b`), testability seams, cache-keying audit, and WO-002 handoff recommendations ( #wo-001 #work-order #audit #git-semver #wo-002)
