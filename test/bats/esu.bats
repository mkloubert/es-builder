#!/usr/bin/env bats
# EmuStation Builder
# Copyright (C) 2026  Marcel Joachim Kloubert
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <http://www.gnu.org/licenses/>.

# Bundle library esu.sh (plan 14 Task 5): member list, extract, manifest, signature, target,
# version, content rule, install order and the dpkg call. Hostile tars are made in the test
# (GNU tar, or python3 tarfile for members tar cannot make without root). Tiny debs are built with
# dpkg-deb. Signatures use a fresh ed25519 test key.
# shellcheck disable=SC2016,SC2034,SC2154  # bats sets output, status, stderr

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  LIB="$ROOT/package/usr/lib/emulationstation/esu.sh"
  T="$BATS_TEST_TMPDIR"
  DEBS="$T/debs"
  mkdir -p "$DEBS"
}

# shellcheck source=test/lib/esu-fixtures.sh
. "$BATS_TEST_DIRNAME/../lib/esu-fixtures.sh"

# esu <function> <args>... : runs one esu.sh function in a fresh bash; stdout in $output, stderr
# in $stderr
esu() {
  run --separate-stderr bash -c '. "$1"; shift; "$@"' _ "$LIB" "$@"
}

# pytar <out> <spec>... : writes a tar with python3; spec is type:name[:linkname], type f|l|h|c|d
pytar() {
  command -v python3 >/dev/null || skip "python3 is missing"
  python3 -I - "$@" <<'PY'
import io, sys, tarfile
out = sys.argv[1]
with tarfile.open(out, "w", format=tarfile.GNU_FORMAT) as t:
    for spec in sys.argv[2:]:
        kind, name, *rest = spec.split(":")
        ti = tarfile.TarInfo(name)
        data = b""
        if kind == "f":
            data = b"FORMAT=1\n"
            ti.size = len(data)
        elif kind == "l":
            ti.type = tarfile.SYMTYPE; ti.linkname = rest[0]
        elif kind == "h":
            ti.type = tarfile.LNKTYPE; ti.linkname = rest[0]
        elif kind == "c":
            ti.type = tarfile.CHRTYPE; ti.devmajor = 1; ti.devminor = 3
        elif kind == "d":
            ti.type = tarfile.DIRTYPE
        t.addfile(ti, io.BytesIO(data) if kind == "f" else None)
PY
}

# --- esu_list -----------------------------------------------------------------------------

@test "esu_list: a good bundle passes" {
  good_esu "$T/b.esu"
  esu esu_list "$T/b.esu"
  [ "$status" -eq 0 ]
}

@test "esu_list: a signed bundle with manifest.sig passes" {
  good_esu "$T/b.esu"
  keys
  sign "$T/good"
  tar_bundle "$T/good" "$T/s.esu"
  esu esu_list "$T/s.esu"
  [ "$status" -eq 0 ]
}

@test "esu_list: hostile member names and types are refused" {
  local spec
  for spec in 'f:../x.deb' 'f:debs/../../etc/x' 'f:debs/../manifest' 'f:/manifest' 'f:./manifest' \
    'f:README' 'f:debs/a.txt' 'f:debs/sub/a.deb' 'f:debs/.a.deb' 'f:debs/A.deb' 'f:debs/a b.deb' \
    'l:debs/a.deb:/etc/passwd' 'h:debs/b.deb:manifest' 'c:debs/null.deb' 'd:debs/' 'd:debs/x.deb' \
    'f:manifest.sig.bak' "f:debs/a"$'\n'"b.deb" "f:debs/a"$'\\'"b.deb" "f:debs/a"$'\t'"b.deb" "f:debs/$(printf 'a%.0s' $(seq 1 197)).deb"; do
    pytar "$T/h.esu" 'f:manifest' "$spec"
    esu esu_list "$T/h.esu"
    [ "$status" -eq 2 ] || { echo "not refused: $spec (status $status)"; false; }
  done
}

