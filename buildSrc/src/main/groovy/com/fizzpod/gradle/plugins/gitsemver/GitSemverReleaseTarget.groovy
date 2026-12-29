/* (C) 2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

public class GitSemverReleaseTarget {

  public static final String RUST_REPOSITORY = 'boxheed/git-semver'
  public static final String LEGACY_REPOSITORY = 'PSanetra/git-semver'
  public static final String SHA256SUMS_ASSET_NAME = 'SHA256SUMS'
  public static final List<String> NON_BINARY_SUFFIXES = [
    '.sha256',
    '.sha512',
    '.sig',
    '.asc',
    '.txt',
    '.json'
  ]

  static boolean isRustRepository(String repository) {
    String normalized = tryNormalizeRepository(repository)
    return normalized != null && normalized.equalsIgnoreCase(RUST_REPOSITORY)
  }

  static boolean isLegacyRepository(String repository) {
    String normalized = tryNormalizeRepository(repository)
    return normalized != null && normalized.equalsIgnoreCase(LEGACY_REPOSITORY)
  }

  static boolean requiresSha256Sums(String repository) {
    return isRustRepository(repository)
  }

  private static String tryNormalizeRepository(String repository) {
    if (repository == null || repository.trim().isEmpty()) {
      return null
    }
    try {
      return GitHubClient.normalizeRepository(repository)
    } catch (IllegalArgumentException ignored) {
      return null
    }
  }

  static boolean isSidecarAsset(String assetName) {
    if (assetName == null || assetName.trim().isEmpty()) {
      return true
    }
    if (assetName == SHA256SUMS_ASSET_NAME) {
      return true
    }
    String lower = assetName.toLowerCase(Locale.ROOT)
    return NON_BINARY_SUFFIXES.any { String suffix -> lower.endsWith(suffix) }
  }

  static List<String> targetTriplesFor(OS.Family os, OS.Arch arch) {
    if (os == null || arch == null) {
      return []
    }
    if (os == OS.Family.LINUX && arch == OS.Arch.AMD64) {
      return ['x86_64-unknown-linux-musl', 'x86_64-unknown-linux-gnu']
    }
    if (os == OS.Family.LINUX && arch == OS.Arch.ARM64) {
      return ['aarch64-unknown-linux-musl', 'aarch64-unknown-linux-gnu']
    }
    if (os == OS.Family.MAC && arch == OS.Arch.AMD64) {
      return ['x86_64-apple-darwin']
    }
    if (os == OS.Family.MAC && arch == OS.Arch.ARM64) {
      return ['aarch64-apple-darwin']
    }
    if (os == OS.Family.WINDOWS && arch == OS.Arch.AMD64) {
      return ['x86_64-pc-windows-msvc', 'x86_64-pc-windows-gnu']
    }
    if (os == OS.Family.WINDOWS && arch == OS.Arch.ARM64) {
      return ['aarch64-pc-windows-msvc']
    }
    return []
  }

  static List<String> archiveExtensionsFor(OS.Family os) {
    if (os == OS.Family.WINDOWS) {
      return ['.zip', '.tar.gz', '.tgz']
    }
    if (os == OS.Family.LINUX || os == OS.Family.MAC) {
      return ['.tar.gz', '.tgz']
    }
    return []
  }

  static Map<String, Object> selectAsset(def release, OS.Family os, OS.Arch arch) {
    if (release?.assets == null || os == null || arch == null) {
      return null
    }
    List candidates = release.assets.findAll { asset ->
      asset?.name instanceof String && !isSidecarAsset(asset.name as String)
    }
    if (candidates.isEmpty()) {
      return null
    }

    List<String> triples = targetTriplesFor(os, arch)
    List<String> extensions = archiveExtensionsFor(os)
    String tagName = (release.tag_name instanceof String) ? (release.tag_name as String).trim() : ''

    // Pass 1: exact Rust release asset name git-semver-<tag>-<target><ext>
    if (tagName) {
      for (String target : triples) {
        for (String ext : extensions) {
          String expected = "git-semver-${tagName}-${target}${ext}"
          def exact = candidates.find { asset -> asset.name == expected }
          if (exact == null) {
            exact = candidates.find { asset -> (asset.name as String).equalsIgnoreCase(expected) }
          }
          if (exact != null) {
            return [asset: exact, targetTriple: target]
          }
        }
      }
    }

    // Pass 2: Rust target-triple suffix match on non-sidecar archives
    for (String target : triples) {
      for (String ext : extensions) {
        String suffix = "${target}${ext}".toLowerCase(Locale.ROOT)
        def bySuffix = candidates.find { asset ->
          (asset.name as String).toLowerCase(Locale.ROOT).endsWith(suffix)
        }
        if (bySuffix != null) {
          return [asset: bySuffix, targetTriple: target]
        }
      }
    }

    // Pass 3: legacy <os.id>_<arch.id> fallback (e.g., PSanetra/git-semver)
    def legacy = candidates.find { asset ->
      String name = asset.name as String
      name.contains(os.id) && name.contains(arch.id)
    }
    if (legacy != null) {
      return [asset: legacy, targetTriple: null]
    }
    return null
  }

  static def findSha256SumsAsset(def release) {
    if (release?.assets == null) {
      return null
    }
    return release.assets.find { asset ->
      asset?.name == SHA256SUMS_ASSET_NAME
    }
  }
}
