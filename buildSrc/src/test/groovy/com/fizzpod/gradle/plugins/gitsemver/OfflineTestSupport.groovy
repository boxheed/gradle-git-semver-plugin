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
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.GZIPOutputStream
import org.apache.commons.compress.archivers.tar.TarArchiveEntry
import org.apache.commons.compress.archivers.tar.TarArchiveOutputStream
import org.apache.commons.compress.archivers.zip.UnixStat
import org.apache.commons.compress.archivers.zip.ZipArchiveEntry
import org.apache.commons.compress.archivers.zip.ZipArchiveOutputStream
import org.rauschig.jarchivelib.ArchiveFormat
import org.rauschig.jarchivelib.ArchiverFactory
import org.rauschig.jarchivelib.CompressionType

class OfflineTestSupport {

  private static File SHARED_TESTKIT_DIR

  static synchronized File sharedTestKitDir() {
    if (SHARED_TESTKIT_DIR == null || !SHARED_TESTKIT_DIR.exists()) {
      Path dir = Files.createTempDirectory('gitsemver-shared-testkit-')
      SHARED_TESTKIT_DIR = dir.toFile()
      Runtime.getRuntime().addShutdownHook(new Thread({
        GitSemverCache.deleteRecursively(dir)
      }))
    }
    return SHARED_TESTKIT_DIR
  }

  static void resetAllCaches() {
    GitHubClient.reset()
    GitSemverInstallation.resetCaches()
  }

  static String sha256Hex(byte[] bytes) {
    MessageDigest digest = MessageDigest.getInstance('SHA-256')
    byte[] hash = digest.digest(bytes)
    StringBuilder hex = new StringBuilder(hash.length * 2)
    for (byte b : hash) {
      hex.append(String.format(Locale.ROOT, '%02x', b & 0xff))
    }
    return hex.toString()
  }

  static byte[] buildSha256Sums(Map<String, byte[]> assetsByName) {
    String content = assetsByName.collect { String name, byte[] bytes ->
      "${sha256Hex(bytes)}  ${name}"
    }.join('\n') + '\n'
    return content.getBytes(StandardCharsets.UTF_8)
  }

  static byte[] createTgzBytes(Path workDir, String innerFileName, String content) {
    return createTgzBytes(workDir, [(innerFileName): content])
  }

  static byte[] createTgzBytes(Path workDir, Map<String, String> filesByName) {
    Path stageDir = Files.createTempDirectory(workDir, 'tgz-stage-')
    Path outDir = Files.createTempDirectory(workDir, 'tgz-out-')
    filesByName.each { String relPath, String content ->
      Path entry = stageDir.resolve(relPath)
      if (entry.parent != null) {
        Files.createDirectories(entry.parent)
      }
      Files.writeString(entry, content, StandardCharsets.UTF_8)
      String fileName = entry.fileName.toString()
      if (fileName == 'git-semver' || fileName == 'git-semver.exe') {
        entry.toFile().setExecutable(true)
      }
    }
    def archiver = ArchiverFactory.createArchiver(ArchiveFormat.TAR, CompressionType.GZIP)
    File archive = archiver.create('git-semver-archive', outDir.toFile(), stageDir.toFile())
    return Files.readAllBytes(archive.toPath())
  }

  static byte[] createZipBytes(Path workDir, Map<String, String> filesByName) {
    ByteArrayOutputStream baos = new ByteArrayOutputStream()
    new ZipArchiveOutputStream(baos).withCloseable { ZipArchiveOutputStream zos ->
      filesByName.each { String relPath, String content ->
        byte[] data = content.getBytes(StandardCharsets.UTF_8)
        ZipArchiveEntry entry = new ZipArchiveEntry(relPath)
        entry.setSize(data.length)
        String fileName = relPath.contains('/') ? relPath.substring(relPath.lastIndexOf('/') + 1) : relPath
        if (fileName == 'git-semver' || fileName == 'git-semver.exe') {
          entry.setUnixMode(UnixStat.FILE_FLAG | 0755)
        } else {
          entry.setUnixMode(UnixStat.FILE_FLAG | 0644)
        }
        zos.putArchiveEntry(entry)
        zos.write(data)
        zos.closeArchiveEntry()
      }
    }
    return baos.toByteArray()
  }

