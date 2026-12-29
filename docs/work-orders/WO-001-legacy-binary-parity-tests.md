# WO-001: Legacy Binary Parity Tests and Cache-Keying Audit

- **Status:** Done
- **Branch:** `feat/wo-001-legacy-binary-parity-tests`

## Goal
Establish a deterministic, 100%-offline characterization and parity test suite (Spock unit tests and Gradle TestKit functional tests) that locks down the existing `PSanetra/git-semver` locator, on-the-fly downloader, cache directory/TTL reuse, OS/architecture mapping, and process-runner behavior — and document the cache-keying, upstream-identity, and integrity gaps — before WO-002 retargets the plugin to the new Rust binary.

## Affected Boundaries
- `buildSrc/build.gradle` (add built-in `testImplementation gradleTestKit()` if needed for functional tests; no new external Maven dependencies)
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/` (minimal, strictly non-breaking testability seams only — e.g., overridable GitHub API base URL and test cache/memoization reset hooks in `GitHubClient` / `GitSemverInstallation`, preserving all existing public APIs and production defaults)
- `buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/` (new offline Spock unit and Gradle TestKit parity specs, plus migrating existing live-network tests in `GitHubClientSpec`, `GitSemverInstallationSpec`, `GitSemverValueSourceSpec`, and `GitSemverPluginSpec` to local offline stubs/fixtures)
- `docs/architecture/legacy-binary-cache-audit.md` (audit document capturing current cache layout, keying mechanics, and upgrade collision risks for WO-002)

## Non-Goals and Constraints
- Do **not** retarget the default `repository` away from `PSanetra/git-semver`, change production download URLs/archive formats, or alter production cache keying/TTL behavior in this Work Order.
- Do **not** delete legacy SemVer, Git, downloader, or task code.
- Do **not** add new third-party Maven dependencies (use Gradle's built-in `gradleTestKit()` and the JDK's `com.sun.net.httpserver.HttpServer` plus local `.tgz`/script fixtures).
- Keep all modified and newly created source and test files focused and under **500 lines**, following `.editorconfig` and passing Spotless (`./gradlew spotlessApply`).
- Do not modify protected governance, script, or acceptance-test paths (`AGENTS.md`, `docs/work-orders/`, `docs/adrs/`, `scripts/`, `tests/acceptance/`, `.github/`, `docs/wiki/`, `.githooks/`, `.agents/`, `.devcontainer/`, `metrics/`, `.gitattributes`, `.gitmodules`).
- Pull Request targets `develop` (never `main` or `master`).

## Scope & Key Behaviors to Characterize

### 1. Offline Downloader, Locator & Platform Mapping
- **`GitHubClient` release resolution against local HTTP fixture:**
  - `version = "latest"` requests `/repos/<owner>/<repo>/releases/latest`.
  - Pinned versions (e.g., `version = "v6.10.0"`) request `/repos/<owner>/<repo>/releases/tags/v6.10.0`.
  - Repo URL normalization handles `owner/repo`, `https://github.com/owner/repo`, and `https://github.com/owner/repo.git`.
  - Asset selection matches `os.id` (`linux`, `darwin`, `windows`) and `arch.id` (`amd64`, `arm64`) against release asset names.
  - Non-200 HTTP responses (e.g., 404, 403/rate limit, 500) and missing matching assets raise the expected `IOException` / `RuntimeException`.
- **`OS` platform/arch mapping:**
  - Characterize `OS.Family` (`windows`, `linux`, `darwin`/`mac`, case/whitespace insensitivity, invalid inputs returning `null`, `current`/blank fallback) and `OS.Arch` (`amd64`, `arm64`, `current`/blank fallback, invalid inputs such as `x86_64`/`aarch64` returning `null` in `findByName`).
  - Characterize `GitSemverInstallAllTask` installing all 5 configured OS/arch targets (`linux/amd64`, `linux/arm64`, `darwin/amd64`, `darwin/arm64`, `windows/amd64`) using offline fixtures.

### 2. Cache Directory, Archive Extraction & TTL Reuse
- **Extraction & installation:** Downloading a local `.tgz` fixture extracts `git-semver` (or `git-semver.exe` for Windows), renames it to `<location>/git-semver_<version>_<os>_<arch>[.exe]`, marks it executable, removes the temporary `tmp_*.tgz` archive, and skips re-download if the target binary already exists.
- **TTL cache resolution (`resolveTtl`):**
  - Reuses a matching cached binary when `(now - lastModified) < ttl`, selecting the newest `lastModified` when multiple matching binaries exist.
  - Treats expired binaries (`>= ttl`) as cache misses and triggers re-installation.
  - Explicitly characterizes current legacy behavior (for WO-002 parity visibility): `resolveTtl` does not scope by `repository` or pinned `toolVersion`, and its trailing `.*` regex matches suffixes appended after `<os>_<arch>`.