@test "esu_list: a symlink member made by GNU tar is refused" {
  mkdir -p "$T/s/debs"
  printf 'FORMAT=1\n' >"$T/s/manifest"
  ln -s /etc/passwd "$T/s/debs/a.deb"
  (cd "$T/s" && tar -cf "$T/l.esu" manifest debs/a.deb)
  esu esu_list "$T/l.esu"
  [ "$status" -eq 2 ]
}

@test "esu_list: a hard link member made by GNU tar is refused" {
  mkdir -p "$T/s/debs"
  printf 'FORMAT=1\n' >"$T/s/manifest"
  printf 'x\n' >"$T/s/debs/a.deb"
  ln "$T/s/debs/a.deb" "$T/s/debs/b.deb"
  (cd "$T/s" && tar -cf "$T/h.esu" manifest debs/a.deb debs/b.deb)
  run tar -tvf "$T/h.esu"
  [[ "$output" == *"link to"* ]]
  esu esu_list "$T/h.esu"
  [ "$status" -eq 2 ]
}

@test "esu_list: ../ names made by GNU tar -P are refused" {
  mkdir -p "$T/s"
  printf 'FORMAT=1\n' >"$T/s/manifest"
  printf 'x\n' >"$T/s/evil"
  (cd "$T/s" && tar -cPf "$T/p.esu" --transform 's,^evil$,../x.deb,' manifest evil)
  run tar -tf "$T/p.esu"
  [[ "$output" == *"../x.deb"* ]]
  esu esu_list "$T/p.esu"
  [ "$status" -eq 2 ]
  (cd "$T/s" && tar -cPf "$T/q.esu" --transform 's,^evil$,debs/../../etc/x,' manifest evil)
  esu esu_list "$T/q.esu"
  [ "$status" -eq 2 ]
}

@test "esu_list: a second manifest is refused" {
  mkdir -p "$T/s"
  printf 'FORMAT=1\n' >"$T/s/manifest"
  (cd "$T/s" && tar -cf "$T/d.esu" manifest && tar -rf "$T/d.esu" manifest)
  esu esu_list "$T/d.esu"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"more than once"* ]]
}

@test "esu_list: a directory entry debs/ is refused" {
  good_esu "$T/b.esu"
  (cd "$T/good" && tar -cf "$T/dir.esu" manifest debs)
  esu esu_list "$T/dir.esu"
  [ "$status" -eq 2 ]
}

