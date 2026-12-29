/* (C) 2024-2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import javax.inject.Inject
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.provider.Property
import org.gradle.api.provider.ValueSource
import org.gradle.api.provider.ValueSourceParameters
import org.gradle.process.ExecOperations

public abstract class GitSemverValueSource implements ValueSource<String, GitSemverValueSource.Params> {

  public static interface Params extends ValueSourceParameters {
    DirectoryProperty getProjectDir()
    Property<String> getSemverDir()
    Property<String> getRepository()
    Property<String> getToolVersion()
    Property<String> getArch()
    Property<String> getOs()
    Property<Long> getTtl()
    Property<Boolean> getStable()
    Property<String> getSnapshotSuffix()
    Property<String> getDefaultVersion()
    Property<File> getBinary()
    Property<String> getApiBaseUrl()
  }

  @Inject
  protected abstract ExecOperations getExecOperations()

  @Override
  public String obtain() {
    def params = getParameters()
    def defaultVersion = params.getDefaultVersion().getOrElse(GitSemverPluginExtension.DEFAULT_VERSION)
    def projectDirProv = params.getProjectDir()
    if (!projectDirProv.isPresent()) {
      return '0.0.0-NO-PROJECT-DIR'
    }
    def projectDir = projectDirProv.get().asFile
    def repoStatus = GitRepoStatus.inspect(getExecOperations(), projectDir)
    if (repoStatus != GitRepoStatus.State.VALID) {
      Loggy.warn(repoStatus.warningMessage(projectDir))
      return defaultVersion
    }

    def semverDirName = params.getSemverDir().getOrElse(GitSemverInstallation.GITSEMVER_INSTALL_DIR)
    def ttl = params.getTtl().getOrElse(1000 * 60 * 60 * 24L)
    File binary
    if (params.getBinary().isPresent()) {
      binary = GitSemverCache.validateOverrideBinary(projectDir, params.getBinary().get())
    } else {
      def location = GitSemverCache.resolveLocation(projectDir, semverDirName)
      def repo = params.getRepository().getOrNull()
      def toolVersion = params.getToolVersion().getOrNull()
      def arch = OS.getArch(params.getArch().getOrNull())
      def os = OS.getOs(params.getOs().getOrNull())

      if (repo && toolVersion) {
        binary = GitSemverInstallation.resolveCachedBinary(location, repo, toolVersion, arch, os, ttl)
      }
      if (binary == null) {
        binary = install(location, params, ttl)
      }
      if (binary == null) {
        return '0.0.0-INSTALL-FAILED'
      }
    }

    def context = [:]
    context.binary = binary
    context.binaryOverride = params.getBinary().getOrNull()
    context.projectDir = projectDir
    context.semverDir = semverDirName
    context.repository = params.getRepository().getOrNull()
    context.version = params.getToolVersion().getOrNull()
    context.os = params.getOs().getOrNull()
    context.arch = params.getArch().getOrNull()
    context.ttl = ttl
    context.stable = params.getStable().getOrElse(true)
    context.apiBaseUrl = params.getApiBaseUrl().getOrNull()

    boolean legacy = GitSemverReleaseTarget.isLegacyRepository(context.repository as String)
    String suffix = params.getSnapshotSuffix().getOrElse('-SNAPSHOT')
    if (!legacy) {
      GitSemverJsonParser.NextResult nextResult = runGitSemverNextStructured(getExecOperations(), context)
      if (nextResult == null) {
        return '0.0.0-LATEST-FAILED'
      }
      boolean hasChanges = checkGitStatus(projectDir)
      boolean snapshot = hasChanges || (nextResult.bump != null) || !nextResult.next.equals(nextResult.current)
      return snapshot ? nextResult.next + suffix : nextResult.next
    }

    // Legacy PSanetra/git-semver two-call flow
    def currentVersion = runGitSemver(getExecOperations(), context, 'latest')
    if (currentVersion == null) {
      return '0.0.0-LATEST-FAILED'
    }

    def nextVersion = runGitSemver(getExecOperations(), context, 'next')
    if (nextVersion == null) {
      nextVersion = currentVersion // Fallback
    }

    def hasChanges = checkGitStatus(projectDir)
    boolean snapshot = hasChanges || !nextVersion.equals(currentVersion)
    return snapshot ? nextVersion + suffix : nextVersion
  }

  private File install(File location, Params params, long ttl) {
    def repo = params.getRepository().getOrNull()
    def arch = params.getArch().getOrNull()
    def os = params.getOs().getOrNull()
    def version = params.getToolVersion().getOrNull()
    def apiBaseUrl = params.getApiBaseUrl().getOrNull()

    if (!repo || !version) {
      return null
    }

    try {
      return GitSemverInstallation.install(repo, arch, os, version, location, apiBaseUrl, ttl <= 0L)
    } catch (Exception e) {
      Loggy.error('{}', e.message ?: 'Unable to install git-semver')
      return null
    }
  }

  private GitSemverJsonParser.NextResult runGitSemverNextStructured(ExecOperations execOperations, Map context) {
    context.mode = 'next'
    try {
      return GitSemverNextVersionTask.runStructured(execOperations, context)
    } catch (Exception e) {
      Loggy.error('{}', e.message ?: 'Unable to run git-semver')
      return null
    }
  }

  private String runGitSemver(ExecOperations execOperations, Map context, String mode) {
    context.mode = mode
    try {
      if (mode == 'latest' || mode == 'current') {
        return GitSemverCurrentVersionTask.run(execOperations, context)
      } else {
        return GitSemverNextVersionTask.run(execOperations, context)
      }
    } catch (Exception e) {
      return null
    }
  }

  private boolean checkGitStatus(File projectDir) {
    try {
      def result = Command.runInDir(getExecOperations(), ['git', 'status', '--porcelain=v1'], projectDir)
      return result.exit == 0 && !result.sout.trim().isEmpty()
    } catch (Exception e) {
      return false
    }
  }
}
