# WO-003: Retarget Binary Locator, Downloader, Verification, and Plain-Text CLI to Rust `boxheed/git-semver`

- **Status:** Done
- **Branch:** `feat/wo-003-retarget-rust-semver`

## Goal
Retarget `gradle-git-semver-plugin` (Gradle 9.9.4) from `PSanetra/git-semver` to the zero-dependency Rust `boxheed/git-semver` GitHub Releases (`git-semver-<tag>-<target>.{tar.gz,zip}` + `SHA256SUMS`) on top of WO-002's source-scoped binary cache, adapting OS/arch asset mapping, archive extraction hardening, `SHA256SUMS` verification, and plain-text CLI invocation while preserving existing Gradle DSL/task names, configuration-cache safety, offline/local override seams, and explicit `PSanetra/git-semver` fallback compatibility.

## Affected Boundaries
- `buildSrc/src/main/groovy/com/fizzpod/gradle/plugins/gitsemver/`
  - `GitSemverPluginExtension.groovy` (retarget `DEFAULT_REPOSITORY` to `'boxheed/git-semver'`; keep all existing DSL properties, defaults, and `ProviderFactory` `-P`/env override conventions intact)
  - `OS.groovy` (add `x86_64` / `aarch64` aliases to `OS.Arch.findByName` and `macos` alias to `OS.Family.findByName` while keeping canonical `id`s `linux`/`darwin`/`windows` and `amd64`/`arm64`)
  - `GitHubClient.groovy` (Rust target-triple asset resolution for `git-semver-<tag>-<target>.{tar.gz,zip}`, `SHA256SUMS` asset discovery, and legacy `<os.id>_<arch.id>` fallback for `PSanetra/git-semver`)
  - `GitSemverInstallation.groovy`, `GitSemverCache.groovy`, and focused helper class(es) (e.g., `Sha256SumsVerifier.groovy` / `GitSemverReleaseTarget.groovy` so every file stays strictly under **500 lines**) for `SHA256SUMS` download/parsing/verification, safe `.tar.gz`/`.tgz`/`.zip` extraction (nested `git-semver-<tag>-<target>/git-semver[.exe]` with path-traversal/symlink rejection), and metadata provenance
  - `GitSemverCurrentVersionTask.groovy`, `GitSemverNextVersionTask.groovy`, `GitSemverValueSource.groovy` (plain-text Rust CLI invocation `current --repo <dir>` / `next --repo <dir>` by default; preserve legacy `latest -w <dir>` / `next --stable=<bool> -w <dir>` when normalized `repository` is `PSanetra/git-semver`)
- `buildSrc/src/test/groovy/com/fizzpod/gradle/plugins/gitsemver/`
  - `OfflineTestSupport.groovy` (add `.zip` archive builder, nested-directory archive helper, `SHA256SUMS` fixture generation on `OfflineGitHubServer`, and Rust/legacy CLI stub support)
  - `GitHubClientSpec.groovy`, `OsSpec.groovy`, `GitSemverInstallationSpec.groovy`, `GitSemverPluginSpec.groovy`, `GitSemverValueSourceSpec.groovy`, `GitSemverFunctionalSpec.groovy`, `GitSemverOverridesAndCacheFunctionalSpec.groovy` (and optional focused `Sha256SumsVerifierSpec.groovy`) updated and expanded for Rust target mapping, `SHA256SUMS` failure/success paths, `.tar.gz`/`.zip` extraction safety, source-scoped migration isolation against pre-existing `psanetra__git-semver` cache entries, CLI adaptation, and `--configuration-cache` verification
- `README.md` (update default `repository` documentation to `boxheed/git-semver` and document WO-002/WO-003 override properties/env vars)
- `docs/adrs/ADR-002-rust-git-semver-release-contract.md` (drafted alongside this Work Order)

## Non-Goals and Constraints
- **Do NOT switch version/result extraction to `--json`:** Defer `--json` parsing and structured CLI output adoption to **WO-004**. Plain-text stdout (`sout.trim()`) remains the extraction contract in WO-003.
- **Do NOT delete legacy SemVer, Git-parsing, or task logic:** Defer cleanup/removal of legacy code to **WO-005**. Keep `GitRepoStatus`, `GitSemverTagTask`'s `git tag` execution, and all existing `gitSemver` DSL properties (including `stable`, `prefix`, `flags`, `snapshotSuffix`, `defaultVersion`, `ttl`) and task names (`semver`, `nextSemver`, `gitStatus`, `tagSemver`, `installSemver`, `installAllSemvers`) intact.
- **Do NOT add new third-party Maven dependencies:** Use JDK `MessageDigest`, `java.nio.file.Files`, `java.util.zip`, Groovy `JsonOutput`/`JsonSlurper`, and existing dependencies already declared in `buildSrc/build.gradle` (`OkHttpClient`, `jarchivelib`, `commons-io`, `commons-lang3`, `commons-compress` transitive via `jarchivelib`).
- **Keep all modified and newly created files strictly under 500 lines**, following `.editorconfig` and passing Spotless (`./gradlew spotlessApply`).
- **Do not modify protected paths during `/factory-build`:** `AGENTS.md`, `docs/work-orders/`, `docs/adrs/`, `scripts/`, `tests/acceptance/`, `.github/`, `docs/wiki/`, `.githooks/`, `.agents/`, `.devcontainer/`, `metrics/`, `.gitattributes`, `.gitmodules`. *(Note: existing acceptance scripts under `tests/acceptance/` that assert the legacy `PSanetra/git-semver` default will be updated during `/factory-qa`.)*
- Pull Request targets `develop` (never `main` or `master`).