@test "esu_list: 200 members pass, 201 are refused" {
  mkdir -p "$T/n/debs"
  printf 'FORMAT=1\n' >"$T/n/manifest"
  local i
  for i in $(seq 1 199); do printf 'x' >"$T/n/debs/p$i.deb"; done
  (cd "$T/n" && tar -cf "$T/200.esu" manifest debs/*.deb)
  esu esu_list "$T/200.esu"
  [ "$status" -eq 0 ]
  printf 'x' >"$T/n/debs/p200.deb"
  (cd "$T/n" && tar -cf "$T/201.esu" manifest debs/*.deb)
  esu esu_list "$T/201.esu"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"too many files"* ]]
}

@test "esu_list: a file over 300 MB is refused before tar reads it" {
  truncate -s 314572801 "$T/big.esu"
  esu esu_list "$T/big.esu"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"too big"* ]]
}

@test "esu_list: a compressed tar, a missing manifest, a non-tar and a missing file are refused" {
  good_esu "$T/b.esu"
  gzip -c "$T/b.esu" >"$T/b.esu.gz"
  esu esu_list "$T/b.esu.gz"
  [ "$status" -eq 2 ]
  pytar "$T/nm.esu" 'f:debs/a.deb'
  esu esu_list "$T/nm.esu"
  [ "$status" -eq 2 ]
  printf 'hello\n' >"$T/text.esu"
  esu esu_list "$T/text.esu"
  [ "$status" -eq 2 ]
  esu esu_list "$T/missing.esu"
  [ "$status" -eq 2 ]
  ln -s "$T/b.esu" "$T/link.esu"
  esu esu_list "$T/link.esu"
  [ "$status" -eq 2 ]
}

# gzbomb <out> : a gzip of a tar whose FNAME header puts "ustar" at byte 257 (the magic check
# alone would pass it); the inner tar has a manifest and a 1 MB debs/big.deb
gzbomb() {
  mkdir -p "$T/gz/debs"
  printf 'FORMAT=1\n' >"$T/gz/manifest"
  head -c 1048576 /dev/zero >"$T/gz/debs/big.deb"
  (cd "$T/gz" && tar -cf "$T/inner.tar" manifest debs/big.deb)
  python3 -I - "$T/inner.tar" "$1" <<'PY2'
import struct, sys, zlib
data = open(sys.argv[1], "rb").read()
c = zlib.compressobj(9, zlib.DEFLATED, -15)
body = c.compress(data) + c.flush()
head = b"\x1f\x8b\x08\x08" + b"\0\0\0\0" + b"\0\xff" + b"A" * 247 + b"ustar\0"
open(sys.argv[2], "wb").write(head + body + struct.pack("<II", zlib.crc32(data), len(data)))
PY2
  cmp -s -n 5 -i 257:0 "$1" <(printf 'ustar')
  gzip -t "$1"
}

@test "esu_list/esu_extract: a gzip with ustar in its header is refused, nothing written" {
  gzbomb "$T/gz.esu"
  esu esu_list "$T/gz.esu"
  [ "$status" -eq 2 ]
  mkdir "$T/x"
  esu esu_extract "$T/gz.esu" "$T/x"
  [ "$status" -eq 2 ]
  [ -z "$(ls -A "$T/x")" ]
}

@test "esu_list/esu_extract: sparse members bigger than the bundle are refused" {
  local fmt
  mkdir -p "$T/sp/debs"
  printf 'FORMAT=1\n' >"$T/sp/manifest"
  truncate -s 2G "$T/sp/debs/big.deb"
  for fmt in gnu oldgnu pax; do
    (cd "$T/sp" && tar --format=$fmt --sparse -cf "$T/sp-$fmt.esu" manifest debs/big.deb)
    [ "$(stat -c %s "$T/sp-$fmt.esu")" -lt 1048576 ]
    esu esu_list "$T/sp-$fmt.esu"
    [ "$status" -eq 2 ] || { echo "not refused: $fmt"; false; }
    [[ "$stderr" == *"too big"* ]]
    rm -rf "$T/x" && mkdir "$T/x"
    esu esu_extract "$T/sp-$fmt.esu" "$T/x"
    [ "$status" -eq 2 ]
    [ -z "$(ls -A "$T/x")" ]
  done
}

# --- esu_extract --------------------------------------------------------------------------

@test "esu_extract: a good bundle is unpacked into the empty folder" {
  good_esu "$T/b.esu"
  mkdir "$T/x"
  esu esu_extract "$T/b.esu" "$T/x"
  [ "$status" -eq 0 ]
  [ -f "$T/x/manifest" ]
  [ -f "$T/x/debs/libfoo.deb" ]
  [ -f "$T/x/debs/emulationstation-system.deb" ]
}

@test "esu_extract: a folder that is not empty, missing or a symlink is refused" {
  good_esu "$T/b.esu"
  mkdir "$T/x"
  : >"$T/x/old"
  esu esu_extract "$T/b.esu" "$T/x"
  [ "$status" -eq 1 ]
  esu esu_extract "$T/b.esu" "$T/nope"
  [ "$status" -eq 1 ]
  mkdir "$T/y"
  ln -s "$T/y" "$T/ly"
  esu esu_extract "$T/b.esu" "$T/ly"
  [ "$status" -eq 1 ]
  [ -z "$(ls -A "$T/y")" ]
}

@test "esu_extract: a hostile bundle writes nothing" {
  mkdir -p "$T/s"
  printf 'FORMAT=1\n' >"$T/s/manifest"
  printf 'x\n' >"$T/s/evil"
  mkdir -p "$T/x/in"
  (cd "$T/s" && tar -cPf "$T/p.esu" --transform 's,^evil$,../x.deb,' manifest evil)
  esu esu_extract "$T/p.esu" "$T/x/in"
  [ "$status" -eq 2 ]
  [ ! -e "$T/x/x.deb" ]
  [ -z "$(ls -A "$T/x/in")" ]
}

# --- esu_manifest_get / esu_check_manifest ------------------------------------------------

@test "esu_manifest_get: prints single values, refuses a missing or repeated key" {
  good_esu "$T/b.esu"
  esu esu_manifest_get "$T/good" VERSION
  [ "$status" -eq 0 ]
  [ "$output" = "1.2.0" ]
  esu esu_manifest_get "$T/good" TARGET
  [ "$output" = "rpi4" ]
  printf 'VERSION=9\n' >>"$T/good/manifest"
  esu esu_manifest_get "$T/good" VERSION
  [ "$status" -eq 2 ]
  esu esu_manifest_get "$T/good" FILE
  [ "$status" -eq 2 ]
}

@test "esu_check_manifest: a good manifest passes" {
  good_esu "$T/b.esu"
  esu esu_check_manifest "$T/good"
  [ "$status" -eq 0 ]
}

@test "esu_check_manifest: bad manifests are refused" {
  good_esu "$T/b.esu"
  cp -a "$T/good" "$T/orig"
  local case
  for case in format unknown-key no-file-line file-missing hash dup-version cr blank bad-target \
    bad-version bad-created dup-file no-version nul file-dotdot file-up; do
    rm -rf "$T/m"
    cp -a "$T/orig" "$T/m"
    case $case in
      format) sed -i 's/^FORMAT=1$/FORMAT=2/' "$T/m/manifest" ;;
      unknown-key) printf 'EXEC=rm -rf /\n' >>"$T/m/manifest" ;;
      no-file-line) sed -i '/libfoo/d' "$T/m/manifest" ;;
      file-missing) rm "$T/m/debs/libfoo.deb" ;;
      hash) printf 'x' >>"$T/m/debs/libfoo.deb" ;;
      dup-version) printf 'VERSION=1.3.0\n' >>"$T/m/manifest" ;;
      cr) sed -i 's/^TARGET=rpi4$/TARGET=rpi4\r/' "$T/m/manifest" ;;
      blank) printf '\n' >>"$T/m/manifest" ;;
      bad-target) sed -i 's/^TARGET=.*/TARGET=pc/' "$T/m/manifest" ;;
      bad-version) sed -i 's/^VERSION=.*/VERSION=1.2.0;x/' "$T/m/manifest" ;;
      bad-created) sed -i 's/^CREATED=.*/CREATED=yesterday/' "$T/m/manifest" ;;
      dup-file) grep '^FILE=.*libfoo' "$T/orig/manifest" >>"$T/m/manifest" ;;
      no-version) sed -i '/^VERSION=/d' "$T/m/manifest" ;;
      nul) printf 'TARGET=rpi4\0x\n' >"$T/m/manifest.new" && grep -v '^TARGET=' "$T/m/manifest" >>"$T/m/manifest.new" && mv "$T/m/manifest.new" "$T/m/manifest" ;;
      file-dotdot) sed -i 's| debs/libfoo.deb$| debs/../libfoo.deb|' "$T/m/manifest" && cp "$T/m/debs/libfoo.deb" "$T/m/libfoo.deb" ;;
      file-up) sed -i 's| debs/libfoo.deb$| ../x.deb|' "$T/m/manifest" ;;
    esac
    esu esu_check_manifest "$T/m"
    [ "$status" -eq 2 ] || { echo "not refused: $case (status $status)"; false; }
  done
}

