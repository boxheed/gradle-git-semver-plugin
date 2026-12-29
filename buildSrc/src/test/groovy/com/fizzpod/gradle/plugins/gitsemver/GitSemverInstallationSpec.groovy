/* (C) 2024-2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import groovy.json.JsonSlurper
import java.nio.file.Path
import nebula.test.ProjectSpec
import spock.lang.TempDir
import spock.lang.Unroll

public class GitSemverInstallationSpec extends ProjectSpec {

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

  @Unroll
  def "find artifact offline for #repoName version #version"() {
    given:
    server.stubReleaseForAssets(repoName, version, ghVersion, [
      "git-semver_${ghVersion}_${osType.id}_${archType.id}.tgz": new byte[0]
    ])

    when:
    def result = GitSemverInstallation.artifact([
      params: [repo: repoName, version: version],
      os: osType,
      arch: archType
    ])

    then:
    result.version == ghVersion
    result.assetName == "git-semver_${ghVersion}_${osType.id}_${archType.id}.tgz"
    result.url.endsWith("/${result.assetName}")

    where:
    repoName                                     | osType          | archType      | version  | ghVersion
    'PSanetra/git-semver'                        | OS.Family.LINUX | OS.Arch.AMD64 | 'latest' | 'v6.10.0'
    'https://github.com/PSanetra/git-semver'     | OS.Family.LINUX | OS.Arch.AMD64 | 'latest' | 'v6.10.0'
    'https://github.com/PSanetra/git-semver.git' | OS.Family.LINUX | OS.Arch.AMD64 | 'v6.9.0' | 'v6.9.0'
  }

  def "install stores binary in source-scoped directory with metadata and avoids leaking archive extras"() {
    given:
    String assetName = 'git-semver_v6.10.0_linux_amd64.tgz'
    byte[] tgz = OfflineTestSupport.createTgzBytes(workDir, [
      'git-semver': '#!/bin/sh\necho 6.10.0\n',
      'LICENSE': 'Apache-2.0',
      'README.md': '# git-semver'
    ])
    String digest = 'sha256:' + OfflineTestSupport.sha256Hex(tgz)
    server.stubReleaseForAssets('PSanetra/git-semver', 'v6.10.0', 'v6.10.0', [(assetName): tgz], [(assetName): digest])
    File location = workDir.resolve('cache-linux').toFile()

    when:
    File installed = GitSemverInstallation.install('PSanetra/git-semver', 'amd64', 'linux', 'v6.10.0', location)
    File metaFile = GitSemverCache.metadataFileFor(installed)
    Map meta = new JsonSlurper().parse(metaFile) as Map

    then:
    installed.exists()
    installed.parentFile == new File(location, 'psanetra__git-semver/linux_amd64')
    installed.name == 'git-semver_v6.10.0_linux_amd64'
    installed.canExecute()
    metaFile.exists()
    meta.schemaVersion == 1
    meta.repository == 'PSanetra/git-semver'
    meta.sourceKey == 'psanetra__git-semver'
    meta.version == 'v6.10.0'
    meta.os == 'linux'
    meta.arch == 'amd64'
    meta.binaryName == installed.name
    meta.binarySha256 == GitSemverCache.sha256Hex(installed)
    meta.assetDigest == digest
    meta.assetName == assetName
    meta.downloadUrl.endsWith("/${assetName}")
    meta.installedAt instanceof Number
    location.listFiles().every { it.name == 'psanetra__git-semver' }
    installed.parentFile.listFiles()*.name.sort() == [installed.name, metaFile.name].sort()
    server.getDownloadCount(assetName) == 1

    when:
    OfflineTestSupport.resetAllCaches()
    GitHubClient.apiBaseUrl = server.baseUrl
    File reused = GitSemverInstallation.install('https://github.com/psanetra/git-semver.git', 'amd64', 'linux', 'v6.10.0', location)

    then:
    reused == installed
    server.getDownloadCount(assetName) == 1
  }

  def "install isolates repositories and supports windows exe naming"() {
    given:
    File location = workDir.resolve('multi-repo').toFile()
    String assetA = 'git-semver_v6.10.0_windows_amd64.tgz'
    String assetB = 'git-semver_v1.0.0-rc.1_windows_amd64.tgz'
    byte[] tgzA = OfflineTestSupport.createTgzBytes(workDir, 'git-semver.exe', 'repo-a-win')
    byte[] tgzB = OfflineTestSupport.createTgzBytes(workDir, 'sub/git-semver.exe', 'repo-b-win')
    server.stubReleaseForAssets('PSanetra/git-semver', 'v6.10.0', 'v6.10.0', [(assetA): tgzA])
    server.stubReleaseForAssets('other-org/git-semver', 'v1.0.0-rc.1', 'v1.0.0-rc.1', [(assetB): tgzB])

    when:
    File binA = GitSemverInstallation.install('PSanetra/git-semver', 'amd64', 'windows', 'v6.10.0', location)
    File binB = GitSemverInstallation.install('other-org/git-semver', 'amd64', 'windows', 'v1.0.0-rc.1', location)

    then:
    binA.parentFile == new File(location, 'psanetra__git-semver/windows_amd64')
    binA.name == 'git-semver_v6.10.0_windows_amd64.exe'
    binA.text == 'repo-a-win'
    binB.parentFile == new File(location, 'other-org__git-semver/windows_amd64')
    binB.name == 'git-semver_v1.0.0-rc.1_windows_amd64.exe'
    binB.text == 'repo-b-win'
    GitSemverInstallation.resolveCachedBinary(location, 'PSanetra/git-semver', 'v1.0.0-rc.1', OS.Arch.AMD64, OS.Family.WINDOWS, 60_000L) == null
    GitSemverInstallation.resolveCachedBinary(location, 'other-org/git-semver', 'v1.0.0-rc.1', OS.Arch.AMD64, OS.Family.WINDOWS, 60_000L) == binB
  }

  def "install rejects archive with mismatched upstream SHA-256 and leaves no temp files"() {
    given:
    String assetName = 'git-semver_v6.10.0_linux_amd64.tgz'
    byte[] tgz = OfflineTestSupport.createTgzBytes(workDir, 'git-semver', '#!/bin/sh\necho bad\n')
    String wrongDigest = 'sha256:' + ('0' * 64)
    server.stubReleaseForAssets('PSanetra/git-semver', 'v6.10.0', 'v6.10.0', [(assetName): tgz], [(assetName): wrongDigest])
    File location = workDir.resolve('bad-digest').toFile()

    when:
    GitSemverInstallation.install('PSanetra/git-semver', 'amd64', 'linux', 'v6.10.0', location)

    then:
    RuntimeException ex = thrown()
    ex.message.contains('Integrity check failed')
    !location.exists() || location.listFiles().length == 0
  }

  def "tampered cached binary and missing or corrupt metadata are rejected and re-fetched"() {
    given:
    String assetName = 'git-semver_v6.10.0_linux_amd64.tgz'
    byte[] tgz = OfflineTestSupport.createTgzBytes(workDir, 'git-semver', '#!/bin/sh\necho clean\n')
    server.stubReleaseForAssets('PSanetra/git-semver', 'v6.10.0', 'v6.10.0', [(assetName): tgz])
    File location = workDir.resolve('tamper-cache').toFile()
    File installed = GitSemverInstallation.install('PSanetra/git-semver', 'amd64', 'linux', 'v6.10.0', location)

    when: 'binary contents are tampered with'
    installed.text = '#!/bin/sh\necho tampered\n'

    then:
    GitSemverInstallation.resolveCachedBinary(location, 'PSanetra/git-semver', 'v6.10.0', OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == null

    when: 're-install heals tampered binary'
    File healed = GitSemverInstallation.install('PSanetra/git-semver', 'amd64', 'linux', 'v6.10.0', location)

    then:
    healed.text.contains('echo clean')
    server.getDownloadCount(assetName) == 2

    when: 'metadata is corrupted or deleted'
    File metaFile = GitSemverCache.metadataFileFor(healed)
    metaFile.text = '{not-json'
    then:
    GitSemverInstallation.resolveCachedBinary(location, 'PSanetra/git-semver', 'v6.10.0', OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == null

    when:
    metaFile.delete()
    then:
    GitSemverInstallation.resolveCachedBinary(location, 'PSanetra/git-semver', 'v6.10.0', OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == null
  }

  def "resolveCachedBinary enforces latest TTL, sidecar exclusion, prerelease support, and pinned exact match"() {
    given:
    File projDir = workDir.resolve('ttl-proj').toFile()
    File location = new File(projDir, '.git-semver')
    long now = System.currentTimeMillis()
    File older = OfflineTestSupport.installStubBinary(projDir, [repository: 'PSanetra/git-semver', toolVersion: 'v6.9.0', os: 'linux', arch: 'amd64'])
    File newer = OfflineTestSupport.installStubBinary(projDir, [repository: 'PSanetra/git-semver', toolVersion: 'v6.10.0-rc.1', os: 'linux', arch: 'amd64'])
    older.setLastModified(now - 30_000L)
    newer.setLastModified(now - 5_000L)
    File sidecar = new File(newer.parentFile, "${newer.name}.sha256")
    sidecar.text = 'deadbeef'
    sidecar.setLastModified(now)

    expect:
    GitSemverInstallation.resolveCachedBinary(location, 'PSanetra/git-semver', 'latest', OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == newer
    GitSemverInstallation.resolveCachedBinary(location, 'PSanetra/git-semver', 'latest', OS.Arch.AMD64, OS.Family.LINUX, 5_000L) == null
    GitSemverInstallation.resolveCachedBinary(location, 'PSanetra/git-semver', 'v6.9.0', OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == older
    GitSemverInstallation.resolveCachedBinary(location, 'PSanetra/git-semver', 'v6.9.0', OS.Arch.AMD64, OS.Family.LINUX, 0L) == null
    GitSemverInstallation.resolveCachedBinary(location, 'PSanetra/git-semver', 'v9.9.9', OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == null
    GitSemverInstallation.resolveCachedBinary(location, 'other-org/git-semver', 'latest', OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == null
    GitSemverCache.extractVersionFromBinaryName('git-semver_v6.10.0_windows_amd64.exeX', OS.Family.WINDOWS, OS.Arch.AMD64) == null
    GitSemverCache.extractVersionFromBinaryName('git-semver_v6.10.0_linux_amd64.meta.json', OS.Family.LINUX, OS.Arch.AMD64) == null
    GitSemverCache.extractVersionFromBinaryName('tmp_git-semver_v6.10.0_linux_amd64', OS.Family.LINUX, OS.Arch.AMD64) == null
  }

  def "legacy flat cache files and unrelated user files are preserved and never executed"() {
    given:
    File projDir = workDir.resolve('legacy-proj').toFile()
    File location = new File(projDir, '.git-semver')
    File legacyBin = OfflineTestSupport.installLegacyFlatStubBinary(projDir, [toolVersion: 'v6.10.0', os: 'linux', arch: 'amd64'])
    File userFile = new File(location, 'README.md')
    userFile.text = 'keep me'
    String assetName = 'git-semver_v6.10.0_linux_amd64.tgz'
    byte[] tgz = OfflineTestSupport.createTgzBytes(workDir, 'git-semver', '#!/bin/sh\necho migrated\n')

    expect:
    GitSemverInstallation.resolveCachedBinary(location, 'PSanetra/git-semver', 'latest', OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == null
    GitSemverInstallation.resolveCachedBinary(location, 'PSanetra/git-semver', 'v6.10.0', OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == null

    when: 'offline fetch fails with actionable message referencing legacy cache'
    GitSemverInstallation.install('PSanetra/git-semver', 'amd64', 'linux', 'v6.10.0', location)

    then:
    RuntimeException ex = thrown()
    ex.message.contains('Legacy flat cache entries')
    ex.message.contains('gitSemver.binary')
    legacyBin.exists()
    userFile.exists()
    userFile.text == 'keep me'

    when: 'release endpoint becomes reachable, installs cleanly into source-scoped cache'
    server.stubReleaseForAssets('PSanetra/git-semver', 'v6.10.0', 'v6.10.0', [(assetName): tgz])
    File migrated = GitSemverInstallation.install('PSanetra/git-semver', 'amd64', 'linux', 'v6.10.0', location)

    then:
    migrated.parentFile == new File(location, 'psanetra__git-semver/linux_amd64')
    migrated.text.contains('echo migrated')
    legacyBin.exists()
    userFile.exists()
  }

  def "expired latest binary refreshes lastModified on upstream re-verification without re-downloading"() {
    given:
    String assetName = 'git-semver_v6.10.0_linux_amd64.tgz'
    byte[] tgz = OfflineTestSupport.createTgzBytes(workDir, 'git-semver', '#!/bin/sh\necho 6.10.0\n')
    server.stubReleaseForAssets('PSanetra/git-semver', 'latest', 'v6.10.0', [(assetName): tgz])
    File location = workDir.resolve('latest-refresh').toFile()

    when:
    File installed = GitSemverInstallation.install('PSanetra/git-semver', 'amd64', 'linux', 'latest', location)
    long expiredTime = System.currentTimeMillis() - 120_000L
    installed.setLastModified(expiredTime)

    then:
    server.getDownloadCount(assetName) == 1
    GitSemverInstallation.resolveCachedBinary(location, 'PSanetra/git-semver', 'latest', OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == null

    when:
    OfflineTestSupport.resetAllCaches()
    GitHubClient.apiBaseUrl = server.baseUrl
    File refreshed = GitSemverInstallation.install('PSanetra/git-semver', 'amd64', 'linux', 'latest', location)

    then:
    refreshed == installed
    server.getDownloadCount(assetName) == 1
    installed.lastModified() > expiredTime
    GitSemverInstallation.resolveCachedBinary(location, 'PSanetra/git-semver', 'latest', OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == installed
  }

  def "downloadAndInstall sanitizes traversal characters in assetName"() {
    given:
    String cleanAsset = 'git-semver_v6.10.0_linux_amd64.tgz'
    String traversalAsset = '../../evil/git-semver_v6.10.0_linux_amd64.tgz'
    byte[] tgz = OfflineTestSupport.createTgzBytes(workDir, 'git-semver', '#!/bin/sh\necho safe\n')
    server.stubReleaseForAssets('PSanetra/git-semver', 'v6.10.0', 'v6.10.0', [(cleanAsset): tgz])
    File location = workDir.resolve('traversal-cache').toFile()
    File targetBinary = GitSemverCache.binaryFile(location, 'PSanetra/git-semver', 'v6.10.0', OS.Family.LINUX, OS.Arch.AMD64)
    String downloadUrl = "${server.baseUrl}/downloads/PSanetra/git-semver/v6.10.0/${cleanAsset}"

    when:
    File installed = GitSemverInstallation.downloadAndInstall(
      downloadUrl,
      targetBinary,
      OS.Family.LINUX,
      OS.Arch.AMD64,
      'PSanetra/git-semver',
      'psanetra__git-semver',
      'v6.10.0',
      traversalAsset,
      null
    )

    then:
    installed == targetBinary
    installed.exists()
    installed.text.contains('echo safe')
    !workDir.resolve('evil').toFile().exists()
  }

  def "resolveLocation resolves relative paths under projectDir and preserves absolute paths"() {
    given:
    File projectDir = workDir.resolve('proj').toFile()
    File absCacheDir = workDir.resolve('abs-cache').toFile()

    expect:
    GitSemverCache.resolveLocation(projectDir, '.git-semver') == new File(projectDir, '.git-semver')
    GitSemverCache.resolveLocation(projectDir, 'custom-cache') == new File(projectDir, 'custom-cache')
    GitSemverCache.resolveLocation(projectDir, absCacheDir.absolutePath) == absCacheDir
    GitSemverCache.resolveLocation(null, 'custom-cache') == new File('custom-cache')

    when:
    GitSemverCache.resolveLocation(projectDir, blankValue)

    then:
    thrown(IllegalArgumentException)

    where:
    blankValue << [null, '', '   ']
  }
}