### 3. Process Runner, Tasks & ValueSource Parity (Unit + Gradle TestKit)
- **CLI invocation parity via local executable stubs:**
  - `semver` invokes `<binary> latest -w <projectDir>`, trims stdout, sets `currentVersion`, and throws on non-zero exit.
  - `nextSemver` invokes `<binary> next --stable=true -w <projectDir>` and `--stable=false -w <projectDir>`, trims stdout, and throws on non-zero exit.
  - `tagSemver` verifies clean `git status --porcelain=v1`, invokes `next` with configured `stable`, tags `<prefix><nextVersion>`, and fails without tagging when the working tree is dirty or `git tag` exits non-zero.
  - `gitStatus` reports clean (`No Changes`) and dirty working trees without throwing on non-zero `git status`.
  - `gitSemver.computedVersion` (`GitSemverValueSource`) verifies clean tagged state (no suffix), clean ahead-of-tag state (`next != current` appends `snapshotSuffix`), dirty working tree (appends `snapshotSuffix`), custom `snapshotSuffix`, `GitRepoStatus` fallbacks (`NOT_A_GIT_REPO`, `NO_COMMITS`, `WORKTREE` returning `defaultVersion`), and error fallbacks (`0.0.0-NO-PROJECT-DIR`, `0.0.0-INSTALL-FAILED`, `0.0.0-LATEST-FAILED`, and falling back to `currentVersion` when `next` fails).
- **Gradle TestKit end-to-end tests:**
  - Apply `com.fizzpod.git-semver` in a real Gradle build using a local stub binary in `.git-semver/` (offline) and verify `semver`, `nextSemver` (with `stable = true` and `stable = false`), `gitStatus`, `tagSemver`, `computedVersion` wiring into `project.version`, and non-zero stub exit failure reporting.

### 4. Cache-Keying & Upgrade Audit Document (`docs/architecture/legacy-binary-cache-audit.md`)
- Document exact current classes, methods, default paths (`.git-semver/git-semver_<version>_<os>_<arch>[.exe]`), TTL window, and regex pattern.
- Document every upgrade-safety gap that WO-002 must address when retargeting from `PSanetra/git-semver` to the new Rust binary:
  1. Missing upstream source identity (`owner/repo`) in cache paths/keys (risk of silently reusing stale `PSanetra/git-semver` binaries after retargeting).
  2. `resolveTtl` ignoring pinned `toolVersion` (any unexpired binary for the OS/arch satisfies a cache hit regardless of requested version).
  3. Missing checksum/digest verification and integrity metadata (plus `resolveTtl`'s trailing `.*` regex hazard if sidecar files like `.sha256` are placed in `.git-semver/`).
  4. Regex inability to match prerelease SemVer tags (e.g., `v1.0.0-rc.1`).
  5. Hardcoded `.tgz` archive format, hardcoded inner executable name (`git-semver` / `git-semver.exe`), and unchecked `renameTo` / non-atomic temp extraction.
  6. JVM-lifetime static `.memoize()` caches in `GitHubClient` and `GitSemverInstallation`.
  7. Unused `GitSemverPluginExtension` properties (`flags`, `binary`) and missing `windows/arm64` in `GitSemverInstallAllTask`.

## Acceptance Criteria
- [x] Running `./scripts/verify.sh` passes end-to-end (Groovy compilation, Spotless formatting, all Spock unit and Gradle TestKit tests, JaCoCo verification, and `validatePlugins`) with exit code `0`.
- [x] All unit and Gradle TestKit tests execute deterministically with zero live external network calls (including previously online tests in `GitHubClientSpec`, `GitSemverInstallationSpec`, `GitSemverValueSourceSpec`, and `GitSemverPluginSpec`); no test contacts `api.github.com` or `github.com`.
- [x] Automated tests verify release resolution for both `version = "latest"` and pinned release tags, repo URL normalization, OS/arch asset matching, and non-200 / missing-asset error handling against a local offline HTTP stub.
- [x] Automated tests verify local `.tgz` extraction into `.git-semver/git-semver_<version>_<os>_<arch>[.exe]`, executable permissions, temp-archive cleanup, cache hit reuse within `ttl`, cache invalidation/re-download after `ttl` expiry, newest-mtime selection, and current legacy `resolveTtl` behavior when version/repo change.
- [x] Automated unit and Gradle TestKit functional tests verify `semver`, `nextSemver` (`stable = true` and `stable = false`), `tagSemver` (clean tagging with `prefix` and dirty-tree rejection), `gitStatus`, `gitSemver.computedVersion` (clean, ahead, dirty, `snapshotSuffix`, `GitRepoStatus` fallbacks, and error sentinels/fallbacks), and non-zero binary exit error handling using local stub executables.
- [x] `docs/architecture/legacy-binary-cache-audit.md` exists and documents the current locator/downloader/cache paths, keying regex, memoization behavior, and all concrete upgrade gaps (missing `owner/repo` source identity, bypassed version pinning on TTL hit, missing checksum/integrity metadata, prerelease regex gap, archive/binary assumptions) needed by WO-002.
- [x] Default plugin production behavior remains unchanged: `GitSemverPluginExtension.repository` still defaults to `PSanetra/git-semver`, `GitHubClient` still defaults to `https://api.github.com`, no legacy SemVer/Git production classes are deleted, no external Maven dependencies are added, no protected paths are modified, and every modified or added source/test file is under 500 lines.

## Verification
- **`./scripts/verify.sh`:** PASS (3s) (commit `55b4ee3`)
- **`/factory-qa` Verdict:** PASS (model: `gemini-4-hydrogen-high`)
- **`/factory-review` Verdict:** APPROVE (model: `claude-sonnet-5-5-medium`)