# --- esu_verify_sig -----------------------------------------------------------------------

@test "esu_verify_sig: a good signature prints the principal" {
  good_esu "$T/b.esu"
  keys
  sign "$T/good"
  esu esu_verify_sig "$T/good" "$T/signers"
  [ "$status" -eq 0 ]
  [ "$output" = "release@test" ]
}

@test "esu_verify_sig: a key with two principals: the one with the right namespace wins" {
  good_esu "$T/b.esu"
  keys
  sign "$T/good"
  { printf 'git@test namespaces="git" '; cut -d' ' -f2- "$T/signers"; cat "$T/signers"; } >"$T/two"
  esu esu_verify_sig "$T/good" "$T/two"
  [ "$status" -eq 0 ]
  [ "$output" = "release@test" ]
}

@test "esu_verify_sig: the joined temp file is removed on success and on failure" {
  good_esu "$T/b.esu"
  keys
  mkdir "$T/tmp"
  cp -a "$T/good" "$T/signed"
  sign "$T/signed"
  TMPDIR="$T/tmp" esu esu_verify_sig "$T/signed" "$T/signers"
  [ "$status" -eq 0 ]
  [ -z "$(ls -A "$T/tmp")" ]
  printf '# none\n' >"$T/none"
  TMPDIR="$T/tmp" esu esu_verify_sig "$T/signed" "$T/none"
  [ "$status" -eq 2 ]
  sed -i 's/^VERSION=.*/VERSION=9.9.9/' "$T/signed/manifest"
  TMPDIR="$T/tmp" esu esu_verify_sig "$T/signed" "$T/signers"
  [ "$status" -eq 2 ]
  [ -z "$(ls -A "$T/tmp")" ]
}

