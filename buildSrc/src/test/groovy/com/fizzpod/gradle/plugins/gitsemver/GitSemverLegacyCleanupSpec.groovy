/* (C) 2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import java.nio.file.Path
import org.gradle.api.Project
import org.gradle.testfixtures.ProjectBuilder
import org.gradle.testkit.runner.BuildResult
import org.gradle.testkit.runner.GradleRunner
import org.gradle.testkit.runner.TaskOutcome
import spock.lang.Specification
import spock.lang.TempDir
import spock.lang.Unroll

class GitSemverLegacyCleanupSpec extends Specification {

  @TempDir
  Path workDir

  private File createProjectDir(String name, boolean initGit = true, boolean withCommit = true) {
    File dir = workDir.resolve(name).toFile()
    dir.mkdirs()
    if (initGit) {
      OfflineTestSupport.initGitRepo(dir, withCommit)
    }
    new File(dir, 'settings.gradle').text = "rootProject.name = '${name}'\n"
    new File(dir, 'gradle.properties').text = '''org.gradle.jvmargs=-Xmx384m -XX:ActiveProcessorCount=2
org.gradle.parallel=false
org.gradle.workers.max=1
'''
    return dir
  }

  private GradleRunner runner(File projectDir, Map<String, String> extraEnv = [:], String... args) {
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

  @Unroll
  def "direct GitSemverInstallation.install throws unwrapped IllegalArgumentException for '#repo'"() {
    given:
    File location = workDir.resolve('direct-install').toFile()

    when:
    GitSemverInstallation.install(repo, 'amd64', 'linux', 'v6.10.0', location)

    then:
    IllegalArgumentException ex = thrown()
    ex.message.contains('PSanetra/git-semver')
    ex.message.contains('boxheed/git-semver')
    !ex.message.contains('Connect to the release endpoint')

    where:
    repo << [
      'PSanetra/git-semver',
      'psanetra/git-semver',
      'https://github.com/PSanetra/git-semver.git'
    ]
  }

  @Unroll
  def "tasks fail fast on legacy repository '#repo' even with binary override and cached psanetra dir"() {
    given:
    File projectDir = createProjectDir("reject-task-${taskName}")
    File overrideBin = OfflineTestSupport.createExecutableStub(new File(projectDir, 'tools/bin'))
    File legacyScoped = OfflineTestSupport.installStubBinary(projectDir, [repository: 'PSanetra/git-semver', toolVersion: 'v6.10.0'])
    new File(projectDir, 'build.gradle').text = """plugins {
  id 'com.fizzpod.git-semver'
}
gitSemver {
  repository = '${repo}'
  binary = file('tools/bin')
}
"""

    when:
    BuildResult res = runner(projectDir, [:], taskName, '--console=plain').buildAndFail()

    then:
    res.output.contains('no longer supported')
    res.output.contains('boxheed/git-semver')
    legacyScoped.exists()
    overrideBin.exists()

    where:
    taskName            | repo
    'installSemver'     | 'PSanetra/git-semver'
    'installAllSemvers' | 'psanetra/git-semver'
    'semver'            | 'https://github.com/PSanetra/git-semver.git'
    'nextSemver'        | 'PSanetra/git-semver'
    'tagSemver'         | 'psanetra/git-semver'
  }

  def "legacy repository rejected via Gradle property and env var while help and gitStatus still succeed"() {
    given:
    File projectDir = createProjectDir('prop-env-reject')
    new File(projectDir, 'build.gradle').text = """plugins {
  id 'com.fizzpod.git-semver'
}
"""

    when: 'via -P property on semver'
    BuildResult propFail = runner(projectDir, [:], 'semver', '-PgitSemver.repository=psanetra/git-semver', '--console=plain').buildAndFail()

    then:
    propFail.output.contains('boxheed/git-semver')

    when: 'via env var on computedVersion'
    new File(projectDir, 'build.gradle').text = """plugins {
  id 'com.fizzpod.git-semver'
}
tasks.register('evalVersion') {
  doLast { println gitSemver.computedVersion.get() }
}
"""
    BuildResult envFail = runner(projectDir, [GIT_SEMVER_REPOSITORY: 'https://github.com/PSanetra/git-semver.git'], 'evalVersion', '--console=plain').buildAndFail()

    then:
    envFail.output.contains('boxheed/git-semver')

    when: 'unrelated tasks help and gitStatus still run when repository is set in DSL'
    new File(projectDir, 'build.gradle').text = """plugins {
  id 'com.fizzpod.git-semver'
}
gitSemver {
  repository = 'PSanetra/git-semver'
}
"""
    BuildResult okRes = runner(projectDir, [:], 'help', 'gitStatus', '--console=plain').build()

    then:
    okRes.task(':help').outcome == TaskOutcome.SUCCESS
    okRes.task(':gitStatus').outcome == TaskOutcome.SUCCESS
  }

  def "legacy repository fails fast in non-git and empty git directories via tasks and computedVersion"() {
    given:
    File nonGit = createProjectDir('legacy-nongit', false)
    File emptyGit = createProjectDir('legacy-empty', true, false)

    expect:
    [nonGit, emptyGit].every { File dir ->
      Project project = ProjectBuilder.builder().withProjectDir(dir).build()
      new GitSemverPlugin().apply(project)
      def ext = project.extensions.getByName(GitSemverPlugin.NAME)
      ext.repository.set('PSanetra/git-semver')
      def cur = project.tasks.getByName(GitSemverCurrentVersionTask.NAME)
      def nxt = project.tasks.getByName(GitSemverNextVersionTask.NAME)
      def tag = project.tasks.getByName(GitSemverTagTask.NAME)

      boolean allRejected = [cur, nxt, tag].every { task ->
        try {
          task.runTask()
          return false
        } catch (IllegalArgumentException e) {
          return e.message.contains('boxheed/git-semver')
        }
      }
      boolean vsRejected = false
      try {
        ext.computedVersion.get()
      } catch (RuntimeException e) {
        vsRejected = e.cause instanceof IllegalArgumentException && e.cause.message.contains('boxheed/git-semver')
      }
      return allRejected && vsRejected
    }
  }

  def "deprecated DSL members emit warnings while clean and blank defaults emit none"() {
    given:
    File projectDir = createProjectDir('deprecation-warnings')
    File argsLog = new File(projectDir, 'stub-args.log')
    OfflineTestSupport.installStubBinary(projectDir, [argsLog: argsLog, latestOutput: '1.2.3', nextStableOutput: '1.3.0'])

    when: 'clean default configuration emits zero deprecation warnings'
    new File(projectDir, 'build.gradle').text = """plugins {
  id 'com.fizzpod.git-semver'
}
version = gitSemver.computedVersion.get()
"""
    BuildResult cleanRes = runner(projectDir, [:], 'nextSemver', '--console=plain').build()

    then:
    cleanRes.task(':nextSemver').outcome == TaskOutcome.SUCCESS
    !cleanRes.output.contains('DEPRECATION WARNING')

    when: 'stable = true and blank flags emit zero deprecation warnings'
    new File(projectDir, 'build.gradle').text = """plugins {
  id 'com.fizzpod.git-semver'
}
gitSemver {
  stable = true
  flags = '   '
}
version = gitSemver.computedVersion.get()
"""
    BuildResult blankRes = runner(projectDir, [:], 'nextSemver', '--console=plain').build()

    then:
    blankRes.task(':nextSemver').outcome == TaskOutcome.SUCCESS
    !blankRes.output.contains('DEPRECATION WARNING')

    when: 'stable = false succeeds without passing --stable and emits deprecation warning'
    argsLog.text = ''
    new File(projectDir, 'build.gradle').text = """plugins {
  id 'com.fizzpod.git-semver'
}
gitSemver {
  stable = false
}
"""
    BuildResult stableRes = runner(projectDir, [:], 'nextSemver', '--console=plain').build()

    then:
    stableRes.task(':nextSemver').outcome == TaskOutcome.SUCCESS
    stableRes.output.contains('DEPRECATION WARNING')
    stableRes.output.contains('gitSemver.stable')
    argsLog.readLines().every { it == "next --repo ${projectDir.absolutePath} --json" }

    when: 'non-blank flags succeeds without passing legacy flags and emits deprecation warning'
    argsLog.text = ''
    new File(projectDir, 'build.gradle').text = """plugins {
  id 'com.fizzpod.git-semver'
}
gitSemver {
  flags = '--example'
}
"""
    BuildResult flagsRes = runner(projectDir, [:], 'nextSemver', '--console=plain').build()

    then:
    flagsRes.task(':nextSemver').outcome == TaskOutcome.SUCCESS
    flagsRes.output.contains('DEPRECATION WARNING')
    flagsRes.output.contains('gitSemver.flags')
    argsLog.readLines().every { it == "next --repo ${projectDir.absolutePath} --json" }

    when: 'evaluating gitSemver.resolve succeeds and emits deprecation warning'
    new File(projectDir, 'build.gradle').text = """plugins {
  id 'com.fizzpod.git-semver'
}
tasks.register('printResolve') {
  def val = gitSemver.resolve.toString()
  doLast { println "RESOLVED=\${val}" }
}
"""
    BuildResult resolveRes = runner(projectDir, [:], 'printResolve', '--console=plain').build()

    then:
    resolveRes.task(':printResolve').outcome == TaskOutcome.SUCCESS
    resolveRes.output.contains('RESOLVED=1.3.0-SNAPSHOT')
    resolveRes.output.contains('DEPRECATION WARNING')
    resolveRes.output.contains('gitSemver.resolve')
    resolveRes.output.contains('gitSemver.computedVersion')
  }
}
