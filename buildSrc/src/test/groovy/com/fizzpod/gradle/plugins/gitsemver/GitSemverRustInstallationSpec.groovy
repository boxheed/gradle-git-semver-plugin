/* (C) 2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import groovy.json.JsonSlurper
import java.nio.charset.StandardCharsets
import java.nio.file.Path
import spock.lang.Specification
import spock.lang.TempDir
import spock.lang.Unroll

class GitSemverRustInstallationSpec extends Specification {

  @TempDir
  Path workDir

  OfflineTestSupport.OfflineGitHubServer server

  def setup() {
    OfflineTestSupport.resetAllCaches()
    server = new OfflineTestSupport.OfflineGitHubServer()
    GitHubClient.apiBaseUrl = server.baseUrl
  }

  def cleanup() {
    server?.close()
    OfflineTestSupport.resetAllCaches()
  }

  def "installs Rust boxheed/git-semver tar.gz and Windows zip with SHA256SUMS verification and clean cache layout"() {
    given:
    String linuxAsset = 'git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz'
    String winAsset = 'git-semver-v0.2.0-x86_64-pc-windows-msvc.zip'
    byte[] linuxArchive = OfflineTestSupport.createRustArchiveBytes(
      workDir, 'v0.2.0', 'x86_64-unknown-linux-musl', '.tar.gz', '#!/bin/sh\necho 0.2.0\n'
    )
    byte[] winArchive = OfflineTestSupport.createRustArchiveBytes(
      workDir, 'v0.2.0', 'x86_64-pc-windows-msvc', '.zip', 'win-rust-bin'
    )
    String linuxDigest = 'sha256:' + OfflineTestSupport.sha256Hex(linuxArchive)
    server.stubRustRelease(
      'boxheed/git-semver',
      'v0.2.0',
      'v0.2.0',
      [(linuxAsset): linuxArchive, (winAsset): winArchive],
      [digestsByName: [(linuxAsset): linuxDigest]]
    )
    File location = workDir.resolve('rust-cache').toFile()

    when:
    File linuxBin = GitSemverInstallation.install('boxheed/git-semver', 'x86_64', 'linux', 'v0.2.0', location)
    File winBin = GitSemverInstallation.install('boxheed/git-semver', 'amd64', 'windows', 'v0.2.0', location)
    Map linuxMeta = new JsonSlurper().parse(GitSemverCache.metadataFileFor(linuxBin)) as Map
    Map winMeta = new JsonSlurper().parse(GitSemverCache.metadataFileFor(winBin)) as Map

    then:
    linuxBin.parentFile == new File(location, 'boxheed__git-semver/linux_amd64')
    linuxBin.name == 'git-semver_v0.2.0_linux_amd64'
    linuxBin.canExecute()
    linuxBin.parentFile.listFiles()*.name.sort() == [linuxBin.name, "${linuxBin.name}.meta.json"].sort()
    linuxMeta.schemaVersion == 1
    linuxMeta.repository == 'boxheed/git-semver'
    linuxMeta.sourceKey == 'boxheed__git-semver'
    linuxMeta.targetTriple == 'x86_64-unknown-linux-musl'
    linuxMeta.checksumSource == 'SHA256SUMS+github-digest'
    linuxMeta.assetDigest == linuxDigest

    winBin.parentFile == new File(location, 'boxheed__git-semver/windows_amd64')
    winBin.name == 'git-semver_v0.2.0_windows_amd64.exe'
    winBin.text == 'win-rust-bin'
    winBin.parentFile.listFiles()*.name.sort() == [winBin.name, "${winBin.name}.meta.json"].sort()
    winMeta.targetTriple == 'x86_64-pc-windows-msvc'
    winMeta.checksumSource == 'SHA256SUMS'
    winMeta.assetDigest == 'sha256:' + OfflineTestSupport.sha256Hex(winArchive)
    location.listFiles()*.name == ['boxheed__git-semver']
  }

  def "installs macos arm64 and linux aarch64 via OS and arch aliases"() {
    given:
    String macAsset = 'git-semver-v0.2.0-aarch64-apple-darwin.tar.gz'
    String armLinuxAsset = 'git-semver-v0.2.0-aarch64-unknown-linux-gnu.tar.gz'
    byte[] macArchive = OfflineTestSupport.createRustArchiveBytes(
      workDir, 'v0.2.0', 'aarch64-apple-darwin', '.tar.gz', '#!/bin/sh\necho mac\n'
    )
    byte[] armLinuxArchive = OfflineTestSupport.createRustArchiveBytes(
      workDir, 'v0.2.0', 'aarch64-unknown-linux-gnu', '.tar.gz', '#!/bin/sh\necho arm-linux\n'
    )
    server.stubRustRelease('boxheed/git-semver', 'v0.2.0', 'v0.2.0', [
      (macAsset): macArchive,
      (armLinuxAsset): armLinuxArchive
    ])
    File location = workDir.resolve('alias-cache').toFile()

    when:
    File macBin = GitSemverInstallation.install('boxheed/git-semver', 'aarch64', 'macos', 'v0.2.0', location)
    File armLinuxBin = GitSemverInstallation.install('boxheed/git-semver', 'aarch64', 'linux', 'v0.2.0', location)

    then:
    macBin.parentFile == new File(location, 'boxheed__git-semver/darwin_arm64')
    macBin.name == 'git-semver_v0.2.0_darwin_arm64'
    armLinuxBin.parentFile == new File(location, 'boxheed__git-semver/linux_arm64')
    armLinuxBin.name == 'git-semver_v0.2.0_linux_arm64'
  }

  @Unroll
  def "fails loudly without promoting files when SHA256SUMS is #scenario"() {
    given:
    String assetName = 'git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz'
    byte[] archive = OfflineTestSupport.createRustArchiveBytes(
      workDir, 'v0.2.0', 'x86_64-unknown-linux-musl', '.tar.gz', '#!/bin/sh\necho ok\n'
    )
    server.stubRustRelease('boxheed/git-semver', 'v0.2.0', 'v0.2.0', [(assetName): archive], opts)
    File location = workDir.resolve("fail-${scenario.replaceAll('\\s+', '-')}").toFile()

    when:
    GitSemverInstallation.install('boxheed/git-semver', 'amd64', 'linux', 'v0.2.0', location)

    then:
    RuntimeException ex = thrown()
    ex.message.contains(expectedError)
    !location.exists() || location.listFiles().length == 0

    where:
    scenario                     | opts                                                                                                  | expectedError
    'missing on boxheed repo'    | [includeSha256Sums: false]                                                                            | 'Required SHA256SUMS asset is missing'
    'malformed manifest line'    | [sha256SumsContent: 'not-a-valid-checksum-line\n']                                                    | 'Malformed SHA256SUMS'
    'missing archive entry'      | [sha256SumsContent: "${'a' * 64}  some-other-file.tar.gz\n"]                                          | 'does not contain an entry'
    'mismatched archive hash'    | [sha256SumsContent: "${'0' * 64}  git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz\n"]              | 'SHA256SUMS integrity check failed'
    'mismatched SHA256SUMS dig'  | [digestsByName: ['SHA256SUMS': 'sha256:' + ('0' * 64)]]                                               | 'Integrity check failed for asset \'SHA256SUMS\''
    'mismatched archive dig'     | [digestsByName: ['git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz': 'sha256:' + ('0' * 64)]]       | 'Integrity check failed for asset'
  }

  @Unroll
  def "enforces mandatory SHA256SUMS on custom forks when SHA256SUMS is #scenario"() {
    given:
    String assetName = 'git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz'
    byte[] archive = OfflineTestSupport.createRustArchiveBytes(
      workDir, 'v0.2.0', 'x86_64-unknown-linux-musl', '.tar.gz', '#!/bin/sh\necho fork\n'
    )
    server.stubRustRelease('acme/custom-semver', 'v0.2.0', 'v0.2.0', [(assetName): archive], opts)
    File location = workDir.resolve("fork-fail-${scenario.replaceAll('\\s+', '-')}").toFile()

    when:
    GitSemverInstallation.install('acme/custom-semver', 'amd64', 'linux', 'v0.2.0', location)

    then:
    RuntimeException ex = thrown()
    ex.message.contains(expectedError)
    !location.exists() || location.listFiles().length == 0

    where:
    scenario    | opts                                                                                     | expectedError
    'missing'   | [includeSha256Sums: false]                                                               | 'Required SHA256SUMS asset is missing'
    'malformed' | [sha256SumsContent: 'not-valid\n']                                                       | 'Malformed SHA256SUMS'
    'mismatch'  | [sha256SumsContent: "${'0' * 64}  git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz\n"] | 'SHA256SUMS integrity check failed'
  }

  def "rejects release containing only legacy os_arch archive even when SHA256SUMS is present"() {
    given:
    String legacyAsset = 'git-semver_v6.10.0_linux_amd64.tgz'
    byte[] archive = OfflineTestSupport.createTgzBytes(workDir, 'git-semver', '#!/bin/sh\necho legacy\n')
    server.stubRustRelease('acme/custom-semver', 'v6.10.0', 'v6.10.0', [(legacyAsset): archive])
    File location = workDir.resolve('legacy-asset-reject').toFile()

    when:
    GitSemverInstallation.install('acme/custom-semver', 'amd64', 'linux', 'v6.10.0', location)

    then:
    RuntimeException ex = thrown()
    ex.message.contains('Unable to download git-semver')
    !location.exists() || location.listFiles().length == 0
  }

  def "rejects path-traversal archive on boxheed/git-semver without promoting any files"() {
    given:
    String assetName = 'git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz'
    byte[] evilArchive = OfflineTestSupport.createTarGzBytesWithRawEntry(
      '../escaped-bin',
      'evil'.getBytes(StandardCharsets.UTF_8)
    )
    server.stubRustRelease('boxheed/git-semver', 'v0.2.0', 'v0.2.0', [(assetName): evilArchive])
    File location = workDir.resolve('traversal-install').toFile()

    when:
    GitSemverInstallation.install('boxheed/git-semver', 'amd64', 'linux', 'v0.2.0', location)

    then:
    RuntimeException ex = thrown()
    ex.message.contains('path traversal')
    !location.exists() || location.listFiles().length == 0
    !workDir.resolve('escaped-bin').toFile().exists()
  }

  def "pre-existing psanetra__git-semver cache and flat legacy files are never reused or deleted for boxheed/git-semver"() {
    given:
    File projDir = workDir.resolve('isolation-proj').toFile()
    File location = new File(projDir, '.git-semver')
    File legacyScoped = OfflineTestSupport.installStubBinary(projDir, [
      repository: 'PSanetra/git-semver',
      toolVersion: 'v6.10.0',
      os: 'linux',
      arch: 'amd64'
    ])
    File legacyFlat = OfflineTestSupport.installLegacyFlatStubBinary(projDir, [
      toolVersion: 'v6.10.0',
      os: 'linux',
      arch: 'amd64'
    ])
    String assetName = 'git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz'
    byte[] rustArchive = OfflineTestSupport.createRustArchiveBytes(
      workDir, 'v0.2.0', 'x86_64-unknown-linux-musl', '.tar.gz', '#!/bin/sh\necho rust\n'
    )
    server.stubRustRelease('boxheed/git-semver', 'v0.2.0', 'v0.2.0', [(assetName): rustArchive])

    expect:
    GitSemverInstallation.resolveCachedBinary(location, 'boxheed/git-semver', 'latest', OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == null

    when:
    File rustBin = GitSemverInstallation.install('boxheed/git-semver', 'amd64', 'linux', 'v0.2.0', location)

    then:
    rustBin.parentFile == new File(location, 'boxheed__git-semver/linux_amd64')
    rustBin.text.contains('echo rust')
    legacyScoped.exists()
    legacyFlat.exists()

    when: 'explicitly resolving cached binary for legacy PSanetra/git-semver fails fast'
    GitSemverInstallation.resolveCachedBinary(location, 'PSanetra/git-semver', 'v6.10.0', OS.Arch.AMD64, OS.Family.LINUX, 60_000L)

    then:
    IllegalArgumentException ex = thrown()
    ex.message.contains('PSanetra/git-semver')
    ex.message.contains('boxheed/git-semver')
    legacyScoped.exists()
    legacyFlat.exists()
  }
}