@test "esu_verify_sig: missing signer files are skipped, comments are allowed" {
  good_esu "$T/b.esu"
  keys
  sign "$T/good"
  { printf '# device keys\n\n'; cat "$T/signers"; } >"$T/device"
  esu esu_verify_sig "$T/good" "$T/missing" "$T/device"
  [ "$status" -eq 0 ]
  [ "$output" = "release@test" ]
}

@test "esu_verify_sig: wrong namespace, unknown key, tampered manifest, no signature -> 2" {
  good_esu "$T/b.esu"
  keys
  cp -a "$T/good" "$T/ns"
  sign "$T/ns" other-namespace
  esu esu_verify_sig "$T/ns" "$T/signers"
  [ "$status" -eq 2 ]

  ssh-keygen -q -t ed25519 -N '' -C other -f "$T/key2"
  cp -a "$T/good" "$T/uk"
  sign "$T/uk" emustation-update "$T/key2"
  esu esu_verify_sig "$T/uk" "$T/signers"
  [ "$status" -eq 2 ]

  cp -a "$T/good" "$T/tm"
  sign "$T/tm"
  sed -i 's/^VERSION=.*/VERSION=9.9.9/' "$T/tm/manifest"
  esu esu_verify_sig "$T/tm" "$T/signers"
  [ "$status" -eq 2 ]

  esu esu_verify_sig "$T/good" "$T/signers"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"not signed"* ]]
}

@test "esu_verify_sig: no keys at all -> updates are off" {
  good_esu "$T/b.esu"
  keys
  sign "$T/good"
  printf '# no keys yet\n' >"$T/empty"
  esu esu_verify_sig "$T/good" "$T/missing" "$T/empty"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"Updates are off. This image has no update key."* ]]
  esu esu_verify_sig "$T/good"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"Updates are off. This image has no update key."* ]]
}

# --- esu_check_target / esu_check_newer ---------------------------------------------------

@test "esu_check_target: same target passes, other target is refused" {
  good_esu "$T/b.esu"
  esu esu_check_target "$T/good" rpi4
  [ "$status" -eq 0 ]
  esu esu_check_target "$T/good" vm-amd64
  [ "$status" -eq 2 ]
}

