/* (C) 2024-2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import javax.inject.Inject
import org.gradle.api.DefaultTask
import org.gradle.api.Project
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.file.RegularFileProperty
import org.gradle.api.provider.Property
import org.gradle.api.tasks.Input
import org.gradle.api.tasks.InputDirectory
import org.gradle.api.tasks.InputFile
import org.gradle.api.tasks.Internal
import org.gradle.api.tasks.Optional as OptionalTask
import org.gradle.api.tasks.PathSensitive
import org.gradle.api.tasks.PathSensitivity
import org.gradle.api.tasks.TaskAction
import org.gradle.api.tasks.UntrackedTask
import org.gradle.process.ExecOperations

@UntrackedTask(because = 'This task requires git-semver execution output')
public abstract class GitSemverNextVersionTask extends DefaultTask {

  public static final String NAME = 'nextSemver'

  @Internal
  abstract Property<String> getCurrentVersion()

  @Internal
  abstract Property<String> getNextVersion()

  @Internal
  abstract Property<String> getBump()

  @PathSensitive(PathSensitivity.RELATIVE)
  @InputDirectory
  abstract DirectoryProperty getProjectDir()

  @Input
  abstract Property<String> getSemverDir()

  @Input
  abstract Property<String> getRepository()

  @Input
  abstract Property<String> getToolVersion()

  @Input
  @OptionalTask
  abstract Property<String> getOs()

  @Input
  @OptionalTask
  abstract Property<String> getArch()

  @Input
  abstract Property<Long> getTtl()

  @Input
  abstract Property<Boolean> getStable()

  @Input
  @OptionalTask
  abstract Property<String> getDefaultVersion()

  @InputFile
  @PathSensitive(PathSensitivity.NONE)
  @OptionalTask
  abstract RegularFileProperty getBinary()

  @Input
  @OptionalTask
  abstract Property<String> getApiBaseUrl()

  @Inject
  protected abstract ExecOperations getExecOperations()

  @Inject
  public GitSemverNextVersionTask() {
  }

  static register(Project project) {
    project.getLogger().info('Registering task {}', NAME)
    def taskContainer = project.getTasks()

    return taskContainer.register(NAME, GitSemverNextVersionTask) {
      it.group = GitSemverPlugin.GROUP
      it.description = 'Gets the next semantic version'
    }
  }

  @TaskAction
  public void runTask() {
    def context = [:]

    context.projectDir = getProjectDir().get().asFile
    context.semverDir = getSemverDir().get()
    context.repository = getRepository().get()
    context.version = getToolVersion().get()
    context.os = getOs().getOrNull()
    context.arch = getArch().getOrNull()
    context.ttl = getTtl().get()
    context.stable = getStable().get()
    context.defaultVersion = getDefaultVersion().getOrElse(GitSemverPluginExtension.DEFAULT_VERSION)
    context.binaryOverride = getBinary().getOrNull()?.asFile
    context.apiBaseUrl = getApiBaseUrl().getOrNull()

    GitSemverJsonParser.NextResult result = runStructured(getExecOperations(), context)
    this.getNextVersion().set(result.next)
    this.getCurrentVersion().set(result.current)
    this.getBump().set(result.bump)
    getLogger().lifecycle(result.next)
  }

  public static String run(ExecOperations execOperations, Map context) {
    return runStructured(execOperations, context).next
  }

  public static GitSemverJsonParser.NextResult runStructured(ExecOperations execOperations, Map context) {
    if (context == null) {
      throw new RuntimeException('Unable to run git-semver: missing execution context')
    }
    def repoStatus = GitRepoStatus.inspect(execOperations, context.projectDir)
    if (repoStatus != GitRepoStatus.State.VALID) {
      Loggy.warn(repoStatus.warningMessage(context.projectDir))
      String fallback = context.defaultVersion ?: GitSemverPluginExtension.DEFAULT_VERSION
      return new GitSemverJsonParser.NextResult(null, fallback, null)
    }
    boolean legacy = GitSemverReleaseTarget.isLegacyRepository(context.repository as String)
    context.mode = 'next'
    def resolved = Optional.ofNullable(context)
      .map { x -> GitSemverInstallTask.location(x) }
      .map { x -> GitSemverInstallTask.ttl(x) }
      .map { x -> GitSemverInstallTask.install(x) }
      .map { x -> GitSemverNextVersionTask.command(x) }
      .orElseThrow { -> new RuntimeException('Unable to run git-semver: unable to resolve git-semver binary') }
    def executed = Command.execute(execOperations, resolved)
    if (executed.exit != 0) {
      String errDetail = (executed.serr ?: '').toString().trim()
      Loggy.error('Could not determine next version (exit {}): {}', executed.exit, errDetail)
      throw new RuntimeException(
        errDetail ? "Unable to run git-semver: ${errDetail}" : "Unable to run git-semver (exit ${executed.exit})"
      )
    }
    String stdout = (executed.sout ?: '').toString()
    if (legacy) {
      return new GitSemverJsonParser.NextResult(null, stdout.trim(), null)
    }
    try {
      return GitSemverJsonParser.parseNext(stdout)
    } catch (IllegalArgumentException e) {
      Loggy.error('Invalid JSON output from git-semver next: {}', e.message)
      throw new RuntimeException("Unable to run git-semver: ${e.message}", e)
    }
  }

  static def command = Loggy.wrap({ x ->
    def commandParts = []
    commandParts.add(x.binary.getAbsolutePath())
    commandParts.add('next')
    if (GitSemverReleaseTarget.isLegacyRepository(x.repository as String)) {
      commandParts.add('--stable=' + x.stable)
      commandParts.add('-w')
      commandParts.add(x.projectDir.getAbsolutePath())
    } else {
      commandParts.add('--repo')
      commandParts.add(x.projectDir.getAbsolutePath())
      commandParts.add('--json')
    }
    x.commandParts = commandParts
    return x
  })
}
