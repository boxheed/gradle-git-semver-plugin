---
title: >-
    WO-003: Retarget Binary Locator, Verification, and Plain-Text CLI to Rust boxheed/git-semver
category: references
tags: [wo-003, work-order, rust-semver, sha256sums, archive-security, gradle-plugin]
relationships:
  - target: "[[concepts/binary-resolution-and-caching]]"
    type: related_to
  - target: "[[concepts/version-computation-and-tasks]]"
    type: related_to
  - target: "[[concepts/offline-parity-testing]]"
    type: related_to
  - target: "[[references/wo-002-cache-source-migration]]"
    type: extends
sources:
  - "repo:boxheed/gradle-git-semver-plugin#docs/work-orders/WO-003-retarget-rust-semver.md"
  - "repo:boxheed/gradle-git-semver-plugin#docs/adrs/ADR-002-rust-git-semver-release-contract.md"
  - "repo:boxheed/gradle-git-semver-plugin@0766d10ad7968e3f37045e01433f4345d332f51e"
summary: >-
    Summary of merged Work Order WO-003 (commit 0766d10): retargets default repository to Rust boxheed/git-semver with target-triple asset mapping, SHA256SUMS verification, safe extraction, and dual-mode plain-text CLI.
provenance:
  extracted: 0.94
  inferred: 0.06
  ambiguous: 0.0
base_confidence: 0.54
lifecycle: draft
lifecycle_changed: 2026-12-29
tier: supporting
created: 2026-12-29T13:02:12Z
updated: 2026-12-29T13:02:12Z
---

# WO-003: Retarget Binary Locator, Verification, and Plain-Text CLI to Rust `boxheed/git-semver`

- **Work Order:** `docs/work-orders/WO-003-retarget-rust-semver.md`
- **Architecture Decision Record:** `docs/adrs/ADR-002-rust-git-semver-release-contract.md`
- **Merged Commit:** `0766d10ad7968e3f37045e01433f4345d332f51e` on `develop` (verified commit `84b042a`, 24 files changed: `+2310 / -265`)
- **Verification Status (from merge commit `0766d10`):** `./scripts/verify.sh` `PASS` (76s), `/factory-qa` `PASS`, `/factory-review` `APPROVE`.

## Goal & Constraints

WO-003 built on [[references/wo-002-cache-source-migration]]'s source-scoped binary cache to retarget `gradle-git-semver-plugin` from `PSanetra/git-semver` to the zero-dependency Rust `boxheed/git-semver` GitHub Releases while preserving DSL/task compatibility and explicit `PSanetra/git-semver` fallback:

- Retargeted `GitSemverPluginExtension.DEFAULT_REPOSITORY` to `'boxheed/git-semver'` (cache key `boxheed__git-semver`) and updated `README.md` with the new default and `-P` / environment variable overrides.
- Deferred `--json` structured CLI output parsing to **WO-004** and legacy SemVer/Git/task cleanup to **WO-005**, keeping plain-text stdout (`sout.trim()`), `GitRepoStatus`, `GitSemverTagTask`, and all existing `gitSemver` DSL properties and task names intact.
- Added zero new third-party Maven dependencies, relying on JDK `java.nio.file.Files` / `java.util.zip.GZIPInputStream` / `MessageDigest` and existing `commons-compress` (transitive via `jarchivelib`), `commons-io`, `commons-lang3`, and `OkHttpClient`.
- Kept all production and test Groovy files strictly under 500 lines (`SafeArchiveExtractor.groovy` 171 lines, `GitSemverReleaseTarget.groovy` 153 lines, `Sha256SumsVerifier.groovy` 80 lines; the new acceptance shell script `tests/acceptance/wo003_rust_semver_blackbox.sh` is 849 lines).

## Key Deliverables Landed

