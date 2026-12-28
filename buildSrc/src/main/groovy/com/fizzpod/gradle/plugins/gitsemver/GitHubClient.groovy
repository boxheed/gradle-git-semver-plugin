/* (C) 2024-2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import groovy.json.*
import okhttp3.*
import org.apache.commons.io.FileUtils

public class GitHubClient {

    public static final String DEFAULT_API_BASE_URL = "https://api.github.com"
    static volatile String apiBaseUrl = DEFAULT_API_BASE_URL

    private static final Closure RESOLVE_IMPL = { String repo, OS.Arch arch, OS.Family os, String version ->
        def params = [
            arch: arch,
            os: os,
            version: version,
            repo: repo
        ]
        def context = [params: params]
        def result = Optional.ofNullable(context)
            .map(x -> GitHubClient.release(x))
            .map(x -> GitHubClient.version(x))
            .map(x -> GitHubClient.url(x))
            .orElseThrow(() -> new RuntimeException("Unable to download git-semver"))
        return result
    }

    static def resolve = RESOLVE_IMPL.memoize()

    static def url = { x ->
        x.url = GitHubClient.getUrl(x.release, x.params.os, x.params.arch)
        x.url? x: null
    }

    private static final Closure GET_URL_IMPL = { release, os, arch ->
        def asset = release.assets.find {
            it.name.contains(os.id) && it.name.contains(arch.id)
        }
        return asset?.browser_download_url
    }

    static def getUrl = GET_URL_IMPL.memoize()

    static def version = { x ->
        x.version = x.release.tag_name
        x.version? x: null
    }

    static def release = { x ->
        x.release = GitHubClient.getRelease(x.params.repo, x.params.version)
        x.release? x: null
    }

    private static final OkHttpClient okclient = new OkHttpClient()
            .newBuilder()
            .build()

    private static final String GITHUB_MEDIA_TYPE = "application/vnd.github+json"
    private static final java.util.regex.Pattern REPO_PATTERN = java.util.regex.Pattern.compile("https?://[^/]+/([^/]+/[^/]+?)(?:\\.git)?\$")
    private static final ThreadLocal<JsonSlurper> JSON_SLURPER = ThreadLocal.withInitial { new JsonSlurper() }

    private static final Closure GET_RELEASE_IMPL = { repo, version ->

        //TODO allow full URL
        if (repo.startsWith("http")) {
            def matcher = REPO_PATTERN.matcher(repo)
            if (matcher.find()) {
                repo = matcher.group(1)
            }
        }

        def baseUrl = apiBaseUrl?.endsWith("/") ? apiBaseUrl[0..-2] : apiBaseUrl
        def url = "${baseUrl}/repos/${repo}/releases/latest"
        if(version != "latest") {
            url = "${baseUrl}/repos/${repo}/releases/tags/${version}"
        }
        Request request = new Request.Builder()
            .url(url)
            .addHeader("Accept", GITHUB_MEDIA_TYPE)
            .addHeader("X-GitHub-Api-Version", "2022-11-28")
            .build()
        def result = null
        try(def response = okclient.newCall(request).execute()) {
            def code = response.code
            result = JSON_SLURPER.get().parse(response.body().charStream())
            if(code != 200)  {
                throw new IOException("Could not find release ${version} on repository ${repo}. status: ${code}")
            }
        }
        return result
    }

    static def getRelease = GET_RELEASE_IMPL.memoize()

    static void resetCaches() {
        resolve = RESOLVE_IMPL.memoize()
        getUrl = GET_URL_IMPL.memoize()
        getRelease = GET_RELEASE_IMPL.memoize()
    }

    static void reset() {
        apiBaseUrl = DEFAULT_API_BASE_URL
        resetCaches()
    }

}
