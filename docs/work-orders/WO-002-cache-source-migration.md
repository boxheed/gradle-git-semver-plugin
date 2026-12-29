# WO-002: Source-Aware Binary Cache and Safe Legacy Migration

- **Status:** Done
- **Branch:** `feat/wo-002-cache-source-migration`

## Goal
Make binary cache storage, lookup, integrity verification, and override configuration source-aware in `gradle-git-semver-plugin` (Gradle 9.9.4) before WO-003 retargets the default release repository to the Rust `git-semver` rewrite, ensuring cached `PSanetra/git-semver` binaries can never collide with or shadow binaries from another upstream source, while safely handling pre-populated legacy flat caches without deleting unrelated user files.

## Affected Boundaries
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/`
  - `GitSemverInstallation.groovy` (and optional focused helper class(es), e.g., cache key/metadata/integrity manager, keeping every file under 500 lines)
  - `GitHubClient.groovy` (repository normalization helper, HTTP status check before JSON parsing, optional per-call `apiBaseUrl`, asset `digest` / `assetName` extraction, daemon-safe caching)
  - `GitSemverPluginExtension.groovy` (configuration-cache-safe `ProviderFactory` conventions for `repository`, `version`, `location`, `binary`, and `apiBaseUrl`)
  - `GitSemverPlugin.groovy` (wire `binary` and `apiBaseUrl` into tasks and `GitSemverValueSource`)
  - `GitSemverInstallTask.groovy`, `GitSemverInstallAllTask.groovy`, `GitSemverCurrentVersionTask.groovy`, `GitSemverNextVersionTask.groovy`, `GitSemverTagTask.groovy`, `GitSemverValueSource.groovy` (pass `repository`, `version`, `binary`, `apiBaseUrl` through cache resolution and preserve Gradle 9.9.4 task/ValueSource input annotations)
- `buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/`
  - `OfflineTestSupport.groovy` (source-scoped stub installer with valid `.meta.json`, legacy flat stub helper for migration tests, optional asset digest support in `OfflineGitHubServer`)
  - `GitSemverInstallationSpec.groovy`, `GitHubClientSpec.groovy`, `GitSemverPluginSpec.groovy`, `GitSemverValueSourceSpec.groovy`, `GitSemverFunctionalSpec.groovy` (update legacy-bug characterization expectations to enforce source-aware caching, add migration/integrity/override/configuration-cache unit and Gradle TestKit tests)
- `docs/adrs/ADR-001-source-scoped-binary-cache.md` (drafted alongside this Work Order)

## Non-Goals and Constraints
- **Do NOT retarget default release coordinates to Rust:** `GitSemverPluginExtension.repository` MUST remain `"PSanetra/git-semver"` and `GitHubClient.DEFAULT_API_BASE_URL` MUST remain `"https://api.github.com"` (retargeting is deferred to WO-003).
- **Do NOT delete legacy SemVer, Git, downloader, or task code**, and do not rename or remove existing Gradle tasks (`semver`, `nextSemver`, `gitStatus`, `tagSemver`, `installSemver`, `installAllSemvers`) or existing `gitSemver` DSL properties.
- **Do NOT add new third-party Maven dependencies** (use JDK `MessageDigest`, `java.nio.file.Files`, Groovy `JsonOutput`/`JsonSlurper`, and existing dependencies in `buildSrc/build.gradle`).
- Keep all modified and newly created source and test files focused and under **500 lines**, following `.editorconfig` and passing Spotless (`./gradlew spotlessApply`).
- Do not modify protected governance, script, or acceptance-test paths (`AGENTS.md`, `docs/work-orders/`, `docs/adrs/`, `scripts/`, `tests/acceptance/`, `.github/`, `docs/wiki/`, `.githooks/`, `.agents/`, `.devcontainer/`, `metrics/`, `.gitattributes`, `.gitmodules`).
- Pull Request targets `develop` (never `main` or `master`).

## Architecture & Design Contract

### 1. Source-Scoped Cache Layout & Keying
- **Repository normalization:** Normalize `repository` inputs (`owner/repo`, `https://github.com/owner/repo`, `https://github.com/owner/repo.git`, `http://...`) to canonical `owner/repo` (trim whitespace, strip trailing `/` and `.git`, reject path traversal such as `..` or invalid single-segment values).
- **Filesystem source key (`<owner>__<repo>`):** Lowercase canonical `owner/repo` and replace `/` with `__` (sanitizing unsafe path characters), e.g., `PSanetra/git-semver` and `https://github.com/psanetra/git-semver.git` both map to `psanetra__git-semver`; `other-org/git-semver` maps to `other-org__git-semver`.
- **Cache path layout:**
  - Target directory: `<location>/<owner>__<repo>/<os.id>_<arch.id>/`
  - Binary path: `<location>/<owner>__<repo>/<os.id>_<arch.id>/git-semver_<version>_<os.id>_<arch.id>[.exe]` (`.exe` only when `os == OS.Family.WINDOWS`). Prerelease tags (e.g., `v1.0.0-rc.1`) are supported without regex rejection.
  - Sibling metadata path: `<binaryPath>.meta.json` (e.g., `git-semver_v6.10.0_linux_amd64.meta.json`).
