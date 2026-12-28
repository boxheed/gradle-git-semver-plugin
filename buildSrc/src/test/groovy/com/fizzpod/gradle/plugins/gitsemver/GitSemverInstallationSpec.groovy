/* (C) 2024-2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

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

  def "find os family by name"() {
    expect:
    GitSemverInstallation.os([params: [os: osName]]).os == family

    where:
    osName    | family
    'windows' | OS.Family.WINDOWS
    'linux'   | OS.Family.LINUX
    'darwin'  | OS.Family.MAC
    'current' | OS.Family.resolve()
    ''        | OS.Family.resolve()
    null      | OS.Family.resolve()
  }

  def "find arch by name"() {
    expect:
    GitSemverInstallation.arch([params: [arch: archName]]).arch == architecture

    where:
    archName  | architecture
    'amd64'   | OS.Arch.AMD64
    'arm64'   | OS.Arch.ARM64
    'current' | OS.Arch.resolve()
    ''        | OS.Arch.resolve()
    null      | OS.Arch.resolve()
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
    result.url == "${server.baseUrl}/downloads/git-semver_${ghVersion}_${osType.id}_${archType.id}.tgz"

    where:
    repoName                                     | osType          | archType      | version  | ghVersion
    'PSanetra/git-semver'                        | OS.Family.LINUX | OS.Arch.AMD64 | 'latest' | 'v6.10.0'
    'https://github.com/PSanetra/git-semver'     | OS.Family.LINUX | OS.Arch.AMD64 | 'latest' | 'v6.10.0'
    'https://github.com/PSanetra/git-semver.git' | OS.Family.LINUX | OS.Arch.AMD64 | 'v6.9.0' | 'v6.9.0'
  }

  def "install extracts linux tgz, sets executable, removes temp archive, and skips existing binary"() {
    given:
    String assetName = 'git-semver_v6.10.0_linux_amd64.tgz'
    byte[] tgz = OfflineTestSupport.createTgzBytes(workDir, 'git-semver', '#!/bin/sh\necho 6.10.0\n')
    server.stubReleaseForAssets('PSanetra/git-semver', 'v6.10.0', 'v6.10.0', [(assetName): tgz])
    File location = workDir.resolve('cache-linux').toFile()

    when:
    File installed = GitSemverInstallation.install('PSanetra/git-semver', 'amd64', 'linux', 'v6.10.0', location)

    then:
    installed.exists()
    installed.name == 'git-semver_v6.10.0_linux_amd64'
    installed.canExecute()
    installed.text.contains('echo 6.10.0')
    location.listFiles().every { !it.name.startsWith('tmp_') && !it.name.endsWith('.tgz') }
    server.getDownloadCount(assetName) == 1

    when:
    OfflineTestSupport.resetAllCaches()
    GitHubClient.apiBaseUrl = server.baseUrl
    File reused = GitSemverInstallation.install('PSanetra/git-semver', 'amd64', 'linux', 'v6.10.0', location)

    then:
    reused == installed
    server.getDownloadCount(assetName) == 1
  }

  def "install extracts windows tgz with exe suffix and removes temp archive"() {
    given:
    String assetName = 'git-semver_v6.10.0_windows_amd64.tgz'
    byte[] tgz = OfflineTestSupport.createTgzBytes(workDir, 'git-semver.exe', 'windows-binary-stub')
    server.stubReleaseForAssets('PSanetra/git-semver', 'v6.10.0', 'v6.10.0', [(assetName): tgz])
    File location = workDir.resolve('cache-win').toFile()

    when:
    File installed = GitSemverInstallation.install('PSanetra/git-semver', 'amd64', 'windows', 'v6.10.0', location)

    then:
    installed.exists()
    installed.name == 'git-semver_v6.10.0_windows_amd64.exe'
    installed.text == 'windows-binary-stub'
    location.listFiles().every { !it.name.startsWith('tmp_') && !it.name.endsWith('.tgz') }
    server.getDownloadCount(assetName) == 1
  }

  def "resolveTtl returns null for missing or empty location"() {
    given:
    File missing = workDir.resolve('does-not-exist').toFile()
    File empty = workDir.resolve('empty-dir').toFile()
    empty.mkdirs()

    expect:
    GitSemverInstallation.resolveTtl(missing, OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == null
    GitSemverInstallation.resolveTtl(empty, OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == null
  }

  def "resolveTtl reuses newest matching binary within ttl and expires old binaries"() {
    given:
    File location = workDir.resolve('ttl-dir').toFile()
    location.mkdirs()
    long now = System.currentTimeMillis()
    File older = new File(location, 'git-semver_v6.9.0_linux_amd64')
    File newer = new File(location, 'git-semver_v6.10.0_linux_amd64')
    older.text = 'old'
    newer.text = 'new'
    older.setLastModified(now - 30_000L)
    newer.setLastModified(now - 5_000L)

    expect:
    GitSemverInstallation.resolveTtl(location, OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == newer
    GitSemverInstallation.resolveTtl(location, OS.Arch.AMD64, OS.Family.LINUX, 5_000L) == null
    GitSemverInstallation.resolveTtl(location, OS.Arch.AMD64, OS.Family.LINUX, 1_000L) == null
  }

  def "GitSemverInstallTask re-installs after ttl expires"() {
    given:
    File projDir = workDir.resolve('expired-proj').toFile()
    File location = new File(projDir, '.git-semver')
    location.mkdirs()
    File stale = new File(location, 'git-semver_v6.8.0_linux_amd64')
    stale.text = 'stale'
    stale.setLastModified(System.currentTimeMillis() - 120_000L)

    String assetName = 'git-semver_v6.10.0_linux_amd64.tgz'
    byte[] tgz = OfflineTestSupport.createTgzBytes(workDir, 'git-semver', '#!/bin/sh\necho fresh\n')
    server.stubReleaseForAssets('PSanetra/git-semver', 'v6.10.0', 'v6.10.0', [(assetName): tgz])

    when:
    Map result = GitSemverInstallTask.run([
      projectDir: projDir,
      semverDir: '.git-semver',
      repository: 'PSanetra/git-semver',
      version: 'v6.10.0',
      os: 'linux',
      arch: 'amd64',
      ttl: 10_000L
    ])

    then:
    result.binary.name == 'git-semver_v6.10.0_linux_amd64'
    result.binary.text.contains('echo fresh')
    server.getDownloadCount(assetName) == 1
  }

  def "legacy resolveTtl ignores repository and pinned toolVersion on cache hit"() {
    given:
    File projDir = workDir.resolve('legacy-ttl-proj').toFile()
    File location = new File(projDir, '.git-semver')
    location.mkdirs()
    File cached = new File(location, 'git-semver_v6.10.0_linux_amd64')
    cached.text = 'legacy-cached'
    cached.setLastModified(System.currentTimeMillis())

    when:
    Map result = GitSemverInstallTask.run([
      projectDir: projDir,
      semverDir: '.git-semver',
      repository: 'other-org/new-rust-semver',
      version: 'v9.0.0',
      os: 'linux',
      arch: 'amd64',
      ttl: 60_000L
    ])

    then:
    result.binary == cached
    server.requests.isEmpty()
  }

  def "legacy resolveTtl regex matches trailing suffixes and misses prerelease tags"() {
    given:
    File location = workDir.resolve('regex-dir').toFile()
    location.mkdirs()
    long now = System.currentTimeMillis()
    File binary = new File(location, 'git-semver_v6.10.0_linux_amd64')
    File sidecar = new File(location, 'git-semver_v6.10.0_linux_amd64.sha256')
    binary.text = 'bin'
    sidecar.text = 'deadbeef'
    binary.setLastModified(now - 2_000L)
    sidecar.setLastModified(now - 1_000L)

    File preDir = workDir.resolve('pre-dir').toFile()
    preDir.mkdirs()
    File prerelease = new File(preDir, 'git-semver_v1.0.0-rc.1_linux_amd64')
    prerelease.text = 'rc'
    prerelease.setLastModified(now)

    expect:
    GitSemverInstallation.resolveTtl(location, OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == sidecar
    GitSemverInstallation.resolveTtl(preDir, OS.Arch.AMD64, OS.Family.LINUX, 60_000L) == null
  }
}