## Architecture & Design Contract

### 1. Default Coordinates & Source-Scoped Cache Isolation
- **`GitSemverPluginExtension.DEFAULT_REPOSITORY`:** `'boxheed/git-semver'` (normalizes to source key `boxheed__git-semver`).
- **`GitSemverPluginExtension.DEFAULT_TOOL_VERSION`:** `'latest'` (pinned release tags such as `'v0.2.0'` or prerelease tags are passed through as-is without auto-prefixing).
- **Existing overrides preserved unchanged (Gradle 9.9.4 `ProviderFactory`, precedence `DSL > -P > env > default`):**
  - `gitSemver.repository` / `GIT_SEMVER_REPOSITORY` (default `'boxheed/git-semver'`)
  - `gitSemver.version` / `GIT_SEMVER_VERSION` (default `'latest'`)
  - `gitSemver.location` / `GIT_SEMVER_LOCATION` (default `'.git-semver'`)
  - `gitSemver.binary` / `GIT_SEMVER_BINARY` (default unset)
  - `gitSemver.apiBaseUrl` / `GIT_SEMVER_API_BASE_URL` (default unset → `https://api.github.com`)
- **Source-scoped cache layout (ADR-001 preserved):**
  - Rust binaries install under `<location>/boxheed__git-semver/<os.id>_<arch.id>/git-semver_<version>_<os.id>_<arch.id>[.exe]` with sibling `.meta.json` (`schemaVersion: 1`, recording optional `targetTriple` and `checksumSource` alongside WO-002's existing required fields).
  - Pre-existing `<location>/psanetra__git-semver/...` entries and flat `<location>/git-semver_*` legacy entries are never reused or collided with when resolving `boxheed/git-semver`, and are never deleted.

### 2. OS/Arch Aliases & Rust Target-Triple Asset Mapping
- **OS/Arch input aliases (`OS.groovy`):**
  - `OS.Arch.findByName`: `amd64` and `x86_64` → `OS.Arch.AMD64` (`id = 'amd64'`); `arm64` and `aarch64` → `OS.Arch.ARM64` (`id = 'arm64'`).
  - `OS.Family.findByName`: `mac`, `darwin`, and `macos` → `OS.Family.MAC` (`id = 'darwin'`); `linux` → `OS.Family.LINUX` (`id = 'linux'`); `windows` → `OS.Family.WINDOWS` (`id = 'windows'`).
- **Rust asset naming & target priority (`git-semver-<tag>-<target>.<ext>`):**
  Resolve release assets in deterministic priority order per `(os, arch)` (ignoring sidecars `.sha256`, `.sha512`, `.sig`, `.asc`, `.txt`, `.json`, and `SHA256SUMS`):

  | `(OS, Arch)` | Ordered Rust `<target>` Candidates | Archive Extension Priority |
  | --- | --- | --- |
  | `LINUX / AMD64` | `x86_64-unknown-linux-musl`, `x86_64-unknown-linux-gnu` | `.tar.gz`, `.tgz` |
  | `LINUX / ARM64` | `aarch64-unknown-linux-musl`, `aarch64-unknown-linux-gnu` | `.tar.gz`, `.tgz` |
  | `MAC / AMD64` | `x86_64-apple-darwin` | `.tar.gz`, `.tgz` |
  | `MAC / ARM64` | `aarch64-apple-darwin` | `.tar.gz`, `.tgz` |
  | `WINDOWS / AMD64` | `x86_64-pc-windows-msvc`, `x86_64-pc-windows-gnu` | `.zip`, `.tar.gz`, `.tgz` |
  | `WINDOWS / ARM64` | `aarch64-pc-windows-msvc` | `.zip`, `.tar.gz`, `.tgz` |

  - Matching checks exact Rust archive naming `git-semver-<release.tag_name>-<target><ext>` first (and if the tag differs only in case or custom naming, `<target><ext>` suffix on non-sidecar archives). On Linux `amd64`, `-musl` is preferred when present (static binary portable across glibc and Alpine/musl), falling back to `-gnu`; on Linux `arm64`, `-musl` is preferred if published, falling back to `aarch64-unknown-linux-gnu.tar.gz` (as published in `boxheed/git-semver` `v0.2.0`).
  - **Legacy fallback:** If no Rust target-triple asset matches, fall back to legacy `asset.name.contains(os.id) && asset.name.contains(arch.id)` (excluding non-binary sidecars) so explicit `repository = 'PSanetra/git-semver'` overrides continue to resolve `git-semver_<ver>_<os>_<arch>.tgz`.
  - **`installAllSemvers` platform matrix:** Retains the 5 published targets (`linux/amd64`, `linux/arm64`, `darwin/amd64`, `darwin/arm64`, `windows/amd64`), matching `boxheed/git-semver` `v0.2.0`.

### 3. `SHA256SUMS` Verification & Safe Archive Extraction
- **`SHA256SUMS` discovery & requirement policy:**
  - `GitHubClient` inspects `release.assets` for an asset named exactly `SHA256SUMS` and exposes its `downloadUrl` and optional GitHub `digest`.
  - **`SHA256SUMS` is strictly required** when the normalized repository is `boxheed/git-semver` (case-insensitive) **and** whenever a `SHA256SUMS` asset is present on any release. Missing `SHA256SUMS` on `boxheed/git-semver` MUST fail loudly with an actionable error without installing any binary.
  - For non-`boxheed/git-semver` repositories (e.g., explicit `PSanetra/git-semver` override) whose release does not include a `SHA256SUMS` asset, fall back to WO-002's GitHub `asset.digest` (`sha256:<hex>`) check when present.
- **`SHA256SUMS` parsing & verification rules:**
  - Download `SHA256SUMS` into the isolated temp directory (cleaned up in `finally`). If GitHub release metadata includes a `sha256:<hex>` `digest` for `SHA256SUMS` itself, verify the downloaded `SHA256SUMS` file against that digest first.
  - Parse UTF-8 lines (ignoring blank lines). Every non-blank line MUST match `^[0-9a-fA-F]{64}[ \t]+[*]?(.+)$` with a valid single-filename or `./<filename>` target (no path traversal `..`, no empty filename). Any malformed line, empty manifest, conflicting duplicate entries for the selected archive, or missing entry for the selected `assetName` MUST fail loudly with an actionable error.
  - Compute SHA-256 of the downloaded archive and verify it matches the `SHA256SUMS` entry (case-insensitive hex). If GitHub release metadata also provides `asset.digest` (`sha256:<hex>`), verify that too; any mismatch fails loudly and leaves no partial/temp files in `<location>`.
- **Safe `.tar.gz` / `.tgz` / `.zip` extraction:**
  - Extract inside the isolated temporary directory (always cleaned up in `finally`).
  - Reject archive entries whose normalized destination path escapes the extraction root (Zip Slip / `..` / absolute paths) or symlinks resolving outside the extraction root, failing loudly before promoting anything.
  - Locate the target executable (`git-semver.exe` on Windows, `git-semver` on Unix) whether at archive root or inside a top-level release directory (`git-semver-<tag>-<target>/git-semver[.exe]`), verify it is a regular file, compute `binarySha256`, atomically promote only the renamed executable and sibling `.meta.json` into `<location>/<owner>__<repo>/<os>_<arch>/`, and leave no `RELEASE_NOTES.md`, `SHA256SUMS`, or temp files behind.

### 4. Repository-Scoped Plain-Text CLI Adaptation (No `--json` Yet)
- Because `boxheed/git-semver` (`v0.2.0`) uses `current --repo <dir>` and `next --repo <dir>` and rejects legacy `PSanetra/git-semver` flags (`latest`, `-w`, `--stable=...`):
  - **Rust CLI mode (default — `boxheed/git-semver` and all non-legacy repositories):**
    - `GitSemverCurrentVersionTask`: `[binary, 'current', '--repo', projectDir]`
    - `GitSemverNextVersionTask`: `[binary, 'next', '--repo', projectDir]`
    - `gitSemver.stable` remains a valid DSL/task input (accepted without error; not passed as `--stable=...` to the Rust CLI).
  - **Legacy CLI mode (only when normalized `repository` equals `PSanetra/git-semver`, case-insensitive):**
    - `GitSemverCurrentVersionTask`: `[binary, 'latest', '-w', projectDir]`
    - `GitSemverNextVersionTask`: `[binary, 'next', '--stable=' + stable, '-w', projectDir]`
- Plain-text stdout (`sout.trim()`) parsing, `GitSemverValueSource` snapshot/dirty computation and sentinel fallbacks (`0.0.0-NO-PROJECT-DIR`, `0.0.0-INSTALL-FAILED`, `0.0.0-LATEST-FAILED`), and `GitSemverTagTask` (`git -C <dir> tag <prefix><next>`) remain unchanged.
- **Gradle 9.9.4 configuration-cache & task inputs:** All tasks (`installSemver`, `installAllSemvers`, `semver`, `nextSemver`, `tagSemver`) and `GitSemverValueSource.Params` preserve `@UntrackedTask` and properly annotated inputs for `repository`, `version`/`toolVersion`, `location`/`semverDir`, `os`, `arch`, `ttl`, `stable`, optional `binary`, and optional `apiBaseUrl`, passing `validatePlugins` with zero errors/warnings.

## Acceptance Criteria
- [x] Running `./scripts/verify.sh` passes end-to-end (Groovy compilation, Spotless formatting, all Spock unit and Gradle TestKit tests, JaCoCo verification, and `validatePlugins`) with exit code `0`, and running `./gradlew test --offline --rerun-tasks` with external HTTP/HTTPS blackholed succeeds with zero external network calls.
- [x] By default (with no `gitSemver.repository` configured), `gitSemver.repository` resolves to `"boxheed/git-semver"` (and `version` to `"latest"`), resolves Rust target-triple archives (`git-semver-<tag>-<target>.tar.gz` on Linux/macOS and `.zip` on Windows, preferring `x86_64-unknown-linux-musl` over `x86_64-unknown-linux-gnu` on `linux/amd64` and falling back to `aarch64-unknown-linux-gnu` on `linux/arm64`), and installs verified executables under `<location>/boxheed__git-semver/<os>_<arch>/git-semver_<version>_<os>_<arch>[.exe]` with sibling `.meta.json` (leaving no `RELEASE_NOTES.md`, `SHA256SUMS`, or temp files in `<location>`).
- [x] `SHA256SUMS` verification succeeds for valid `.tar.gz` (nested `git-semver-<tag>-<target>/git-semver`) and `.zip` (nested `git-semver-<tag>-<target>/git-semver.exe`) archives, and fails loudly (non-zero exit with actionable error and zero files promoted into the cache) when: (a) `SHA256SUMS` is missing on `boxheed/git-semver`, (b) `SHA256SUMS` contains malformed lines, (c) `SHA256SUMS` lacks an entry for the selected archive, (d) the downloaded archive SHA-256 mismatches `SHA256SUMS`, or (e) an archive contains path-traversal (`..`) entries.
- [x] Pre-existing cached binaries under `<location>/psanetra__git-semver/<os>_<arch>/` or flat legacy `<location>/git-semver_*` files are never reused, collided with, or deleted when running with default `boxheed/git-semver`; explicitly overriding `repository` to `PSanetra/git-semver` (via DSL, `-PgitSemver.repository`, or `GIT_SEMVER_REPOSITORY`) continues to resolve legacy `git-semver_<ver>_<os>_<arch>.tgz` releases (falling back to `asset.digest` when `SHA256SUMS` is absent) into `<location>/psanetra__git-semver/<os>_<arch>/` and invokes legacy CLI flags (`latest -w <dir>`, `next --stable=<bool> -w <dir>`).
- [x] For default `boxheed/git-semver` (and local `gitSemver.binary` overrides using the default repository), `semver`, `nextSemver`, `tagSemver`, and `computedVersion` invoke plain-text Rust CLI commands (`current --repo <projectDir>` and `next --repo <projectDir>`, without `--json`, `-w`, or `--stable=...`), accept `gitSemver { stable = false }` without error, and produce the expected clean/ahead/dirty/snapshot versions and Git tags.
- [x] `installAllSemvers` installs all 5 target platforms (`linux/amd64`, `linux/arm64`, `darwin/amd64`, `darwin/arm64`, `windows/amd64`) from a Rust-shaped offline release server (including `.tar.gz` for Unix and `.zip` for Windows with `SHA256SUMS` verification), and `OS.Arch` / `OS.Family` accept `x86_64`, `aarch64`, and `macos` aliases cleanly.
- [x] Consumer Gradle 9.9.4 builds with `--configuration-cache` achieve configuration-cache reuse on repeated runs and invalidate properly when `repository`, `version`, `location`, `binary`, or `apiBaseUrl` changes via DSL, `-P`, or environment variables.
- [x] Existing DSL and task names remain unchanged, `--json` parsing is not introduced, no legacy SemVer/Git classes are deleted, no external Maven dependencies are added, no protected paths are modified, `README.md` documents the new default repository and overrides, and all modified/added source and test files are strictly under 500 lines.

## Verification
- **`./scripts/verify.sh`:** PASS (76s) (commit `84b042a`)
- **`/factory-qa` Verdict:** PASS (model: `gemini-4-hydrogen-high`)
- **`/factory-review` Verdict:** APPROVE (model: `claude-sonnet-5-5-medium`)
