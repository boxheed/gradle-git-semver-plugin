/* (C) 2024-2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import groovy.json.JsonOutput
import spock.lang.Specification
import spock.lang.Unroll

class GitHubClientSpec extends Specification {

  OfflineTestSupport.OfflineGitHubServer server

  def setup() {
    OfflineTestSupport.resetAllCaches()
    server = new OfflineTestSupport.OfflineGitHubServer()
    GitHubClient.apiBaseUrl = server.baseUrl
  }

  def cleanup() {
    server?.close()
    OfflineTestSupport.resetAllCaches()
  }

  def "verify GitHubClient static fields and reset defaults"() {
    expect:
    GitHubClient.GITHUB_MEDIA_TYPE == 'application/vnd.github+json'
    GitHubClient.DEFAULT_API_BASE_URL == 'https://api.github.com'
    GitHubClient.okclient != null

    when:
    GitHubClient.reset()

    then:
    GitHubClient.apiBaseUrl == 'https://api.github.com'
  }

  def "getRelease requests latest release endpoint with expected headers"() {
    given:
    server.stubReleaseForAssets('PSanetra/git-semver', 'latest', 'v6.10.0', [
      'git-semver_v6.10.0_linux_amd64.tgz': new byte[0]
    ])

    when:
    def result = GitHubClient.getRelease('PSanetra/git-semver', 'latest')

    then:
    result != null
    result.tag_name == 'v6.10.0'
    result.assets instanceof List
    server.requests.size() == 1
    server.requests[0].method == 'GET'
    server.requests[0].path == '/repos/PSanetra/git-semver/releases/latest'
    server.requests[0].accept == 'application/vnd.github+json'
    server.requests[0].apiVersion == '2022-11-28'
  }

  def "getRelease requests tag endpoint for pinned versions"() {
    given:
    server.stubReleaseForAssets('PSanetra/git-semver', 'v6.10.0', 'v6.10.0', [
      'git-semver_v6.10.0_linux_amd64.tgz': new byte[0]
    ])

    when:
    def result = GitHubClient.getRelease('PSanetra/git-semver', 'v6.10.0')

    then:
    result.tag_name == 'v6.10.0'
    server.requests.size() == 1
    server.requests[0].path == '/repos/PSanetra/git-semver/releases/tags/v6.10.0'
  }

  @Unroll
  def "getRelease normalizes repository input '#repoInput'"() {
    given:
    server.stubReleaseForAssets(expectedRepo, 'latest', 'v6.10.0', [:])

    when:
    def result = GitHubClient.getRelease(repoInput, 'latest')

    then:
    result.tag_name == 'v6.10.0'
    server.requests[0].path == "/repos/${expectedRepo}/releases/latest"

    where:
    repoInput                                       | expectedRepo
    'PSanetra/git-semver'                           | 'PSanetra/git-semver'
    'https://github.com/PSanetra/git-semver'        | 'PSanetra/git-semver'
    'https://github.com/PSanetra/git-semver.git'    | 'PSanetra/git-semver'
    'http://github.com/example/custom-semver.git'   | 'example/custom-semver'
  }

  @Unroll
  def "resolve selects asset matching #os.id and #arch.id"() {
    given:
    def assetMap = [
      'git-semver_v6.10.0_linux_amd64.tgz': new byte[0],
      'git-semver_v6.10.0_linux_arm64.tgz': new byte[0],
      'git-semver_v6.10.0_darwin_amd64.tgz': new byte[0],
      'git-semver_v6.10.0_darwin_arm64.tgz': new byte[0],
      'git-semver_v6.10.0_windows_amd64.tgz': new byte[0],
      'git-semver_v6.10.0_windows_arm64.tgz': new byte[0]
    ]
    server.stubReleaseForAssets('PSanetra/git-semver', 'v6.10.0', 'v6.10.0', assetMap)

    when:
    def resolved = GitHubClient.resolve('PSanetra/git-semver', arch, os, 'v6.10.0')

    then:
    resolved.version == 'v6.10.0'
    resolved.url == "${server.baseUrl}/downloads/git-semver_v6.10.0_${os.id}_${arch.id}.tgz"

    where:
    os                | arch
    OS.Family.LINUX   | OS.Arch.AMD64
    OS.Family.LINUX   | OS.Arch.ARM64
    OS.Family.MAC     | OS.Arch.AMD64
    OS.Family.MAC     | OS.Arch.ARM64
    OS.Family.WINDOWS | OS.Arch.AMD64
    OS.Family.WINDOWS | OS.Arch.ARM64
  }

  @Unroll
  def "getRelease throws IOException for HTTP #statusCode"() {
    given:
    server.stubRelease(
      '/repos/PSanetra/git-semver/releases/tags/v9.9.9',
      statusCode,
      JsonOutput.toJson([message: message])
    )

    when:
    GitHubClient.getRelease('PSanetra/git-semver', 'v9.9.9')

    then:
    IOException ex = thrown()
    ex.message.contains("status: ${statusCode}")
    ex.message.contains('v9.9.9')
    ex.message.contains('PSanetra/git-semver')

    where:
    statusCode | message
    404        | 'Not Found'
    403        | 'API rate limit exceeded'
    500        | 'Internal Server Error'
  }

  def "resolve throws RuntimeException when no asset matches OS and arch"() {
    given:
    server.stubReleaseForAssets('PSanetra/git-semver', 'latest', 'v6.10.0', [
      'git-semver_v6.10.0_linux_amd64.tgz': new byte[0]
    ])

    when:
    GitHubClient.resolve('PSanetra/git-semver', OS.Arch.ARM64, OS.Family.WINDOWS, 'latest')

    then:
    RuntimeException ex = thrown()
    ex.message == 'Unable to download git-semver'
  }

  def "getRelease memoizes identical requests until resetCaches is called"() {
    given:
    server.stubReleaseForAssets('PSanetra/git-semver', 'latest', 'v6.10.0', [:])

    when:
    def first = GitHubClient.getRelease('PSanetra/git-semver', 'latest')
    def second = GitHubClient.getRelease('PSanetra/git-semver', 'latest')

    then:
    first == second
    server.requests.size() == 1

    when:
    GitHubClient.resetCaches()
    GitHubClient.getRelease('PSanetra/git-semver', 'latest')

    then:
    server.requests.size() == 2
  }
}