- **Metadata schema (`.meta.json`):** JSON object containing `schemaVersion` (`1`), `repository` (canonical `owner/repo`), `sourceKey` (`<owner>__<repo>`), `version` (resolved concrete tag), `os` (`os.id`), `arch` (`arch.id`), `binaryName`, `binarySha256` (lowercase hex SHA-256 of the installed executable), `assetDigest` (upstream digest string from GitHub release asset `digest` when available, otherwise `null`), `assetName`, `downloadUrl`, and `installedAt` (epoch millis).

### 2. Integrity Verification, Atomic Extraction & Lookup Rules
- **GitHub release lookup (`GitHubClient`):**
  - Check HTTP status (`response.code != 200`) **before** parsing JSON so non-JSON error responses (e.g., proxy HTML 502/503) throw contextual `IOException`.
  - Include optional asset `digest` (when present in the GitHub release JSON, e.g., `"sha256:<hex>"`) and `assetName` in resolved artifact metadata.
  - Support an optional per-call `apiBaseUrl` parameter (defaulting to `GitHubClient.apiBaseUrl`, which defaults to `https://api.github.com`) while preserving `GitHubClient.apiBaseUrl`, `GitHubClient.resetCaches()`, and `GitHubClient.reset()` for existing unit tests.
- **Download, digest verification & atomic install:**
  - Download and extract inside an isolated temporary directory, always cleaned up in a `finally` block (preventing leftover `tmp_*.tgz`, partial binaries, or loose `LICENSE`/`README.md` files in `<location>`).
  - If upstream `assetDigest` specifies a `sha256:<hex>` digest, verify the downloaded archive SHA-256 before extraction; on mismatch, fail with an actionable integrity error without promoting files into the cache.
  - Locate `git-semver` (or `git-semver.exe` on Windows) in the extracted temp directory, compute `binarySha256`, move/replace atomically into the target binary path (checking result and failing on error), set executable permissions, and atomically write `<binaryName>.meta.json`.
- **Source-aware cache lookup & TTL rules:**
  - **Never** use a trailing `.*` regex; sidecar files (`.meta.json`, `.sha256`, `tmp_*`, unrelated files) can never be selected as executables.
  - Every candidate binary must have a valid sibling `.meta.json` whose `sourceKey`, `os`, `arch`, `binaryName`, and (for pinned requests) `version` match, AND whose on-disk SHA-256 matches `binarySha256`. Invalid/corrupted/tampered entries are logged with an actionable warning and treated as cache misses (re-fetched cleanly, or failing with an actionable error if offline/fetch fails).
  - **Pinned versions (`version != "latest"`):** Require an exact verified match for `(sourceKey, os, arch, version)`. Never satisfy a pinned version from a different version or different repository. When valid and `ttl > 0`, reuse directly without network calls; `ttl <= 0` forces re-fetch.
  - **Mutable selector (`version == "latest"`):** Scan only verified entries in `<location>/<owner>__<repo>/<os>_<arch>/` with `(now - binary.lastModified()) < ttl`, selecting the newest `lastModified()`. Never cross repository or `(os, arch)` boundaries.
  - **Daemon-safe memoization:** Remove unbounded JVM-lifetime `.memoize()` pinning of resolved binaries/artifacts across TTL expiry and repository changes while keeping `GitSemverInstallation.resetCaches()` / `GitHubClient.resetCaches()` functional.

