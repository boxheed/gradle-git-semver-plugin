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

  @Unroll
  def "normalizeRepository accepts '#repoInput' -> '#expected'"() {
    expect:
    GitHubClient.normalizeRepository(repoInput) == expected

    where:
    repoInput                                       | expected
    'PSanetra/git-semver'                           | 'PSanetra/git-semver'
    '  PSanetra/git-semver/  '                      | 'PSanetra/git-semver'
    'https://github.com/PSanetra/git-semver'        | 'PSanetra/git-semver'
    'https://github.com/PSanetra/git-semver/'       | 'PSanetra/git-semver'
    'https://github.com/PSanetra/git-semver.git'    | 'PSanetra/git-semver'
    'http://github.com/example/custom-semver.git'   | 'example/custom-semver'
    'https://github.com/PSanetra/git-semver.git/'   | 'PSanetra/git-semver'
  }

  @Unroll
  def "normalizeRepository rejects invalid input '#repoInput'"() {
    when:
    GitHubClient.normalizeRepository(repoInput)

    then:
    thrown(IllegalArgumentException)

    where:
    repoInput << [
      null,
      '',
      '   ',
      'only-one-segment',
      'a/b/c',
      '../escape',
      'owner/../repo',
      'owner/repo\\bad',
      'ftp://github.com/owner/repo',
      'https://github.com/owner/repo?x=1',
      'https://github.com/owner/repo#frag'
    ]
  }

  def "getRelease requests latest release endpoint with expected headers"() {
    given:
    server.stubRustRelease('boxheed/git-semver', 'latest', 'v0.2.0', [
      'git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz': new byte[0]
    ])

    when:
    def result = GitHubClient.getRelease('boxheed/git-semver', 'latest')

    then:
    result != null
    result.tag_name == 'v0.2.0'
    result.assets instanceof List
    server.requests.size() == 1
    server.requests[0].method == 'GET'
    server.requests[0].path == '/repos/boxheed/git-semver/releases/latest'
    server.requests[0].accept == 'application/vnd.github+json'
    server.requests[0].apiVersion == '2022-11-28'
  }

  def "getRelease requests tag endpoint for pinned versions"() {
    given:
    server.stubRustRelease('acme/custom-semver', 'v0.2.0', 'v0.2.0', [
      'git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz': new byte[0]
    ])

    when:
    def result = GitHubClient.getRelease('acme/custom-semver', 'v0.2.0')

    then:
    result.tag_name == 'v0.2.0'
    server.requests.size() == 1
    server.requests[0].path == '/repos/acme/custom-semver/releases/tags/v0.2.0'
  }

  def "resolve extracts assetName and digest and prefers binary over sidecar"() {
    given:
    String assetName = 'git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz'
    String digest = 'sha256:' + ('a' * 64)
    server.stubRustRelease(
      'acme/custom-semver',
      'v0.2.0',
      'v0.2.0',
      [
        ("${assetName}.sha256".toString()): new byte[0],
        (assetName): new byte[0]
      ],
      [digestsByName: [(assetName): digest]]
    )

    when:
    def resolved = GitHubClient.resolve('acme/custom-semver', OS.Arch.AMD64, OS.Family.LINUX, 'v0.2.0')

    then:
    resolved.version == 'v0.2.0'
    resolved.assetName == assetName
    resolved.targetTriple == 'x86_64-unknown-linux-musl'
    resolved.assetDigest == digest
    resolved.sha256SumsUrl.endsWith('/SHA256SUMS')
    resolved.url.endsWith("/downloads/acme/custom-semver/v0.2.0/${assetName}")
  }

  def "resolve supports per-call apiBaseUrl without mutating global default"() {
    given:
    OfflineTestSupport.OfflineGitHubServer altServer = new OfflineTestSupport.OfflineGitHubServer()
    GitHubClient.apiBaseUrl = 'https://invalid.example.test'
    altServer.stubRustRelease('other-org/git-semver', 'latest', 'v2.0.0', [
      'git-semver-v2.0.0-x86_64-unknown-linux-musl.tar.gz': new byte[0]
    ])

    when:
    def resolved = GitHubClient.resolve('other-org/git-semver', OS.Arch.AMD64, OS.Family.LINUX, 'latest', altServer.baseUrl)

    then:
    resolved.version == 'v2.0.0'
    resolved.url.startsWith(altServer.baseUrl)
    GitHubClient.apiBaseUrl == 'https://invalid.example.test'

    cleanup:
    altServer.close()
  }

  @Unroll
  def "getRelease throws IOException for HTTP #statusCode including non-JSON HTML"() {
    given:
    server.stubReleaseRaw(
      '/repos/boxheed/git-semver/releases/tags/v9.9.9',
      statusCode,
      contentType,
      body
    )

    when:
    GitHubClient.getRelease('boxheed/git-semver', 'v9.9.9')

    then:
    IOException ex = thrown()
    ex.message.contains("status: ${statusCode}")
    ex.message.contains('v9.9.9')
    ex.message.contains('boxheed/git-semver')

    where:
    statusCode | contentType        | body
    404        | 'application/json' | JsonOutput.toJson([message: 'Not Found'])
    403        | 'application/json' | JsonOutput.toJson([message: 'API rate limit exceeded'])
    502        | 'text/html'        | '<html><body>502 Bad Gateway</body></html>'
    503        | 'text/html'        | '<html><body>503 Service Unavailable</body></html>'
  }

  def "resolve throws RuntimeException when no asset matches OS and arch"() {
    given:
    server.stubRustRelease('boxheed/git-semver', 'latest', 'v0.2.0', [
      'git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz': new byte[0]
    ])

    when:
    GitHubClient.resolve('boxheed/git-semver', OS.Arch.ARM64, OS.Family.WINDOWS, 'latest')

    then:
    RuntimeException ex = thrown()
    ex.message == 'Unable to download git-semver'
  }

  def "resolve rejects legacy os_arch asset names without Rust target triple"() {
    given:
    server.stubRustRelease('acme/custom-semver', 'v6.10.0', 'v6.10.0', [
      'git-semver_v6.10.0_linux_amd64.tgz': new byte[0]
    ])

    when:
    GitHubClient.resolve('acme/custom-semver', OS.Arch.AMD64, OS.Family.LINUX, 'v6.10.0')

    then:
    RuntimeException ex = thrown()
    ex.message == 'Unable to download git-semver'
  }

  @Unroll
  def "resolve and getRelease fail fast on legacy repository '#repoInput' with zero HTTP requests"() {
    when:
    GitHubClient.resolve(repoInput, OS.Arch.AMD64, OS.Family.LINUX, 'latest')

    then:
    IllegalArgumentException resolveEx = thrown()
    resolveEx.message.contains('PSanetra/git-semver')
    resolveEx.message.contains('boxheed/git-semver')
    server.requests.isEmpty()

    when:
    GitHubClient.getRelease(repoInput, 'latest')

    then:
    IllegalArgumentException releaseEx = thrown()
    releaseEx.message.contains('PSanetra/git-semver')
    releaseEx.message.contains('boxheed/git-semver')
    server.requests.isEmpty()

    where:
    repoInput << [
      'PSanetra/git-semver',
      'psanetra/git-semver',
      'https://github.com/PSanetra/git-semver',
      'https://github.com/psanetra/git-semver.git'
    ]
  }

  def "getRelease caches within TTL and refreshes after TTL expiry without resetCaches"() {
    given:
    server.stubRustRelease('boxheed/git-semver', 'latest', 'v0.2.0', [:])
    GitHubClient.releaseCacheTtlMs = 80L

    when:
    def first = GitHubClient.getRelease('boxheed/git-semver', 'latest')
    def second = GitHubClient.getRelease('boxheed/git-semver', 'latest')

    then:
    first == second
    server.requests.size() == 1

    when:
    Thread.sleep(120L)
    GitHubClient.getRelease('boxheed/git-semver', 'latest')

    then:
    server.requests.size() == 2

    when:
    GitHubClient.getRelease('boxheed/git-semver', 'latest', null, 0L)

    then:
    server.requests.size() == 3
  }

  @Unroll
  def "resolve maps #os/#arch to Rust target triple '#expectedTriple' and extracts SHA256SUMS"() {
    given:
    String sumsDigest = 'sha256:' + ('f' * 64)
    server.stubRustRelease(
      'boxheed/git-semver',
      'v0.2.0',
      'v0.2.0',
      [
        'git-semver-v0.2.0-x86_64-unknown-linux-gnu.tar.gz': 'gnu'.bytes,
        'git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz': 'musl'.bytes,
        'git-semver-v0.2.0-aarch64-unknown-linux-gnu.tar.gz': 'arm-gnu'.bytes,
        'git-semver-v0.2.0-x86_64-apple-darwin.tar.gz': 'mac-x64'.bytes,
        'git-semver-v0.2.0-aarch64-apple-darwin.tar.gz': 'mac-arm'.bytes,
        'git-semver-v0.2.0-x86_64-pc-windows-msvc.tar.gz': 'win-tgz'.bytes,
        'git-semver-v0.2.0-x86_64-pc-windows-msvc.zip': 'win-zip'.bytes,
        'git-semver-v0.2.0-aarch64-pc-windows-msvc.zip': 'win-arm'.bytes
      ],
      [digestsByName: ['SHA256SUMS': sumsDigest]]
    )

    when:
    def resolved = GitHubClient.resolve('boxheed/git-semver', arch, os, 'v0.2.0')

    then:
    resolved.assetName == expectedAsset
    resolved.targetTriple == expectedTriple
    resolved.sha256SumsUrl.endsWith('/SHA256SUMS')
    resolved.sha256SumsDigest == sumsDigest

    where:
    os                | arch          | expectedTriple              | expectedAsset
    OS.Family.LINUX   | OS.Arch.AMD64 | 'x86_64-unknown-linux-musl' | 'git-semver-v0.2.0-x86_64-unknown-linux-musl.tar.gz'
    OS.Family.LINUX   | OS.Arch.ARM64 | 'aarch64-unknown-linux-gnu' | 'git-semver-v0.2.0-aarch64-unknown-linux-gnu.tar.gz'
    OS.Family.MAC     | OS.Arch.AMD64 | 'x86_64-apple-darwin'       | 'git-semver-v0.2.0-x86_64-apple-darwin.tar.gz'
    OS.Family.MAC     | OS.Arch.ARM64 | 'aarch64-apple-darwin'      | 'git-semver-v0.2.0-aarch64-apple-darwin.tar.gz'
    OS.Family.WINDOWS | OS.Arch.AMD64 | 'x86_64-pc-windows-msvc'    | 'git-semver-v0.2.0-x86_64-pc-windows-msvc.zip'
    OS.Family.WINDOWS | OS.Arch.ARM64 | 'aarch64-pc-windows-msvc'   | 'git-semver-v0.2.0-aarch64-pc-windows-msvc.zip'
  }

  def "resolve falls back to linux gnu when musl absent and ignores sidecars"() {
    given:
    server.stubRustRelease('boxheed/git-semver', 'v0.2.0', 'v0.2.0', [
      'git-semver-v0.2.0-x86_64-unknown-linux-gnu.tar.gz.sha256': 'sig'.bytes,
      'git-semver-v0.2.0-x86_64-unknown-linux-gnu.tar.gz': 'gnu'.bytes
    ])

    when:
    def resolved = GitHubClient.resolve('boxheed/git-semver', OS.Arch.AMD64, OS.Family.LINUX, 'v0.2.0')

    then:
    resolved.assetName == 'git-semver-v0.2.0-x86_64-unknown-linux-gnu.tar.gz'
    resolved.targetTriple == 'x86_64-unknown-linux-gnu'
  }

  def "resolve supports suffix matching when archive tag differs from release tag"() {
    given:
    server.stubRustRelease('boxheed/git-semver', 'v0.2.0', 'v0.2.0', [
      'custom-prefix-x86_64-apple-darwin.tar.gz': 'mac'.bytes
    ])

    when:
    def resolved = GitHubClient.resolve('boxheed/git-semver', OS.Arch.AMD64, OS.Family.MAC, 'v0.2.0')

    then:
    resolved.assetName == 'custom-prefix-x86_64-apple-darwin.tar.gz'
    resolved.targetTriple == 'x86_64-apple-darwin'
  }
}
