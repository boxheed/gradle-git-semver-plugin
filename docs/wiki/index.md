# Wiki Index

## Project Overview

- **Repository:** `gradle-git-semver-plugin` (Gradle plugin ID `com.fizzpod.git-semver`, Apache-2.0)
- **Language & Build:** Groovy on JVM (Gradle 9.9.4 wrapper; CircleCI uses OpenJDK 17, devcontainer provides OpenJDK 21)
- **Purpose:** Integrates `PSanetra/git-semver` into Gradle builds to compute current/next semantic versions from Git history and tags, check repository status, install the `git-semver` binary, and tag releases.

## Architecture & Layout

- **Self-Applying Plugin Structure:** Production sources (`buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/`) and Spock unit tests (`buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/`) live in `buildSrc/` and are mapped into root `sourceSets` in `build.gradle`, allowing the project to apply `com.fizzpod.git-semver` to itself.
- **Dependencies & Build Conventions:** Core dependencies, Spock/JUnit test dependencies, and transitive security constraints live in `buildSrc/build.gradle` (applied from root `build.gradle`). Root `build.gradle` also applies `com.fizzpod.pater-build` (from `com.fizzpod:gradle-plugin-opinion`) for Spotless, JaCoCo, Lefthook, OSV, and publishing conventions.
- **Plugin Entrypoint & Tasks:** `GitSemverPlugin` registers the `gitSemver` extension (`GitSemverPluginExtension`, backed by `GitSemverValueSource` for configuration-cache-friendly version resolution) and tasks `semver`, `nextSemver`, `gitStatus`, `tagSemver`, `installSemver`, and `installAllSemvers`.

## Verification & Workflow

- **Deterministic Check (`./scripts/verify.sh`):** Runs `./gradlew check --console=plain` (Groovy compilation, Spotless formatting checks, plugin descriptor generation, Spock test suite, JaCoCo coverage verification, and `validatePlugins`). `build.gradle` automatically falls back Spotless `ratchetFrom` from `origin/develop` to `host/develop` (or `develop`) when `origin/develop` is absent, and supports `-PspotlessRatchet=false` or `-PspotlessRatchetFrom=<ref>` overrides.
- **Branching & Releases:** Development work and PRs target `develop`. CircleCI builds (`./gradlew clean build`), runs OSV security scans (`osvInstall`/`osvScan`), tags releases on `main`/`master`, and publishes on `v*.*.*` tags.