### 3. Legacy Flat-Cache Upgrade / Migration Behavior
- Pre-populated flat legacy binaries directly in `<location>/` (e.g., `<location>/git-semver_v6.10.0_linux_amd64` or `git-semver_v6.10.0_windows_amd64.exe`) are **never executed** and **never silently deleted**.
- Unrelated user files in `<location>/` (e.g., `LICENSE`, `README.md`, custom files) are preserved untouched.
- When flat legacy `git-semver_*` files exist in `<location>/` and no valid source-scoped entry exists for `(repository, version, os, arch)`:
  1. Log an actionable warning noting the ignored legacy file(s), the source-scoped cache path being used instead, and that legacy files can be removed manually if desired.
  2. Fetch and install cleanly into `<location>/<owner>__<repo>/<os>_<arch>/`.
  3. If fetching fails (e.g., offline), surface an actionable error message stating that legacy flat cache entries were not reused because their upstream source/integrity is unverified, and explaining remediation options (connect to network, populate source-scoped cache, or set `gitSemver.binary` / `-PgitSemver.binary` / `GIT_SEMVER_BINARY`). For `GitSemverValueSource`, log the actionable error and preserve the `"0.0.0-INSTALL-FAILED"` fallback sentinel.

### 4. Gradle Property, Environment Variable & Local Binary Overrides (Gradle 9.9.4 Configuration-Cache Safe)
Wire conventions via Gradle's `ProviderFactory` (`providers.gradleProperty(...)` and `providers.environmentVariable(...)`) with precedence: explicit `gitSemver { ... }` DSL > Gradle property (`-P`) > environment variable > plugin default.

| Extension Property | Gradle Property (`-P`) | Environment Variable | Default |
| --- | --- | --- | --- |
| `gitSemver.repository` | `gitSemver.repository` | `GIT_SEMVER_REPOSITORY` | `"PSanetra/git-semver"` |
| `gitSemver.version` | `gitSemver.version` | `GIT_SEMVER_VERSION` | `"latest"` |
| `gitSemver.location` | `gitSemver.location` | `GIT_SEMVER_LOCATION` | `".git-semver"` |
| `gitSemver.binary` | `gitSemver.binary` | `GIT_SEMVER_BINARY` | unset |
| `gitSemver.apiBaseUrl` | `gitSemver.apiBaseUrl` | `GIT_SEMVER_API_BASE_URL` | unset (uses `GitHubClient.apiBaseUrl` / `https://api.github.com`) |

- **Local binary override (`binary`):** When configured via DSL, `-PgitSemver.binary`, or `GIT_SEMVER_BINARY` (resolving relative paths against `projectDir`), validate that the path exists, is a regular file, and is executable (failing with an actionable error otherwise), then invoke it directly — bypassing both cache lookup and network downloads.
- **Gradle 9.9.4 configuration-cache & task inputs:**
  - All tasks (`installSemver`, `installAllSemvers`, `semver`, `nextSemver`, `tagSemver`) retain `@UntrackedTask` and declare properly annotated inputs for `repository`, `version`/`toolVersion`, `location`/`semverDir`, `os`, `arch`, `ttl`, optional `binary`, and optional `apiBaseUrl` (passing `validatePlugins` with zero warnings/errors).
  - `GitSemverValueSource.Params` includes `repository`, `toolVersion`, `semverDir`, `os`, `arch`, `ttl`, `binary`, and `apiBaseUrl` so Gradle 9.9.4 `--configuration-cache` correctly reuses cached entries when inputs are unchanged and invalidates when `repository`, `version`, `binary`, or `apiBaseUrl` changes.

