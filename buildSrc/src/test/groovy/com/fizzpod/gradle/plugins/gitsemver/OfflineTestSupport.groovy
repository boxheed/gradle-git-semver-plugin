/* (C) 2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import groovy.json.JsonOutput
import java.net.InetSocketAddress
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.Path
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import org.rauschig.jarchivelib.ArchiveFormat
import org.rauschig.jarchivelib.ArchiverFactory
import org.rauschig.jarchivelib.CompressionType

class OfflineTestSupport {

  static void resetAllCaches() {
    GitHubClient.reset()
    GitSemverInstallation.resetCaches()
  }

  static byte[] createTgzBytes(Path workDir, String innerFileName, String content) {
    Path stageDir = Files.createTempDirectory(workDir, 'tgz-stage-')
    Path outDir = Files.createTempDirectory(workDir, 'tgz-out-')
    Path binaryFile = stageDir.resolve(innerFileName)
    Files.writeString(binaryFile, content, StandardCharsets.UTF_8)
    binaryFile.toFile().setExecutable(true)

    def archiver = ArchiverFactory.createArchiver(ArchiveFormat.TAR, CompressionType.GZIP)
    File archive = archiver.create('git-semver-archive', outDir.toFile(), stageDir.toFile())
    return Files.readAllBytes(archive.toPath())
  }

  static Map runProcess(File dir, List<String> command) {
    ProcessBuilder pb = new ProcessBuilder(command)
    pb.directory(dir)
    def env = pb.environment()
    env.remove('GIT_INDEX_FILE')
    env.remove('GIT_DIR')
    env.remove('GIT_WORK_TREE')
    env.remove('GIT_COMMON_DIR')
    env.remove('GIT_PREFIX')
    Process process = pb.start()
    ByteArrayOutputStream stdout = new ByteArrayOutputStream()
    ByteArrayOutputStream stderr = new ByteArrayOutputStream()
    Thread outThread = Thread.start { process.inputStream.transferTo(stdout) }
    Thread errThread = Thread.start { process.errorStream.transferTo(stderr) }
    int exit = process.waitFor()
    outThread.join()
    errThread.join()
    return [
      exit: exit,
      sout: stdout.toString(StandardCharsets.UTF_8),
      serr: stderr.toString(StandardCharsets.UTF_8)
    ]
  }

  static void initGitRepo(File dir, boolean withCommit = true, boolean ignoreSemverDir = true) {
    dir.mkdirs()
    assert runProcess(dir, ['git', 'init']).exit == 0
    assert runProcess(dir, ['git', 'config', 'user.email', 'test@example.com']).exit == 0
    assert runProcess(dir, ['git', 'config', 'user.name', 'TestUser']).exit == 0
    File noHooksDir = new File(dir, '.git/no-hooks')
    noHooksDir.mkdirs()
    assert runProcess(dir, ['git', 'config', 'core.hooksPath', noHooksDir.absolutePath]).exit == 0
    assert runProcess(dir, ['git', 'config', 'commit.gpgsign', 'false']).exit == 0
    assert runProcess(dir, ['git', 'config', 'tag.gpgSign', 'false']).exit == 0
    if (withCommit) {
      if (ignoreSemverDir) {
        new File(dir, '.gitignore').text = '.git-semver/\n.gradle/\nbuild/\nstub-args.log\nuserHome/\n'
        assert runProcess(dir, ['git', 'add', '.gitignore']).exit == 0
        assert runProcess(dir, ['git', 'commit', '--no-verify', '-m', 'chore: initial commit']).exit == 0
      } else {
        assert runProcess(dir, ['git', 'commit', '--no-verify', '--allow-empty', '-m', 'chore: initial commit']).exit == 0
      }
    }
  }

  static File installStubBinary(File projectDir, Map cfg = [:]) {
    String toolVersion = cfg.get('toolVersion', 'v6.10.0')
    String semverDir = cfg.get('semverDir', GitSemverInstallation.GITSEMVER_INSTALL_DIR)
    File argsLog = cfg.get('argsLog') as File
    String latestOutput = cfg.get('latestOutput', '1.2.3')
    int latestExit = (cfg.get('latestExit', 0) as Number).intValue()
    String latestErr = cfg.get('latestErr', '')
    String nextStableOutput = cfg.get('nextStableOutput', '1.2.3')
    String nextUnstableOutput = cfg.get('nextUnstableOutput', '1.3.0-alpha.1')
    int nextExit = (cfg.get('nextExit', 0) as Number).intValue()
    String nextErr = cfg.get('nextErr', '')

    OS.Family os = OS.getOs('current')
    OS.Arch arch = OS.getArch('current')
    File binDir = new File(projectDir, semverDir)
    binDir.mkdirs()
    String binName = GitSemverInstallation.getBinaryName(toolVersion, os, arch)
    File binFile = new File(binDir, binName)

    String logLine = argsLog ? "printf '%s\\n' \"\$*\" >> '${shellQuote(argsLog.absolutePath)}'\n" : ''
    String script = """#!/bin/sh
${logLine}cmd="\$1"
if [ "\$cmd" = "latest" ]; then
  ${latestErr ? "printf '%s\\n' '${shellQuote(latestErr)}' >&2" : ''}
  ${latestExit == 0 ? "printf '%s' '${shellQuote(latestOutput)}'" : ''}
  exit ${latestExit}
elif [ "\$cmd" = "next" ]; then
  ${nextErr ? "printf '%s\\n' '${shellQuote(nextErr)}' >&2" : ''}
  if [ ${nextExit} -ne 0 ]; then
    exit ${nextExit}
  fi
  if [ "\$2" = "--stable=false" ]; then
    printf '%s' '${shellQuote(nextUnstableOutput)}'
  else
    printf '%s' '${shellQuote(nextStableOutput)}'
  fi
  exit 0
fi
printf 'unexpected command: %s\\n' "\$cmd" >&2
exit 2
"""
    binFile.text = script
    binFile.setExecutable(true)
    return binFile
  }

  private static String shellQuote(String value) {
    return value.replace("'", "'\"'\"'")
  }

  static class OfflineGitHubServer implements AutoCloseable {

    private final HttpServer server
    final List<Map> requests = new CopyOnWriteArrayList<>()
    private final Map<String, Map> releaseRoutes = new ConcurrentHashMap<>()
    private final Map<String, byte[]> downloadRoutes = new ConcurrentHashMap<>()
    private final Map<String, AtomicInteger> downloadCounts = new ConcurrentHashMap<>()

    OfflineGitHubServer() {
      this.server = HttpServer.create(new InetSocketAddress('127.0.0.1', 0), 0)
      this.server.createContext('/') { HttpExchange exchange ->
        handle(exchange)
      }
      this.server.start()
    }

    String getBaseUrl() {
      return "http://127.0.0.1:${server.address.port}"
    }

    void stubRelease(String path, int statusCode, String jsonBody) {
      releaseRoutes[path] = [status: statusCode, body: jsonBody]
    }

    void stubReleaseForAssets(String repo, String versionPath, String tagName, Map<String, byte[]> assetsByName) {
      String normalizedRepo = repo
      def matcher = (repo =~ /^https?:\/\/[^\/]+\/([^\/]+\/[^\/]+?)(?:\.git)?$/)
      if (matcher.find()) {
        normalizedRepo = matcher.group(1)
      }
      String path = versionPath == 'latest'
        ? "/repos/${normalizedRepo}/releases/latest"
        : "/repos/${normalizedRepo}/releases/tags/${versionPath}"

      List<Map> assets = assetsByName.collect { String name, byte[] bytes ->
        String dlPath = "/downloads/${name}"
        downloadRoutes[dlPath] = bytes
        downloadCounts.putIfAbsent(name, new AtomicInteger(0))
        [name: name, browser_download_url: "${baseUrl}${dlPath}"]
      }
      stubRelease(path, 200, JsonOutput.toJson([tag_name: tagName, assets: assets]))
    }

    void stubDownload(String name, byte[] bytes) {
      downloadRoutes["/downloads/${name}"] = bytes
      downloadCounts.putIfAbsent(name, new AtomicInteger(0))
    }

    int getDownloadCount(String name) {
      return downloadCounts[name]?.get() ?: 0
    }

    List<Map> getReleaseRequests() {
      return requests.findAll { it.path.startsWith('/repos/') }
    }

    private void handle(HttpExchange exchange) {
      String path = exchange.requestURI.path
      requests.add([
        method: exchange.requestMethod,
        path: path,
        accept: exchange.requestHeaders.getFirst('Accept'),
        apiVersion: exchange.requestHeaders.getFirst('X-GitHub-Api-Version')
      ])

      if (path.startsWith('/downloads/') && downloadRoutes.containsKey(path)) {
        String assetName = path.substring('/downloads/'.length())
        downloadCounts.computeIfAbsent(assetName) { new AtomicInteger(0) }.incrementAndGet()
        byte[] payload = downloadRoutes[path]
        exchange.responseHeaders.add('Content-Type', 'application/octet-stream')
        exchange.sendResponseHeaders(200, payload.length)
        exchange.responseBody.withCloseable { it.write(payload) }
        return
      }

      Map stub = releaseRoutes[path]
      int status = stub ? stub.status as int : 404
      String body = stub ? stub.body as String : '{"message":"Not Found"}'
      byte[] payload = body.getBytes(StandardCharsets.UTF_8)
      exchange.responseHeaders.add('Content-Type', 'application/json')
      exchange.sendResponseHeaders(status, payload.length)
      exchange.responseBody.withCloseable { it.write(payload) }
    }

    @Override
    void close() {
      server.stop(0)
    }
  }
}
