/* (C) 2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import java.nio.file.Path
import org.gradle.api.Project
import org.gradle.testfixtures.ProjectBuilder
import spock.lang.Specification
import spock.lang.TempDir
import spock.lang.Unroll

class GitSemverJsonTasksSpec extends Specification {

  @TempDir
  Path workDir

  private Project createProject(File root, Closure configure = null) {
    Project project = ProjectBuilder.builder().withProjectDir(root).build()
    new GitSemverPlugin().apply(project)
    if (configure != null) {
      configure.call(project.extensions.getByName(GitSemverPlugin.NAME))
    }
    return project
  }

  def "nextSemver populates @Internal properties for Rust null bump, legacy mode, and non-valid repo"() {
    given:
    File root = workDir.resolve('next-null-bump').toFile()
    OfflineTestSupport.initGitRepo(root)
    OfflineTestSupport.installStubBinary(root, [
      latestOutput: '1.2.3',
      nextStableOutput: '1.2.3'
    ])
    Project rustProject = createProject(root)
    def rustTask = rustProject.getTasksByName(GitSemverNextVersionTask.NAME, false).iterator().next()

    when:
    rustTask.runTask()

    then:
    rustTask.currentVersion.get() == '1.2.3'
    rustTask.nextVersion.get() == '1.2.3'
    !rustTask.bump.isPresent()

    when: 'explicit legacy PSanetra/git-semver leaves currentVersion and bump unset'
    OfflineTestSupport.installStubBinary(root, [
      repository: 'PSanetra/git-semver',
      nextStableOutput: '2.0.0'
    ])
    Project legacyProject = createProject(root) { ext ->
      ext.repository.set('PSanetra/git-semver')
    }
    def legacyTask = legacyProject.getTasksByName(GitSemverNextVersionTask.NAME, false).iterator().next()
    legacyTask.runTask()

    then:
    legacyTask.nextVersion.get() == '2.0.0'
    !legacyTask.currentVersion.isPresent()
    !legacyTask.bump.isPresent()

    when: 'non-valid git repo sets nextVersion to defaultVersion and leaves currentVersion/bump unset'
    File nonGit = workDir.resolve('next-non-git').toFile()
    nonGit.mkdirs()
    Project nonGitProject = createProject(nonGit) { ext ->
      ext.defaultVersion.set('0.1.0')
    }
    def nonGitTask = nonGitProject.getTasksByName(GitSemverNextVersionTask.NAME, false).iterator().next()
    nonGitTask.runTask()

    then:
    nonGitTask.nextVersion.get() == '0.1.0'
    !nonGitTask.currentVersion.isPresent()
    !nonGitTask.bump.isPresent()
  }

  def "tagSemver supports default, custom, and empty prefixes with annotated tags"() {
    given:
    File root = workDir.resolve('tag-prefixes').toFile()
    OfflineTestSupport.initGitRepo(root)
    File argsLog = new File(root, 'stub-args.log')
    OfflineTestSupport.installStubBinary(root, [
      argsLog: argsLog,
      latestOutput: '1.2.3',
      nextStableOutput: '1.3.0',
      bump: 'minor'
    ])
    Project project = createProject(root)
    def ext = project.extensions.getByName(GitSemverPlugin.NAME)
    def task = project.getTasksByName(GitSemverTagTask.NAME, false).iterator().next()

    when: 'default v prefix'
    task.runTask()

    then:
    task.createdTag.get() == 'v1.3.0'
    task.taggedVersion.get() == '1.3.0'
    task.tagKind.get() == 'annotated'
    task.dryRun.get() == false
    OfflineTestSupport.runProcess(root, ['git', 'cat-file', '-t', 'v1.3.0']).sout.trim() == 'tag'

    when: 'custom release- prefix'
    ext.prefix.set('release-')
    task.runTask()

    then:
    task.createdTag.get() == 'release-1.3.0'
    OfflineTestSupport.runProcess(root, ['git', 'cat-file', '-t', 'release-1.3.0']).sout.trim() == 'tag'

    when: 'empty prefix'
    ext.prefix.set('')
    task.runTask()

    then:
    task.createdTag.get() == '1.3.0'
    OfflineTestSupport.runProcess(root, ['git', 'cat-file', '-t', '1.3.0']).sout.trim() == 'tag'
    argsLog.readLines() == [
      "tag --repo ${root.absolutePath} --prefix v --json",
      "tag --repo ${root.absolutePath} --prefix release- --json",
      "tag --repo ${root.absolutePath} --prefix  --json"
    ]
  }

  def "tagSemver parses dry_run true and lightweight kind from Rust JSON output"() {
    given:
    File root = workDir.resolve('tag-dryrun').toFile()
    OfflineTestSupport.initGitRepo(root)
    OfflineTestSupport.installStubBinary(root, [
      latestOutput: '1.0.0',
      nextStableOutput: '1.1.0',
      bump: 'minor',
      tagKind: 'lightweight',
      tagDryRun: true
    ])
    Project project = createProject(root)
    def task = project.getTasksByName(GitSemverTagTask.NAME, false).iterator().next()

    when:
    task.runTask()

    then:
    task.createdTag.get() == 'v1.1.0'
    task.taggedVersion.get() == '1.1.0'
    task.tagKind.get() == 'lightweight'
    task.dryRun.get() == true
    OfflineTestSupport.runProcess(root, ['git', 'tag', '--list']).sout.trim() == ''
  }

  @Unroll
  def "tagSemver fails loudly without tagging on guardrail failure: #scenario"() {
    given:
    File root = workDir.resolve("tag-guard-${scenario.replaceAll('\\s+', '-')}").toFile()
    OfflineTestSupport.initGitRepo(root)
    OfflineTestSupport.installStubBinary(root, [
      latestOutput: '1.2.3',
      nextStableOutput: nextVersion,
      bump: bumpVal
    ])
    if (dirty) {
      new File(root, 'dirty.txt').text = 'dirty'
    }
    if (existingTag) {
      assert OfflineTestSupport.runProcess(root, ['git', 'tag', existingTag]).exit == 0
    }
    Project project = createProject(root) { ext ->
      ext.prefix.set(prefixVal)
    }
    def task = project.getTasksByName(GitSemverTagTask.NAME, false).iterator().next()

    when:
    task.runTask()

    then:
    RuntimeException ex = thrown()
    ex.message.startsWith('Unable to tag repository')
    ex.message.contains(expectedDetail)
    OfflineTestSupport.runProcess(root, ['git', 'tag', '--list']).sout.readLines() == (existingTag ? [existingTag] : [])

    where:
    scenario         | nextVersion | bumpVal | prefixVal     | dirty | existingTag | expectedDetail
    'dirty tree'     | '1.3.0'     | 'minor' | 'v'           | true  | null        | 'dirty'
    'no bump'        | '1.2.3'     | null    | 'v'           | false | null        | 'bump'
    'duplicate tag'  | '1.3.0'     | 'minor' | 'v'           | false | 'v1.3.0'    | 'already exists'
    'invalid prefix' | '1.3.0'     | 'minor' | 'bad..prefix/'| false | null        | 'invalid tag'
  }

  def "tagSemver in explicit PSanetra/git-semver mode creates lightweight tag and enforces clean tree"() {
    given:
    File root = workDir.resolve('tag-legacy').toFile()
    OfflineTestSupport.initGitRepo(root)
    OfflineTestSupport.installStubBinary(root, [
      repository: 'PSanetra/git-semver',
      nextStableOutput: '1.5.0'
    ])
    Project project = createProject(root) { ext ->
      ext.repository.set('PSanetra/git-semver')
      ext.prefix.set('v')
    }
    def task = project.getTasksByName(GitSemverTagTask.NAME, false).iterator().next()

    when:
    task.runTask()

    then:
    task.createdTag.get() == 'v1.5.0'
    task.taggedVersion.get() == '1.5.0'
    task.tagKind.get() == 'lightweight'
    task.dryRun.get() == false
    OfflineTestSupport.runProcess(root, ['git', 'cat-file', '-t', 'v1.5.0']).sout.trim() == 'commit'

    when: 'dirty working tree fails without creating another tag'
    new File(root, 'dirty.txt').text = 'dirty'
    task.runTask()

    then:
    RuntimeException dirtyEx = thrown()
    dirtyEx.message.startsWith('Unable to tag repository')

    when: 'duplicate tag fails'
    new File(root, 'dirty.txt').delete()
    task.runTask()

    then:
    RuntimeException dupEx = thrown()
    dupEx.message.startsWith('Unable to tag repository')
  }

  @Unroll
  def "Rust tasks strictly reject invalid JSON without plain-text fallback: #label"() {
    given:
    File root = workDir.resolve("bad-json-${label.replaceAll('\\s+', '-')}").toFile()
    OfflineTestSupport.initGitRepo(root)
    OfflineTestSupport.installStubBinary(root, [
      currentRawOutput: rawOutput,
      nextRawOutput: rawOutput,
      tagRawOutput: rawOutput
    ])
    Project project = createProject(root)
    def cur = project.getTasksByName(GitSemverCurrentVersionTask.NAME, false).iterator().next()
    def nxt = project.getTasksByName(GitSemverNextVersionTask.NAME, false).iterator().next()
    def tag = project.getTasksByName(GitSemverTagTask.NAME, false).iterator().next()

    when:
    cur.runTask()
    then:
    RuntimeException curEx = thrown()
    curEx.message.startsWith('Unable to run git-semver')

    when:
    nxt.runTask()
    then:
    RuntimeException nxtEx = thrown()
    nxtEx.message.startsWith('Unable to run git-semver')

    when:
    tag.runTask()
    then:
    RuntimeException tagEx = thrown()
    tagEx.message.startsWith('Unable to tag repository')

    where:
    label             | rawOutput
    'plain text'      | '1.2.3'
    'malformed json'  | '{not-json'
    'empty stdout'    | ''
    'wrong root type' | '["1.2.3"]'
    'missing fields'  | '{"foo":"bar"}'
  }
}
