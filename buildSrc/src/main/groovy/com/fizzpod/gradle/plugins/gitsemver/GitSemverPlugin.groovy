/* (C) 2024-2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import org.gradle.api.Plugin
import org.gradle.api.Project

public class GitSemverPlugin implements Plugin<Project> {

  public static final String NAME = 'gitSemver'
  public static final String GROUP = 'Git Semver'
  public static final String EXE_NAME = 'git-semver'

  void apply(Project project) {
    GitSemverPluginExtension extension = project.extensions.create(NAME, GitSemverPluginExtension)
    File projectDirFile = project.getLayout().getProjectDirectory().asFile
    def resolvedBinary = GitSemverPluginExtension.resolveRelativeFile(extension.binary, projectDirFile)

    def installTask = GitSemverInstallTask.register(project)
    installTask.configure {
      it.projectDir.set(project.getLayout().getProjectDirectory())
      it.version.set(extension.version)
      it.location.set(extension.location)
      it.repository.set(extension.repository)
      it.os.set(extension.os)
      it.arch.set(extension.arch)
      it.ttl.set(extension.ttl)
      it.binary.fileProvider(resolvedBinary)
      it.apiBaseUrl.set(extension.apiBaseUrl)
    }

    def installAllTask = GitSemverInstallAllTask.register(project)
    installAllTask.configure {
      it.projectDir.set(project.getLayout().getProjectDirectory())
      it.semverDir.set(extension.location)
      it.repository.set(extension.repository)
      it.toolVersion.set(extension.version)
      it.ttl.set(extension.ttl)
      it.binary.fileProvider(resolvedBinary)
      it.apiBaseUrl.set(extension.apiBaseUrl)
    }

    def currentVersionTask = GitSemverCurrentVersionTask.register(project)
    currentVersionTask.configure {
      it.projectDir.set(project.getLayout().getProjectDirectory())
      it.semverDir.set(extension.location)
      it.repository.set(extension.repository)
      it.toolVersion.set(extension.version)
      it.os.set(extension.os)
      it.arch.set(extension.arch)
      it.ttl.set(extension.ttl)
      it.defaultVersion.set(extension.defaultVersion)
      it.binary.fileProvider(resolvedBinary)
      it.apiBaseUrl.set(extension.apiBaseUrl)
    }

    def nextVersionTask = GitSemverNextVersionTask.register(project)
    nextVersionTask.configure {
      it.projectDir.set(project.getLayout().getProjectDirectory())
      it.semverDir.set(extension.location)
      it.repository.set(extension.repository)
      it.toolVersion.set(extension.version)
      it.os.set(extension.os)
      it.arch.set(extension.arch)
      it.ttl.set(extension.ttl)
      it.defaultVersion.set(extension.defaultVersion)
      it.binary.fileProvider(resolvedBinary)
      it.apiBaseUrl.set(extension.apiBaseUrl)
    }

    def statusTask = GitSemverStatusTask.register(project)
    statusTask.configure {
      it.projectDir.set(project.getLayout().getProjectDirectory())
    }

    def tagTask = GitSemverTagTask.register(project)
    tagTask.configure {
      it.projectDir.set(project.getLayout().getProjectDirectory())
      it.semverDir.set(extension.location)
      it.repository.set(extension.repository)
      it.toolVersion.set(extension.version)
      it.os.set(extension.os)
      it.arch.set(extension.arch)
      it.ttl.set(extension.ttl)
      it.prefix.set(extension.prefix)
      it.binary.fileProvider(resolvedBinary)
      it.apiBaseUrl.set(extension.apiBaseUrl)
    }

    project.afterEvaluate {
      String flagsValue = extension.flags.getOrNull()
      if (flagsValue != null && !flagsValue.trim().isEmpty()) {
        Loggy.warn("DEPRECATION WARNING: 'gitSemver.flags' is deprecated and unused; remove it from your build configuration.")
      }
      if (!extension.stable.getOrElse(true)) {
        Loggy.warn("DEPRECATION WARNING: 'gitSemver.stable' is deprecated and has no effect; remove it from your build configuration.")
      }
    }
  }
}
