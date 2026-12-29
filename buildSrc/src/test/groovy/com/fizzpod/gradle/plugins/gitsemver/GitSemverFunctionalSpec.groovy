/* (C) 2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import java.nio.file.Path
import org.gradle.testkit.runner.BuildResult
import org.gradle.testkit.runner.GradleRunner
import org.gradle.testkit.runner.TaskOutcome
import spock.lang.Specification
import spock.lang.TempDir

class GitSemverFunctionalSpec extends Specification {

  @TempDir
  Path projectPath

  File projectDir

  def setup() {
    projectDir = projectPath.toFile()
    OfflineTestSupport.initGitRepo(projectDir)
    new File(projectDir, 'settings.gradle').text = "rootProject.name = 'test-project'\n"
    new File(projectDir, 'gradle.properties').text = '''org.gradle.jvmargs=-Xmx384m -XX:ActiveProcessorCount=2
org.gradle.parallel=false
org.gradle.workers.max=1
'''
  }

  private void writeBuildFile(String extraConfig = '') {
    new File(projectDir, 'build.gradle').text = """plugins {
  id 'com.fizzpod.git-semver'
}
${extraConfig}
version = gitSemver.computedVersion.get()

tasks.register('printVersion') {
  doLast {
    println "PROJECT_VERSION=\${project.version}"
  }
}
"""
  }

  private void commitProjectFiles(String message = 'chore: add gradle build files') {
    assert OfflineTestSupport.runProcess(projectDir, ['git', 'add', '-A']).exit == 0
    assert OfflineTestSupport.runProcess(projectDir, ['git', 'commit', '--no-verify', '-m', message]).exit == 0
  }

  private GradleRunner runner(String... args) {
    Map<String, String> cleanEnv = new LinkedHashMap<>(System.getenv())
    ['GIT_INDEX_FILE', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_PREFIX'].each {
      cleanEnv.remove(it)
    }
    return GradleRunner.create()
      .withProjectDir(projectDir)
      .withPluginClasspath()
      .withTestKitDir(OfflineTestSupport.sharedTestKitDir())
      .withEnvironment(cleanEnv)
      .withArguments(args as List<String>)
  }

  def "semver and nextSemver tasks invoke Rust CLI by default and legacy CLI for PSanetra/git-semver"() {
    given:
    File argsLog = new File(projectDir, 'stub-args.log')
    OfflineTestSupport.installStubBinary(projectDir, [
      argsLog: argsLog,
      latestOutput: '  1.2.3 \n',
      nextStableOutput: '  1.3.0 \n',
      nextUnstableOutput: '  1.3.0-alpha.1 \n'
    ])
    writeBuildFile()

    when:
    BuildResult rustResult = runner('semver', 'nextSemver', '--console=plain').build()

    then:
    rustResult.task(':semver').outcome == TaskOutcome.SUCCESS
    rustResult.task(':nextSemver').outcome == TaskOutcome.SUCCESS
    rustResult.output.contains('1.2.3')
    rustResult.output.contains('1.3.0')
    argsLog.readLines().any { it == "current --repo ${projectDir.absolutePath}" }
    argsLog.readLines().any { it == "next --repo ${projectDir.absolutePath}" }

    when:
    argsLog.text = ''
    writeBuildFile('gitSemver { stable = false }')
    BuildResult rustStableFalseResult = runner('nextSemver', '--console=plain').build()

    then:
    rustStableFalseResult.task(':nextSemver').outcome == TaskOutcome.SUCCESS
    rustStableFalseResult.output.contains('1.3.0')
    argsLog.readLines().every { it == "next --repo ${projectDir.absolutePath}" || it == "current --repo ${projectDir.absolutePath}" }

    when:
    argsLog.text = ''
    OfflineTestSupport.installStubBinary(projectDir, [
      repository: 'PSanetra/git-semver',
      argsLog: argsLog,
      latestOutput: '1.2.3',
      nextStableOutput: '1.3.0',
      nextUnstableOutput: '1.3.0-alpha.1'
    ])
    writeBuildFile("gitSemver { repository = 'PSanetra/git-semver'; stable = false }")
    BuildResult legacyResult = runner('semver', 'nextSemver', '--console=plain').build()

    then:
    legacyResult.task(':semver').outcome == TaskOutcome.SUCCESS
    legacyResult.task(':nextSemver').outcome == TaskOutcome.SUCCESS
    legacyResult.output.contains('1.3.0-alpha.1')
    argsLog.readLines().any { it == "latest -w ${projectDir.absolutePath}" }
    argsLog.readLines().any { it == "next --stable=false -w ${projectDir.absolutePath}" }
  }

  def "gitStatus reports clean and dirty working trees"() {
    given:
    OfflineTestSupport.installStubBinary(projectDir)
    writeBuildFile()
    commitProjectFiles()

    when:
    BuildResult cleanResult = runner('gitStatus', '--console=plain').build()

    then:
    cleanResult.task(':gitStatus').outcome == TaskOutcome.SUCCESS
    cleanResult.output.contains('No Changes')

    when:
    new File(projectDir, 'dirty.txt').text = 'modified'
    BuildResult dirtyResult = runner('gitStatus', '--console=plain').build()

    then:
    dirtyResult.task(':gitStatus').outcome == TaskOutcome.SUCCESS
    dirtyResult.output.contains('dirty.txt')
  }

  def "tagSemver tags clean repo with configured prefix and fails on dirty tree"() {
    given:
    OfflineTestSupport.installStubBinary(projectDir, [nextStableOutput: '1.4.0'])
    writeBuildFile("gitSemver { prefix = 'rel-' }")
    commitProjectFiles()

    when:
    BuildResult okResult = runner('tagSemver', '--console=plain').build()

    then:
    okResult.task(':tagSemver').outcome == TaskOutcome.SUCCESS
    OfflineTestSupport.runProcess(projectDir, ['git', 'tag', '--list']).sout.readLines() == ['rel-1.4.0']

    when:
    new File(projectDir, 'dirty.txt').text = 'dirty'
    BuildResult failResult = runner('tagSemver', '--console=plain').buildAndFail()

    then:
    failResult.output.contains('Unable to tag repository')
    OfflineTestSupport.runProcess(projectDir, ['git', 'tag', '--list']).sout.readLines() == ['rel-1.4.0']
  }

  def "computedVersion wires into project.version across clean, ahead, dirty, and custom suffix"() {
    given:
    OfflineTestSupport.installStubBinary(projectDir, [
      latestOutput: '1.2.3',
      nextStableOutput: '1.2.3'
    ])
    writeBuildFile()
    commitProjectFiles()

    when:
    BuildResult cleanResult = runner('printVersion', '--console=plain').build()

    then:
    cleanResult.output.contains('PROJECT_VERSION=1.2.3')

    when:
    OfflineTestSupport.installStubBinary(projectDir, [
      latestOutput: '1.2.3',
      nextStableOutput: '1.3.0'
    ])
    BuildResult aheadResult = runner('printVersion', '--console=plain').build()

    then:
    aheadResult.output.contains('PROJECT_VERSION=1.3.0-SNAPSHOT')

    when:
    writeBuildFile("gitSemver { snapshotSuffix = '-dev' }")
    OfflineTestSupport.installStubBinary(projectDir, [
      latestOutput: '1.2.3',
      nextStableOutput: '1.2.3'
    ])
    new File(projectDir, 'dirty.txt').text = 'dirty'
    BuildResult dirtyResult = runner('printVersion', '--console=plain').build()

    then:
    dirtyResult.output.contains('PROJECT_VERSION=1.2.3-dev')
  }

  def "semver and nextSemver fail cleanly on non-zero stub exit"() {
    given:
    OfflineTestSupport.installStubBinary(projectDir, [
      latestExit: 1,
      latestErr: 'latest boom',
      nextExit: 2,
      nextErr: 'next boom'
    ])
    writeBuildFile()

    when:
    BuildResult latestFail = runner('semver', '--console=plain').buildAndFail()
    BuildResult nextFail = runner('nextSemver', '--console=plain').buildAndFail()

    then:
    latestFail.output.contains('Unable to run git-semver')
    nextFail.output.contains('Unable to run git-semver')
  }
}
