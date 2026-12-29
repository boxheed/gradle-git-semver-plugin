/* (C) 2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.util.zip.GZIPInputStream
import org.apache.commons.compress.archivers.tar.TarArchiveEntry
import org.apache.commons.compress.archivers.tar.TarArchiveInputStream
import org.apache.commons.compress.archivers.zip.ZipArchiveEntry
import org.apache.commons.compress.archivers.zip.ZipFile

public class SafeArchiveExtractor {

  static void extract(Path archivePath, Path extractDir, String archiveNameOrUrl) {
    String lower = (archiveNameOrUrl ?: '').toLowerCase(Locale.ROOT)
    int qIdx = lower.indexOf('?')
    if (qIdx >= 0) {
      lower = lower.substring(0, qIdx)
    }
    Files.createDirectories(extractDir)
    if (lower.endsWith('.zip')) {
      extractZip(archivePath, extractDir)
    } else {
      extractTarGz(archivePath, extractDir)
    }
  }

  static Path resolveSafeEntryPath(Path normalizedRoot, String rawEntryName, boolean isDirectory) {
    if (rawEntryName == null || rawEntryName.isEmpty()) {
      throw new IOException('Archive contains an entry with an empty path')
    }
    if (rawEntryName.contains('\0')) {
      throw new IOException("Archive entry '${rawEntryName}' contains a null byte")
    }
    if (rawEntryName.startsWith('/') || rawEntryName.startsWith('\\') || rawEntryName.matches('^[A-Za-z]:.*')) {
      throw new IOException("Archive entry '${rawEntryName}' uses an absolute path")
    }
    String normalizedSeparators = rawEntryName.replace('\\', '/')
    for (String segment : normalizedSeparators.split('/', -1)) {
      if (segment == '..') {
        throw new IOException("Archive entry '${rawEntryName}' contains path traversal")
      }
    }
    Path dest = normalizedRoot.resolve(normalizedSeparators).normalize()
    if (!dest.startsWith(normalizedRoot)) {
      throw new IOException("Archive entry '${rawEntryName}' escapes extraction root")
    }
    if (dest == normalizedRoot) {
      if (isDirectory) {
        return null
      }
      throw new IOException("Archive entry '${rawEntryName}' resolves to extraction root")
    }
    return dest
  }

  static void validateLinkTarget(
    Path normalizedRoot,
    Path entryPath,
    String rawEntryName,
    String linkTarget,
    String linkKind
  ) {
    if (linkTarget == null || linkTarget.trim().isEmpty() || linkTarget.contains('\0')) {
      throw new IOException("Archive entry '${rawEntryName}' is a ${linkKind} with an invalid target")
    }
    if (linkTarget.startsWith('/') || linkTarget.startsWith('\\') || linkTarget.matches('^[A-Za-z]:.*')) {
      throw new IOException("Archive entry '${rawEntryName}' is a ${linkKind} escaping extraction root: '${linkTarget}'")
    }
    Path baseDir = (linkKind == 'hard link') ? normalizedRoot : entryPath.parent
    Path resolved = baseDir.resolve(linkTarget.replace('\\', '/')).normalize()
    if (!resolved.startsWith(normalizedRoot)) {
      throw new IOException("Archive entry '${rawEntryName}' is a ${linkKind} escaping extraction root: '${linkTarget}'")
    }
  }

  private static void extractTarGz(Path archivePath, Path extractDir) {
    Path normalizedRoot = extractDir.toAbsolutePath().normalize()
    Files.newInputStream(archivePath).withCloseable { InputStream fileIn ->
      new BufferedInputStream(fileIn).withCloseable { BufferedInputStream bufIn ->
        new GZIPInputStream(bufIn).withCloseable { GZIPInputStream gzipIn ->
          new TarArchiveInputStream(gzipIn).withCloseable { TarArchiveInputStream tarIn ->
            TarArchiveEntry entry
            while ((entry = tarIn.getNextEntry()) != null) {
              Path dest = resolveSafeEntryPath(normalizedRoot, entry.name, entry.isDirectory())
              if (dest == null) {
                continue
              }
              if (entry.isSymbolicLink()) {
                validateLinkTarget(normalizedRoot, dest, entry.name, entry.linkName, 'symlink')
                continue
              }
              if (entry.isLink()) {
                validateLinkTarget(normalizedRoot, dest, entry.name, entry.linkName, 'hard link')
                continue
              }
              if (entry.isDirectory()) {
                Files.createDirectories(dest)
              } else if (entry.isFile()) {
                if (dest.parent != null) {
                  Files.createDirectories(dest.parent)
                }
                Files.copy(tarIn, dest, StandardCopyOption.REPLACE_EXISTING)
                if ((entry.mode & 0111) != 0) {
                  dest.toFile().setExecutable(true)
                }
              }
            }
          }
        }
      }
    }
  }

  private static void extractZip(Path archivePath, Path extractDir) {
    Path normalizedRoot = extractDir.toAbsolutePath().normalize()
    ZipFile.builder().setFile(archivePath.toFile()).get().withCloseable { ZipFile zipFile ->
      Enumeration<ZipArchiveEntry> entries = zipFile.getEntries()
      while (entries.hasMoreElements()) {
        ZipArchiveEntry entry = entries.nextElement()
        Path dest = resolveSafeEntryPath(normalizedRoot, entry.name, entry.isDirectory())
        if (dest == null) {
          continue
        }
        if (entry.isUnixSymlink()) {
          String target = zipFile.getUnixSymlink(entry)
          validateLinkTarget(normalizedRoot, dest, entry.name, target, 'symlink')
          continue
        }
        if (entry.isDirectory()) {
          Files.createDirectories(dest)
        } else {
          if (dest.parent != null) {
            Files.createDirectories(dest.parent)
          }
          zipFile.getInputStream(entry).withCloseable { InputStream entryIn ->
            Files.copy(entryIn, dest, StandardCopyOption.REPLACE_EXISTING)
          }
          if ((entry.unixMode & 0111) != 0) {
            dest.toFile().setExecutable(true)
          }
        }
      }
    }
  }

  static Path findExecutable(Path extractDir, String innerName) {
    Path normalizedRoot = extractDir.toAbsolutePath().normalize()
    Path direct = normalizedRoot.resolve(innerName).normalize()
    if (direct.startsWith(normalizedRoot) && Files.isRegularFile(direct, LinkOption.NOFOLLOW_LINKS)) {
      return direct
    }
    Files.walk(normalizedRoot).withCloseable { stream ->
      return stream
        .filter { Path p ->
          p.toAbsolutePath().normalize().startsWith(normalizedRoot) &&
            Files.isRegularFile(p, LinkOption.NOFOLLOW_LINKS) &&
            p.fileName.toString() == innerName
        }
        .sorted { Path a, Path b ->
          int cmp = Integer.compare(a.nameCount, b.nameCount)
          cmp != 0 ? cmp : a.toString() <=> b.toString()
        }
        .findFirst()
        .orElse(null)
    }
  }
}
