/* (C) 2024-2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import java.nio.file.Path
import org.gradle.api.Project
import org.gradle.testfixtures.ProjectBuilder
import spock.lang.Specification
import spock.lang.TempDir
import spock.lang.Unroll
import spock.util.io.FileSystemFixture

class GitSemverPluginSpec extends Specification {

  @TempDir
  FileSystemFixture fsFixture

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

  def "initialise plugin"() {
    setup:
    def root = fsFixture.getCurrentPath().toFile()
    Project project = ProjectBuilder.builder().withProjectDir(root).build()

    when:
    new GitSemverPlugin().apply(project)

    then:
    !project.getTasksByName(GitSemverInstallTask.NAME, false).isEmpty()
    project.getExtensions().findByName(GitSemverPlugin.NAME) != null
  }

  def "verify extension properties"() {
    setup:
    def root = fsFixture.getCurrentPath().toFile()
    Project project = ProjectBuilder.builder().withProjectDir(root).build()

    when:
    new GitSemverPlugin().apply(project)
    def extension = project.extensions.getByName(GitSemverPlugin.NAME)

    then:
    extension.version instanceof org.gradle.api.provider.Property
    extension.version.get() == 'latest'

    extension.location instanceof org.gradle.api.provider.Property
    extension.location.get() == '.git-semver'

    extension.repository instanceof org.gradle.api.provider.Property
    extension.repository.get() == 'PSanetra/git-semver'

    extension.prefix instanceof org.gradle.api.provider.Property
    extension.prefix.get() == 'v'

    extension.flags instanceof org.gradle.api.provider.Property
    extension.flags.get() == ''

    extension.snapshotSuffix instanceof org.gradle.api.provider.Property
    extension.snapshotSuffix.get() == '-SNAPSHOT'

    extension.defaultVersion instanceof org.gradle.api.provider.Property
    extension.defaultVersion.get() == '0.0.0'

    extension.ttl instanceof org.gradle.api.provider.Property
    extension.ttl.get() == 1000 * 60 * 60 * 24L

    extension.stable instanceof org.gradle.api.provider.Property
    extension.stable.get() == true

    extension.binary instanceof org.gradle.api.provider.Property
    !extension.binary.isPresent()

    extension.apiBaseUrl instanceof org.gradle.api.provider.Property
    !extension.apiBaseUrl.isPresent()
  }

  def "run GitSemverCurrentVersionTask trims output and passes latest args"() {
    setup:
    def root = fsFixture.getCurrentPath().toFile()
    OfflineTestSupport.initGitRepo(root)
    File argsLog = new File(root, 'stub-args.log')
    OfflineTestSupport.installStubBinary(root, [
      argsLog: argsLog,
      latestOutput: '  1.2.3 \n'
    ])
    Project project = ProjectBuilder.builder().withProjectDir(root).build()

    when:
    new GitSemverPlugin().apply(project)
    def task = project.getTasksByName(GitSemverCurrentVersionTask.NAME, false).iterator().next()
    task.runTask()

    then:
    task.currentVersion.get() == '1.2.3'
    argsLog.readLines() == ["latest -w ${root.absolutePath}"]
  }

  def "run GitSemverCurrentVersionTask throws on non-zero exit"() {
    setup:
    def root = fsFixture.getCurrentPath().toFile()
    OfflineTestSupport.initGitRepo(root)
    OfflineTestSupport.installStubBinary(root, [latestExit: 1, latestErr: 'boom'])
    Project project = ProjectBuilder.builder().withProjectDir(root).build()

    when:
    new GitSemverPlugin().apply(project)
    def task = project.getTasksByName(GitSemverCurrentVersionTask.NAME, false).iterator().next()
    task.runTask()

    then:
    RuntimeException ex = thrown()
    ex.message == 'Unable to run git-semver'
  }

  @Unroll
  def "run GitSemverNextVersionTask passes stable=#stableFlag and trims output"() {
    setup:
    def root = fsFixture.getCurrentPath().toFile()
    OfflineTestSupport.initGitRepo(root)
    File argsLog = new File(root, 'stub-args.log')
    OfflineTestSupport.installStubBinary(root, [
      argsLog: argsLog,
      nextStableOutput: '  1.3.0 \n',
      nextUnstableOutput: '  1.3.0-alpha.1 \n'
    ])
    Project project = ProjectBuilder.builder().withProjectDir(root).build()

    when:
    new GitSemverPlugin().apply(project)
    def extension = project.extensions.getByName(GitSemverPlugin.NAME)
    extension.stable.set(stableFlag)
    def task = project.getTasksByName(GitSemverNextVersionTask.NAME, false).iterator().next()
    String result = GitSemverNextVersionTask.run(task.execOperations, [
      projectDir: root,
      semverDir: '.git-semver',
      repository: 'PSanetra/git-semver',
      version: 'latest',
      os: null,
      arch: null,
      ttl: 60_000L,
      stable: stableFlag,
      defaultVersion: '0.0.0'
    ])
    task.runTask()

    then:
    result == expected
    argsLog.readLines().every { it == "next --stable=${stableFlag} -w ${root.absolutePath}" }

    where:
    stableFlag | expected
    true       | '1.3.0'
    false      | '1.3.0-alpha.1'
  }

  def "run GitSemverNextVersionTask throws on non-zero exit"() {
    setup:
    def root = fsFixture.getCurrentPath().toFile()
    OfflineTestSupport.initGitRepo(root)
    OfflineTestSupport.installStubBinary(root, [nextExit: 2, nextErr: 'next failed'])
    Project project = ProjectBuilder.builder().withProjectDir(root).build()

    when:
    new GitSemverPlugin().apply(project)
    def task = project.getTasksByName(GitSemverNextVersionTask.NAME, false).iterator().next()
    task.runTask()

    then:
    RuntimeException ex = thrown()
    ex.message == 'Unable to run git-semver'
  }

  def "run GitSemverInstallAllTask downloads all five targets into source-scoped paths with metadata"() {
    setup:
    def root = fsFixture.getCurrentPath().toFile()
    byte[] unixTgz = OfflineTestSupport.createTgzBytes(workDir, 'git-semver', '#!/bin/sh\necho 6.10.0\n')
    byte[] winTgz = OfflineTestSupport.createTgzBytes(workDir, 'git-semver.exe', 'win-stub')
    server.stubReleaseForAssets('PSanetra/git-semver', 'v6.10.0', 'v6.10.0', [
      'git-semver_v6.10.0_linux_amd64.tgz': unixTgz,
      'git-semver_v6.10.0_linux_arm64.tgz': unixTgz,
      'git-semver_v6.10.0_darwin_amd64.tgz': unixTgz,
      'git-semver_v6.10.0_darwin_arm64.tgz': unixTgz,
      'git-semver_v6.10.0_windows_amd64.tgz': winTgz
    ])
    Project project = ProjectBuilder.builder().withProjectDir(root).build()

    when:
    new GitSemverPlugin().apply(project)
    project.extensions.getByName(GitSemverPlugin.NAME).version.set('v6.10.0')
    def task = project.getTasksByName(GitSemverInstallAllTask.NAME, false).iterator().next()
    task.runTask()

    then:
    [
      [OS.Family.LINUX, OS.Arch.AMD64],
      [OS.Family.LINUX, OS.Arch.ARM64],
      [OS.Family.MAC, OS.Arch.AMD64],
      [OS.Family.MAC, OS.Arch.ARM64],
      [OS.Family.WINDOWS, OS.Arch.AMD64]
    ].every { pair ->
      File bin = GitSemverCache.binaryFile(new File(root, '.git-semver'), 'PSanetra/git-semver', 'v6.10.0', pair[0], pair[1])
      bin.exists() && GitSemverCache.metadataFileFor(bin).exists()
    }
    server.getDownloadCount('git-semver_v6.10.0_linux_amd64.tgz') == 1
    server.getDownloadCount('git-semver_v6.10.0_linux_arm64.tgz') == 1
    server.getDownloadCount('git-semver_v6.10.0_darwin_amd64.tgz') == 1
    server.getDownloadCount('git-semver_v6.10.0_darwin_arm64.tgz') == 1
    server.getDownloadCount('git-semver_v6.10.0_windows_amd64.tgz') == 1
  }

  def "run GitSemverInstallTask downloads offline into source-scoped cache and reuses verified binary"() {
    setup:
    def root = fsFixture.getCurrentPath().toFile()
    OS.Family os = OS.getOs('current')
    OS.Arch arch = OS.getArch('current')
    String innerName = os == OS.Family.WINDOWS ? 'git-semver.exe' : 'git-semver'
    String assetName = "git-semver_v6.10.0_${os.id}_${arch.id}.tgz"
    byte[] tgz = OfflineTestSupport.createTgzBytes(workDir, innerName, '#!/bin/sh\necho 6.10.0\n')
    server.stubReleaseForAssets('PSanetra/git-semver', 'v6.10.0', 'v6.10.0', [(assetName): tgz])
    Project project = ProjectBuilder.builder().withProjectDir(root).build()

    when:
    new GitSemverPlugin().apply(project)
    project.extensions.getByName(GitSemverPlugin.NAME).version.set('v6.10.0')
    def task = project.getTasksByName(GitSemverInstallTask.NAME, false).iterator().next()
    task.runTask()
    OfflineTestSupport.resetAllCaches()
    GitHubClient.apiBaseUrl = server.baseUrl
    task.runTask()

    then:
    server.getDownloadCount(assetName) == 1
    File expected = GitSemverCache.binaryFile(new File(root, '.git-semver'), 'PSanetra/git-semver', 'v6.10.0', os, arch)
    expected.exists()
    GitSemverCache.metadataFileFor(expected).exists()
  }

  def "binary override runs tasks without cache and rejects missing, directory, or non-executable paths"() {
    setup:
    def root = fsFixture.getCurrentPath().toFile()
    OfflineTestSupport.initGitRepo(root)
    File overrideBin = new File(root, 'tools/custom-semver')
    OfflineTestSupport.createExecutableStub(overrideBin, [latestOutput: '7.7.7', nextStableOutput: '7.8.0'])
    Project project = ProjectBuilder.builder().withProjectDir(root).build()
    new GitSemverPlugin().apply(project)
    def ext = project.extensions.getByName(GitSemverPlugin.NAME)
    ext.binary.set(new File('tools/custom-semver'))

    when:
    def cur = project.getTasksByName(GitSemverCurrentVersionTask.NAME, false).iterator().next()
    def inst = project.getTasksByName(GitSemverInstallTask.NAME, false).iterator().next()
    def instAll = project.getTasksByName(GitSemverInstallAllTask.NAME, false).iterator().next()
    inst.runTask()
    instAll.runTask()
    cur.runTask()

    then:
    cur.currentVersion.get() == '7.7.7'
    !new File(root, '.git-semver').exists()
    server.requests.isEmpty()

    when: 'missing file'
    ext.binary.set(new File(root, 'tools/missing'))
    cur.runTask()
    then:
    IllegalArgumentException missingEx = thrown()
    missingEx.message.contains('does not exist')

    when: 'directory instead of file'
    ext.binary.set(new File(root, 'tools'))
    cur.runTask()
    then:
    IllegalArgumentException dirEx = thrown()
    dirEx.message.contains('not a regular file')

    when: 'non-executable file'
    File nonExec = new File(root, 'tools/non-exec')
    nonExec.text = '#!/bin/sh\necho hi\n'
    nonExec.setExecutable(false)
    ext.binary.set(nonExec)
    cur.runTask()
    then:
    IllegalArgumentException execEx = thrown()
    execEx.message.contains('not executable')
  }

  def "run GitSemverStatusTask handles clean, dirty, and non-git directories"() {
    setup:
    def repoDir = workDir.resolve('status-repo').toFile()
    OfflineTestSupport.initGitRepo(repoDir)
    Project repoProject = ProjectBuilder.builder().withProjectDir(repoDir).build()
    new GitSemverPlugin().apply(repoProject)
    def repoTask = repoProject.getTasksByName(GitSemverStatusTask.NAME, false).iterator().next()

    when:
    def cleanStatus = repoTask.runGitStatus([projectDir: repoDir])
    repoTask.runTask()

    then:
    cleanStatus.exit == 0
    cleanStatus.sout == ''

    when:
    new File(repoDir, 'dirty.txt').text = 'uncommitted'
    def dirtyStatus = repoTask.runGitStatus([projectDir: repoDir])
    repoTask.runTask()

    then:
    dirtyStatus.exit == 0
    dirtyStatus.sout.contains('dirty.txt')

    when:
    def nonGitDir = workDir.resolve('not-a-repo').toFile()
    nonGitDir.mkdirs()
    Project nonGitProject = ProjectBuilder.builder().withProjectDir(nonGitDir).build()
    new GitSemverPlugin().apply(nonGitProject)
    def nonGitTask = nonGitProject.getTasksByName(GitSemverStatusTask.NAME, false).iterator().next()
    def errorStatus = nonGitTask.runGitStatus([projectDir: nonGitDir])
    nonGitTask.runTask()

    then:
    noExceptionThrown()
    errorStatus.exit != 0
  }

  def "run GitSemverTagTask tags clean repo with default and custom prefix"() {
    setup:
    def root = workDir.resolve('tag-repo').toFile()
    OfflineTestSupport.initGitRepo(root)
    File argsLog = new File(root, 'stub-args.log')
    OfflineTestSupport.installStubBinary(root, [
      argsLog: argsLog,
      nextStableOutput: '1.3.0',
      nextUnstableOutput: '1.3.0-alpha.1'
    ])
    Project project = ProjectBuilder.builder().withProjectDir(root).build()
    new GitSemverPlugin().apply(project)
    def extension = project.extensions.getByName(GitSemverPlugin.NAME)
    def task = project.getTasksByName(GitSemverTagTask.NAME, false).iterator().next()

    when:
    task.runTask()

    then:
    OfflineTestSupport.runProcess(root, ['git', 'tag', '--list']).sout.readLines() == ['v1.3.0']

    when:
    extension.prefix.set('release-')
    extension.stable.set(false)
    task.runTask()

    then:
    OfflineTestSupport.runProcess(root, ['git', 'tag', '--list']).sout.readLines().sort() == ['release-1.3.0-alpha.1', 'v1.3.0']
    argsLog.readLines().last() == "next --stable=false -w ${root.absolutePath}"
  }

  def "run GitSemverTagTask fails without tagging on dirty tree or duplicate tag"() {
    setup:
    def root = workDir.resolve('tag-fail-repo').toFile()
    OfflineTestSupport.initGitRepo(root)
    OfflineTestSupport.installStubBinary(root, [nextStableOutput: '1.3.0'])
    Project project = ProjectBuilder.builder().withProjectDir(root).build()
    new GitSemverPlugin().apply(project)
    def task = project.getTasksByName(GitSemverTagTask.NAME, false).iterator().next()
    new File(root, 'dirty.txt').text = 'dirty'

    when:
    task.runTask()

    then:
    RuntimeException dirtyEx = thrown()
    dirtyEx.message == 'Unable to tag repository'
    OfflineTestSupport.runProcess(root, ['git', 'tag', '--list']).sout.trim() == ''

    when:
    new File(root, 'dirty.txt').delete()
    assert OfflineTestSupport.runProcess(root, ['git', 'tag', 'v1.3.0']).exit == 0
    task.runTask()

    then:
    RuntimeException dupEx = thrown()
    dupEx.message == 'Unable to tag repository'
  }

  def "GitSemverCurrentVersionTask and NextVersionTask handle non-git, empty, and worktree repos"() {
    setup:
    def nonGit = workDir.resolve('ng').toFile()
    nonGit.mkdirs()
    def emptyRepo = workDir.resolve('empty').toFile()
    OfflineTestSupport.initGitRepo(emptyRepo, false)
    def mainRepo = workDir.resolve('main').toFile()
    OfflineTestSupport.initGitRepo(mainRepo)
    def wtDir = workDir.resolve('wt').toFile()
    assert OfflineTestSupport.runProcess(mainRepo, ['git', 'worktree', 'add', wtDir.absolutePath]).exit == 0

    expect:
    [nonGit, emptyRepo, wtDir].every { dir ->
      Project p = ProjectBuilder.builder().withProjectDir(dir).build()
      new GitSemverPlugin().apply(p)
      def cur = p.getTasksByName(GitSemverCurrentVersionTask.NAME, false).iterator().next()
      def nxt = p.getTasksByName(GitSemverNextVersionTask.NAME, false).iterator().next()
      cur.runTask()
      nxt.runTask()
      cur.currentVersion.get() == '0.0.0'
    }
  }
}
