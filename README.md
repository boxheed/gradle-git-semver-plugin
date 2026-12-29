# Gradle Git Semver Plugin

## Introduction

The `gradle-git-semver-plugin` is a Gradle plugin designed to manage semantic versioning using Git tags. It automates the process of versioning your project based on the Git history, ensuring that your project versions are consistent and follow the semantic versioning specification.

## Installation

To apply the `gradle-git-semver-plugin`, add the following to your `build.gradle` file:

```groovy
plugins {
    id 'com.fizzpod.gradle-git-semver-plugin' version '24.0.0'
}
```

## Configuration

Configure the plugin in your `build.gradle` file using the following options:

```groovy
gitSemver {
    version = "latest" // The version of git-semver to use (e.g., "v0.2.0")
    location = ".git-semver" // Directory where git-semver is cached
    repository = "boxheed/git-semver" // Repository to download git-semver from
    prefix = "v" // Prefix for version tags
    os = null // Operating system override (supports linux, darwin/mac/macos, windows)
    arch = null // Architecture override (supports amd64/x86_64, arm64/aarch64)
    flags = "" // Deprecated (unused); kept for build-script compatibility and warns if non-blank
    binary = null // Optional local git-semver executable override
    apiBaseUrl = null // Optional GitHub API base URL override
    snapshotSuffix = "-SNAPSHOT" // Suffix for snapshot versions
    ttl = 1000 * 60 * 60 * 24 // Time-to-live for the binary in milliseconds
    stable = true // Deprecated (no effect); kept for build-script compatibility and warns if false
}
```

### Breaking Change: `boxheed/git-semver` Only

Support for legacy `PSanetra/git-semver` releases, plain-text CLI flags, two-call `computedVersion` fallback, lightweight `git tag` fallback, and legacy `<os>_<arch>` asset matching has been removed. Explicitly configuring `repository = "PSanetra/git-semver"` (in any casing or GitHub URL form via DSL, `-PgitSemver.repository`, or `GIT_SEMVER_REPOSITORY`) now fails fast across `installSemver`, `installAllSemvers`, `semver`, `nextSemver`, `tagSemver`, and `computedVersion` with an actionable error directing migration to `boxheed/git-semver`. Unrelated tasks such as `help` and `gitStatus` continue to run.

The DSL members `stable`, `flags`, and `resolve` remain temporarily `@Deprecated` for build-script compatibility (for example, `com.fizzpod.pater-build`) and emit `WARN`-level deprecation notices when `stable = false`, `flags` is non-blank, or `resolve` is evaluated. Migrate `gitSemver.resolve` usages to `gitSemver.computedVersion`, and remove `stable` and `flags` from your build scripts.

### Source-Scoped Cache, Integrity Verification, and Overrides

Downloaded binaries are cached under `<location>/<owner>__<repo>/<os>_<arch>/` with a sibling `.meta.json` file recording SHA-256 and provenance metadata. For **every** repository (`boxheed/git-semver` and custom forks), releases are resolved exclusively by Rust target triple (preferring `x86_64-unknown-linux-musl` on Linux `amd64`, falling back to `-gnu`, and using `.zip` on Windows) and strictly verified against a mandatory release `SHA256SUMS` asset before extraction (alongside GitHub `asset.digest` when present). Missing, malformed, or mismatched `SHA256SUMS` manifests and legacy `<os>_<arch>` archive names fail loudly without installing any file.

Pre-existing caches under `<location>/psanetra__git-semver/` and flat legacy `<location>/git-semver_*` files are never reused or deleted; flat legacy entries emit a warning during online refresh and include offline remediation guidance when installation fails.

Configuration-cache-safe overrides follow the precedence `gitSemver { ... }` DSL > Gradle property (`-P`) > environment variable > default:

| DSL Property |     Gradle Property      |   Environment Variable    |         Default          |
|--------------|--------------------------|---------------------------|--------------------------|
| `repository` | `-PgitSemver.repository` | `GIT_SEMVER_REPOSITORY`   | `boxheed/git-semver`     |
| `version`    | `-PgitSemver.version`    | `GIT_SEMVER_VERSION`      | `latest`                 |
| `location`   | `-PgitSemver.location`   | `GIT_SEMVER_LOCATION`     | `.git-semver`            |
| `binary`     | `-PgitSemver.binary`     | `GIT_SEMVER_BINARY`       | unset                    |
| `apiBaseUrl` | `-PgitSemver.apiBaseUrl` | `GIT_SEMVER_API_BASE_URL` | `https://api.github.com` |

### `--json` CLI Contract & Tagging Semantics

For all supported repositories (including `boxheed/git-semver`, custom forks, and local `gitSemver.binary` overrides), the plugin strictly invokes the `--json` CLI contract and validates every response against its required schema (no plain-text fallback):

- **`semver`:** Runs `git-semver current --repo <projectDir> --json` expecting `{"version":"<str>"}`, outputs the plain version, and populates the task's internal `currentVersion` property.
- **`nextSemver`:** Runs `git-semver next --repo <projectDir> --json` expecting `{"current":"<str>","next":"<str>","bump":"major"|"minor"|"patch"|null}`, outputs the plain `next` version, and populates internal `currentVersion`, `nextVersion`, and `bump` properties (`bump` is unset when `null`).
- **`computedVersion`:** Executes a **single** `git-semver next --repo <projectDir> --json` call (eliminating the redundant `current` call). It appends `snapshotSuffix` when the working tree is dirty, `bump != null`, or `next != current`. Non-zero exits or invalid JSON return `0.0.0-LATEST-FAILED`.
- **`tagSemver`:** Delegates tag creation directly to `git-semver tag --repo <projectDir> --prefix <prefix> --json` expecting `{"tag":"<str>","version":"<str>","dry_run":<bool>,"kind":"annotated"|"lightweight"}`, and populates internal `createdTag`, `taggedVersion`, `tagKind`, and `dryRun` properties. Tags are **annotated** by default (requiring Git committer identity), and `git-semver tag` enforces its pre-flight guardrails: valid repository/HEAD, required releasable bump (`bump != null`), clean working tree, valid ref name, and duplicate-tag rejection.

Malformed JSON, empty stdout on exit `0`, or schema violations fail loudly with actionable diagnostics in `semver`, `nextSemver`, and `tagSemver`. Unknown extra JSON fields are ignored for forward compatibility.

## Usage Examples

To use the plugin, simply run the following Gradle tasks:

- To print the current version:

  ```bash
  ./gradlew semver
  ```
- To create a new version tag:

  ```bash
  ./gradlew tagSemver
  ```

## Available Tasks

- **semver**: Retrieves the current semantic version of the project via `git-semver current --repo <dir> --json`.

- **nextSemver**: Calculates the next semantic version via `git-semver next --repo <dir> --json`.

- **gitStatus**: Provides the status of the current versioning, showing any changes that might affect the version.

- **tagSemver**: Creates a new annotated Git tag by delegating to `git-semver tag --repo <dir> --prefix <prefix> --json` (with bump, clean-tree, ref-name, and duplicate-tag guardrails).

- **installSemver**: Installs the current version of the project, potentially preparing it for deployment.

- **installAllSemvers**: Installs all components of the project, ensuring everything is up-to-date and ready for use.

## License Information

This project is licensed under the Apache-2 Licence. See the LICENSE file for more details.
