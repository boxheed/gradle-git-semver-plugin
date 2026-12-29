/* (C) 2024-2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import javax.inject.Inject
import org.gradle.api.Transformer
import org.gradle.api.file.ProjectLayout
import org.gradle.api.model.ObjectFactory
import org.gradle.api.provider.Property
import org.gradle.api.provider.Provider
import org.gradle.api.provider.ProviderFactory

public abstract class GitSemverPluginExtension {

  public static final String DEFAULT_VERSION = '0.0.0'
  public static final String DEFAULT_REPOSITORY = 'boxheed/git-semver'
  public static final String DEFAULT_TOOL_VERSION = 'latest'
  public static final String DEFAULT_LOCATION = GitSemverInstallation.GITSEMVER_INSTALL_DIR

  private static final NonBlankTransformer NON_BLANK = new NonBlankTransformer()

  abstract Property<String> getVersion()
  abstract Property<String> getLocation()
  abstract Property<String> getRepository()
  abstract Property<String> getPrefix()
  abstract Property<String> getOs()
  abstract Property<String> getArch()
  @Deprecated
  abstract Property<String> getFlags()
  abstract Property<File> getBinary()
  abstract Property<String> getApiBaseUrl()

  abstract Property<String> getSnapshotSuffix()
  abstract Property<String> getDefaultVersion()
  abstract Property<Long> getTtl()
  @Deprecated
  abstract Property<Boolean> getStable()

  // New provider
  abstract Property<String> getComputedVersion()

  @Deprecated
  def resolve = new GitSemverVersionResolver()

  @Inject
  public GitSemverPluginExtension(ObjectFactory objects, ProviderFactory providers, ProjectLayout layout) {
    File projectDirFile = layout.getProjectDirectory().asFile

    getRepository().convention(
      stringOverride(providers, 'gitSemver.repository', 'GIT_SEMVER_REPOSITORY').orElse(DEFAULT_REPOSITORY)
    )
    getVersion().convention(
      stringOverride(providers, 'gitSemver.version', 'GIT_SEMVER_VERSION').orElse(DEFAULT_TOOL_VERSION)
    )
    getLocation().convention(
      stringOverride(providers, 'gitSemver.location', 'GIT_SEMVER_LOCATION').orElse(DEFAULT_LOCATION)
    )
    getBinary().convention(
      stringOverride(providers, 'gitSemver.binary', 'GIT_SEMVER_BINARY')
        .map(new ResolvePathToFileTransformer(projectDirFile))
    )
    getApiBaseUrl().convention(
      stringOverride(providers, 'gitSemver.apiBaseUrl', 'GIT_SEMVER_API_BASE_URL')
    )

    getPrefix().convention('v')
    getFlags().convention('')
    getSnapshotSuffix().convention('-SNAPSHOT')
    getDefaultVersion().convention(DEFAULT_VERSION)
    getTtl().convention(1000 * 60 * 60 * 24L)
    getStable().convention(true)

    // Configure computedVersion
    getComputedVersion().set(providers.of(GitSemverValueSource) { spec ->
      spec.parameters.projectDir.set(layout.getProjectDirectory())
      spec.parameters.semverDir.set(getLocation())
      spec.parameters.repository.set(getRepository())
      spec.parameters.toolVersion.set(getVersion())
      spec.parameters.arch.set(getArch())
      spec.parameters.os.set(getOs())
      spec.parameters.ttl.set(getTtl())
      spec.parameters.snapshotSuffix.set(getSnapshotSuffix())
      spec.parameters.defaultVersion.set(getDefaultVersion())
      spec.parameters.binary.set(resolveRelativeFile(getBinary(), projectDirFile))
      spec.parameters.apiBaseUrl.set(getApiBaseUrl())
    })
  }

  static Provider<String> stringOverride(ProviderFactory providers, String gradlePropertyName, String envVarName) {
    return providers.gradleProperty(gradlePropertyName)
      .map(NON_BLANK)
      .orElse(providers.environmentVariable(envVarName).map(NON_BLANK))
  }

  static Provider<File> resolveRelativeFile(Property<File> binaryProperty, File projectDir) {
    return binaryProperty.map(new ResolveRelativeFileTransformer(projectDir))
  }

  static final class NonBlankTransformer implements Transformer<String, String> {
    @Override
    String transform(String value) {
      if (value == null) {
        return null
      }
      String trimmed = value.trim()
      return trimmed.isEmpty() ? null : trimmed
    }
  }

  static final class ResolvePathToFileTransformer implements Transformer<File, String> {
    private final File projectDir

    ResolvePathToFileTransformer(File projectDir) {
      this.projectDir = projectDir
    }

    @Override
    File transform(String value) {
      File file = new File(value)
      return file.isAbsolute() ? file : new File(projectDir, value)
    }
  }

  static final class ResolveRelativeFileTransformer implements Transformer<File, File> {
    private final File projectDir

    ResolveRelativeFileTransformer(File projectDir) {
      this.projectDir = projectDir
    }

    @Override
    File transform(File value) {
      return value.isAbsolute() ? value : new File(projectDir, value.path)
    }
  }

  @Deprecated
  public class GitSemverVersionResolver {

    def nextVersion = null
    def currentVersion = null

    public String toString() {
      Loggy.warn("DEPRECATION WARNING: 'gitSemver.resolve' is deprecated; use 'gitSemver.computedVersion' instead.")
      return GitSemverPluginExtension.this.getComputedVersion().get()
    }
  }
}