@test "esu_check_newer: newer passes, same or older is refused, empty passes" {
  good_esu "$T/b.esu"
  local row inst want
  for row in ':0' '1.1.9:0' '1.2.0~rc1:0' '1.2.0:2' '1.2.0+local:2' '1.3.0:2' '0.0.0:0'; do
    inst=${row%:*} want=${row##*:}
    esu esu_check_newer "$T/good" "$inst"
    [ "$status" -eq "$want" ] || { echo "installed '$inst': status $status, want $want"; false; }
  done
}

# --- esu_check_content --------------------------------------------------------------------

@test "esu_check_content: system package with a transitive dependency passes" {
  mkdeb emulationstation-system 1.2.0 'libfoo (>= 1), jq'
  mkdeb libfoo 1.0 'libbar'
  mkdeb libbar 2.0
  mkdeb jq 1.6
  mkdir_bundle "$T/c" emulationstation-system libfoo libbar jq
  esu esu_check_content "$T/c"
  [ "$status" -eq 0 ]
}

@test "esu_check_content: a foreign package is refused" {
  mkdeb emulationstation-system 1.2.0 'libfoo'
  mkdeb libfoo 1.0
  mkdeb cowsay 3.0
  mkdir_bundle "$T/c" emulationstation-system libfoo cowsay
  esu esu_check_content "$T/c"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"cowsay"* ]]
}

@test "esu_check_content: dependency through Provides and through a | b passes" {
  mkdeb emulationstation-system 1.2.0 'mail-transport-agent, python3:any (>= 3.11), x | libb (>= 2)' 'prelib'
  mkdeb postfix-lite 1.0 '' '' 'mail-transport-agent, smtp (= 1.0)'
  mkdeb python3 3.11
  mkdeb libb 2.1
  mkdeb prelib 1.0
  mkdir_bundle "$T/c" emulationstation-system postfix-lite python3 libb prelib
  esu esu_check_content "$T/c"
  [ "$status" -eq 0 ]
}

@test "esu_check_content: no system package or two of it are refused" {
  mkdeb libfoo 1.0
  mkdir_bundle "$T/c" libfoo
  esu esu_check_content "$T/c"
  [ "$status" -eq 2 ]
  mkdeb emulationstation-system 1.2.0
  cp "$DEBS/emulationstation-system.deb" "$DEBS/system2.deb"
  mkdir_bundle "$T/d" emulationstation-system system2
  esu esu_check_content "$T/d"
  [ "$status" -eq 2 ]
}

@test "esu_check_content: a dependency of a foreign package does not count" {
  mkdeb emulationstation-system 1.2.0
  mkdeb cowsay 3.0 'libfoo'
  mkdeb libfoo 1.0
  mkdir_bundle "$T/c" emulationstation-system cowsay libfoo
  esu esu_check_content "$T/c"
  [ "$status" -eq 2 ]
}

