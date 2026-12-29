/* (C) 2024-2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import org.apache.commons.io.FileUtils

public class GitSemverInstallation {

  public static final String GITSEMVER_INSTALL_DIR = '.git-semver'

  static File install(
    String repo,
    String arch,
    String os,
    String version,
    File location,
    String apiBaseUrl = null,
    boolean forceRefresh = false
  ) {
    String canonicalRepo = GitHubClient.normalizeRepository(repo)
    String sourceKey = GitSemverCache.toSourceKey(canonicalRepo)
    OS.Family resolvedOs = OS.getOs(os)
    OS.Arch resolvedArch = OS.getArch(arch)
    if (resolvedOs == null || resolvedArch == null) {
      throw new IllegalArgumentException("Unsupported platform os='${os}', arch='${arch}'")
    }
    if (version != 'latest') {
      GitSemverCache.validateVersionSegment(version)
    }

    File targetDir = GitSemverCache.targetDir(location, canonicalRepo, resolvedOs, resolvedArch)
    List<File> legacyFiles = GitSemverCache.findLegacyFlatBinaries(location)

    try {
      if (version != 'latest' && !forceRefresh) {
        File existing = GitSemverCache.binaryFile(location, canonicalRepo, version, resolvedOs, resolvedArch)
        if (GitSemverCache.verifyCachedBinary(existing, sourceKey, resolvedOs, resolvedArch, version)) {
          return existing
        }
      }

      GitSemverCache.warnLegacyFlatBinariesIfPresent(location, legacyFiles, targetDir)

      def resolved = GitSemverInstallation.resolveArtifact(
        canonicalRepo,
        resolvedArch,
        resolvedOs,
        version,
        apiBaseUrl,
        forceRefresh ? 0L : null
      )
      String resolvedVersion = resolved.version
      File targetBinary = GitSemverCache.binaryFile(location, canonicalRepo, resolvedVersion, resolvedOs, resolvedArch)
      if (!forceRefresh && GitSemverCache.verifyCachedBinary(targetBinary, sourceKey, resolvedOs, resolvedArch, resolvedVersion)) {
        if (version == 'latest') {
          targetBinary.setLastModified(System.currentTimeMillis())
        }
        return targetBinary
      }

      boolean requireSha256Sums = GitSemverReleaseTarget.requiresSha256Sums(canonicalRepo)
      return downloadAndInstall(
        resolved.url as String,
        targetBinary,
        resolvedOs,
        resolvedArch,
        canonicalRepo,
        sourceKey,
        resolvedVersion,
        resolved.assetName as String,
        resolved.assetDigest as String,
        resolved.targetTriple as String,
        resolved.sha256SumsUrl as String,
        resolved.sha256SumsDigest as String,
        requireSha256Sums
      )
    } catch (Exception e) {
      String message = GitSemverCache.buildInstallFailureMessage(
        canonicalRepo,
        version,
        resolvedOs,
        resolvedArch,
        location,
        targetDir,
        legacyFiles,
        e
      )
      throw new RuntimeException(message, e)
    }
  }

  static File downloadAndInstall(
    String url,
    File targetBinary,
    OS.Family os,
    OS.Arch arch = null,
    String canonicalRepo = null,
    String sourceKey = null,
    String version = null,
    String assetName = null,
    String assetDigest = null,
    String targetTriple = null,
    String sha256SumsUrl = null,
    String sha256SumsDigest = null,
    boolean requireSha256Sums = false
  ) {
    if (requireSha256Sums && (sha256SumsUrl == null || sha256SumsUrl.trim().isEmpty())) {
      throw new IOException(
        "Required SHA256SUMS asset is missing from release ${canonicalRepo ?: 'unknown'}@${version ?: 'unknown'}; refusing to install unverified binary"
      )
    }
    OS.Arch effectiveArch = arch ?: OS.getArch('current')
    String effectiveAssetName = assetName ?: extractAssetNameFromUrl(url)
    Path workTempDir = Files.createTempDirectory('git-semver-install-')
    Path stagedBinary = null
    try {
      String archiveFileName = sanitizeArchiveFileName(effectiveAssetName)
      Path normalizedTempDir = workTempDir.normalize()
      Path archivePath = normalizedTempDir.resolve(archiveFileName).normalize()
      if (!archivePath.startsWith(normalizedTempDir)) {
        throw new IOException("Invalid archive file name '${effectiveAssetName}': path escapes temporary directory")
      }
      FileUtils.copyURLToFile(new URL(url), archivePath.toFile(), 120000, 120000)

      String sha256SumsHash = null
      boolean hasSha256Sums = sha256SumsUrl != null && !sha256SumsUrl.trim().isEmpty()
      boolean hasAssetDigest = assetDigest != null && !assetDigest.trim().isEmpty()
      if (hasSha256Sums) {
        Path sha256SumsPath = normalizedTempDir.resolve(GitSemverReleaseTarget.SHA256SUMS_ASSET_NAME)
        FileUtils.copyURLToFile(new URL(sha256SumsUrl), sha256SumsPath.toFile(), 120000, 120000)
        if (sha256SumsDigest != null && !sha256SumsDigest.trim().isEmpty()) {
          GitSemverCache.verifyAssetDigest(sha256SumsPath.toFile(), sha256SumsDigest, GitSemverReleaseTarget.SHA256SUMS_ASSET_NAME)
        }
        String manifestContent = Files.readString(sha256SumsPath, StandardCharsets.UTF_8)
        sha256SumsHash = Sha256SumsVerifier.verifyArchive(
          archivePath.toFile(),
          effectiveAssetName ?: archiveFileName,
          manifestContent
        )
      }
      if (hasAssetDigest) {
        GitSemverCache.verifyAssetDigest(archivePath.toFile(), assetDigest, effectiveAssetName ?: archiveFileName)
      }

      String checksumSource = resolveChecksumSource(hasSha256Sums, hasAssetDigest)
      String effectiveAssetDigest = hasAssetDigest
        ? assetDigest.trim()
        : (sha256SumsHash ? "sha256:${sha256SumsHash}" : null)

      Path extractDir = workTempDir.resolve('extract')
      SafeArchiveExtractor.extract(archivePath, extractDir, archiveFileName)

      String innerName = os == OS.Family.WINDOWS ? 'git-semver.exe' : 'git-semver'
      Path extractedBinary = SafeArchiveExtractor.findExecutable(extractDir, innerName)
      if (extractedBinary == null) {
        throw new IOException("Expected executable '${innerName}' was not found inside downloaded archive '${archiveFileName}'")
      }

      String binarySha256 = GitSemverCache.sha256Hex(extractedBinary.toFile())

      File parentDir = targetBinary.parentFile
      Files.createDirectories(parentDir.toPath())
      stagedBinary = Files.createTempFile(parentDir.toPath(), ".${targetBinary.name}.", '.tmp')
      Files.copy(extractedBinary, stagedBinary, StandardCopyOption.REPLACE_EXISTING)
      stagedBinary.toFile().setExecutable(true)

      GitSemverCache.moveAtomically(stagedBinary, targetBinary.toPath())
      stagedBinary = null
      targetBinary.setExecutable(true)

      if (canonicalRepo && sourceKey && version) {
        Map<String, Object> metadata = GitSemverCache.buildMetadata(
          canonicalRepo,
          sourceKey,
          version,
          os,
          effectiveArch,
          targetBinary.name,
          binarySha256,
          effectiveAssetDigest,
          effectiveAssetName,
          url,
          System.currentTimeMillis(),
          targetTriple,
          checksumSource
        )
        GitSemverCache.writeMetadataAtomically(GitSemverCache.metadataFileFor(targetBinary), metadata)
      }
      return targetBinary
    } finally {
      if (stagedBinary != null) {
        try {
          Files.deleteIfExists(stagedBinary)
        } catch (Exception ignored) {
          // Best-effort cleanup
        }
      }
      GitSemverCache.deleteRecursively(workTempDir)
    }
  }

  private static String resolveChecksumSource(boolean hasSha256Sums, boolean hasAssetDigest) {
    if (hasSha256Sums && hasAssetDigest) {
      return 'SHA256SUMS+github-digest'
    }
    if (hasSha256Sums) {
      return 'SHA256SUMS'
    }
    if (hasAssetDigest) {
      return 'github-digest'
    }
    return 'none'
  }

  private static String extractAssetNameFromUrl(String url) {
    if (!url) {
      return null
    }
    String path = url
    int qIdx = path.indexOf('?')
    if (qIdx >= 0) {
      path = path.substring(0, qIdx)
    }
    int slashIdx = path.lastIndexOf('/')
    return slashIdx >= 0 ? path.substring(slashIdx + 1) : path
  }

  private static String sanitizeArchiveFileName(String rawName) {
    if (rawName == null || rawName.trim().isEmpty()) {
      return 'archive.tgz'
    }
    String name = rawName.trim()
    int lastSlash = Math.max(name.lastIndexOf('/'), name.lastIndexOf('\\'))
    if (lastSlash >= 0) {
      name = name.substring(lastSlash + 1)
    }
    if (!name || name == '.' || name == '..' || name.contains('..')) {
      return 'archive.tgz'
    }
    return name
  }

  static File binary(File location, String version, OS.Family os, OS.Arch arch) {
    return new File(location, GitSemverInstallation.getBinaryName(version, os, arch))
  }

  static String getBinaryName(String version, OS.Family os, OS.Arch arch) {
    String osId = os.id
    String archId = arch.id
    String extension = os == OS.Family.WINDOWS ? '.exe' : ''
    return "git-semver_${version}_${osId}_${archId}${extension}"
  }

  static File resolveCachedBinary(
    File location,
    String repository,
    String version,
    OS.Arch arch,
    OS.Family os,
    long ttl
  ) {
    if (ttl <= 0L || location == null || os == null || arch == null) {
      return null
    }
    String canonicalRepo = GitHubClient.normalizeRepository(repository)
    String sourceKey = GitSemverCache.toSourceKey(canonicalRepo)

    if (version != 'latest') {
      File pinned = GitSemverCache.binaryFile(location, canonicalRepo, version, os, arch)
      if (GitSemverCache.verifyCachedBinary(pinned, sourceKey, os, arch, version)) {
        Loggy.info('Using verified cached git-semver {} for {}@{}', pinned, canonicalRepo, version)
        return pinned
      }
      return null
    }

    File dir = GitSemverCache.targetDir(location, canonicalRepo, os, arch)
    if (!dir.isDirectory()) {
      return null
    }
    File[] candidates = dir.listFiles()
    if (candidates == null) {
      return null
    }
    long now = System.currentTimeMillis()
    File newest = null
    for (File file : candidates) {
      if (!file.isFile()) {
        continue
      }
      if (GitSemverCache.extractVersionFromBinaryName(file.name, os, arch) == null) {
        continue
      }
      if (!GitSemverCache.verifyCachedBinary(file, sourceKey, os, arch, null)) {
        continue
      }
      long timeDiff = now - file.lastModified()
      if (timeDiff < ttl) {
        Loggy.info('{} within ttl of {}', file.name, ttl)
        if (newest == null || newest.lastModified() < file.lastModified()) {
          newest = file
        }
      } else {
        Loggy.info('{} outside ttl of {}', file.name, ttl)
      }
    }
    if (newest == null) {
      Loggy.info('Verified git-semver not found for {} in {}', canonicalRepo, dir)
    } else {
      Loggy.info('Using git-semver {}', newest)
    }
    return newest
  }

  static File resolveTtl(File location, String repository, String version, OS.Arch arch, OS.Family os, long ttl) {
    return resolveCachedBinary(location, repository, version, arch, os, ttl)
  }

  static File resolveTtl(File location, OS.Arch arch, OS.Family os, long ttl) {
    return resolveCachedBinary(location, GitSemverPluginExtension.DEFAULT_REPOSITORY, 'latest', arch, os, ttl)
  }

  static def artifact = Loggy.wrap({ x ->
    x + GitSemverInstallation.resolveArtifact(x.params.repo, x.arch, x.os, x.params.version, x.params.apiBaseUrl, null)
  })

  static Map resolveArtifact(
    String repo,
    OS.Arch arch,
    OS.Family os,
    String version,
    String apiBaseUrl = null,
    Long cacheTtlMs = null
  ) {
    def resolved = GitHubClient.resolve(repo, arch, os, version, apiBaseUrl, cacheTtlMs)
    return [
      url: resolved.url,
      version: resolved.version,
      assetName: resolved.assetName,
      assetDigest: resolved.assetDigest,
      targetTriple: resolved.targetTriple,
      sha256SumsUrl: resolved.sha256SumsUrl,
      sha256SumsDigest: resolved.sha256SumsDigest
    ]
  }

  static def os = Loggy.wrap({ def x ->
    x.os = OS.getOs(x.params.os)
    x.os ? x : null
  })

  static def arch = Loggy.wrap({ def x ->
    x.arch = OS.getArch(x.params.arch)
    x.arch ? x : null
  })

  static void resetCaches() {
    GitHubClient.resetCaches()
  }
}