## Acceptance Criteria
- [x] Running `./scripts/verify.sh` passes end-to-end (Groovy compilation, Spotless formatting, all Spock unit and Gradle TestKit tests, JaCoCo verification, and `validatePlugins`) with exit code `0`, and all tests run offline with zero external network calls.
- [x] Installing binaries from two different repositories (e.g., `PSanetra/git-semver` and `other-org/git-semver`, including URL variants such as `https://github.com/PSanetra/git-semver.git`) stores each under `<location>/<owner>__<repo>/<os>_<arch>/git-semver_<version>_<os>_<arch>[.exe]` alongside `<binary>.meta.json` (recording normalized repository, version, os, arch, binary SHA-256, and upstream asset digest when present), and switching `repository` never reuses or collides with a binary cached for a different repository.
- [x] Pinned versions (including prerelease tags such as `v1.0.0-rc.1`) require an exact verified `(repository, version, os, arch)` cache hit and never silently reuse a different cached version; `version = "latest"` reuses only unexpired verified binaries within the same `(repository, os, arch)` directory and never selects sidecar files (e.g., `.meta.json` or `.sha256`).
- [x] Integrity verification rejects downloaded archives whose SHA-256 mismatches the upstream release asset digest (leaving no partial/temp files in `<location>`), and detects modified/corrupted cached binaries or missing/mismatched `.meta.json` files by refusing to execute them and re-fetching cleanly (or failing with an actionable message offline).
- [x] Pre-populated legacy flat cache binaries in `<location>/` (e.g., `<location>/git-semver_v6.10.0_linux_amd64`) and unrelated user files in `<location>/` are never deleted and never executed: when no source-scoped entry exists, the plugin logs an actionable warning and fetches into `<location>/<owner>__<repo>/<os>_<arch>/` when a release endpoint is reachable, or fails with an actionable error message (and `0.0.0-INSTALL-FAILED` for `computedVersion`) when offline.
- [x] Gradle property and environment variable overrides (`gitSemver.repository`/`GIT_SEMVER_REPOSITORY`, `gitSemver.version`/`GIT_SEMVER_VERSION`, `gitSemver.location`/`GIT_SEMVER_LOCATION`, `gitSemver.binary`/`GIT_SEMVER_BINARY`, and `gitSemver.apiBaseUrl`/`GIT_SEMVER_API_BASE_URL`) work end-to-end with precedence DSL > Gradle property > env var > default, and configuring a local executable via `gitSemver.binary` (DSL, `-P`, or env var) runs `semver`, `nextSemver`, `tagSemver`, and `computedVersion` completely offline without touching the cache or network (while invalid/missing/non-executable `binary` paths fail with an actionable error).
- [x] Running consumer Gradle builds with `--configuration-cache` succeeds across repeated runs (configuration cache hit) and correctly invalidates when `repository`, `version`, `binary`, or `apiBaseUrl` changes via DSL, `-P`, or environment variables.
- [x] Default production behavior preserves existing DSL/task names, `GitSemverPluginExtension.repository` still defaults to `"PSanetra/git-semver"`, `GitHubClient.DEFAULT_API_BASE_URL` still defaults to `"https://api.github.com"`, no legacy SemVer/Git classes are deleted, no external Maven dependencies are added, no protected paths are modified, and all modified/added files are under 500 lines.

## Verification
- **`./scripts/verify.sh`:** PASS (81s) (commit `04e8973`)
- **`/factory-qa` Verdict:** PASS (model: `gemini-4-hydrogen-high`)
- **`/factory-review` Verdict:** APPROVE (model: `claude-sonnet-5-5-medium`)