  static byte[] createRustArchiveBytes(
    Path workDir,
    String tag,
    String targetTriple,
    String ext,
    String binaryContent,
    String releaseNotes = '# Release Notes\n'
  ) {
    String dirPrefix = "git-semver-${tag}-${targetTriple}"
    String exeName = targetTriple.contains('windows') ? 'git-semver.exe' : 'git-semver'
    Map<String, String> files = [
      ("${dirPrefix}/${exeName}".toString()): binaryContent,
      ("${dirPrefix}/RELEASE_NOTES.md".toString()): releaseNotes
    ]
    return ext == '.zip' ? createZipBytes(workDir, files) : createTgzBytes(workDir, files)
  }

  static byte[] createTarGzBytesWithRawEntry(String entryName, byte[] content) {
    ByteArrayOutputStream baos = new ByteArrayOutputStream()
    new GZIPOutputStream(baos).withCloseable { GZIPOutputStream gzos ->
      new TarArchiveOutputStream(gzos).withCloseable { TarArchiveOutputStream tos ->
        tos.setLongFileMode(TarArchiveOutputStream.LONGFILE_POSIX)
        TarArchiveEntry entry = new TarArchiveEntry(entryName, true)
        entry.setSize(content.length)
        entry.setMode(0755)
        tos.putArchiveEntry(entry)
        tos.write(content)
        tos.closeArchiveEntry()
      }
    }
    return baos.toByteArray()
  }

  static byte[] createTarGzBytesWithSymlink(String linkName, String linkTarget) {
    ByteArrayOutputStream baos = new ByteArrayOutputStream()
    new GZIPOutputStream(baos).withCloseable { GZIPOutputStream gzos ->
      new TarArchiveOutputStream(gzos).withCloseable { TarArchiveOutputStream tos ->
        tos.setLongFileMode(TarArchiveOutputStream.LONGFILE_POSIX)
        TarArchiveEntry entry = new TarArchiveEntry(linkName, TarArchiveEntry.LF_SYMLINK, true)
        entry.setLinkName(linkTarget)
        tos.putArchiveEntry(entry)
        tos.closeArchiveEntry()
      }
    }
    return baos.toByteArray()
  }

  static byte[] createZipBytesWithRawEntry(String entryName, byte[] content) {
    ByteArrayOutputStream baos = new ByteArrayOutputStream()
    new ZipArchiveOutputStream(baos).withCloseable { ZipArchiveOutputStream zos ->
      ZipArchiveEntry entry = new ZipArchiveEntry(entryName)
      entry.setSize(content.length)
      entry.setUnixMode(UnixStat.FILE_FLAG | 0755)
      zos.putArchiveEntry(entry)
      zos.write(content)
      zos.closeArchiveEntry()
    }
    return baos.toByteArray()
  }

  static byte[] createZipBytesWithUnixSymlink(String linkName, String linkTarget) {
    ByteArrayOutputStream baos = new ByteArrayOutputStream()
    new ZipArchiveOutputStream(baos).withCloseable { ZipArchiveOutputStream zos ->
      byte[] targetBytes = linkTarget.getBytes(StandardCharsets.UTF_8)
      ZipArchiveEntry entry = new ZipArchiveEntry(linkName)
      entry.setUnixMode(UnixStat.LINK_FLAG | 0777)
      entry.setSize(targetBytes.length)
      zos.putArchiveEntry(entry)
      zos.write(targetBytes)
      zos.closeArchiveEntry()
    }
    return baos.toByteArray()
  }

  static String rustTargetFor(OS.Family os, OS.Arch arch) {
    return GitSemverReleaseTarget.targetTriplesFor(os, arch).first()
  }

