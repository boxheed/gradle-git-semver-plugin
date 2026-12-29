/* (C) 2024-2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import nebula.test.ProjectSpec
import spock.lang.Unroll

public class OsSpec extends ProjectSpec {

  @Unroll
  def "find os family by name '#name'"() {
    expect:
    OS.Family.findByName(name) == family

    where:
    name       | family
    'windows'  | OS.Family.WINDOWS
    'WINDOWS'  | OS.Family.WINDOWS
    'linux'    | OS.Family.LINUX
    'LINUX'    | OS.Family.LINUX
    'mac'      | OS.Family.MAC
    'MAC'      | OS.Family.MAC
    'macos'    | OS.Family.MAC
    'macOS'    | OS.Family.MAC
    ' MACOS '  | OS.Family.MAC
    'darwin'   | OS.Family.MAC
    ' darwin'  | OS.Family.MAC
    ' darwin ' | OS.Family.MAC
    ''         | null
    '   '      | null
    'freebsd'  | null
    'banana'   | null
    null       | null
  }

  @Unroll
  def "find arch by name '#name'"() {
    expect:
    OS.Arch.findByName(name) == arch

    where:
    name      | arch
    'ARM64'   | OS.Arch.ARM64
    'arm64'   | OS.Arch.ARM64
    'AMD64'   | OS.Arch.AMD64
    'amd64'    | OS.Arch.AMD64
    ' amd64'   | OS.Arch.AMD64
    ' amd64 '  | OS.Arch.AMD64
    'x86_64'   | OS.Arch.AMD64
    'X86_64'   | OS.Arch.AMD64
    ' x86_64 ' | OS.Arch.AMD64
    'aarch64'  | OS.Arch.ARM64
    'AARCH64'  | OS.Arch.ARM64
    ''        | null
    '   '     | null
    'banana'  | null
    null      | null
  }

  @Unroll
  def "OS.getOs falls back to current family for '#name'"() {
    expect:
    OS.getOs(name) == expected

    where:
    name      | expected
    null      | OS.Family.resolve()
    ''        | OS.Family.resolve()
    'current' | OS.Family.resolve()
    'linux'   | OS.Family.LINUX
    'darwin'  | OS.Family.MAC
    'mac'     | OS.Family.MAC
    'macos'   | OS.Family.MAC
    'windows' | OS.Family.WINDOWS
    'freebsd' | null
  }

  @Unroll
  def "OS.getArch falls back to current arch for '#name'"() {
    expect:
    OS.getArch(name) == expected

    where:
    name      | expected
    null      | OS.Arch.resolve()
    ''        | OS.Arch.resolve()
    'current' | OS.Arch.resolve()
    'amd64'   | OS.Arch.AMD64
    'arm64'   | OS.Arch.ARM64
    'x86_64'  | OS.Arch.AMD64
    'aarch64' | OS.Arch.ARM64
  }
}
