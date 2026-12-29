/* (C) 2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import groovy.json.JsonException
import groovy.json.JsonParserType
import groovy.json.JsonSlurper

/**
 * Strict RFC 8259 JSON parser and schema validator for {@code boxheed/git-semver --json} output.
 */
public final class GitSemverJsonParser {

  public static final Set<String> VALID_BUMPS =
    Collections.unmodifiableSet(new LinkedHashSet<>(['major', 'minor', 'patch']))

  public static final Set<String> VALID_TAG_KINDS =
    Collections.unmodifiableSet(new LinkedHashSet<>(['annotated', 'lightweight']))

  private GitSemverJsonParser() {
  }

  static final class CurrentResult {
    final String version

    CurrentResult(String version) {
      this.version = version
    }

    @Override
    boolean equals(Object o) {
      if (this.is(o)) {
        return true
      }
      if (!(o instanceof CurrentResult)) {
        return false
      }
      return Objects.equals(this.version, ((CurrentResult) o).version)
    }

    @Override
    int hashCode() {
      return Objects.hashCode(this.version)
    }

    @Override
    String toString() {
      return "CurrentResult(version=${version})"
    }
  }

  static final class NextResult {
    final String current
    final String next
    final String bump

    NextResult(String current, String next, String bump) {
      this.current = current
      this.next = next
      this.bump = bump
    }

    @Override
    boolean equals(Object o) {
      if (this.is(o)) {
        return true
      }
      if (!(o instanceof NextResult)) {
        return false
      }
      NextResult other = (NextResult) o
      return Objects.equals(this.current, other.current) &&
        Objects.equals(this.next, other.next) &&
        Objects.equals(this.bump, other.bump)
    }

    @Override
    int hashCode() {
      return Objects.hash(this.current, this.next, this.bump)
    }

    @Override
    String toString() {
      return "NextResult(current=${current}, next=${next}, bump=${bump})"
    }
  }

  static final class TagResult {
    final String tag
    final String version
    final boolean dryRun
    final String kind

    TagResult(String tag, String version, boolean dryRun, String kind) {
      this.tag = tag
      this.version = version
      this.dryRun = dryRun
      this.kind = kind
    }

    @Override
    boolean equals(Object o) {
      if (this.is(o)) {
        return true
      }
      if (!(o instanceof TagResult)) {
        return false
      }
      TagResult other = (TagResult) o
      return this.dryRun == other.dryRun &&
        Objects.equals(this.tag, other.tag) &&
        Objects.equals(this.version, other.version) &&
        Objects.equals(this.kind, other.kind)
    }

    @Override
    int hashCode() {
      return Objects.hash(this.tag, this.version, this.dryRun, this.kind)
    }

    @Override
    String toString() {
      return "TagResult(tag=${tag}, version=${version}, dryRun=${dryRun}, kind=${kind})"
    }
  }

  static CurrentResult parseCurrent(String stdout) {
    Map<?, ?> map = parseObject(stdout, 'current')
    String version = requireNonBlankString(map, 'version', 'current')
    return new CurrentResult(version)
  }

  static NextResult parseNext(String stdout) {
    Map<?, ?> map = parseObject(stdout, 'next')
    String current = requireNonBlankString(map, 'current', 'next')
    String next = requireNonBlankString(map, 'next', 'next')
    if (!map.containsKey('bump')) {
      throw new IllegalArgumentException("Missing required field 'bump' in git-semver next --json output")
    }
    Object rawBump = map.get('bump')
    String bump = null
    if (rawBump != null) {
      if (!(rawBump instanceof String)) {
        throw new IllegalArgumentException(
          "Field 'bump' in git-semver next --json output must be a string or null, got ${typeName(rawBump)}"
        )
      }
      String bumpStr = (String) rawBump
      if (!VALID_BUMPS.contains(bumpStr)) {
        throw new IllegalArgumentException(
          "Invalid 'bump' value '${bumpStr}' in git-semver next --json output; expected one of ${VALID_BUMPS} or null"
        )
      }
      bump = bumpStr
    }
    return new NextResult(current, next, bump)
  }