@test "esu_check_content: the system package must match the manifest VERSION, TARGET and its arch" {
  local row ver tgt arch want
  # version:target-field:arch:want (manifest: rpi4, 1.2.0)
  for row in '1.2.0:rpi4:arm64:0' '1.2.1:rpi4:arm64:2' '1.2.0+x:rpi4:arm64:2' '1.2.0:vm-arm64:arm64:2' \
    '1.2.0:none:arm64:2' '1.2.0:rpi4:amd64:2' '1.2.0:rpi4:all:2'; do
    IFS=: read -r ver tgt arch want <<<"$row"
    rm -rf "$T/c" "${DEBS:?}"/*
    SYS_TARGET=$tgt SYS_ARCH=$arch mkdeb emulationstation-system "$ver"
    mkdir_bundle "$T/c" emulationstation-system
    esu esu_check_content "$T/c"
    [ "$status" -eq "$want" ] || { echo "row $row: status $status, want $want"; false; }
  done
  # vm-amd64 needs amd64
  rm -rf "$T/c" "${DEBS:?}"/*
  SYS_TARGET=vm-amd64 SYS_ARCH=amd64 mkdeb emulationstation-system 1.2.0
  mkdir_bundle "$T/c" emulationstation-system
  sed -i 's/^TARGET=rpi4$/TARGET=vm-amd64/' "$T/c/manifest"
  esu esu_check_content "$T/c"
  [ "$status" -eq 0 ]
  SYS_TARGET=vm-amd64 SYS_ARCH=arm64 mkdeb emulationstation-system 1.2.0
  cp "$DEBS/emulationstation-system.deb" "$T/c/debs/"
  esu esu_check_content "$T/c"
  [ "$status" -eq 2 ]
  [[ $stderr == *"does not fit"* ]]
}

# --- esu_install_order --------------------------------------------------------------------

# query_stub <lines> : a dpkg-query stub; each line "name status version" of the stub database
query_stub() {
  printf '%s\n' "$@" >"$T/db"
  cat >"$T/dpkg-query" <<EOF
#!/bin/bash
# args: -W -f=<format> <name>
name=\${@: -1}
printf '%s\n' "\$name" >>"$T/queries"
# QUERY_PLAIN_ONLY=1: like a dpkg that does not match name:arch
if [ -n "\${QUERY_PLAIN_ONLY:-}" ] && [ "\$name" != "\${name%%:*}" ]; then
  echo "dpkg-query: no packages found matching \$name" >&2
  exit 1
fi
name=\${name%%:*}
found=1
while read -r n s v; do
  [ "\$n" = "\$name" ] || continue
  printf '%s %s\n' "\$s" "\$v"
  found=0
done <"$T/db"
[ \$found -eq 0 ] || { echo "dpkg-query: no packages found matching \$name" >&2; exit 1; }
EOF
  chmod +x "$T/dpkg-query"
  export ESU_DPKG_QUERY="$T/dpkg-query"
}

@test "esu_install_order: newer or same installed deps are skipped, older and missing are kept" {
  mkdeb emulationstation-system 1.2.0 'liba, libb, libc, libd, libe'
  mkdeb liba 1.0
  mkdeb libb 2.0
  mkdeb libc 3.0
  mkdeb libd 4.0
  mkdeb libe 5.0
  mkdir_bundle "$T/o" emulationstation-system liba libb libc libd libe
  query_stub 'emulationstation-system installed 9.0.0' 'liba installed 1.0+deb12u1' \
    'libb installed 1.9' 'libc installed 3.0' 'libe config-files 5.0'
  esu esu_install_order "$T/o"
  [ "$status" -eq 0 ]
  [ "$output" = "$T/o/debs/emulationstation-system.deb
$T/o/debs/libb.deb
$T/o/debs/libd.deb
$T/o/debs/libe.deb" ]
  grep -qx 'liba:all' "$T/queries"
}

@test "esu_install_order: falls back to the plain name when name:arch finds nothing" {
  mkdeb emulationstation-system 1.2.0 'liba, libb'
  mkdeb liba 1.0
  mkdeb libb 2.0
  mkdir_bundle "$T/o" emulationstation-system liba libb
  query_stub 'liba installed 1.5' 'libb installed 1.0'
  QUERY_PLAIN_ONLY=1 esu esu_install_order "$T/o"
  [ "$status" -eq 0 ]
  [ "$output" = "$T/o/debs/emulationstation-system.deb
$T/o/debs/libb.deb" ]
  grep -qx 'liba:all' "$T/queries"
  grep -qx 'liba' "$T/queries"
}

@test "esu_install_order: Pre-Depends targets come first" {
  mkdeb emulationstation-system 1.2.0 'aaa, zzz' 'pre1'
  mkdeb aaa 1.0 '' 'pre2'
  mkdeb zzz 1.0
  mkdeb pre1 1.0 '' 'pre0'
  mkdeb pre2 1.0
  mkdeb pre0 1.0
  mkdir_bundle "$T/o" emulationstation-system aaa zzz pre1 pre2 pre0
  query_stub 'none none 0'
  esu esu_install_order "$T/o"
  [ "$status" -eq 0 ]
  [ "$output" = "$T/o/debs/pre0.deb
$T/o/debs/pre1.deb
$T/o/debs/pre2.deb
$T/o/debs/aaa.deb
$T/o/debs/emulationstation-system.deb
$T/o/debs/zzz.deb" ]
}

# --- esu_dpkg_install ---------------------------------------------------------------------

@test "esu_dpkg_install: dpkg -i with the conffile options and no questions" {
  cat >"$T/dpkg" <<EOF
#!/bin/bash
printf 'FRONTEND=%s\n' "\$DEBIAN_FRONTEND" >"$T/call"
printf '%s\n' "\$@" >>"$T/call"
EOF
  chmod +x "$T/dpkg"
  ESU_DPKG="$T/dpkg" esu esu_dpkg_install /x/a.deb '/x/b c.deb'
  [ "$status" -eq 0 ]
  [ "$(cat "$T/call")" = "FRONTEND=noninteractive
-i
--force-confdef
--force-confnew
--force-confmiss
/x/a.deb
/x/b c.deb" ]
}

@test "esu_dpkg_install: a dpkg failure returns 1" {
  printf '#!/bin/bash\nexit 2\n' >"$T/dpkg"
  chmod +x "$T/dpkg"
  ESU_DPKG="$T/dpkg" esu esu_dpkg_install /x/a.deb
  [ "$status" -eq 1 ]
}

# --- esu_check_bundle (shared by priv update-install and update-install) ----------------------

@test "esu_check_bundle: a signed bundle passes; --no-sig is needed for an unsigned one" {
  keys
  good_esu "$T/unsigned.esu"
  sign "$T/good"
  tar_bundle "$T/good" "$T/signed.esu"
  mkdir -m 700 "$T/a" "$T/b" "$T/c" "$T/d"
  esu esu_check_bundle "$T/signed.esu" "$T/a" rpi4 1.1.0 "$T/signers" "$T/missing"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # unsigned: refused with signers, refused without any signers file, accepted with --no-sig
  esu esu_check_bundle "$T/unsigned.esu" "$T/b" rpi4 1.1.0 "$T/signers"
  [ "$status" -eq 2 ]
  esu esu_check_bundle "$T/unsigned.esu" "$T/c" rpi4 ""
  [ "$status" -eq 2 ]
  esu esu_check_bundle "$T/unsigned.esu" "$T/d" rpi4 "" --no-sig
  [ "$status" -eq 0 ]
}

@test "esu_check_bundle: target and newer checks; an empty installed version skips newer" {
  keys
  good_esu "$T/u.esu"
  sign "$T/good"
  tar_bundle "$T/good" "$T/s.esu"
  mkdir -m 700 "$T/a" "$T/b" "$T/c"
  esu esu_check_bundle "$T/s.esu" "$T/a" vm-amd64 "" "$T/signers"
  [ "$status" -eq 2 ]
  esu esu_check_bundle "$T/s.esu" "$T/b" rpi4 1.2.0 "$T/signers"
  [ "$status" -eq 2 ]
  esu esu_check_bundle "$T/s.esu" "$T/c" rpi4 "" "$T/signers"
  [ "$status" -eq 0 ]
  esu esu_check_bundle "$T/s.esu" "$T/c"
  [ "$status" -eq 1 ]
}

@test "esu_copy: copies a plain file; refuses a symlink, a folder and a too big file" {
  printf 'data\n' >"$T/src"
  ln -s "$T/src" "$T/link"
  mkdir "$T/dir"
  : >"$T/dst"
  esu esu_copy "$T" src "$T/dst" 10
  [ "$status" -eq 0 ]
  cmp "$T/src" "$T/dst"
  local n
  for n in link dir missing ../src; do
    esu esu_copy "$T" "$n" "$T/dst" 10
    [ "$status" -eq 2 ] || { echo "$n: $status"; false; }
  done
  run --separate-stderr bash -c '. "$1"; ESU_MAX_BYTES=3; esu_copy "$2" src "$2/dst" 10' _ "$LIB" "$T"
  [ "$status" -eq 2 ]
}