- **OS/Arch Aliases & Rust Target-Triple Mapping (`OS`, `GitSemverReleaseTarget`, `GitHubClient`):**
  - `OS.Family.findByName` adds `'macos'` (`MAC` / `darwin`) and `OS.Arch.findByName` adds `'x86_64'` (`AMD64` / `amd64`) and `'aarch64'` (`ARM64` / `arm64`).
  - `GitSemverReleaseTarget.selectAsset` resolves `git-semver-<tag>-<target>.<ext>` (and `<target><ext>` suffix fallback) in deterministic priority order per `(OS.Family, OS.Arch)`—preferring `x86_64-unknown-linux-musl` over `-gnu` on `linux/amd64`, falling back to `aarch64-unknown-linux-gnu` on `linux/arm64`, and choosing `.zip` first on Windows—while retaining legacy `<os.id>`/`<arch.id>` matching for `PSanetra/git-semver`. See [[concepts/binary-resolution-and-caching]].
- **`SHA256SUMS` Verification & Safe Archive Extraction (`Sha256SumsVerifier`, `SafeArchiveExtractor`, `GitSemverInstallation`, `GitSemverCache`):**
  - Strictly requires a `SHA256SUMS` asset on `boxheed/git-semver` releases (and verifies it whenever present on any release), checks upstream `sha256:` digest on `SHA256SUMS` when provided, rejects malformed/empty/conflicting manifests and hash mismatches before extraction, and allows non-`boxheed/git-semver` repositories without `SHA256SUMS` to fall back to GitHub `asset.digest`.
  - `SafeArchiveExtractor` unpacks `.zip` and `.tar.gz`/`.tgz` inside the isolated temp directory, rejecting path traversal (`..`, null bytes, absolute/drive paths) and escaping symlinks/hard links, then promotes only the renamed executable (`git-semver` / `git-semver.exe`) and sibling `.meta.json` (recording `targetTriple` and `checksumSource`), discarding `RELEASE_NOTES.md` and `SHA256SUMS`. See [[concepts/binary-resolution-and-caching]].
- **Dual-Mode Plain-Text CLI (`GitSemverCurrentVersionTask`, `GitSemverNextVersionTask`, `GitSemverValueSource`):**
  - Default (`boxheed/git-semver` and non-legacy repositories) invokes `current --repo <projectDir>` and `next --repo <projectDir>`, accepting `gitSemver.stable` on the DSL as a backwards-compatible no-op.
  - Explicit `PSanetra/git-semver` overrides (case-insensitive) retain legacy `latest -w <projectDir>` and `next --stable=<stable> -w <projectDir>` invocations into `<location>/psanetra__git-semver/<os>_<arch>/`. See [[concepts/version-computation-and-tasks]].
- **Offline Rust Parity & Security Test Expansion:**
  - Added `GitSemverRustInstallationSpec` and `Sha256SumsVerifierSpec`, expanded `OfflineTestSupport` and the existing unit/TestKit specs, updated `wo001_plugin_parity_blackbox.sh` and `wo002_source_cache_and_migration.sh` for the new default/fallback split, and added `tests/acceptance/wo003_rust_semver_blackbox.sh`. See [[concepts/offline-parity-testing]].

## Handoff to WO-004

WO-004 can build on the verified `boxheed/git-semver` binary installation and dual-mode CLI seam to adopt structured `--json` output parsing without altering cache isolation or `SHA256SUMS` verification. ^[inferred]

## Open Questions

- How will WO-004 handle `--json` output when `repository` is explicitly overridden to legacy `PSanetra/git-semver`, and what disposition will WO-005 choose for `gitSemver.stable`, `gitSemver.flags`, and `windows/arm64` in `installAllSemvers`? ^[inferred]

## Sources

- `docs/work-orders/WO-003-retarget-rust-semver.md` — Work Order specification, design contract, and acceptance criteria
- `docs/adrs/ADR-002-rust-git-semver-release-contract.md` — Rust release contract, `SHA256SUMS` policy, and dual-mode CLI ADR
- Git merge commit `0766d10ad7968e3f37045e01433f4345d332f51e` (`git show --stat HEAD` / `git diff HEAD~1..HEAD`)
