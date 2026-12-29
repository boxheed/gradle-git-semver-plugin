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

tasks.named('nextSemver') {
  doLast {
    println "NEXT_CURRENT=\${currentVersion.getOrNull()}"
    println "NEXT_VERSION=\${nextVersion.getOrNull()}"
    println "NEXT_BUMP=\${bump.getOrNull()}"
  }
}

tasks.named('tagSemver') {
  doLast {
    println "TAG_CREATED=\${createdTag.getOrNull()}"
    println "TAG_VERSION=\${taggedVersion.getOrNull()}"
    println "TAG_KIND=\${tagKind.getOrNull()}"
    println "TAG_DRY_RUN=\${dryRun.getOrNull()}"
  }
}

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
    rustResult.output.contains('NEXT_CURRENT=1.2.3')
    rustResult.output.contains('NEXT_VERSION=1.3.0')
    rustResult.output.contains('NEXT_BUMP=minor')
    argsLog.readLines().any { it == "current --repo ${projectDir.absolutePath} --json" }
    argsLog.readLines().any { it == "next --repo ${projectDir.absolutePath} --json" }

    when:
    argsLog.text = ''
    writeBuildFile('gitSemver { stable = false }')
    BuildResult rustStableFalseResult = runner('nextSemver', '--console=plain').build()

    then:
    rustStableFalseResult.task(':nextSemver').outcome == TaskOutcome.SUCCESS
    rustStableFalseResult.output.contains('1.3.0')
    argsLog.readLines().every { it == "next --repo ${projectDir.absolutePath} --json" }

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
    legacyResult.output.contains('NEXT_CURRENT=null')
    legacyResult.output.contains('NEXT_VERSION=1.3.0-alpha.1')
    legacyResult.output.contains('NEXT_BUMP=null')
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

  def "tagSemver delegates to git-semver tag --json for default, custom, and empty prefix and enforces guardrails"() {
    given:
    File argsLog = new File(projectDir, 'stub-args.log')
    OfflineTestSupport.installStubBinary(projectDir, [argsLog: argsLog, nextStableOutput: '1.4.0'])
    writeBuildFile("gitSemver { prefix = 'rel-' }")
    commitProjectFiles()

    when:
    BuildResult okResult = runner('tagSemver', '--console=plain').build()

    then:
    okResult.task(':tagSemver').outcome == TaskOutcome.SUCCESS
    okResult.output.contains('TAG_CREATED=rel-1.4.0')
    okResult.output.contains('TAG_VERSION=1.4.0')
    okResult.output.contains('TAG_KIND=annotated')
    okResult.output.contains('TAG_DRY_RUN=false')
    OfflineTestSupport.runProcess(projectDir, ['git', 'tag', '--list']).sout.readLines() == ['rel-1.4.0']
    OfflineTestSupport.runProcess(projectDir, ['git', 'cat-file', '-t', 'rel-1.4.0']).sout.trim() == 'tag'
    argsLog.readLines().any { it == "tag --repo ${projectDir.absolutePath} --prefix rel- --json" }

    when: 'empty prefix creates bare annotated tag'
    writeBuildFile("gitSemver { prefix = '' }")
    commitProjectFiles('chore: empty prefix')
    BuildResult emptyPrefixResult = runner('tagSemver', '--console=plain').build()

    then:
    emptyPrefixResult.task(':tagSemver').outcome == TaskOutcome.SUCCESS
    OfflineTestSupport.runProcess(projectDir, ['git', 'cat-file', '-t', '1.4.0']).sout.trim() == 'tag'
    argsLog.readLines().any { it == "tag --repo ${projectDir.absolutePath} --prefix  --json" }

    when: 'dirty working tree fails without creating another tag'
    new File(projectDir, 'dirty.txt').text = 'dirty'
    BuildResult failResult = runner('tagSemver', '--console=plain').buildAndFail()

    then:
    failResult.output.contains('Unable to tag repository')
    OfflineTestSupport.runProcess(projectDir, ['git', 'tag', '--list']).sout.readLines().sort() == ['1.4.0', 'rel-1.4.0']

    when: 'null bump fails cleanly'
    new File(projectDir, 'dirty.txt').delete()
    OfflineTestSupport.installStubBinary(projectDir, [latestOutput: '1.4.0', nextStableOutput: '1.4.0', bump: null])
    BuildResult noBumpResult = runner('tagSemver', '--console=plain').buildAndFail()

    then:
    noBumpResult.output.contains('Unable to tag repository')
    noBumpResult.output.contains('bump')
  }

  def "computedVersion uses single next --json call and wires into project.version across clean, ahead, dirty, and custom suffix"() {
    given:
    File argsLog = new File(projectDir, 'stub-args.log')
    OfflineTestSupport.installStubBinary(projectDir, [
      argsLog: argsLog,
      latestOutput: '1.2.3',
      nextStableOutput: '1.2.3'
    ])
    writeBuildFile()
    commitProjectFiles()

    when:
    BuildResult cleanResult = runner('printVersion', '--console=plain').build()

    then:
    cleanResult.output.contains('PROJECT_VERSION=1.2.3')
    argsLog.readLines() == ["next --repo ${projectDir.absolutePath} --json"]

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

  def "semver, nextSemver, and tagSemver fail cleanly on non-zero exit and invalid JSON"() {
    given:
    OfflineTestSupport.installStubBinary(projectDir, [
      latestExit: 1,
      latestErr: 'latest boom',
      nextExit: 2,
      nextErr: 'next boom',
      tagExit: 3,
      tagErr: 'tag boom'
    ])
    writeBuildFile()

    when:
    BuildResult latestFail = runner('semver', '--console=plain').buildAndFail()
    BuildResult nextFail = runner('nextSemver', '--console=plain').buildAndFail()
    BuildResult tagFail = runner('tagSemver', '--console=plain').buildAndFail()

    then:
    latestFail.output.contains('Unable to run git-semver')
    nextFail.output.contains('Unable to run git-semver')
    tagFail.output.contains('Unable to tag repository')

    when: 'plain-text stdout is strictly rejected in Rust mode'
    OfflineTestSupport.installStubBinary(projectDir, [
      currentRawOutput: '1.2.3',
      nextRawOutput: '1.3.0',
      tagRawOutput: 'v1.3.0'
    ])
    BuildResult badCur = runner('semver', '--console=plain').buildAndFail()
    BuildResult badNext = runner('nextSemver', '--console=plain').buildAndFail()
    BuildResult badTag = runner('tagSemver', '--console=plain').buildAndFail()
    BuildResult badComputed = runner('printVersion', '--console=plain').build()

    then:
    badCur.output.contains('Unable to run git-semver')
    badNext.output.contains('Unable to run git-semver')
    badTag.output.contains('Unable to tag repository')
    badComputed.output.contains('PROJECT_VERSION=0.0.0-LATEST-FAILED')
  }
}
