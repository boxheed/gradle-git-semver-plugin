/* (C) 2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import groovy.json.JsonOutput
import groovy.json.JsonSlurper
import java.nio.charset.StandardCharsets
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.regex.Pattern

public class GitSemverCache {

  public static final int METADATA_SCHEMA_VERSION = 1
  public static final String META_SUFFIX = '.meta.json'

  private static final Pattern SHA256_HEX_PATTERN = Pattern.compile('^[0-9a-f]{64}$')
  private static final Pattern UNSAFE_KEY_CHARS = Pattern.compile('[^a-z0-9._-]')

  static String toSourceKey(String repository) {
    String canonical = GitHubClient.normalizeRepository(repository)
    String[] parts = canonical.toLowerCase(Locale.ROOT).split('/', 2)
    String safeOwner = sanitizeKeySegment(parts[0], repository)
    String safeRepo = sanitizeKeySegment(parts[1], repository)
    return "${safeOwner}__${safeRepo}"
  }

  private static String sanitizeKeySegment(String segment, String original) {
    String sanitized = UNSAFE_KEY_CHARS.matcher(segment).replaceAll('_')
    if (!sanitized || sanitized == '.' || sanitized == '..' || sanitized.contains('..')) {
      throw new IllegalArgumentException("Invalid repository segment in '${original}'")
    }
    return sanitized
  }

  static File resolveLocation(File projectDir, String semverDir) {
    if (semverDir == null || semverDir.trim().isEmpty()) {
      throw new IllegalArgumentException('Cache location must not be blank')
    }
    File candidate = new File(semverDir.trim())
    return (candidate.isAbsolute() || projectDir == null)
      ? candidate
      : new File(projectDir, candidate.path)
  }

  static File targetDir(File location, String repository, OS.Family os, OS.Arch arch) {
    if (location == null) {
      throw new IllegalArgumentException('Cache location must not be null')
    }
    if (os == null || arch == null) {
      throw new IllegalArgumentException('OS family and architecture must not be null')
    }
    return new File(new File(location, toSourceKey(repository)), "${os.id}_${arch.id}")
  }

  static File binaryFile(File location, String repository, String version, OS.Family os, OS.Arch arch) {
    validateVersionSegment(version)
    return new File(targetDir(location, repository, os, arch), GitSemverInstallation.getBinaryName(version, os, arch))
  }

  static void validateVersionSegment(String version) {
    if (version == null || version.trim().isEmpty()) {
      throw new IllegalArgumentException('Version must not be blank')
    }
    if (version.contains('/') || version.contains('\\') || version.contains('..') || version.matches('.*\\s+.*')) {
      throw new IllegalArgumentException("Invalid version '${version}': contains path separator, traversal, or whitespace")
    }
  }

  static File metadataFileFor(File binaryFile) {
    return new File(binaryFile.parentFile, "${binaryFile.name}${META_SUFFIX}")
  }

  static String extractVersionFromBinaryName(String fileName, OS.Family os, OS.Arch arch) {
    if (!fileName || os == null || arch == null) {
      return null
    }
    String prefix = 'git-semver_'
    String ext = os == OS.Family.WINDOWS ? '.exe' : ''
    String suffix = "_${os.id}_${arch.id}${ext}"
    if (!fileName.startsWith(prefix) || !fileName.endsWith(suffix)) {
      return null
    }
    if (fileName.length() <= prefix.length() + suffix.length()) {
      return null
    }
    String version = fileName.substring(prefix.length(), fileName.length() - suffix.length())
    if (!version || version == '.' || version.contains('..') || version.contains('/') || version.contains('\\') || version.matches('.*\\s+.*')) {
      return null
    }
    return version
  }

  static String sha256Hex(File file) {
    MessageDigest digest = MessageDigest.getInstance('SHA-256')
    byte[] buffer = new byte[8192]
    Files.newInputStream(file.toPath()).withCloseable { InputStream input ->
      int read
      while ((read = input.read(buffer)) != -1) {
        digest.update(buffer, 0, read)
      }
    }
    byte[] hash = digest.digest()
    StringBuilder hex = new StringBuilder(hash.length * 2)
    for (byte b : hash) {
      hex.append(String.format(Locale.ROOT, '%02x', b & 0xff))
    }
    return hex.toString()
  }

  static void verifyAssetDigest(File archiveFile, String assetDigest, String assetName) {
    if (assetDigest == null || assetDigest.trim().isEmpty()) {
      return
    }
    String trimmed = assetDigest.trim()
    if (!trimmed.toLowerCase(Locale.ROOT).startsWith('sha256:')) {
      return
    }
    String expected = trimmed.substring('sha256:'.length()).trim().toLowerCase(Locale.ROOT)
    String actual = sha256Hex(archiveFile)
    if (!SHA256_HEX_PATTERN.matcher(expected).matches()) {
      throw new IOException("Invalid upstream SHA-256 digest '${assetDigest}' for asset '${assetName}'")
    }
    if (actual != expected) {
      throw new IOException(
        "Integrity check failed for asset '${assetName}': expected sha256:${expected} but downloaded archive was sha256:${actual}"
      )
    }
  }

  static Map<String, Object> buildMetadata(
    String canonicalRepo,
    String sourceKey,
    String version,
    OS.Family os,
    OS.Arch arch,
    String binaryName,
    String binarySha256,
    String assetDigest,
    String assetName,
    String downloadUrl,
    long installedAt = System.currentTimeMillis(),
    String targetTriple = null,
    String checksumSource = null
  ) {
    Map<String, Object> meta = new LinkedHashMap<>()
    meta.put('schemaVersion', METADATA_SCHEMA_VERSION)
    meta.put('repository', canonicalRepo)
    meta.put('sourceKey', sourceKey)
    meta.put('version', version)
    meta.put('os', os.id)
    meta.put('arch', arch.id)
    meta.put('binaryName', binaryName)
    meta.put('binarySha256', binarySha256)
    meta.put('assetDigest', assetDigest ?: null)
    meta.put('assetName', assetName ?: null)
    meta.put('downloadUrl', downloadUrl ?: null)
    meta.put('installedAt', installedAt)
    meta.put('targetTriple', targetTriple ?: null)
    meta.put('checksumSource', checksumSource ?: null)
    return meta
  }

  static void moveAtomically(Path source, Path target) {
    Path parent = target.parent
    if (parent != null) {
      Files.createDirectories(parent)
    }
    try {
      Files.move(source, target, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
    } catch (AtomicMoveNotSupportedException ignored) {
      Files.move(source, target, StandardCopyOption.REPLACE_EXISTING)
    }
    if (!Files.isRegularFile(target)) {
      throw new IOException("Failed to move file atomically into cache path '${target}'")
    }
  }

  static void writeMetadataAtomically(File metaFile, Map<String, Object> metadata) {
    File parent = metaFile.parentFile
    if (parent != null) {
      Files.createDirectories(parent.toPath())
    }
    String json = JsonOutput.prettyPrint(JsonOutput.toJson(metadata)) + '\n'
    Path tempFile = Files.createTempFile(parent.toPath(), ".${metaFile.name}.", '.tmp')
    try {
      Files.writeString(tempFile, json, StandardCharsets.UTF_8)
      moveAtomically(tempFile, metaFile.toPath())
    } finally {
      Files.deleteIfExists(tempFile)
    }
  }

  static boolean verifyCachedBinary(
    File binaryFile,
    String expectedSourceKey,
    OS.Family expectedOs,
    OS.Arch expectedArch,
    String expectedPinnedVersion = null
  ) {
    if (binaryFile == null || !binaryFile.isFile()) {
      return false
    }
    String extractedVersion = extractVersionFromBinaryName(binaryFile.name, expectedOs, expectedArch)
    if (extractedVersion == null) {
      Loggy.warn('Ignoring cached file {} because its name does not match expected platform {}/{}', binaryFile, expectedOs?.id, expectedArch?.id)
      return false
    }
    if (expectedPinnedVersion != null && extractedVersion != expectedPinnedVersion) {
      return false
    }
    File metaFile = metadataFileFor(binaryFile)
    if (!metaFile.isFile()) {
      Loggy.warn('Ignoring cached binary {} because sibling metadata {} is missing; it will be re-fetched.', binaryFile, metaFile.name)
      return false
    }
    Object parsed
    try {
      parsed = new JsonSlurper().parseText(Files.readString(metaFile.toPath(), StandardCharsets.UTF_8))
    } catch (Exception e) {
      Loggy.warn('Ignoring cached binary {} because metadata {} could not be parsed ({}); it will be re-fetched.', binaryFile, metaFile.name, e.message)
      return false
    }
    if (!(parsed instanceof Map)) {
      Loggy.warn('Ignoring cached binary {} because metadata {} is not a JSON object; it will be re-fetched.', binaryFile, metaFile.name)
      return false
    }
    Map meta = parsed as Map
    def schema = meta.get('schemaVersion')
    boolean validSchema = (schema instanceof Number) && ((Number) schema).intValue() == METADATA_SCHEMA_VERSION
    if (!validSchema) {
      Loggy.warn('Ignoring cached binary {} due to unsupported metadata schemaVersion {}; it will be re-fetched.', binaryFile, schema)
      return false
    }
    if (meta.get('sourceKey') != expectedSourceKey || meta.get('os') != expectedOs.id || meta.get('arch') != expectedArch.id || meta.get('binaryName') != binaryFile.name || meta.get('version') != extractedVersion) {
      Loggy.warn('Ignoring cached binary {} because metadata {} does not match expected source/platform/version; it will be re-fetched.', binaryFile, metaFile.name)
      return false
    }
    if (expectedPinnedVersion != null && meta.get('version') != expectedPinnedVersion) {
      return false
    }
    def expectedSha = meta.get('binarySha256')
    if (!(expectedSha instanceof String) || !SHA256_HEX_PATTERN.matcher(expectedSha as String).matches()) {
      Loggy.warn('Ignoring cached binary {} because metadata {} has an invalid binarySha256; it will be re-fetched.', binaryFile, metaFile.name)
      return false
    }
    String actualSha
    try {
      actualSha = sha256Hex(binaryFile)
    } catch (Exception e) {
      Loggy.warn('Ignoring cached binary {} because SHA-256 verification failed ({}); it will be re-fetched.', binaryFile, e.message)
      return false
    }
    if (actualSha != expectedSha) {
      Loggy.warn('Ignoring tampered/corrupted cached binary {}: expected sha256 {} but found {}; it will be re-fetched.', binaryFile, expectedSha, actualSha)
      return false
    }
    return true
  }

  static List<File> findLegacyFlatBinaries(File location) {
    if (location == null || !location.isDirectory()) {
      return []
    }
    File[] files = location.listFiles()
    if (files == null) {
      return []
    }
    return files
      .findAll { File f -> f.isFile() && f.name.startsWith('git-semver_') }
      .sort { File f -> f.name }
  }

  static void warnLegacyFlatBinariesIfPresent(File location, List<File> legacyFiles, File targetDir) {
    if (!legacyFiles) {
      return
    }
    String names = legacyFiles*.name.join(', ')
    Loggy.warn(
      'Ignoring legacy flat git-semver cache file(s) in {}: [{}]. Their upstream source and integrity are unverified. Using source-scoped cache directory {} instead; legacy files will not be deleted and may be removed manually if desired.',
      location,
      names,
      targetDir
    )
  }

  static String buildInstallFailureMessage(
    String canonicalRepo,
    String version,
    OS.Family os,
    OS.Arch arch,
    File location,
    File targetDir,
    List<File> legacyFiles,
    Throwable cause
  ) {
    String base = "Unable to install git-semver (${canonicalRepo}@${version}, ${os?.id}/${arch?.id}) into ${targetDir}"
    String detail = cause?.message ? ": ${cause.message}" : ''
    if (legacyFiles) {
      String names = legacyFiles*.name.join(', ')
      return "${base}${detail}. Legacy flat cache entries in ${location} ([${names}]) were not reused because their upstream source/integrity is unverified. To remediate: connect to the release endpoint, populate the source-scoped cache at ${targetDir}, or set a local executable via gitSemver.binary / -PgitSemver.binary / GIT_SEMVER_BINARY."
    }
    return "${base}${detail}. Connect to the release endpoint, populate ${targetDir}, or set a local executable via gitSemver.binary / -PgitSemver.binary / GIT_SEMVER_BINARY."
  }

  static File validateOverrideBinary(File projectDir, File binaryOverride) {
    if (binaryOverride == null) {
      return null
    }
    File resolved = binaryOverride.isAbsolute() || projectDir == null
      ? binaryOverride
      : new File(projectDir, binaryOverride.path)
    if (!resolved.exists()) {
      throw new IllegalArgumentException("Configured gitSemver.binary does not exist: ${resolved.absolutePath}")
    }
    if (!resolved.isFile()) {
      throw new IllegalArgumentException("Configured gitSemver.binary is not a regular file: ${resolved.absolutePath}")
    }
    if (!resolved.canExecute()) {
      throw new IllegalArgumentException("Configured gitSemver.binary is not executable: ${resolved.absolutePath}")
    }
    return resolved
  }

  static void deleteRecursively(Path dir) {
    if (dir == null || !Files.exists(dir)) {
      return
    }
    try {
      Files.walk(dir).withCloseable { stream ->
        stream.sorted(Comparator.reverseOrder()).forEach { Path p ->
          try {
            Files.deleteIfExists(p)
          } catch (Exception ignored) {
            // Best-effort cleanup of temp directory
          }
        }
      }
    } catch (Exception ignored) {
      // Best-effort cleanup of temp directory
    }
  }
}
