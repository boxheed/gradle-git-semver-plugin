/* (C) 2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import java.nio.file.Path
import org.gradle.testkit.runner.BuildResult
import org.gradle.testkit.runner.GradleRunner
import org.gradle.testkit.runner.TaskOutcome
import spock.lang.Specification
import spock.lang.TempDir

class GitSemverOverridesAndCacheFunctionalSpec extends Specification {

  @TempDir
  Path projectPath

  File projectDir
  OfflineTestSupport.OfflineGitHubServer server

  def setup() {
    OfflineTestSupport.resetAllCaches()
    projectDir = projectPath.toFile()
    OfflineTestSupport.initGitRepo(projectDir)
    new File(projectDir, 'settings.gradle').text = "rootProject.name = 'override-project'\n"
    new File(projectDir, 'gradle.properties').text = '''org.gradle.jvmargs=-Xmx384m -XX:ActiveProcessorCount=2
org.gradle.parallel=false
org.gradle.workers.max=1
'''
    server = new OfflineTestSupport.OfflineGitHubServer()
  }

  def cleanup() {
    server?.close()
    OfflineTestSupport.resetAllCaches()
  }

  private void writeBuildFile(String extraConfig = '') {
    new File(projectDir, 'build.gradle').text = """plugins {
  id 'com.fizzpod.git-semver'
}
${extraConfig}
version = gitSemver.computedVersion.get()

tasks.register('printConfig') {
  def repo = gitSemver.repository
  def ver = gitSemver.version
  def loc = gitSemver.location
  def bin = gitSemver.binary
  def api = gitSemver.apiBaseUrl
  def projVer = project.version.toString()
  doLast {
    println "CFG_REPO=\${repo.getOrNull()}"
    println "CFG_VERSION=\${ver.getOrNull()}"
    println "CFG_LOCATION=\${loc.getOrNull()}"
    println "CFG_BINARY=\${bin.getOrNull()?.absolutePath}"
    println "CFG_API=\${api.getOrNull()}"
    println "PROJECT_VERSION=\${projVer}"
  }
}
"""
  }

  private void commitProjectFiles() {
    assert OfflineTestSupport.runProcess(projectDir, ['git', 'add', '-A']).exit == 0
    assert OfflineTestSupport.runProcess(projectDir, ['git', 'commit', '--no-verify', '-m', 'chore: add build files']).exit == 0
  }

  private GradleRunner runner(Map<String, String> extraEnv = [:], String... args) {
    Map<String, String> cleanEnv = new LinkedHashMap<>(System.getenv())
    ['GIT_INDEX_FILE', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_PREFIX',
     'GIT_SEMVER_REPOSITORY', 'GIT_SEMVER_VERSION', 'GIT_SEMVER_LOCATION',
     'GIT_SEMVER_BINARY', 'GIT_SEMVER_API_BASE_URL'].each {
      cleanEnv.remove(it)
    }
    cleanEnv.putAll(extraEnv)
    return GradleRunner.create()
      .withProjectDir(projectDir)
      .withPluginClasspath()
      .withTestKitDir(OfflineTestSupport.sharedTestKitDir())
      .withEnvironment(cleanEnv)
      .withArguments(args as List<String>)
  }

  def "override precedence enforces DSL > Gradle property > env var > default"() {
    given:
    File envBin = OfflineTestSupport.createExecutableStub(new File(projectDir, 'tools/env-bin'), [latestOutput: '1.0.0', nextStableOutput: '1.0.0'])
    File propBin = OfflineTestSupport.createExecutableStub(new File(projectDir, 'tools/prop-bin'), [latestOutput: '2.0.0', nextStableOutput: '2.0.0'])
    File dslBin = OfflineTestSupport.createExecutableStub(new File(projectDir, 'tools/dsl-bin'), [latestOutput: '3.0.0', nextStableOutput: '3.0.0'])
    writeBuildFile()

    when: 'env vars only'
    BuildResult envRes = runner([
      GIT_SEMVER_REPOSITORY: 'env-org/repo',
      GIT_SEMVER_VERSION: 'v1.0.0',
      GIT_SEMVER_LOCATION: 'env-cache',
      GIT_SEMVER_BINARY: 'tools/env-bin',
      GIT_SEMVER_API_BASE_URL: 'http://127.0.0.1:10001'
    ], 'printConfig', '--console=plain').build()

    then:
    envRes.output.contains('CFG_REPO=env-org/repo')
    envRes.output.contains('CFG_VERSION=v1.0.0')
    envRes.output.contains('CFG_LOCATION=env-cache')
    envRes.output.contains("CFG_BINARY=${envBin.absolutePath}")
    envRes.output.contains('CFG_API=http://127.0.0.1:10001')
    envRes.output.contains('PROJECT_VERSION=1.0.0')

    when: 'Gradle properties override env vars'
    BuildResult propRes = runner([
      GIT_SEMVER_REPOSITORY: 'env-org/repo',
      GIT_SEMVER_VERSION: 'v1.0.0',
      GIT_SEMVER_LOCATION: 'env-cache',
      GIT_SEMVER_BINARY: 'tools/env-bin',
      GIT_SEMVER_API_BASE_URL: 'http://127.0.0.1:10001'
    ], 'printConfig', '--console=plain',
      '-PgitSemver.repository=prop-org/repo',
      '-PgitSemver.version=v2.0.0',
      '-PgitSemver.location=prop-cache',
      '-PgitSemver.binary=tools/prop-bin',
      '-PgitSemver.apiBaseUrl=http://127.0.0.1:10002'
    ).build()

    then:
    propRes.output.contains('CFG_REPO=prop-org/repo')
    propRes.output.contains('CFG_VERSION=v2.0.0')
    propRes.output.contains('CFG_LOCATION=prop-cache')
    propRes.output.contains("CFG_BINARY=${propBin.absolutePath}")
    propRes.output.contains('CFG_API=http://127.0.0.1:10002')
    propRes.output.contains('PROJECT_VERSION=2.0.0')

    when: 'DSL overrides Gradle properties and env vars'
    writeBuildFile("""gitSemver {
  repository = 'dsl-org/repo'
  version = 'v3.0.0'
  location = 'dsl-cache'
  binary = file('tools/dsl-bin')
  apiBaseUrl = 'http://127.0.0.1:10003'
}""")
    BuildResult dslRes = runner([
      GIT_SEMVER_REPOSITORY: 'env-org/repo',
      GIT_SEMVER_VERSION: 'v1.0.0',
      GIT_SEMVER_LOCATION: 'env-cache',
      GIT_SEMVER_BINARY: 'tools/env-bin',
      GIT_SEMVER_API_BASE_URL: 'http://127.0.0.1:10001'
    ], 'printConfig', '--console=plain',
      '-PgitSemver.repository=prop-org/repo',
      '-PgitSemver.version=v2.0.0',
      '-PgitSemver.location=prop-cache',
      '-PgitSemver.binary=tools/prop-bin',
      '-PgitSemver.apiBaseUrl=http://127.0.0.1:10002'
    ).build()

    then:
    dslRes.output.contains('CFG_REPO=dsl-org/repo')
    dslRes.output.contains('CFG_VERSION=v3.0.0')
    dslRes.output.contains('CFG_LOCATION=dsl-cache')
    dslRes.output.contains("CFG_BINARY=${dslBin.absolutePath}")
    dslRes.output.contains('CFG_API=http://127.0.0.1:10003')
    dslRes.output.contains('PROJECT_VERSION=3.0.0')
  }

  def "local binary override runs tasks completely offline and fails cleanly when invalid"() {
    given:
    OfflineTestSupport.createExecutableStub(new File(projectDir, 'tools/local-bin'), [
      latestOutput: '4.5.5',
      nextStableOutput: '4.5.6',
      bump: 'patch'
    ])
    writeBuildFile()
    commitProjectFiles()

    when:
    BuildResult res = runner([:], 'printConfig', 'semver', 'nextSemver', 'tagSemver', '-PgitSemver.binary=tools/local-bin', '--console=plain').build()

    then:
    res.task(':semver').outcome == TaskOutcome.SUCCESS
    res.task(':nextSemver').outcome == TaskOutcome.SUCCESS
    res.task(':tagSemver').outcome == TaskOutcome.SUCCESS
    res.output.contains('PROJECT_VERSION=4.5.6-SNAPSHOT')
    !new File(projectDir, '.git-semver').exists()
    OfflineTestSupport.runProcess(projectDir, ['git', 'tag', '--list']).sout.readLines() == ['v4.5.6']
    OfflineTestSupport.runProcess(projectDir, ['git', 'cat-file', '-t', 'v4.5.6']).sout.trim() == 'tag'

    when: 'invalid missing path'
    BuildResult missingRes = runner([:], 'printConfig', '-PgitSemver.binary=tools/does-not-exist', '--console=plain').buildAndFail()

    then:
    missingRes.output.contains('does not exist')

    when: 'directory instead of regular file'
    BuildResult dirRes = runner([:], 'printConfig', '-PgitSemver.binary=tools', '--console=plain').buildAndFail()

    then:
    dirRes.output.contains('not a regular file')

    when: 'non-executable file'
    File nonExec = new File(projectDir, 'tools/non-exec')
    nonExec.text = '#!/bin/sh\necho hi\n'
    nonExec.setExecutable(false)
    BuildResult nonExecRes = runner([:], 'printConfig', '-PgitSemver.binary=tools/non-exec', '--console=plain').buildAndFail()

    then:
    nonExecRes.output.contains('not executable')
  }

  def "absolute location override installs and reads directly from the absolute directory"() {
    given:
    File absCacheProp = projectPath.resolveSibling("${projectPath.fileName}-abs-prop-cache").toFile()
    File absCacheEnv = projectPath.resolveSibling("${projectPath.fileName}-abs-env-cache").toFile()
    OS.Family os = OS.getOs('current')
    OS.Arch arch = OS.getArch('current')
    String target = OfflineTestSupport.rustTargetFor(os, arch)
    String ext = os == OS.Family.WINDOWS ? '.zip' : '.tar.gz'
    String assetName = "git-semver-v0.2.0-${target}${ext}"
    byte[] archive = OfflineTestSupport.createRustArchiveBytes(
      projectPath, 'v0.2.0', target, ext, StubBinaryFactory.rustStubScript([latestOutput: '0.2.0', nextStableOutput: '0.2.0'])
    )
    server.stubRustRelease('boxheed/git-semver', 'v0.2.0', 'v0.2.0', [(assetName): archive])
    writeBuildFile()

    when: 'configured via Gradle property'
    BuildResult propRes = runner(
      [:],
      'installSemver',
      'semver',
      'printConfig',
      "-PgitSemver.apiBaseUrl=${server.baseUrl}",
      '-PgitSemver.version=v0.2.0',
      "-PgitSemver.location=${absCacheProp.absolutePath}",
      '--console=plain'
    ).build()

    then:
    propRes.task(':installSemver').outcome == TaskOutcome.SUCCESS
    propRes.task(':semver').outcome == TaskOutcome.SUCCESS
    propRes.output.contains('PROJECT_VERSION=0.2.0')
    GitSemverCache.binaryFile(absCacheProp, 'boxheed/git-semver', 'v0.2.0', os, arch).exists()
    !new File(projectDir, absCacheProp.path.replaceFirst('^/', '')).exists()

    when: 'configured via environment variable'
    BuildResult envRes = runner(
      [
        GIT_SEMVER_API_BASE_URL: server.baseUrl,
        GIT_SEMVER_VERSION: 'v0.2.0',
        GIT_SEMVER_LOCATION: absCacheEnv.absolutePath
      ],
      'installSemver',
      'semver',
      'printConfig',
      '--console=plain'
    ).build()

    then:
    envRes.task(':installSemver').outcome == TaskOutcome.SUCCESS
    envRes.task(':semver').outcome == TaskOutcome.SUCCESS
    envRes.output.contains('PROJECT_VERSION=0.2.0')
    GitSemverCache.binaryFile(absCacheEnv, 'boxheed/git-semver', 'v0.2.0', os, arch).exists()
    !new File(projectDir, absCacheEnv.path.replaceFirst('^/', '')).exists()

    cleanup:
    GitSemverCache.deleteRecursively(absCacheProp?.toPath())
    GitSemverCache.deleteRecursively(absCacheEnv?.toPath())
  }

  def "default boxheed/git-semver isolates against psanetra__git-semver and legacy flat cache while custom forks use SHA256SUMS"() {
    given:
    OS.Family os = OS.getOs('current')
    OS.Arch arch = OS.getArch('current')
    String target = OfflineTestSupport.rustTargetFor(os, arch)
    String ext = os == OS.Family.WINDOWS ? '.zip' : '.tar.gz'
    String rustAsset = "git-semver-v0.2.0-${target}${ext}"
    String forkAsset = "git-semver-v0.3.0-${target}${ext}"
    byte[] rustArchive = OfflineTestSupport.createRustArchiveBytes(
      projectPath, 'v0.2.0', target, ext, StubBinaryFactory.rustStubScript([latestOutput: '0.2.0', nextStableOutput: '0.2.0'])
    )
    byte[] forkArchive = OfflineTestSupport.createRustArchiveBytes(
      projectPath, 'v0.3.0', target, ext, StubBinaryFactory.rustStubScript([latestOutput: '0.3.0', nextStableOutput: '0.3.0'])
    )

    File legacyScoped = OfflineTestSupport.installStubBinary(projectDir, [repository: 'PSanetra/git-semver', toolVersion: 'v6.10.0', latestOutput: '8.8.8', nextStableOutput: '8.8.8'])
    File legacyFlat = OfflineTestSupport.installLegacyFlatStubBinary(projectDir, [latestOutput: '9.9.9', nextStableOutput: '9.9.9'])
    File userNote = new File(projectDir, '.git-semver/README.md')
    userNote.text = 'preserve me'
    writeBuildFile()

    when: 'offline legacy caches fail with INSTALL-FAILED and preserve files'
    BuildResult offlineRes = runner([:], 'printConfig', "-PgitSemver.apiBaseUrl=${server.baseUrl}", '--console=plain').build()

    then:
    offlineRes.output.contains('PROJECT_VERSION=0.0.0-INSTALL-FAILED')
    offlineRes.output.contains('Ignoring legacy flat git-semver cache file(s)')
    legacyScoped.exists()
    legacyFlat.exists()
    userNote.exists()
    userNote.text == 'preserve me'

    when: 'server provides boxheed/git-semver and custom Rust fork (both with SHA256SUMS)'
    server.stubRustRelease('boxheed/git-semver', 'v0.2.0', 'v0.2.0', [(rustAsset): rustArchive])
    server.stubRustRelease('acme/custom-semver', 'v0.3.0', 'v0.3.0', [(forkAsset): forkArchive])
    BuildResult rustRes = runner([:], 'printConfig', "-PgitSemver.apiBaseUrl=${server.baseUrl}", '-PgitSemver.version=v0.2.0', '--console=plain').build()
    BuildResult forkRes = runner([:], 'printConfig', "-PgitSemver.apiBaseUrl=${server.baseUrl}", '-PgitSemver.repository=acme/custom-semver', '-PgitSemver.version=v0.3.0', '--console=plain').build()

    then:
    rustRes.output.contains('CFG_REPO=boxheed/git-semver')
    rustRes.output.contains('PROJECT_VERSION=0.2.0')
    rustRes.output.contains('Ignoring legacy flat git-semver cache file(s)')
    forkRes.output.contains('CFG_REPO=acme/custom-semver')
    forkRes.output.contains('PROJECT_VERSION=0.3.0')
    legacyScoped.exists()
    legacyFlat.exists()
    userNote.exists()
    GitSemverCache.binaryFile(new File(projectDir, '.git-semver'), 'boxheed/git-semver', 'v0.2.0', os, arch).exists()
    GitSemverCache.binaryFile(new File(projectDir, '.git-semver'), 'acme/custom-semver', 'v0.3.0', os, arch).exists()
  }

  def "configuration cache reuses unchanged builds and invalidates when overrides change"() {
    given:
    OfflineTestSupport.createExecutableStub(new File(projectDir, 'tools/bin-a'), [latestOutput: '1.1.1', nextStableOutput: '1.1.1'])
    OfflineTestSupport.createExecutableStub(new File(projectDir, 'tools/bin-b'), [latestOutput: '2.2.2', nextStableOutput: '2.2.2'])
    writeBuildFile()

    when: 'first run stores configuration cache'
    BuildResult run1 = runner([:], 'printConfig', 'semver', 'nextSemver', '--configuration-cache', '--console=plain', '-PgitSemver.binary=tools/bin-a', '-PgitSemver.repository=org-a/repo', '-PgitSemver.version=v1.1.1', '-PgitSemver.location=.cache-a', '-PgitSemver.apiBaseUrl=http://127.0.0.1:11111').build()

    then:
    run1.output.contains('PROJECT_VERSION=1.1.1')
    run1.output.contains('Configuration cache entry stored')

    when: 'second run with identical inputs reuses configuration cache'
    BuildResult run2 = runner([:], 'printConfig', 'semver', 'nextSemver', '--configuration-cache', '--console=plain', '-PgitSemver.binary=tools/bin-a', '-PgitSemver.repository=org-a/repo', '-PgitSemver.version=v1.1.1', '-PgitSemver.location=.cache-a', '-PgitSemver.apiBaseUrl=http://127.0.0.1:11111').build()

    then:
    run2.output.contains('PROJECT_VERSION=1.1.1')
    run2.output.contains('Reusing configuration cache')

    when: 'changing binary invalidates configuration cache'
    BuildResult run3 = runner([:], 'printConfig', 'semver', 'nextSemver', '--configuration-cache', '--console=plain', '-PgitSemver.binary=tools/bin-b', '-PgitSemver.repository=org-a/repo', '-PgitSemver.version=v1.1.1', '-PgitSemver.location=.cache-a', '-PgitSemver.apiBaseUrl=http://127.0.0.1:11111').build()

    then:
    run3.output.contains('PROJECT_VERSION=2.2.2')
    !run3.output.contains('Reusing configuration cache')

    when: 'changing repository invalidates configuration cache'
    BuildResult run4 = runner([:], 'printConfig', 'semver', 'nextSemver', '--configuration-cache', '--console=plain', '-PgitSemver.binary=tools/bin-b', '-PgitSemver.repository=org-b/repo', '-PgitSemver.version=v1.1.1', '-PgitSemver.location=.cache-a', '-PgitSemver.apiBaseUrl=http://127.0.0.1:11111').build()

    then:
    run4.output.contains('CFG_REPO=org-b/repo')
    !run4.output.contains('Reusing configuration cache')

    when: 'changing version invalidates configuration cache'
    BuildResult run5 = runner([:], 'printConfig', 'semver', 'nextSemver', '--configuration-cache', '--console=plain', '-PgitSemver.binary=tools/bin-b', '-PgitSemver.repository=org-b/repo', '-PgitSemver.version=v2.2.2', '-PgitSemver.location=.cache-a', '-PgitSemver.apiBaseUrl=http://127.0.0.1:11111').build()

    then:
    run5.output.contains('CFG_VERSION=v2.2.2')
    !run5.output.contains('Reusing configuration cache')

    when: 'changing location invalidates configuration cache'
    BuildResult run6 = runner([:], 'printConfig', 'semver', 'nextSemver', '--configuration-cache', '--console=plain', '-PgitSemver.binary=tools/bin-b', '-PgitSemver.repository=org-b/repo', '-PgitSemver.version=v2.2.2', '-PgitSemver.location=.cache-b', '-PgitSemver.apiBaseUrl=http://127.0.0.1:11111').build()

    then:
    run6.output.contains('CFG_LOCATION=.cache-b')
    !run6.output.contains('Reusing configuration cache')

    when: 'changing apiBaseUrl invalidates configuration cache'
    BuildResult run7 = runner([:], 'printConfig', 'semver', 'nextSemver', '--configuration-cache', '--console=plain', '-PgitSemver.binary=tools/bin-b', '-PgitSemver.repository=org-b/repo', '-PgitSemver.version=v2.2.2', '-PgitSemver.location=.cache-b', '-PgitSemver.apiBaseUrl=http://127.0.0.1:22222').build()

    then:
    run7.output.contains('CFG_API=http://127.0.0.1:22222')
    !run7.output.contains('Reusing configuration cache')
  }

  def "configuration cache reuses unchanged env var builds and invalidates when env vars change"() {
    given:
    OfflineTestSupport.createExecutableStub(new File(projectDir, 'tools/env-a'), [latestOutput: '1.1.1', nextStableOutput: '1.1.1'])
    OfflineTestSupport.createExecutableStub(new File(projectDir, 'tools/env-b'), [latestOutput: '2.2.2', nextStableOutput: '2.2.2'])
    writeBuildFile()
    Map<String, String> baseEnv = [
      GIT_SEMVER_BINARY: 'tools/env-a',
      GIT_SEMVER_REPOSITORY: 'env-a/repo',
      GIT_SEMVER_VERSION: 'v1.1.1',
      GIT_SEMVER_API_BASE_URL: 'http://127.0.0.1:31111'
    ]

    when: 'first run stores configuration cache'
    BuildResult run1 = runner(baseEnv, 'printConfig', 'semver', '--configuration-cache', '--console=plain').build()

    then:
    run1.output.contains('PROJECT_VERSION=1.1.1')
    run1.output.contains('Configuration cache entry stored')

    when: 'second run with identical env vars reuses configuration cache'
    BuildResult run2 = runner(baseEnv, 'printConfig', 'semver', '--configuration-cache', '--console=plain').build()

    then:
    run2.output.contains('PROJECT_VERSION=1.1.1')
    run2.output.contains('Reusing configuration cache')

    when: 'changing GIT_SEMVER_BINARY invalidates configuration cache'
    BuildResult run3 = runner(baseEnv + [GIT_SEMVER_BINARY: 'tools/env-b'], 'printConfig', 'semver', '--configuration-cache', '--console=plain').build()

    then:
    run3.output.contains('PROJECT_VERSION=2.2.2')
    !run3.output.contains('Reusing configuration cache')

    when: 'changing GIT_SEMVER_REPOSITORY invalidates configuration cache'
    BuildResult run4 = runner(baseEnv + [GIT_SEMVER_BINARY: 'tools/env-b', GIT_SEMVER_REPOSITORY: 'env-b/repo'], 'printConfig', 'semver', '--configuration-cache', '--console=plain').build()

    then:
    run4.output.contains('CFG_REPO=env-b/repo')
    !run4.output.contains('Reusing configuration cache')

    when: 'changing GIT_SEMVER_VERSION invalidates configuration cache'
    BuildResult run5 = runner(baseEnv + [GIT_SEMVER_BINARY: 'tools/env-b', GIT_SEMVER_REPOSITORY: 'env-b/repo', GIT_SEMVER_VERSION: 'v2.2.2'], 'printConfig', 'semver', '--configuration-cache', '--console=plain').build()

    then:
    run5.output.contains('CFG_VERSION=v2.2.2')
    !run5.output.contains('Reusing configuration cache')

    when: 'changing GIT_SEMVER_API_BASE_URL invalidates configuration cache'
    BuildResult run6 = runner(baseEnv + [GIT_SEMVER_BINARY: 'tools/env-b', GIT_SEMVER_REPOSITORY: 'env-b/repo', GIT_SEMVER_VERSION: 'v2.2.2', GIT_SEMVER_API_BASE_URL: 'http://127.0.0.1:32222'], 'printConfig', 'semver', '--configuration-cache', '--console=plain').build()

    then:
    run6.output.contains('CFG_API=http://127.0.0.1:32222')
    !run6.output.contains('Reusing configuration cache')
  }
}
