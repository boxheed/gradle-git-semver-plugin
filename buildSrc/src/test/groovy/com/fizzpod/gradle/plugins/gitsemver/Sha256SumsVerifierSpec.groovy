/* (C) 2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.Path
import spock.lang.Specification
import spock.lang.TempDir
import spock.lang.Unroll

class Sha256SumsVerifierSpec extends Specification {

  @TempDir
  Path workDir

  def "parse accepts valid two-space, tab, binary star, dot-slash, uppercase hex, blank lines, and CRLF"() {
    given:
    String h1 = 'A' * 64
    String h2 = 'b' * 64
    String h3 = 'c' * 64
    String manifest = "\r\n${h1}  git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz\r\n" +
      "\t \r\n" +
      "${h2}\t*./git-semver-v0.2.0-x86_64-pc-windows-msvc.zip\r\n" +
      "${h3}  git-semver-v0.2.0-aarch64-apple-darwin.tar.gz\r\n"

    when:
    Map<String, String> parsed = Sha256SumsVerifier.parse(manifest)

    then:
    parsed.size() == 3
    parsed['git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz'] == h1.toLowerCase(Locale.ROOT)
    parsed['git-semver-v0.2.0-x86_64-pc-windows-msvc.zip'] == h2
    parsed['git-semver-v0.2.0-aarch64-apple-darwin.tar.gz'] == h3
  }

  @Unroll
  def "parse rejects empty or malformed manifest: #label"() {
    when:
    Sha256SumsVerifier.parse(manifest)

    then:
    thrown(IOException)

    where:
    label                  | manifest
    'null'                 | null
    'blank'                | '   \n\t\n'
    'short hash'           | "${'a' * 63}  file.tar.gz"
    'non-hex hash'         | "${'g' * 64}  file.tar.gz"
    'no separator'         | "${'a' * 64}file.tar.gz"
    'trailing space'       | "${'a' * 64}  file.tar.gz "
    'dot-dot traversal'    | "${'a' * 64}  ../evil.tar.gz"
    'subdirectory path'    | "${'a' * 64}  sub/file.tar.gz"
    'absolute path'        | "${'a' * 64}  /etc/passwd"
    'backslash path'       | "${'a' * 64}  dir\\file.zip"
    'dot target'           | "${'a' * 64}  ."
    'whitespace target'    | "${'a' * 64}     "
    'conflicting dupes'    | "${'a' * 64}  file.tar.gz\n${'b' * 64}  file.tar.gz"
  }

  def "parse allows identical duplicate entries and verifyArchive checks missing and mismatched hashes"() {
    given:
    File archive = workDir.resolve('pkg.tar.gz').toFile()
    archive.bytes = 'archive-bytes'.getBytes(StandardCharsets.UTF_8)
    String realHash = OfflineTestSupport.sha256Hex(archive.bytes)
    String validManifest = "${realHash}  pkg.tar.gz\n${realHash}  ./pkg.tar.gz\n"

    expect:
    Sha256SumsVerifier.verifyArchive(archive, 'pkg.tar.gz', validManifest) == realHash

    when:
    Sha256SumsVerifier.verifyArchive(archive, 'other.tar.gz', validManifest)

    then:
    IOException missingEx = thrown()
    missingEx.message.contains('does not contain an entry')

    when:
    Sha256SumsVerifier.verifyArchive(archive, 'pkg.tar.gz', "${'0' * 64}  pkg.tar.gz\n")

    then:
    IOException mismatchEx = thrown()
    mismatchEx.message.contains('SHA256SUMS integrity check failed')
  }

  def "SafeArchiveExtractor extracts nested and flat tar.gz and zip archives safely"() {
    given:
    byte[] tgzBytes = OfflineTestSupport.createRustArchiveBytes(
      workDir, 'v0.2.0', 'x86_64-unknown-linux-musl', '.tar.gz', '#!/bin/sh\necho ok\n'
    )
    byte[] zipBytes = OfflineTestSupport.createRustArchiveBytes(
      workDir, 'v0.2.0', 'x86_64-pc-windows-msvc', '.zip', 'win-exe'
    )
    Path tgzFile = workDir.resolve('test.tar.gz')
    Path zipFile = workDir.resolve('test.zip')
    Files.write(tgzFile, tgzBytes)
    Files.write(zipFile, zipBytes)
    Path tgzOut = workDir.resolve('tgz-extract')
    Path zipOut = workDir.resolve('zip-extract')

    when:
    SafeArchiveExtractor.extract(tgzFile, tgzOut, 'test.tar.gz')
    SafeArchiveExtractor.extract(zipFile, zipOut, 'test.zip')
    Path unixExe = SafeArchiveExtractor.findExecutable(tgzOut, 'git-semver')
    Path winExe = SafeArchiveExtractor.findExecutable(zipOut, 'git-semver.exe')

    then:
    unixExe != null && Files.isRegularFile(unixExe)
    unixExe.toFile().text.contains('echo ok')
    winExe != null && Files.isRegularFile(winExe)
    winExe.toFile().text == 'win-exe'
  }

  @Unroll
  def "SafeArchiveExtractor rejects path traversal entry '#entryName' in tar.gz and zip"() {
    given:
    byte[] data = 'evil'.getBytes(StandardCharsets.UTF_8)
    Path tgzFile = workDir.resolve("bad-tgz-${label}.tar.gz")
    Path zipFile = workDir.resolve("bad-zip-${label}.zip")
    Files.write(tgzFile, OfflineTestSupport.createTarGzBytesWithRawEntry(entryName, data))
    Files.write(zipFile, OfflineTestSupport.createZipBytesWithRawEntry(entryName, data))
    Path tgzOut = workDir.resolve("out-tgz-${label}")
    Path zipOut = workDir.resolve("out-zip-${label}")

    when:
    SafeArchiveExtractor.extract(tgzFile, tgzOut, 'evil.tar.gz')

    then:
    thrown(IOException)

    when:
    SafeArchiveExtractor.extract(zipFile, zipOut, 'evil.zip')

    then:
    thrown(IOException)

    where:
    label       | entryName
    'parent'    | '../evil'
    'nested'    | 'a/../../evil'
    'absolute'  | '/tmp/evil'
    'win-drive' | 'C:\\evil'
  }

  @Unroll
  def "SafeArchiveExtractor rejects escaping symlink '#linkTarget' in tar.gz and zip"() {
    given:
    Path tgzFile = workDir.resolve("sym-tgz-${label}.tar.gz")
    Path zipFile = workDir.resolve("sym-zip-${label}.zip")
    Files.write(tgzFile, OfflineTestSupport.createTarGzBytesWithSymlink('git-semver', linkTarget))
    Files.write(zipFile, OfflineTestSupport.createZipBytesWithUnixSymlink('git-semver', linkTarget))
    Path tgzOut = workDir.resolve("sym-out-tgz-${label}")
    Path zipOut = workDir.resolve("sym-out-zip-${label}")

    when:
    SafeArchiveExtractor.extract(tgzFile, tgzOut, 'sym.tar.gz')

    then:
    thrown(IOException)

    when:
    SafeArchiveExtractor.extract(zipFile, zipOut, 'sym.zip')

    then:
    thrown(IOException)

    where:
    label      | linkTarget
    'parent'   | '../outside'
    'absolute' | '/etc/passwd'
  }

  def "SafeArchiveExtractor ignores in-root symlink and does not return symlink as executable"() {
    given:
    Path tgzFile = workDir.resolve('inroot-sym.tar.gz')
    Files.write(tgzFile, OfflineTestSupport.createTarGzBytesWithSymlink('git-semver', 'other-file'))
    Path extractDir = workDir.resolve('inroot-extract')

    when:
    SafeArchiveExtractor.extract(tgzFile, extractDir, 'inroot-sym.tar.gz')

    then:
    SafeArchiveExtractor.findExecutable(extractDir, 'git-semver') == null
  }
}
