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

  def "computedVersion uses single Rust next --json call and treats stable=false as a no-op"() {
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
    version == '1.3.0-SNAPSHOT'
    argsLog.readLines() == ["next --repo ${root.absolutePath} --json"]
  }

  def "computedVersion marks snapshot when bump is non-null or next differs from current even on clean tree"() {
    given:
    def root = tempDir.resolve('bump-snapshot-repo').toFile()
    OfflineTestSupport.initGitRepo(root)

    when: 'explicit bump with equal current and next'
    OfflineTestSupport.installStubBinary(root, [
      latestOutput: '1.2.3',
      nextStableOutput: '1.2.3',
      bump: 'patch'
    ])
    then:
    createExtension(root).computedVersion.get() == '1.2.3-SNAPSHOT'

    when: 'null bump but next differs from current'
    OfflineTestSupport.installStubBinary(root, [
      latestOutput: '1.2.3',
      nextStableOutput: '1.2.4',
      bump: null
    ])
    then:
    createExtension(root).computedVersion.get() == '1.2.4-SNAPSHOT'

    when: 'clean with null bump and equal current and next'
    OfflineTestSupport.installStubBinary(root, [
      latestOutput: '1.2.3',
      nextStableOutput: '1.2.3',
      bump: null
    ])
    then:
    createExtension(root).computedVersion.get() == '1.2.3'
  }

  def "computedVersion fails fast with IllegalArgumentException when repository is PSanetra/git-semver"() {
    given:
    def nonGit = tempDir.resolve('legacy-non-git').toFile()
    nonGit.mkdirs()
    def withCacheAndOverride = tempDir.resolve('legacy-with-cache').toFile()
    OfflineTestSupport.initGitRepo(withCacheAndOverride)
    OfflineTestSupport.installStubBinary(withCacheAndOverride, [repository: 'PSanetra/git-semver'])
    File overrideBin = OfflineTestSupport.createExecutableStub(new File(withCacheAndOverride, 'tools/bin'))

    when: 'configured in non-git directory'
    def nonGitExt = createExtension(nonGit)
    nonGitExt.repository.set('PSanetra/git-semver')
    nonGitExt.computedVersion.get()

    then:
    RuntimeException nonGitEx = thrown()
    nonGitEx.cause instanceof IllegalArgumentException
    nonGitEx.cause.message.contains('PSanetra/git-semver')
    nonGitEx.cause.message.contains('boxheed/git-semver')

    when: 'configured with URL variant, cached psanetra dir, and binary override'
    def overrideExt = createExtension(withCacheAndOverride)
    overrideExt.repository.set('https://github.com/psanetra/git-semver.git')
    overrideExt.binary.set(overrideBin)
    overrideExt.computedVersion.get()

    then:
    RuntimeException overrideEx = thrown()
    overrideEx.cause instanceof IllegalArgumentException
    overrideEx.cause.message.contains('boxheed/git-semver')
  }

  def "pre-existing psanetra__git-semver cache is not reused by default boxheed/git-semver offline"() {
    given:
    def root = tempDir.resolve('psanetra-isolated-vs').toFile()
    OfflineTestSupport.initGitRepo(root)
    File legacyScoped = OfflineTestSupport.installStubBinary(root, [
      repository: 'PSanetra/git-semver',
      latestOutput: '9.9.9',
      nextStableOutput: '9.9.9'
    ])
    def extension = createExtension(root)

    expect:
    extension.computedVersion.get() == '0.0.0-INSTALL-FAILED'
    legacyScoped.exists()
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

  def "legacy flat cache offline is not executed or deleted and returns INSTALL-FAILED"() {
    given:
    def root = tempDir.resolve('legacy-vs').toFile()
    OfflineTestSupport.initGitRepo(root)
    File legacyBin = OfflineTestSupport.installLegacyFlatStubBinary(root, [latestOutput: '9.9.9', nextStableOutput: '9.9.9'])
    File unrelated = new File(root, '.git-semver/README.md')
    unrelated.text = 'preserve'
    def extension = createExtension(root)

    expect:
    extension.computedVersion.get() == '0.0.0-INSTALL-FAILED'
    legacyBin.exists()
    unrelated.exists()
    unrelated.text == 'preserve'
  }

  def "binary override runs computedVersion offline and rejects invalid paths"() {
    given:
    def root = tempDir.resolve('binary-override-vs').toFile()
    OfflineTestSupport.initGitRepo(root)
    File overrideBin = new File(root, 'tools/my-git-semver')
    OfflineTestSupport.createExecutableStub(overrideBin, [latestOutput: '3.4.5', nextStableOutput: '3.4.5'])
    def extension = createExtension(root)
    extension.binary.set(new File('tools/my-git-semver'))

    expect:
    extension.computedVersion.get() == '3.4.5'
    !new File(root, '.git-semver').exists()
    server.requests.isEmpty()

    when:
    def badExt = createExtension(root)
    badExt.binary.set(new File(root, 'tools/missing'))
    badExt.computedVersion.get()

    then:
    RuntimeException ex = thrown()
    ex.cause instanceof IllegalArgumentException
    ex.cause.message.contains('does not exist')
  }

  def "apiBaseUrl parameter installs from specified local release endpoint"() {
    given:
    def root = tempDir.resolve('api-base-vs').toFile()
    OfflineTestSupport.initGitRepo(root)
    OS.Family os = OS.getOs('current')
    OS.Arch arch = OS.getArch('current')
    String target = OfflineTestSupport.rustTargetFor(os, arch)
    String ext = os == OS.Family.WINDOWS ? '.zip' : '.tar.gz'
    String assetName = "git-semver-v2.1.0-${target}${ext}"
    byte[] archive = OfflineTestSupport.createRustArchiveBytes(
      tempDir,
      'v2.1.0',
      target,
      ext,
      StubBinaryFactory.rustStubScript([latestOutput: '2.1.0', nextStableOutput: '2.1.0'])
    )
    server.stubRustRelease('acme/custom-semver', 'v2.1.0', 'v2.1.0', [(assetName): archive])
    GitHubClient.apiBaseUrl = 'https://invalid.example.test'

    def extension = createExtension(root)
    extension.repository.set('acme/custom-semver')
    extension.version.set('v2.1.0')
    extension.apiBaseUrl.set(server.baseUrl)

    expect:
    extension.computedVersion.get() == '2.1.0'
    GitSemverCache.binaryFile(new File(root, '.git-semver'), 'acme/custom-semver', 'v2.1.0', os, arch).exists()
  }

  def "returns LATEST-FAILED sentinel when Rust next --json fails or emits invalid JSON"() {
    given:
    def root = tempDir.resolve('next-json-fail').toFile()
    OfflineTestSupport.initGitRepo(root)
    File argsLog = new File(root, 'stub-args.log')
    OfflineTestSupport.installStubBinary(root, [argsLog: argsLog, nextExit: 1, nextErr: 'boom'])

    expect:
    createExtension(root).computedVersion.get() == '0.0.0-LATEST-FAILED'
    argsLog.readLines() == ["next --repo ${root.absolutePath} --json"]

    when: 'plain-text stdout'
    OfflineTestSupport.installStubBinary(root, [nextRawOutput: '1.2.3'])
    then:
    createExtension(root).computedVersion.get() == '0.0.0-LATEST-FAILED'

    when: 'malformed JSON'
    OfflineTestSupport.installStubBinary(root, [nextRawOutput: '{bad'])
    then:
    createExtension(root).computedVersion.get() == '0.0.0-LATEST-FAILED'

    when: 'empty stdout on exit 0'
    OfflineTestSupport.installStubBinary(root, [nextRawOutput: ''])
    then:
    createExtension(root).computedVersion.get() == '0.0.0-LATEST-FAILED'

    when: 'missing bump key'
    OfflineTestSupport.installStubBinary(root, [nextRawOutput: '{"current":"1.2.3","next":"1.2.3"}'])
    then:
    createExtension(root).computedVersion.get() == '0.0.0-LATEST-FAILED'
  }

}
