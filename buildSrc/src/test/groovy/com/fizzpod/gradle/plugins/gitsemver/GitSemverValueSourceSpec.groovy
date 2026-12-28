/* (C) 2024-2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import java.nio.file.Path
import org.gradle.api.Project
import org.gradle.testfixtures.ProjectBuilder
import spock.lang.Specification
import spock.lang.TempDir

class GitSemverValueSourceSpec extends Specification {

  @TempDir
  Path tempDir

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

  def "computedVersion returns bare version for clean tagged state"() {
    given:
    def root = tempDir.resolve('clean-tagged').toFile()
    OfflineTestSupport.initGitRepo(root)
    OfflineTestSupport.installStubBinary(root, [
      latestOutput: '1.2.3',
      nextStableOutput: '1.2.3'
    ])
    Project project = ProjectBuilder.builder().withProjectDir(root).build()
    new GitSemverPlugin().apply(project)
    def extension = project.extensions.getByName(GitSemverPlugin.NAME)

    expect:
    extension.computedVersion.get() == '1.2.3'
    extension.resolve.toString() == '1.2.3'
  }

  private def createExtension(File root) {
    Project project = ProjectBuilder.builder().withProjectDir(root).build()
    new GitSemverPlugin().apply(project)
    return project.extensions.getByName(GitSemverPlugin.NAME)
  }

  def "computedVersion appends snapshotSuffix when ahead of tag or dirty"() {
    given:
    def root = tempDir.resolve('snapshot-repo').toFile()
    OfflineTestSupport.initGitRepo(root)
    OfflineTestSupport.installStubBinary(root, [
      latestOutput: '1.2.3',
      nextStableOutput: '1.3.0',
      nextUnstableOutput: '1.3.0-alpha.1'
    ])

    expect:
    createExtension(root).computedVersion.get() == '1.3.0-SNAPSHOT'

    when:
    def customExt = createExtension(root)
    customExt.snapshotSuffix.set('-rc')

    then:
    customExt.computedVersion.get() == '1.3.0-rc'

    when:
    OfflineTestSupport.installStubBinary(root, [
      latestOutput: '1.2.3',
      nextStableOutput: '1.2.3'
    ])
    new File(root, 'dirty.txt').text = 'uncommitted'

    then:
    createExtension(root).computedVersion.get() == '1.2.3-SNAPSHOT'
  }

  def "computedVersion passes configured stable flag to next invocation"() {
    given:
    def root = tempDir.resolve('unstable-repo').toFile()
    OfflineTestSupport.initGitRepo(root)
    File argsLog = new File(root, 'stub-args.log')
    OfflineTestSupport.installStubBinary(root, [
      argsLog: argsLog,
      latestOutput: '1.2.3',
      nextStableOutput: '1.3.0',
      nextUnstableOutput: '1.3.0-alpha.1'
    ])
    Project project = ProjectBuilder.builder().withProjectDir(root).build()
    new GitSemverPlugin().apply(project)
    def extension = project.extensions.getByName(GitSemverPlugin.NAME)
    extension.stable.set(false)

    when:
    String version = extension.computedVersion.get()

    then:
    version == '1.3.0-alpha.1-SNAPSHOT'
    argsLog.readLines().any { it == "next --stable=false -w ${root.absolutePath}" }
  }

  def "defaults to static version when not in a git repository"() {
    setup:
    def root = tempDir.resolve('not-git').toFile()
    root.mkdirs()
    Project project = ProjectBuilder.builder().withProjectDir(root).build()

    when:
    new GitSemverPlugin().apply(project)
    def extension = project.extensions.getByName(GitSemverPlugin.NAME)

    then:
    extension.computedVersion.get() == '0.0.0'
  }

  def "uses configured defaultVersion when not in a git repository"() {
    setup:
    def root = tempDir.resolve('custom-default').toFile()
    root.mkdirs()
    Project project = ProjectBuilder.builder().withProjectDir(root).build()

    when:
    new GitSemverPlugin().apply(project)
    def extension = project.extensions.getByName(GitSemverPlugin.NAME)
    extension.defaultVersion.set('1.0.0-static')

    then:
    extension.computedVersion.get() == '1.0.0-static'
  }

  def "defaults to static version when git repository has no commits"() {
    setup:
    def root = tempDir.resolve('no-commits').toFile()
    OfflineTestSupport.initGitRepo(root, false)
    Project project = ProjectBuilder.builder().withProjectDir(root).build()

    when:
    new GitSemverPlugin().apply(project)
    def extension = project.extensions.getByName(GitSemverPlugin.NAME)

    then:
    extension.computedVersion.get() == '0.0.0'
  }

  def "defaults to static version when in a git worktree"() {
    setup:
    def mainRepo = tempDir.resolve('main-repo').toFile()
    OfflineTestSupport.initGitRepo(mainRepo)
    def worktreeDir = tempDir.resolve('worktree').toFile()
    assert OfflineTestSupport.runProcess(mainRepo, ['git', 'worktree', 'add', worktreeDir.absolutePath]).exit == 0
    Project project = ProjectBuilder.builder().withProjectDir(worktreeDir).build()

    when:
    new GitSemverPlugin().apply(project)
    def extension = project.extensions.getByName(GitSemverPlugin.NAME)

    then:
    extension.computedVersion.get() == '0.0.0'
  }

  def "returns NO-PROJECT-DIR sentinel when projectDir parameter is absent"() {
    given:
    def root = tempDir.resolve('missing-param').toFile()
    root.mkdirs()
    Project project = ProjectBuilder.builder().withProjectDir(root).build()

    when:
    def provider = project.providers.of(GitSemverValueSource) { spec ->
      spec.parameters.defaultVersion.set('0.0.0')
    }

    then:
    provider.get() == '0.0.0-NO-PROJECT-DIR'
  }

  def "returns INSTALL-FAILED sentinel when binary is missing and download fails"() {
    given:
    def root = tempDir.resolve('install-fail').toFile()
    OfflineTestSupport.initGitRepo(root)
    Project project = ProjectBuilder.builder().withProjectDir(root).build()
    new GitSemverPlugin().apply(project)
    def extension = project.extensions.getByName(GitSemverPlugin.NAME)
    extension.version.set('v9.9.9')

    expect:
    extension.computedVersion.get() == '0.0.0-INSTALL-FAILED'
  }

  def "returns LATEST-FAILED sentinel when latest command exits non-zero"() {
    given:
    def root = tempDir.resolve('latest-fail').toFile()
    OfflineTestSupport.initGitRepo(root)
    OfflineTestSupport.installStubBinary(root, [latestExit: 1, latestErr: 'boom'])
    Project project = ProjectBuilder.builder().withProjectDir(root).build()
    new GitSemverPlugin().apply(project)
    def extension = project.extensions.getByName(GitSemverPlugin.NAME)

    expect:
    extension.computedVersion.get() == '0.0.0-LATEST-FAILED'
  }

  def "falls back to currentVersion when next command exits non-zero"() {
    given:
    def root = tempDir.resolve('next-fail').toFile()
    OfflineTestSupport.initGitRepo(root)
    OfflineTestSupport.installStubBinary(root, [
      latestOutput: '1.2.3',
      nextExit: 1,
      nextErr: 'next failed'
    ])

    expect:
    createExtension(root).computedVersion.get() == '1.2.3'

    when:
    new File(root, 'dirty.txt').text = 'dirty'

    then:
    createExtension(root).computedVersion.get() == '1.2.3-SNAPSHOT'
  }
}