  static TagResult parseTag(String stdout) {
    Map<?, ?> map = parseObject(stdout, 'tag')
    String tag = requireNonBlankString(map, 'tag', 'tag')
    String version = requireNonBlankString(map, 'version', 'tag')
    if (!map.containsKey('dry_run')) {
      throw new IllegalArgumentException("Missing required field 'dry_run' in git-semver tag --json output")
    }
    Object rawDryRun = map.get('dry_run')
    if (!(rawDryRun instanceof Boolean)) {
      throw new IllegalArgumentException(
        "Field 'dry_run' in git-semver tag --json output must be a boolean, got ${typeName(rawDryRun)}"
      )
    }
    if (!map.containsKey('kind')) {
      throw new IllegalArgumentException("Missing required field 'kind' in git-semver tag --json output")
    }
    Object rawKind = map.get('kind')
    if (!(rawKind instanceof String)) {
      throw new IllegalArgumentException(
        "Field 'kind' in git-semver tag --json output must be a string, got ${typeName(rawKind)}"
      )
    }
    String kind = (String) rawKind
    if (!VALID_TAG_KINDS.contains(kind)) {
      throw new IllegalArgumentException(
        "Invalid 'kind' value '${kind}' in git-semver tag --json output; expected one of ${VALID_TAG_KINDS}"
      )
    }
    return new TagResult(tag, version, (Boolean) rawDryRun, kind)
  }

  private static Map<?, ?> parseObject(String stdout, String command) {
    if (stdout == null || stdout.trim().isEmpty()) {
      throw new IllegalArgumentException("git-semver ${command} --json produced empty stdout")
    }
    String trimmed = stdout.trim()
    ensureNoTrailingTokensAfterObject(trimmed, command)

    Object parsed
    try {
      parsed = new JsonSlurper(type: JsonParserType.CHAR_BUFFER).parseText(trimmed)
    } catch (JsonException | IllegalArgumentException e) {
      throw new IllegalArgumentException("Invalid JSON from git-semver ${command} --json: ${e.message}", e)
    }
    if (!(parsed instanceof Map)) {
      throw new IllegalArgumentException(
        "Expected JSON object from git-semver ${command} --json, got ${typeName(parsed)}"
      )
    }
    return (Map<?, ?>) parsed
  }

  private static void ensureNoTrailingTokensAfterObject(String trimmed, String command) {
    if (!trimmed.startsWith('{')) {
      return
    }
    int depth = 0
    boolean inString = false
    boolean escaped = false
    int endIdx = -1
    for (int i = 0; i < trimmed.length(); i++) {
      char c = trimmed.charAt(i)
      if (inString) {
        if (escaped) {
          escaped = false
        } else if (c == ('\\' as char)) {
          escaped = true
        } else if (c == ('"' as char)) {
          inString = false
        }
      } else {
        if (c == ('"' as char)) {
          inString = true
        } else if (c == ('{' as char)) {
          depth++
        } else if (c == ('}' as char)) {
          depth--
          if (depth == 0) {
            endIdx = i
            break
          }
        }
      }
    }
    if (endIdx >= 0 && endIdx < trimmed.length() - 1) {
      throw new IllegalArgumentException(
        "Invalid JSON from git-semver ${command} --json: unexpected trailing content after root object"
      )
    }
  }

  private static String requireNonBlankString(Map<?, ?> map, String field, String command) {
    if (!map.containsKey(field)) {
      throw new IllegalArgumentException("Missing required field '${field}' in git-semver ${command} --json output")
    }
    Object value = map.get(field)
    if (!(value instanceof String)) {
      throw new IllegalArgumentException(
        "Field '${field}' in git-semver ${command} --json output must be a string, got ${typeName(value)}"
      )
    }
    String str = (String) value
    if (str.trim().isEmpty()) {
      throw new IllegalArgumentException("Field '${field}' in git-semver ${command} --json output must not be blank")
    }
    return str
  }

  private static String typeName(Object value) {
    return value == null ? 'null' : value.getClass().getSimpleName()
  }
}
