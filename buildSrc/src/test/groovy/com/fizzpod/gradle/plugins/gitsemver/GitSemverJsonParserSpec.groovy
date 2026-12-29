/* (C) 2026 */
/* SPDX-License-Identifier: Apache-2.0 */
package com.fizzpod.gradle.plugins.gitsemver

import spock.lang.Specification
import spock.lang.Unroll

class GitSemverJsonParserSpec extends Specification {

  @Unroll
  def "parseCurrent accepts valid payload #label"() {
    when:
    GitSemverJsonParser.CurrentResult result = GitSemverJsonParser.parseCurrent(input)

    then:
    result.version == expected
    result == new GitSemverJsonParser.CurrentResult(expected)
    result.hashCode() == new GitSemverJsonParser.CurrentResult(expected).hashCode()
    result.toString().contains(expected)

    where:
    label                     | input                                                | expected
    'minimal'                 | '{"version":"1.2.3"}'                                | '1.2.3'
    'trailing newline/spaces' | '  {"version":"1.2.3-rc.1"}\r\n  '                   | '1.2.3-rc.1'
    'extra unknown fields'    | '{"version":"2.0.0","extra":{"ignored":true},"x":1}' | '2.0.0'
  }

  @Unroll
  def "parseNext accepts valid payload #label"() {
    when:
    GitSemverJsonParser.NextResult result = GitSemverJsonParser.parseNext(input)

    then:
    result.current == expectedCurrent
    result.next == expectedNext
    result.bump == expectedBump
    result == new GitSemverJsonParser.NextResult(expectedCurrent, expectedNext, expectedBump)
    result.hashCode() == new GitSemverJsonParser.NextResult(expectedCurrent, expectedNext, expectedBump).hashCode()
    result.toString().contains(expectedNext)

    where:
    label          | input                                                                  | expectedCurrent | expectedNext | expectedBump
    'major bump'   | '{"current":"1.2.3","next":"2.0.0","bump":"major"}'                    | '1.2.3'         | '2.0.0'      | 'major'
    'minor bump'   | '{"current":"1.2.3","next":"1.3.0","bump":"minor"}\n'                  | '1.2.3'         | '1.3.0'      | 'minor'
    'patch bump'   | ' {"current":"1.2.3","next":"1.2.4","bump":"patch"} '                  | '1.2.3'         | '1.2.4'      | 'patch'
    'null bump'    | '{"current":"1.2.3","next":"1.2.3","bump":null}'                       | '1.2.3'         | '1.2.3'      | null
    'extra fields' | '{"current":"1.2.3","next":"1.3.0","bump":"minor","commits":3,"y":[]}' | '1.2.3'         | '1.3.0'      | 'minor'
  }

  @Unroll
  def "parseTag accepts valid payload #label"() {
    when:
    GitSemverJsonParser.TagResult result = GitSemverJsonParser.parseTag(input)

    then:
    result.tag == expectedTag
    result.version == expectedVersion
    result.dryRun == expectedDryRun
    result.kind == expectedKind
    result == new GitSemverJsonParser.TagResult(expectedTag, expectedVersion, expectedDryRun, expectedKind)
    result.hashCode() == new GitSemverJsonParser.TagResult(expectedTag, expectedVersion, expectedDryRun, expectedKind).hashCode()
    result.toString().contains(expectedTag)

    where:
    label          | input                                                                                 | expectedTag | expectedVersion | expectedDryRun | expectedKind
    'annotated'    | '{"tag":"v1.3.0","version":"1.3.0","dry_run":false,"kind":"annotated"}'               | 'v1.3.0'    | '1.3.0'         | false          | 'annotated'
    'lightweight'  | '  {"tag":"1.3.0","version":"1.3.0","dry_run":true,"kind":"lightweight"}\n'           | '1.3.0'     | '1.3.0'         | true           | 'lightweight'
    'extra fields' | '{"tag":"rel-2.0.0","version":"2.0.0","dry_run":false,"kind":"annotated","sha":"ab"}' | 'rel-2.0.0' | '2.0.0'         | false          | 'annotated'
  }

