/* (C) 2024-2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import groovy.json.JsonSlurper
import java.util.concurrent.ConcurrentHashMap
import java.util.regex.Pattern
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response

public class GitHubClient {

  public static final String DEFAULT_API_BASE_URL = 'https://api.github.com'
  public static final long DEFAULT_CACHE_TTL_MS = 60_000L
  private static final int MAX_CACHE_ENTRIES = 64

  static volatile String apiBaseUrl = DEFAULT_API_BASE_URL
  static volatile long releaseCacheTtlMs = DEFAULT_CACHE_TTL_MS

  private static final OkHttpClient okclient = new OkHttpClient()
    .newBuilder()
    .build()

  private static final String GITHUB_MEDIA_TYPE = 'application/vnd.github+json'
  private static final Pattern SEGMENT_PATTERN = Pattern.compile('^[A-Za-z0-9._-]+$')
  private static final ThreadLocal<JsonSlurper> JSON_SLURPER = ThreadLocal.withInitial { new JsonSlurper() }
  private static final ConcurrentHashMap<String, Map<String, Object>> RELEASE_CACHE = new ConcurrentHashMap<>()

  public static String normalizeRepository(String repo) {
    if (repo == null) {
      throw new IllegalArgumentException('Repository must not be null or empty')
    }
    String trimmed = repo.trim()
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length() - 1)
    }
    if (trimmed.isEmpty()) {
      throw new IllegalArgumentException('Repository must not be null or empty')
    }
    if (trimmed.contains('\\')) {
      throw new IllegalArgumentException("Invalid repository '${repo}': backslashes are not allowed")
    }
    String path = trimmed
    if (trimmed.contains('://')) {
      URI uri
      try {
        uri = new URI(trimmed)
      } catch (Exception e) {
        throw new IllegalArgumentException("Invalid repository URL '${repo}': ${e.message}", e)
      }
      String scheme = uri.scheme?.toLowerCase(Locale.ROOT)
      if (scheme != 'http' && scheme != 'https') {
        throw new IllegalArgumentException("Invalid repository URL scheme in '${repo}': only http and https are supported")
      }
      if (!uri.host) {
        throw new IllegalArgumentException("Invalid repository URL '${repo}': missing host")
      }
      if (uri.rawQuery != null || uri.rawFragment != null) {
        throw new IllegalArgumentException("Invalid repository URL '${repo}': query parameters and fragments are not allowed")
      }
      path = uri.path ?: ''
    } else if (trimmed.contains('?') || trimmed.contains('#')) {
      throw new IllegalArgumentException("Invalid repository '${repo}': query parameters and fragments are not allowed")
    }
    if (path.startsWith('/')) {
      path = path.substring(1)
    }
    while (path.endsWith('/')) {
      path = path.substring(0, path.length() - 1)
    }
    if (path.toLowerCase(Locale.ROOT).endsWith('.git')) {
      path = path.substring(0, path.length() - 4)
    }
    while (path.endsWith('/')) {
      path = path.substring(0, path.length() - 1)
    }
    if (path.contains('..')) {
      throw new IllegalArgumentException("Invalid repository '${repo}': path traversal is not allowed")
    }
    String[] segments = path.split('/', -1)
    if (segments.length != 2) {
      throw new IllegalArgumentException("Invalid repository '${repo}': expected 'owner/repo' or GitHub repository URL")
    }
    String owner = segments[0]
    String name = segments[1]
    if (!isValidRepoSegment(owner) || !isValidRepoSegment(name)) {
      throw new IllegalArgumentException("Invalid repository '${repo}': owner and repo names must match [A-Za-z0-9._-]+")
    }
    return "${owner}/${name}"
  }

  private static boolean isValidRepoSegment(String segment) {
    return segment && segment != '.' && segment != '..' && SEGMENT_PATTERN.matcher(segment).matches()
  }

  static Map resolve(
    String repo,
    OS.Arch arch,
    OS.Family os,
    String version,
    String overrideApiBaseUrl = null,
    Long cacheTtlMs = null
  ) {
    String normalizedRepo = normalizeRepository(repo)
    GitSemverReleaseTarget.assertSupportedRepository(normalizedRepo)
    def params = [
      arch: arch,
      os: os,
      version: version,
      repo: normalizedRepo,
      apiBaseUrl: overrideApiBaseUrl
    ]
    def context = [params: params]
    def result = Optional.ofNullable(context)
      .map { x -> GitHubClient.release(x, overrideApiBaseUrl, cacheTtlMs) }
      .map { x -> GitHubClient.version(x) }
      .map { x -> GitHubClient.url(x) }
      .orElseThrow { -> new RuntimeException('Unable to download git-semver') }
    return result
  }

  static def url = { x ->
    Map<String, Object> selected = GitSemverReleaseTarget.selectAsset(x.release, x.params.os, x.params.arch)
    def asset = selected?.asset
    def sha256SumsAsset = GitSemverReleaseTarget.findSha256SumsAsset(x.release)
    x.asset = asset
    x.assetName = asset?.name
    x.targetTriple = selected?.targetTriple
    def rawDigest = asset?.digest
    x.assetDigest = (rawDigest instanceof String && !rawDigest.trim().isEmpty()) ? rawDigest.trim() : null
    x.url = asset?.browser_download_url
    x.sha256SumsAsset = sha256SumsAsset
    x.sha256SumsUrl = sha256SumsAsset?.browser_download_url
    def rawSumsDigest = sha256SumsAsset?.digest
    x.sha256SumsDigest = (rawSumsDigest instanceof String && !rawSumsDigest.trim().isEmpty()) ? rawSumsDigest.trim() : null
    x.url ? x : null
  }

  static def findAsset(def release, OS.Family os, OS.Arch arch) {
    return GitSemverReleaseTarget.selectAsset(release, os, arch)?.asset
  }

  static def findSha256SumsAsset(def release) {
    return GitSemverReleaseTarget.findSha256SumsAsset(release)
  }

  static def getUrl(def release, OS.Family os, OS.Arch arch) {
    return findAsset(release, os, arch)?.browser_download_url
  }

  static def version = { x ->
    x.version = x.release?.tag_name
    x.version ? x : null
  }

  static def release = { x, String overrideApiBaseUrl = null, Long cacheTtlMs = null ->
    x.release = GitHubClient.getRelease(x.params.repo, x.params.version, overrideApiBaseUrl, cacheTtlMs)
    x.release ? x : null
  }

  static def getRelease(
    String repo,
    String version,
    String overrideApiBaseUrl = null,
    Long cacheTtlMs = null
  ) {
    String normalizedRepo = normalizeRepository(repo)
    GitSemverReleaseTarget.assertSupportedRepository(normalizedRepo)
    String effectiveBaseUrl = resolveBaseUrl(overrideApiBaseUrl)
    long effectiveTtl = cacheTtlMs != null ? cacheTtlMs.longValue() : releaseCacheTtlMs
    String cacheKey = "${effectiveBaseUrl}|${normalizedRepo}|${version}"
    long now = System.currentTimeMillis()

    if (effectiveTtl > 0L) {
      Map<String, Object> cached = RELEASE_CACHE.get(cacheKey)
      if (cached != null) {
        long cachedAt = (cached.cachedAt as Long).longValue()
        if ((now - cachedAt) < effectiveTtl) {
          return cached.payload
        }
        RELEASE_CACHE.remove(cacheKey, cached)
      }
    }

    String requestUrl = version == 'latest'
      ? "${effectiveBaseUrl}/repos/${normalizedRepo}/releases/latest"
      : "${effectiveBaseUrl}/repos/${normalizedRepo}/releases/tags/${version}"

    Request request = new Request.Builder()
      .url(requestUrl)
      .addHeader('Accept', GITHUB_MEDIA_TYPE)
      .addHeader('X-GitHub-Api-Version', '2022-11-28')
      .build()

    def result
    try (Response response = okclient.newCall(request).execute()) {
      int code = response.code()
      String bodyText = response.body() != null ? response.body().string() : ''
      if (code != 200) {
        String snippet = bodyText.replaceAll('\\s+', ' ').trim()
        if (snippet.length() > 200) {
          snippet = snippet.substring(0, 200)
        }
        String suffix = snippet ? " - ${snippet}" : ''
        throw new IOException("Could not find release ${version} on repository ${normalizedRepo}. status: ${code}${suffix}")
      }
      result = JSON_SLURPER.get().parseText(bodyText)
    }

    if (effectiveTtl > 0L && result != null) {
      evictExpiredIfFull(now, effectiveTtl)
      RELEASE_CACHE.put(cacheKey, [payload: result, cachedAt: now])
    }
    return result
  }

  private static String resolveBaseUrl(String overrideApiBaseUrl) {
    String raw = (overrideApiBaseUrl != null && !overrideApiBaseUrl.trim().isEmpty())
      ? overrideApiBaseUrl.trim()
      : apiBaseUrl
    if (raw == null || raw.trim().isEmpty()) {
      raw = DEFAULT_API_BASE_URL
    }
    while (raw.endsWith('/')) {
      raw = raw.substring(0, raw.length() - 1)
    }
    return raw
  }

  private static void evictExpiredIfFull(long now, long ttlMs) {
    if (RELEASE_CACHE.size() < MAX_CACHE_ENTRIES) {
      return
    }
    RELEASE_CACHE.entrySet().removeIf { entry ->
      long cachedAt = (entry.value.cachedAt as Long).longValue()
      (now - cachedAt) >= ttlMs
    }
    if (RELEASE_CACHE.size() >= MAX_CACHE_ENTRIES) {
      RELEASE_CACHE.clear()
    }
  }

  static void resetCaches() {
    RELEASE_CACHE.clear()
  }

  static void reset() {
    apiBaseUrl = DEFAULT_API_BASE_URL
    releaseCacheTtlMs = DEFAULT_CACHE_TTL_MS
    resetCaches()
  }
}
