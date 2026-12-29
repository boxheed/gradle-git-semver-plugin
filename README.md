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
    flags = "" // Additional flags for git-semver
    binary = null // Optional local git-semver executable override
    apiBaseUrl = null // Optional GitHub API base URL override
    snapshotSuffix = "-SNAPSHOT" // Suffix for snapshot versions
    ttl = 1000 * 60 * 60 * 24 // Time-to-live for the binary in milliseconds
    stable = true // Passed to legacy PSanetra/git-semver; accepted as a no-op for boxheed/git-semver
}
```

### Source-Scoped Cache, Integrity Verification, and Overrides

Downloaded binaries are cached under `<location>/<owner>__<repo>/<os>_<arch>/` with a sibling `.meta.json` file recording SHA-256 and provenance metadata. Releases from `boxheed/git-semver` are resolved by Rust target triple (preferring `x86_64-unknown-linux-musl` on Linux `amd64`, falling back to `-gnu`, and using `.zip` on Windows) and strictly verified against the release `SHA256SUMS` asset before extraction.

Pre-existing caches under `<location>/psanetra__git-semver/` and flat legacy `<location>/git-semver_*` files are never reused or deleted when running with `boxheed/git-semver`.

Configuration-cache-safe overrides follow the precedence `gitSemver { ... }` DSL > Gradle property (`-P`) > environment variable > default:

| DSL Property |     Gradle Property      |   Environment Variable    |         Default          |
|--------------|--------------------------|---------------------------|--------------------------|
| `repository` | `-PgitSemver.repository` | `GIT_SEMVER_REPOSITORY`   | `boxheed/git-semver`     |
| `version`    | `-PgitSemver.version`    | `GIT_SEMVER_VERSION`      | `latest`                 |
| `location`   | `-PgitSemver.location`   | `GIT_SEMVER_LOCATION`     | `.git-semver`            |
| `binary`     | `-PgitSemver.binary`     | `GIT_SEMVER_BINARY`       | unset                    |
| `apiBaseUrl` | `-PgitSemver.apiBaseUrl` | `GIT_SEMVER_API_BASE_URL` | `https://api.github.com` |

To temporarily fall back to legacy `PSanetra/git-semver` releases and CLI flags (`latest -w <dir>`, `next --stable=<bool> -w <dir>`), set `repository = "PSanetra/git-semver"` (or pass `-PgitSemver.repository=PSanetra/git-semver` / `GIT_SEMVER_REPOSITORY=PSanetra/git-semver`).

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

- **semver**: Retrieves the current semantic version of the project based on the Git tags.

- **nextSemver**: Calculates the next semantic version based on the current version and the commit history.

- **gitStatus**: Provides the status of the current versioning, showing any changes that might affect the version.

- **tagSemver**: Creates a new Git tag for the current version, effectively marking a release point in the repository.

- **installSemver**: Installs the current version of the project, potentially preparing it for deployment.

- **installAllSemvers**: Installs all components of the project, ensuring everything is up-to-date and ready for use.

## License Information

This project is licensed under the Apache-2 Licence. See the LICENSE file for more details.