  @Unroll
  def "parseCurrent rejects invalid payload #label"() {
    when:
    GitSemverJsonParser.parseCurrent(input)

    then:
    thrown(IllegalArgumentException)

    where:
    label               | input
    'null input'        | null
    'empty string'      | ''
    'whitespace only'   | '   \n\t'
    'plain text semver' | '1.2.3'
    'plain text short'  | '1.2'
    'plain text v'      | 'v1.2.3'
    'malformed json'    | '{bad'
    'unclosed object'   | '{"version":"1.0.0"'
    'trailing content'  | '{"version":"1.0.0"} trailing'
    'second object'     | '{"version":"1.0.0"}{"version":"2.0.0"}'
    'array root'        | '[]'
    'number root'       | '123'
    'string root'       | '"1.2.3"'
    'boolean root'      | 'true'
    'null root'         | 'null'
    'missing version'   | '{}'
    'blank version'     | '{"version":""}'
    'ws version'        | '{"version":"   "}'
    'null version'      | '{"version":null}'
    'numeric version'   | '{"version":123}'
    'boolean version'   | '{"version":true}'
    'array version'     | '{"version":["1.2.3"]}'
  }

  @Unroll
  def "parseNext rejects invalid payload #label"() {
    when:
    GitSemverJsonParser.parseNext(input)

    then:
    thrown(IllegalArgumentException)

    where:
    label                | input
    'null input'         | null
    'empty string'       | ''
    'whitespace only'    | '  \n'
    'plain text'         | '1.3.0'
    'malformed json'     | '{invalid'
    'trailing content'   | '{"current":"1.0.0","next":"1.1.0","bump":"minor"} extra'
    'array root'         | '[{"current":"1.0.0","next":"1.1.0","bump":"minor"}]'
    'missing current'    | '{"next":"1.1.0","bump":"minor"}'
    'missing next'       | '{"current":"1.0.0","bump":"minor"}'
    'missing bump key'   | '{"current":"1.0.0","next":"1.1.0"}'
    'blank current'      | '{"current":" ","next":"1.1.0","bump":"minor"}'
    'blank next'         | '{"current":"1.0.0","next":"","bump":"minor"}'
    'numeric current'    | '{"current":1,"next":"1.1.0","bump":"minor"}'
    'boolean next'       | '{"current":"1.0.0","next":false,"bump":"minor"}'
    'numeric bump'       | '{"current":"1.0.0","next":"1.1.0","bump":1}'
    'boolean bump'       | '{"current":"1.0.0","next":"1.1.0","bump":true}'
    'invalid bump enum'  | '{"current":"1.0.0","next":"1.1.0","bump":"prerelease"}'
    'empty bump string'  | '{"current":"1.0.0","next":"1.1.0","bump":""}'
    'uppercase bump'     | '{"current":"1.0.0","next":"1.1.0","bump":"MAJOR"}'
  }

  @Unroll
  def "parseTag rejects invalid payload #label"() {
    when:
    GitSemverJsonParser.parseTag(input)

    then:
    thrown(IllegalArgumentException)

    where:
    label              | input
    'null input'       | null
    'empty string'     | ''
    'whitespace only'  | ' \n '
    'plain text'       | 'v1.3.0'
    'malformed json'   | '{"tag":'
    'trailing content' | '{"tag":"v1.3.0","version":"1.3.0","dry_run":false,"kind":"annotated"} !'
    'array root'       | '[]'
    'null root'        | 'null'
    'missing tag'      | '{"version":"1.3.0","dry_run":false,"kind":"annotated"}'
    'missing version'  | '{"tag":"v1.3.0","dry_run":false,"kind":"annotated"}'
    'missing dry_run'  | '{"tag":"v1.3.0","version":"1.3.0","kind":"annotated"}'
    'missing kind'     | '{"tag":"v1.3.0","version":"1.3.0","dry_run":false}'
    'blank tag'        | '{"tag":" ","version":"1.3.0","dry_run":false,"kind":"annotated"}'
    'blank version'    | '{"tag":"v1.3.0","version":"","dry_run":false,"kind":"annotated"}'
    'object tag'       | '{"tag":{},"version":"1.3.0","dry_run":false,"kind":"annotated"}'
    'string dry_run'   | '{"tag":"v1.3.0","version":"1.3.0","dry_run":"false","kind":"annotated"}'
    'number dry_run'   | '{"tag":"v1.3.0","version":"1.3.0","dry_run":0,"kind":"annotated"}'
    'null dry_run'     | '{"tag":"v1.3.0","version":"1.3.0","dry_run":null,"kind":"annotated"}'
    'null kind'        | '{"tag":"v1.3.0","version":"1.3.0","dry_run":false,"kind":null}'
    'number kind'      | '{"tag":"v1.3.0","version":"1.3.0","dry_run":false,"kind":1}'
    'invalid kind'     | '{"tag":"v1.3.0","version":"1.3.0","dry_run":false,"kind":"signed"}'
    'empty kind'       | '{"tag":"v1.3.0","version":"1.3.0","dry_run":false,"kind":""}'
    'uppercase kind'   | '{"tag":"v1.3.0","version":"1.3.0","dry_run":false,"kind":"ANNOTATED"}'
  }
}
