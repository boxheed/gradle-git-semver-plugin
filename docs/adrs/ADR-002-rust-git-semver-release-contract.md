# ADR-002: Rust `boxheed/git-semver` Release Contract, `SHA256SUMS` Verification, and Dual-Mode Plain-Text CLI

- **Status:** Proposed
- **Date:** 2026-12-29
- **Related Work Order:** [WO-003](../work-orders/WO-003-retarget-rust-semver.md)
- **Extends:** [ADR-001](./ADR-001-source-scoped-binary-cache.md)

## Context

With source-scoped binary caching, SHA-256 verification, non-destructive legacy migration, and configuration-cache-safe overrides established in [ADR-001](./ADR-001-source-scoped-binary-cache.md) (WO-002), `gradle-git-semver-plugin` is ready to retarget its default upstream binary source from `PSanetra/git-semver` to the zero-dependency Rust rewrite at `boxheed/git-semver`.

Inspecting `boxheed/git-semver` release `v0.2.0` revealed three structural differences from legacy `PSanetra/git-semver` releases:

1. **Archive naming & layout:** Rust releases publish `git-semver-<tag>-<target>.tar.gz` (Unix) and `git-semver-<tag>-<target>.zip` (Windows), where `<target>` is a Rust target triple (`x86_64-unknown-linux-musl`, `x86_64-unknown-linux-gnu`, `aarch64-unknown-linux-gnu`, `x86_64-apple-darwin`, `aarch64-apple-darwin`, `x86_64-pc-windows-msvc`). Each archive unpacks a nested `git-semver-<tag>-<target>/` directory containing `git-semver` (or `git-semver.exe`) alongside `RELEASE_NOTES.md`.
2. **Integrity manifest:** Rust releases publish a `SHA256SUMS` asset containing `<64-hex>  <archive-filename>` lines for all platform archives (in addition to GitHub's per-asset `digest` field).
3. **CLI contract:** `boxheed/git-semver` `v0.2.0` accepts `current --repo <path>` and `next --repo <path>` (plus `--json`, deferred to WO-004) and rejects legacy `PSanetra/git-semver` arguments (`latest`, `-w`, `--stable=...`) with a non-zero exit code.

## Decision

1. **Default Upstream Source & Target-Triple Resolution:**
   - Retarget `GitSemverPluginExtension.DEFAULT_REPOSITORY` to `boxheed/git-semver` (cache key `boxheed__git-semver`), keeping `DEFAULT_TOOL_VERSION = 'latest'`.
   - Map `(OS.Family, OS.Arch)` to ordered Rust target triples:
     - `linux/amd64`: `x86_64-unknown-linux-musl` → `x86_64-unknown-linux-gnu` (`.tar.gz`/`.tgz`)
     - `linux/arm64`: `aarch64-unknown-linux-musl` → `aarch64-unknown-linux-gnu` (`.tar.gz`/`.tgz`)
     - `darwin/amd64`: `x86_64-apple-darwin` (`.tar.gz`/`.tgz`)
     - `darwin/arm64`: `aarch64-apple-darwin` (`.tar.gz`/`.tgz`)
     - `windows/amd64`: `x86_64-pc-windows-msvc` → `x86_64-pc-windows-gnu` (`.zip`, fallback `.tar.gz`/`.tgz`)
     - `windows/arm64`: `aarch64-pc-windows-msvc` (`.zip`, fallback `.tar.gz`/`.tgz`)
   - Prefer `-musl` over `-gnu` on Linux when both are present so `linux/amd64` resolves to a static binary compatible with both glibc and Alpine/musl environments, while falling back cleanly to `-gnu` (e.g., `aarch64-unknown-linux-gnu`).
   - Retain legacy `<os.id>`/`<arch.id>` substring asset matching as a fallback when no Rust target-triple asset matches, allowing explicit `repository = 'PSanetra/git-semver'` overrides to continue functioning.

2. **Strict `SHA256SUMS` Verification & Safe Extraction:**
   - Require a valid `SHA256SUMS` release asset for `boxheed/git-semver` and enforce verification whenever `SHA256SUMS` is present on any release.
   - Fail loudly without installing any file on missing `SHA256SUMS` (for `boxheed/git-semver`), malformed manifest lines, missing/conflicting archive entries, SHA-256 mismatch against either `SHA256SUMS` or GitHub `asset.digest`, or archive path-traversal/symlink escape entries.
   - Allow non-`boxheed/git-semver` repositories without a `SHA256SUMS` asset (such as explicit `PSanetra/git-semver` overrides) to fall back to GitHub `asset.digest` verification.
   - Promote only the extracted executable and sibling `.meta.json` (keeping `schemaVersion: 1` with optional provenance fields) atomically into `<location>/<owner>__<repo>/<os>_<arch>/`, discarding `RELEASE_NOTES.md`, `SHA256SUMS`, and temp directories in `finally`.

3. **Repository-Scoped Plain-Text CLI Compatibility (Pre-WO-004):**
   - Invoke Rust plain-text CLI (`current --repo <projectDir>` and `next --repo <projectDir>`) for `boxheed/git-semver` and all non-legacy sources, retaining `gitSemver.stable` on the DSL as a backwards-compatible no-op for Rust.
   - Invoke legacy CLI (`latest -w <projectDir>` and `next --stable=<bool> -w <projectDir>`) only when the normalized `repository` equals `PSanetra/git-semver`.
   - Defer `--json` structured output parsing to WO-004 and legacy Git/SemVer cleanup to WO-005.

## Consequences

- **Positive:**
  - Consumer builds and the plugin's own self-applied `build.gradle` seamlessly switch to verified Rust `boxheed/git-semver` binaries without colliding with pre-existing `psanetra__git-semver` or legacy flat caches.
  - Static `x86_64-unknown-linux-musl` preference avoids glibc version/Alpine compatibility pitfalls in CI containers.
  - Teams needing a temporary escape hatch can pin `repository = 'PSanetra/git-semver'` (via DSL, `-P`, or env var) and retain end-to-end download and CLI compatibility.
- **Trade-offs:**
  - `gitSemver.stable` is accepted without error but has no effect when executing `boxheed/git-semver` `v0.2.0` (which does not expose a `--stable` flag); structured `--json` and any future CLI flags will be addressed in WO-004.
  - Existing acceptance tests (`tests/acceptance/wo001_plugin_parity_blackbox.sh` and `tests/acceptance/wo002_source_cache_and_migration.sh`) assert `PSanetra/git-semver` as the default repository and legacy CLI flags; they must be updated in `/factory-qa` to align with WO-003.
