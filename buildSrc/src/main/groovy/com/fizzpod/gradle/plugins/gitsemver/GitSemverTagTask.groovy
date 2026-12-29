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
public abstract class GitSemverTagTask extends DefaultTask {

  public static final String NAME = 'tagSemver'

  @Internal
  abstract Property<String> getCreatedTag()

  @Internal
  abstract Property<String> getTaggedVersion()

  @Internal
  abstract Property<String> getTagKind()

  @Internal
  abstract Property<Boolean> getDryRun()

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
  abstract Property<String> getPrefix()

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
  public GitSemverTagTask() {
  }

  static register(Project project) {
    project.getLogger().info('Registering task {}', NAME)
    def taskContainer = project.getTasks()

    return taskContainer.register(NAME, GitSemverTagTask) {
      it.group = GitSemverPlugin.GROUP
      it.description = 'Tags the repository with the next semantic version'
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
    context.prefix = getPrefix().get()
    context.binaryOverride = getBinary().getOrNull()?.asFile
    context.apiBaseUrl = getApiBaseUrl().getOrNull()

    def tag = run(getExecOperations(), context)
    this.getCreatedTag().set(tag.createdTag as String)
    this.getTaggedVersion().set(tag.taggedVersion as String)
    this.getTagKind().set(tag.tagKind as String)
    this.getDryRun().set(tag.dryRun as Boolean)
    Loggy.lifecycle('Tagged repository with: \n{}', tag.createdTag)
  }

  public static Map run(ExecOperations execOperations, Map context) {
    if (context == null) {
      throw new RuntimeException('Unable to tag repository: missing execution context')
    }
    if (GitSemverReleaseTarget.isLegacyRepository(context.repository as String)) {
      return runLegacy(execOperations, context)
    }
    return runRust(execOperations, context)
  }

  private static Map runRust(ExecOperations execOperations, Map context) {
    context.mode = 'tag'
    def resolved = Optional.ofNullable(context)
      .map { x -> GitSemverInstallTask.location(x) }
      .map { x -> GitSemverInstallTask.ttl(x) }
      .map { x -> GitSemverInstallTask.install(x) }
      .map { x -> GitSemverTagTask.rustCommand(x) }
      .orElseThrow { -> new RuntimeException('Unable to tag repository: unable to resolve git-semver binary') }
    def executed = Command.execute(execOperations, resolved)
    if (executed.exit != 0) {
      String errDetail = (executed.serr ?: '').toString().trim()
      Loggy.error('Failed to tag repository (exit {}): {}', executed.exit, errDetail)
      throw new RuntimeException(
        errDetail ? "Unable to tag repository: ${errDetail}" : "Unable to tag repository (exit ${executed.exit})"
      )
    }
    String stdout = (executed.sout ?: '').toString()
    try {
      GitSemverJsonParser.TagResult tagResult = GitSemverJsonParser.parseTag(stdout)
      return executed + [
        version: tagResult.tag,
        createdTag: tagResult.tag,
        taggedVersion: tagResult.version,
        tagKind: tagResult.kind,
        dryRun: tagResult.dryRun,
        tagResult: tagResult
      ]
    } catch (IllegalArgumentException e) {
      Loggy.error('Invalid JSON output from git-semver tag: {}', e.message)
      throw new RuntimeException("Unable to tag repository: ${e.message}", e)
    }
  }

  private static Map runLegacy(ExecOperations execOperations, Map context) {
    def clean = isClean(execOperations, context)
    if (clean == null) {
      throw new RuntimeException('Unable to tag repository: working tree is not clean')
    }
    String nextVer = GitSemverNextVersionTask.run(execOperations, [:] + clean)
    String prefix = clean.prefix != null ? clean.prefix.toString() : ''
    String tagName = prefix + nextVer
    clean.version = tagName
    def executed = Command.execute(execOperations, command(clean))
    if (executed.exit != 0) {
      String errDetail = (executed.serr ?: '').toString().trim()
      Loggy.error('Failed to tag repository (exit {}): {}', executed.exit, errDetail)
      throw new RuntimeException(
        errDetail ? "Unable to tag repository: ${errDetail}" : "Unable to tag repository (exit ${executed.exit})"
      )
    }
    return executed + [
      version: tagName,
      createdTag: tagName,
      taggedVersion: nextVer,
      tagKind: 'lightweight',
      dryRun: false
    ]
  }

  private static Map isClean(ExecOperations execOperations, Map x) {
    x.clean = false
    def result = Command.runInDir(execOperations, ['git', 'status', '--porcelain=v1'], x.projectDir)
    x.status = [exit: result.exit, sout: result.sout, serr: result.serr]
    if (result.exit == 0 && result.sout.trim() == '') {
      Loggy.debug('Local repository is clean; nothing to commit')
      x.clean = true
    } else {
      Loggy.error('Repository is not clean: \n{}\n{}', x.status.sout, x.status.serr)
    }
    return x.clean ? x : null
  }

  static def rustCommand = Loggy.wrap({ x ->
    def commandParts = []
    commandParts.add(x.binary.getAbsolutePath())
    commandParts.add('tag')
    commandParts.add('--repo')
    commandParts.add(x.projectDir.getAbsolutePath())
    commandParts.add('--prefix')
    commandParts.add(x.prefix != null ? x.prefix.toString() : '')
    commandParts.add('--json')
    x.commandParts = commandParts
    return x
  })

  static def command = Loggy.wrap({ x ->
    def commandParts = []
    commandParts.add('git')
    commandParts.add('-C')
    commandParts.add(x.projectDir.getAbsolutePath())
    commandParts.add('tag')
    commandParts.add(x.version)
    x.commandParts = commandParts
    return x
  })
}
