/* (C) 2024-2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import org.gradle.api.DefaultTask
import org.gradle.api.Project
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.file.RegularFileProperty
import org.gradle.api.provider.Property
import org.gradle.api.tasks.Input
import org.gradle.api.tasks.InputDirectory
import org.gradle.api.tasks.InputFile
import org.gradle.api.tasks.Optional as OptionalTask
import org.gradle.api.tasks.PathSensitive
import org.gradle.api.tasks.PathSensitivity
import org.gradle.api.tasks.TaskAction
import org.gradle.api.tasks.UntrackedTask

@UntrackedTask(because = 'This task requires git-semver execution output')
public abstract class GitSemverInstallTask extends DefaultTask {

  public static final String NAME = 'installSemver'

  @PathSensitive(PathSensitivity.RELATIVE)
  @InputDirectory
  abstract DirectoryProperty getProjectDir()

  @Input
  abstract Property<String> getVersion()

  @Input
  abstract Property<String> getLocation()

  @Input
  abstract Property<String> getRepository()

  @Input
  @OptionalTask
  abstract Property<String> getOs()

  @Input
  @OptionalTask
  abstract Property<String> getArch()

  @Input
  abstract Property<Long> getTtl()

  @InputFile
  @PathSensitive(PathSensitivity.NONE)
  @OptionalTask
  abstract RegularFileProperty getBinary()

  @Input
  @OptionalTask
  abstract Property<String> getApiBaseUrl()

  static register(Project project) {
    project.getLogger().info('Registering task {}', NAME)
    def taskContainer = project.getTasks()

    return taskContainer.register(NAME, GitSemverInstallTask) {
      it.group = GitSemverPlugin.GROUP
      it.description = 'Downloads and installs git-semver'
    }
  }

  @TaskAction
  public void runTask() {
    def context = [:]
    context.projectDir = getProjectDir().get().asFile
    context.semverDir = getLocation().get()
    context.repository = getRepository().get()
    context.version = getVersion().get()
    context.os = getOs().getOrNull()
    context.arch = getArch().getOrNull()
    context.ttl = getTtl().get()
    context.binaryOverride = getBinary().getOrNull()?.asFile
    context.apiBaseUrl = getApiBaseUrl().getOrNull()

    run(context)
  }

  public static Map run(Map context) {
    if (context != null) {
      GitSemverReleaseTarget.assertSupportedRepository(context.repository as String)
    }
    return Optional.ofNullable(context)
      .map { x -> GitSemverInstallTask.location(x) }
      .map { x -> GitSemverInstallTask.ttl(x) }
      .map { x -> GitSemverInstallTask.install(x) }
      .orElseThrow { -> new RuntimeException('Unable to install git-semver') }
  }

  /**
   * Find the most recent verified binary matching source/version/platform within ttl.
   */
  static def ttl = { x ->
    if (x.binaryOverride != null) {
      x.binary = GitSemverCache.validateOverrideBinary(x.projectDir as File, x.binaryOverride as File)
      return x
    }
    def binary = x.binary
    if (binary == null || !binary.exists()) {
      def location = x.location as File
      def arch = OS.getArch(x.arch)
      def os = OS.getOs(x.os)
      long ttlVal = (x.ttl != null ? x.ttl : 0L) as long
      binary = GitSemverInstallation.resolveCachedBinary(location, x.repository as String, x.version as String, arch, os, ttlVal)
    }
    if (binary != null && binary.exists()) {
      x.binary = binary
    }
    return x
  }

  static def install = Loggy.wrap({ x ->
    if (x.binaryOverride != null) {
      x.binary = GitSemverCache.validateOverrideBinary(x.projectDir as File, x.binaryOverride as File)
      return x
    }
    def repo = x.repository as String
    def arch = x.arch as String
    def os = x.os as String
    def version = x.version as String
    def location = x.location as File
    def apiBaseUrl = x.apiBaseUrl as String
    long ttlVal = (x.ttl != null ? x.ttl : 0L) as long
    if (!x.binary || !x.binary.exists()) {
      x.binary = GitSemverInstallation.install(repo, arch, os, version, location, apiBaseUrl, ttlVal <= 0L)
    }
    return x.binary ? x : null
  })

  static def location = Loggy.wrap({ x ->
    if (x.binaryOverride != null) {
      return x
    }
    def projectDir = x.projectDir as File
    def semverDir = x.semverDir as String
    x.location = GitSemverCache.resolveLocation(projectDir, semverDir)
    return x.location ? x : null
  })
}