  static Map runProcess(File dir, List<String> command) {
    ProcessBuilder pb = new ProcessBuilder(command)
    pb.directory(dir)
    def env = pb.environment()
    ['GIT_INDEX_FILE', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_PREFIX'].each { env.remove(it) }
    Process process = pb.start()
    ByteArrayOutputStream stdout = new ByteArrayOutputStream()
    ByteArrayOutputStream stderr = new ByteArrayOutputStream()
    Thread outThread = Thread.start { process.inputStream.transferTo(stdout) }
    Thread errThread = Thread.start { process.errorStream.transferTo(stderr) }
    int exit = process.waitFor()
    outThread.join()
    errThread.join()
    return [exit: exit, sout: stdout.toString(StandardCharsets.UTF_8), serr: stderr.toString(StandardCharsets.UTF_8)]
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
        new File(dir, '.gitignore').text = '.git-semver/\n.gradle/\nbuild/\nstub-args.log\nuserHome/\ncustom-cache/\ntools/\n'
        assert runProcess(dir, ['git', 'add', '.gitignore']).exit == 0
        assert runProcess(dir, ['git', 'commit', '--no-verify', '-m', 'chore: initial commit']).exit == 0
      } else {
        assert runProcess(dir, ['git', 'commit', '--no-verify', '--allow-empty', '-m', 'chore: initial commit']).exit == 0
      }
    }
  }

  static File createExecutableStub(File targetFile, Map cfg = [:]) {
    String cliMode = (cfg.get('cliMode', 'rust') as String)
    File argsLog = cfg.get('argsLog') as File
    String latestOutput = cfg.get('latestOutput', '1.2.3')
    int latestExit = (cfg.get('latestExit', 0) as Number).intValue()
    String latestErr = cfg.get('latestErr', '')
    String nextStableOutput = cfg.get('nextStableOutput', '1.2.3')
    String nextUnstableOutput = cfg.get('nextUnstableOutput', '1.3.0-alpha.1')
    int nextExit = (cfg.get('nextExit', 0) as Number).intValue()
    String nextErr = cfg.get('nextErr', '')

    if (targetFile.parentFile != null) {
      targetFile.parentFile.mkdirs()
    }
    String logLine = argsLog ? "printf '%s\\n' \"\$*\" >> '${shellQuote(argsLog.absolutePath)}'\n" : ''
    String script
    if (cliMode == 'legacy') {
      script = """#!/bin/sh
${logLine}cmd="\$1"
if [ "\$cmd" = "latest" ] && [ "\$2" = "-w" ] && [ -n "\$3" ] && [ \$# -eq 3 ]; then
  ${latestErr ? "printf '%s\\n' '${shellQuote(latestErr)}' >&2" : ''}
  ${latestExit == 0 ? "printf '%s' '${shellQuote(latestOutput)}'" : ''}
  exit ${latestExit}
elif [ "\$cmd" = "next" ] && [ "\$3" = "-w" ] && [ -n "\$4" ] && [ \$# -eq 4 ]; then
  ${nextErr ? "printf '%s\\n' '${shellQuote(nextErr)}' >&2" : ''}
  if [ ${nextExit} -ne 0 ]; then exit ${nextExit}; fi
  if [ "\$2" = "--stable=false" ]; then
    printf '%s' '${shellQuote(nextUnstableOutput)}'
  elif [ "\$2" = "--stable=true" ]; then
    printf '%s' '${shellQuote(nextStableOutput)}'
  else
    printf 'unexpected legacy flag: %s\\n' "\$2" >&2
    exit 2
  fi
  exit 0
fi
printf 'unexpected legacy command: %s\\n' "\$*" >&2
exit 2
"""
    } else {
      script = """#!/bin/sh
${logLine}cmd="\$1"
if [ "\$cmd" = "current" ] && [ "\$2" = "--repo" ] && [ -n "\$3" ] && [ \$# -eq 3 ]; then
  ${latestErr ? "printf '%s\\n' '${shellQuote(latestErr)}' >&2" : ''}
  ${latestExit == 0 ? "printf '%s' '${shellQuote(latestOutput)}'" : ''}
  exit ${latestExit}
elif [ "\$cmd" = "next" ] && [ "\$2" = "--repo" ] && [ -n "\$3" ] && [ \$# -eq 3 ]; then
  ${nextErr ? "printf '%s\\n' '${shellQuote(nextErr)}' >&2" : ''}
  if [ ${nextExit} -ne 0 ]; then exit ${nextExit}; fi
  printf '%s' '${shellQuote(nextStableOutput)}'
  exit 0
fi
printf 'unexpected rust command: %s\\n' "\$*" >&2
exit 2
"""
    }
    targetFile.text = script
    targetFile.setExecutable(true)
    return targetFile
  }

  static File installStubBinary(File projectDir, Map cfg = [:]) {
    String repository = cfg.get('repository', GitSemverPluginExtension.DEFAULT_REPOSITORY)
    boolean legacy = GitSemverReleaseTarget.isLegacyRepository(repository)
    String toolVersion = cfg.get('toolVersion', legacy ? 'v6.10.0' : 'v0.2.0')
    String semverDir = cfg.get('semverDir', GitSemverInstallation.GITSEMVER_INSTALL_DIR)
    OS.Family os = cfg.get('os') ? OS.getOs(cfg.get('os') as String) : OS.getOs('current')
    OS.Arch arch = cfg.get('arch') ? OS.getArch(cfg.get('arch') as String) : OS.getArch('current')
    Map stubCfg = new LinkedHashMap(cfg)
    stubCfg.putIfAbsent('cliMode', legacy ? 'legacy' : 'rust')

    String canonicalRepo = GitHubClient.normalizeRepository(repository)
    String sourceKey = GitSemverCache.toSourceKey(canonicalRepo)
    File location = new File(projectDir, semverDir)
    File binFile = GitSemverCache.binaryFile(location, canonicalRepo, toolVersion, os, arch)
    createExecutableStub(binFile, stubCfg)

    String binarySha = GitSemverCache.sha256Hex(binFile)
    String defaultAsset = legacy
      ? "git-semver_${toolVersion}_${os.id}_${arch.id}.tgz"
      : "git-semver-${toolVersion}-${rustTargetFor(os, arch)}${os == OS.Family.WINDOWS ? '.zip' : '.tar.gz'}"
    String assetName = cfg.get('assetName', defaultAsset) as String
    String assetDigest = cfg.get('assetDigest') as String
    String downloadUrl = cfg.get('downloadUrl', "http://127.0.0.1/downloads/${assetName}") as String
    String targetTriple = cfg.get('targetTriple', legacy ? null : rustTargetFor(os, arch)) as String
    String checksumSource = cfg.get('checksumSource', legacy ? 'none' : 'SHA256SUMS') as String
    Map<String, Object> metadata = GitSemverCache.buildMetadata(
      canonicalRepo, sourceKey, toolVersion, os, arch, binFile.name, binarySha,
      assetDigest, assetName, downloadUrl, System.currentTimeMillis(), targetTriple, checksumSource
    )
    GitSemverCache.writeMetadataAtomically(GitSemverCache.metadataFileFor(binFile), metadata)
    return binFile
  }

  static File installLegacyFlatStubBinary(File projectDir, Map cfg = [:]) {
    String toolVersion = cfg.get('toolVersion', 'v6.10.0')
    String semverDir = cfg.get('semverDir', GitSemverInstallation.GITSEMVER_INSTALL_DIR)
    OS.Family os = cfg.get('os') ? OS.getOs(cfg.get('os') as String) : OS.getOs('current')
    OS.Arch arch = cfg.get('arch') ? OS.getArch(cfg.get('arch') as String) : OS.getArch('current')
    Map stubCfg = new LinkedHashMap(cfg)
    stubCfg.putIfAbsent('cliMode', 'legacy')
    File binDir = new File(projectDir, semverDir)
    binDir.mkdirs()
    File binFile = new File(binDir, GitSemverInstallation.getBinaryName(toolVersion, os, arch))
    return createExecutableStub(binFile, stubCfg)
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
      this.server.createContext('/') { HttpExchange exchange -> handle(exchange) }
      this.server.start()
    }

    String getBaseUrl() {
      return "http://127.0.0.1:${server.address.port}"
    }

    void stubRelease(String path, int statusCode, String jsonBody) {
      stubReleaseRaw(path, statusCode, 'application/json', jsonBody)
    }

    void stubReleaseRaw(String path, int statusCode, String contentType, String body) {
      releaseRoutes[path] = [status: statusCode, contentType: contentType, body: body]
    }

    void stubReleaseForAssets(
      String repo,
      String versionPath,
      String tagName,
      Map<String, byte[]> assetsByName,
      Map<String, String> digestsByName = [:]
    ) {
      String normalizedRepo = GitHubClient.normalizeRepository(repo)
      String path = versionPath == 'latest'
        ? "/repos/${normalizedRepo}/releases/latest"
        : "/repos/${normalizedRepo}/releases/tags/${versionPath}"
      List<Map> assets = assetsByName.collect { String name, byte[] bytes ->
        String dlPath = "/downloads/${normalizedRepo}/${tagName}/${name}"
        downloadRoutes[dlPath] = bytes
        downloadCounts.putIfAbsent(name, new AtomicInteger(0))
        Map<String, Object> asset = [name: name, browser_download_url: "${baseUrl}${dlPath}"]
        if (digestsByName != null && digestsByName.containsKey(name)) {
          asset.digest = digestsByName[name]
        }
        return asset
      }
      stubRelease(path, 200, JsonOutput.toJson([tag_name: tagName, assets: assets]))
    }

    void stubRustRelease(
      String repo,
      String versionPath,
      String tagName,
      Map<String, byte[]> archiveAssets,
      Map opts = [:]
    ) {
      Map<String, byte[]> allAssets = new LinkedHashMap<>(archiveAssets)
      Map<String, String> digests = opts.get('digestsByName') ? new LinkedHashMap<>(opts.get('digestsByName') as Map) : [:]
      boolean includeSha256Sums = opts.containsKey('includeSha256Sums') ? (opts.get('includeSha256Sums') as boolean) : true
      if (includeSha256Sums) {
        byte[] sumsBytes = opts.containsKey('sha256SumsContent')
          ? (opts.get('sha256SumsContent') as String).getBytes(StandardCharsets.UTF_8)
          : buildSha256Sums(archiveAssets)
        allAssets.put('SHA256SUMS', sumsBytes)
      }
      stubReleaseForAssets(repo, versionPath, tagName, allAssets, digests)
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
        String assetName = path.substring(path.lastIndexOf('/') + 1)
        downloadCounts.computeIfAbsent(assetName) { new AtomicInteger(0) }.incrementAndGet()
        byte[] payload = downloadRoutes[path]
        exchange.responseHeaders.add('Content-Type', 'application/octet-stream')
        exchange.sendResponseHeaders(200, payload.length)
        exchange.responseBody.withCloseable { it.write(payload) }
        return
      }
      Map stub = releaseRoutes[path]
      int status = stub ? stub.status as int : 404
      String contentType = stub?.contentType ?: 'application/json'
      String body = stub ? stub.body as String : '{"message":"Not Found"}'
      byte[] payload = body.getBytes(StandardCharsets.UTF_8)
      exchange.responseHeaders.add('Content-Type', contentType)
      exchange.sendResponseHeaders(status, payload.length)
      exchange.responseBody.withCloseable { it.write(payload) }
    }

    @Override
    void close() {
      server.stop(0)
    }
  }
}
