/* (C) 2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import groovy.json.JsonOutput

class StubBinaryFactory {

  static String rustStubScript(Map cfg = [:]) {
    File argsLog = cfg.get('argsLog') as File
    String latestOutput = (cfg.get('latestOutput', '1.2.3') as String).trim()
    int latestExit = (cfg.get('latestExit', 0) as Number).intValue()
    String latestErr = (cfg.get('latestErr', '') as String)
    boolean hasCurrentRaw = cfg.containsKey('currentRawOutput')
    String currentRaw = hasCurrentRaw ? (cfg.get('currentRawOutput') == null ? '' : cfg.get('currentRawOutput') as String) : ''

    String nextStableOutput = (cfg.get('nextStableOutput', '1.2.3') as String).trim()
    int nextExit = (cfg.get('nextExit', 0) as Number).intValue()
    String nextErr = (cfg.get('nextErr', '') as String)
    boolean hasNextRaw = cfg.containsKey('nextRawOutput')
    String nextRaw = hasNextRaw ? (cfg.get('nextRawOutput') == null ? '' : cfg.get('nextRawOutput') as String) : ''

    boolean hasExplicitBump = cfg.containsKey('bump')
    String bumpValue = hasExplicitBump ? (cfg.get('bump') as String) : (latestOutput == nextStableOutput ? null : 'minor')

    int tagExit = (cfg.get('tagExit', 0) as Number).intValue()
    String tagErr = (cfg.get('tagErr', '') as String)
    boolean hasTagRaw = cfg.containsKey('tagRawOutput')
    String tagRaw = hasTagRaw ? (cfg.get('tagRawOutput') == null ? '' : cfg.get('tagRawOutput') as String) : ''
    boolean enforceTagGuardrails = cfg.containsKey('enforceTagGuardrails') ? (cfg.get('enforceTagGuardrails') as boolean) : true
    String tagKind = (cfg.get('tagKind', 'annotated') as String)
    boolean tagDryRun = (cfg.get('tagDryRun', false) as boolean)
    String tagVersion = (cfg.get('tagVersion', nextStableOutput) as String).trim()

    String currentJson = JsonOutput.toJson([version: latestOutput])
    Map<String, Object> nextPayload = new LinkedHashMap<>()
    nextPayload.put('current', latestOutput)
    nextPayload.put('next', nextStableOutput)
    nextPayload.put('bump', bumpValue)
    String nextJson = JsonOutput.toJson(nextPayload)

    String logLine = argsLog ? "printf '%s\\n' \"\$*\" >> '${shellQuote(argsLog.absolutePath)}'\n" : ''
    String currentBody = hasCurrentRaw
      ? "printf '%s' '${shellQuote(currentRaw)}'"
      : "printf '%s\\n' '${shellQuote(currentJson)}'"
    String nextBody = hasNextRaw
      ? "printf '%s' '${shellQuote(nextRaw)}'"
      : "printf '%s\\n' '${shellQuote(nextJson)}'"
    String tagOutputLine = hasTagRaw
      ? "printf '%s' '${shellQuote(tagRaw)}'\n  exit 0"
      : buildTagGuardrailsAndOutput(bumpValue, tagVersion, tagKind, tagDryRun, enforceTagGuardrails)

    return """#!/bin/sh
${logLine}unset GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_PREFIX
cmd="\$1"
if [ "\$cmd" = "current" ] && [ "\$2" = "--repo" ] && [ -n "\$3" ] && [ "\$4" = "--json" ] && [ \$# -eq 4 ]; then
  ${latestErr ? "printf '%s\\n' '${shellQuote(latestErr)}' >&2" : ''}
  if [ ${latestExit} -ne 0 ]; then exit ${latestExit}; fi
  ${currentBody}
  exit 0
elif [ "\$cmd" = "next" ] && [ "\$2" = "--repo" ] && [ -n "\$3" ] && [ "\$4" = "--json" ] && [ \$# -eq 4 ]; then
  ${nextErr ? "printf '%s\\n' '${shellQuote(nextErr)}' >&2" : ''}
  if [ ${nextExit} -ne 0 ]; then exit ${nextExit}; fi
  ${nextBody}
  exit 0
elif [ "\$cmd" = "tag" ] && [ "\$2" = "--repo" ] && [ -n "\$3" ] && [ "\$4" = "--prefix" ] && [ "\$6" = "--json" ] && [ \$# -eq 6 ]; then
  repo="\$3"
  prefix="\$5"
  ${tagErr ? "printf '%s\\n' '${shellQuote(tagErr)}' >&2" : ''}
  if [ ${tagExit} -ne 0 ]; then exit ${tagExit}; fi
  ${tagOutputLine}
fi
printf 'unexpected rust command: %s\\n' "\$*" >&2
exit 2
"""
  }

  private static String buildTagGuardrailsAndOutput(
    String bumpValue,
    String tagVersion,
    String tagKind,
    boolean tagDryRun,
    boolean enforceTagGuardrails
  ) {
    StringBuilder sb = new StringBuilder()
    sb.append("  tag_name=\"\${prefix}${shellQuote(tagVersion)}\"\n")
    if (enforceTagGuardrails) {
      sb.append("""  if ! git -C "\$repo" rev-parse --verify HEAD >/dev/null 2>&1; then
    printf 'error: repository has no commits or is not a git repository\\n' >&2
    exit 1
  fi
""")
      if (bumpValue == null) {
        sb.append("""  printf 'error: no releasable bump detected\\n' >&2
  exit 1
""")
      }
      sb.append("""  if [ -n "\$(git -C "\$repo" status --porcelain=v1)" ]; then
    printf 'error: working tree is dirty\\n' >&2
    exit 1
  fi
  if ! git -C "\$repo" check-ref-format "refs/tags/\$tag_name" >/dev/null 2>&1; then
    printf 'error: invalid tag name: %s\\n' "\$tag_name" >&2
    exit 1
  fi
  if git -C "\$repo" rev-parse --verify --quiet "refs/tags/\$tag_name" >/dev/null 2>&1; then
    printf 'error: tag %s already exists\\n' "\$tag_name" >&2
    exit 1
  fi
""")
    }
    if (!tagDryRun && bumpValue != null) {
      if (tagKind == 'lightweight') {
        sb.append("""  if ! git -C "\$repo" tag "\$tag_name"; then
    printf 'error: failed to create lightweight tag %s\\n' "\$tag_name" >&2
    exit 1
  fi
""")
      } else {
        sb.append("""  if ! git -C "\$repo" tag -a "\$tag_name" -m "Release \$tag_name"; then
    printf 'error: failed to create annotated tag %s\\n' "\$tag_name" >&2
    exit 1
  fi
""")
      }
    } else if (!tagDryRun && !enforceTagGuardrails) {
      if (tagKind == 'lightweight') {
        sb.append("  git -C \"\$repo\" tag \"\$tag_name\" || exit 1\n")
      } else {
        sb.append("  git -C \"\$repo\" tag -a \"\$tag_name\" -m \"Release \$tag_name\" || exit 1\n")
      }
    }
    sb.append("""  printf '{"tag":"%s","version":"%s","dry_run":%s,"kind":"%s"}\\n' "\$tag_name" '${shellQuote(tagVersion)}' '${tagDryRun ? 'true' : 'false'}' '${shellQuote(tagKind)}'
  exit 0""")
    return sb.toString()
  }

  static String legacyStubScript(Map cfg = [:]) {
    File argsLog = cfg.get('argsLog') as File
    String latestOutput = cfg.get('latestOutput', '1.2.3')
    int latestExit = (cfg.get('latestExit', 0) as Number).intValue()
    String latestErr = cfg.get('latestErr', '')
    String nextStableOutput = cfg.get('nextStableOutput', '1.2.3')
    String nextUnstableOutput = cfg.get('nextUnstableOutput', '1.3.0-alpha.1')
    int nextExit = (cfg.get('nextExit', 0) as Number).intValue()
    String nextErr = cfg.get('nextErr', '')

    String logLine = argsLog ? "printf '%s\\n' \"\$*\" >> '${shellQuote(argsLog.absolutePath)}'\n" : ''
    return """#!/bin/sh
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
  }

  static File createExecutableStub(File targetFile, Map cfg = [:]) {
    String cliMode = (cfg.get('cliMode', 'rust') as String)
    if (targetFile.parentFile != null) {
      targetFile.parentFile.mkdirs()
    }
    targetFile.text = (cliMode == 'legacy') ? legacyStubScript(cfg) : rustStubScript(cfg)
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
      : "git-semver-${toolVersion}-${OfflineTestSupport.rustTargetFor(os, arch)}${os == OS.Family.WINDOWS ? '.zip' : '.tar.gz'}"
    String assetName = cfg.get('assetName', defaultAsset) as String
    String assetDigest = cfg.get('assetDigest') as String
    String downloadUrl = cfg.get('downloadUrl', "http://127.0.0.1/downloads/${assetName}") as String
    String targetTriple = cfg.get('targetTriple', legacy ? null : OfflineTestSupport.rustTargetFor(os, arch)) as String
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
}
