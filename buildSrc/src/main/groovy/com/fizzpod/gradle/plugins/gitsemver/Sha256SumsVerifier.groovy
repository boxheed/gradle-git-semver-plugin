/* (C) 2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import java.util.regex.Matcher
import java.util.regex.Pattern

public class Sha256SumsVerifier {

  private static final Pattern LINE_PATTERN = Pattern.compile('^([0-9a-fA-F]{64})[ \\t]+[*]?(.+)$')

  static Map<String, String> parse(String manifestContent) {
    if (manifestContent == null) {
      throw new IOException('SHA256SUMS manifest is empty')
    }
    Map<String, String> entries = new LinkedHashMap<>()
    String[] lines = manifestContent.split('\\r?\\n', -1)
    int nonBlankCount = 0
    for (int i = 0; i < lines.length; i++) {
      String line = lines[i]
      if (line.trim().isEmpty()) {
        continue
      }
      nonBlankCount++
      int lineNumber = i + 1
      Matcher matcher = LINE_PATTERN.matcher(line)
      if (!matcher.matches()) {
        throw new IOException("Malformed SHA256SUMS line ${lineNumber}: '${line}'")
      }
      String hash = matcher.group(1).toLowerCase(Locale.ROOT)
      String rawTarget = matcher.group(2)
      if (rawTarget.trim().isEmpty() || rawTarget != rawTarget.trim()) {
        throw new IOException("Malformed SHA256SUMS line ${lineNumber}: invalid filename '${rawTarget}'")
      }
      String target = stripLeadingDotSlash(rawTarget)
      if (!isValidTargetFileName(target)) {
        throw new IOException("Malformed SHA256SUMS line ${lineNumber}: unsafe or invalid filename '${rawTarget}'")
      }
      String previous = entries.get(target)
      if (previous != null && previous != hash) {
        throw new IOException("Conflicting duplicate SHA256SUMS entries for '${target}'")
      }
      entries.put(target, hash)
    }
    if (nonBlankCount == 0) {
      throw new IOException('SHA256SUMS manifest is empty')
    }
    return entries
  }

  static String verifyArchive(File archiveFile, String assetName, String manifestContent) {
    Map<String, String> entries = parse(manifestContent)
    String normalizedAssetName = stripLeadingDotSlash(assetName ?: '')
    String expected = entries.get(normalizedAssetName)
    if (expected == null) {
      throw new IOException("SHA256SUMS manifest does not contain an entry for archive '${assetName}'")
    }
    String actual = GitSemverCache.sha256Hex(archiveFile)
    if (actual != expected) {
      throw new IOException(
        "SHA256SUMS integrity check failed for asset '${assetName}': expected sha256:${expected} but downloaded archive was sha256:${actual}"
      )
    }
    return expected
  }

  private static String stripLeadingDotSlash(String name) {
    return name.startsWith('./') ? name.substring(2) : name
  }

  private static boolean isValidTargetFileName(String target) {
    if (!target || target == '.' || target == '..') {
      return false
    }
    if (target.contains('..') || target.contains('/') || target.contains('\\') || target.contains('\0')) {
      return false
    }
    return true
  }
}
