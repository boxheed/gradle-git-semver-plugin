# Project Agent Guide

`gradle-git-semver-plugin` (`com.fizzpod.git-semver`) is a Groovy Gradle plugin (Gradle 9.9.4 wrapper, Java 17+) that integrates `PSanetra/git-semver` for Git-tag-based semantic versioning; its primary entrypoint is `com.fizzpod.gradle.plugins.gitsemver.GitSemverPlugin` under `buildSrc/src/main/groovy/`.

## Architecture & Context

- **Architecture Decision Records:** `docs/adrs/`
- **Project Knowledge Base (read-only during `/factory-build`):** `docs/wiki/index.md`
- **Work Orders:** `docs/work-orders/`
- **Source & Test Layout:** Plugin sources live in `buildSrc/src/main/groovy/` and Spock tests in `buildSrc/src/test/groovy/` (wired into root `sourceSets` in `build.gradle`) so the plugin can self-apply to its own build. Dependencies and constraints are managed in `buildSrc/build.gradle`.
- **OSV Remediation Playbook:** `.agents/skills/osv-remediation/SKILL.md`

## Commands

- **Start / run the application** (required by `/factory-qa`; library/Gradle plugin with no standalone server — verifies build, Spotless formatting, Spock tests, JaCoCo, and `validatePlugins`):

  ```bash
  ./gradlew check
  ```
- **Deterministic verification sensor** (must be executable, non-interactive, and exit `0` on pass):

  ```bash
  ./scripts/verify.sh
  ```
- **Black-box acceptance tests** (executed by `/factory-qa`; runs scripts and independent cases in parallel through a bounded `--no-daemon` + folder-isolated slot pool, configurable via `QA_MAX_JOBS`; new acceptance scripts should source `tests/acceptance/lib/common.sh` to reuse the shared slot pool, pre-published read-only Maven repo, `qa_clone_dir`, and `qa_batch_*` helpers):

  ```bash
  ./scripts/run-acceptance.sh
  ```

## Boundaries & Conventions

- **Branching:** Pull Requests target the branch specified in the task or Work Order (defaulting to `develop`). Never target `main` or `master`, which are reserved for automated releases and versioning.
- **Dependency & OSV Remediation:** Prefer upgrading direct dependencies or adding `dependencies { constraints { ... } }` in `buildSrc/build.gradle` (never place `implementation` or `constraints` inside `buildscript { ... }`). Use `osv-scanner.toml` `[[IgnoredVulns]]` only as a temporary fallback when no compatible upstream fix exists (see `.agents/skills/osv-remediation/SKILL.md`).
- **Code Style & Spotless:** Follow `.editorconfig` (UTF-8, LF, final newline, 2-space indent for Groovy/Gradle, 4-space for Java) and run `./gradlew spotlessApply` before verification. `build.gradle` auto-falls back Spotless `ratchetFrom` from `origin/develop` to `host/develop` (or `develop`) when `origin/develop` is absent, and supports `-PspotlessRatchet=false` or `-PspotlessRatchetFrom=<ref>` overrides.
- Keep modified source files focused and under **500 lines**.
- Use Conventional Commits (`<type>(<scope>): <imperative summary>`) with a concise bullet body explaining *why* and `Refs: WO-XXX` when working on a Work Order.
- During `/factory-build`, never edit protected paths (`AGENTS.md`, `docs/work-orders/`, `docs/adrs/`, `scripts/`, `tests/acceptance/`, `.github/`, `docs/wiki/`, `.githooks/`, `.agents/`, `.devcontainer/`, `metrics/`, `.gitattributes`, `.gitmodules`).

