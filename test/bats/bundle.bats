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

# Bundle build (plan 14 Task 6): builder/lib/bundle.sh (base list, fake status, bundle_make,
# bundle_sign), builder/bundle-deps.sh and builder/bundle-install.sh with stubs, the commands
# "./build.sh bundle" and "./build.sh sign" with a docker stub, and the new order of step 40.
# Tiny debs are built with dpkg-deb; signatures use a fresh ed25519 test key.
# shellcheck disable=SC2016,SC2030,SC2031,SC2034,SC2154  # bats sets output, status, stderr

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  T="$BATS_TEST_TMPDIR"
  LIB="$ROOT/builder/lib/bundle.sh"
  ESU="$ROOT/package/usr/lib/emulationstation/esu.sh"
  CALLS="$T/calls"
  : >"$CALLS"
  export CALLS
  mkdir -p "$T/debs"
}

# lib <function> <args>... : runs one bundle.sh function in a fresh bash
lib() {
  run --separate-stderr bash -c '. "$1"; shift; "$@"' _ "$LIB" "$@"
}

# esu <function> <args>... : runs one esu.sh function in a fresh bash
esu() {
  run --separate-stderr bash -c '. "$1"; shift; "$@"' _ "$ESU" "$@"
}

# mkdeb <dir> <name> <version> [<Depends>] : builds <dir>/<name>_<version>_<arch>.deb; arch is
# all, but emulationstation-system is amd64 with X-Emustation-Target vm-amd64 (like make_esu)
mkdeb() {
  local dir=$1 name=$2 ver=$3 dep=${4-} d="$T/pkg-$2" arch=all
  [ "$name" != emulationstation-system ] || arch=amd64
  mkdir -p "$d/DEBIAN" "$dir"
  {
    printf 'Package: %s\nVersion: %s\nArchitecture: %s\nMaintainer: Test <t@example.org>\n' "$name" "$ver" "$arch"
    [ "$arch" = all ] || printf 'X-Emustation-Target: vm-amd64\n'
    [ -z "$dep" ] || printf 'Depends: %s\n' "$dep"
    printf 'Description: test package\n'
  } >"$d/DEBIAN/control"
  dpkg-deb --build --root-owner-group "$d" "$dir/${name}_${ver}_$arch.deb" >/dev/null
  rm -rf "$d"
}

# make_esu <out.esu> : a bundle of emulationstation-system 1.2.3 (depends on jq) and jq
make_esu() {
  mkdeb "$T/debs" emulationstation-system 1.2.3 jq
  mkdeb "$T/debs" jq 1.6
  bash -c '. "$1"; bundle_make vm-amd64 1.2.3 "$2" "$3"' _ "$LIB" "$T/debs" "$1"
}

# new_key <name> : a fresh ed25519 key without pass phrase and an allowed signers file
new_key() {
  ssh-keygen -q -t ed25519 -N '' -C "$1" -f "$T/$1"
  printf '%s namespaces="emustation-update" %s\n' "$1" "$(cut -d' ' -f1,2 "$T/$1.pub")" >"$T/$1.signers"
}

# --- base list and fake status ---------------------------------------------------------------

# fake_admindir <dir> : a dpkg admin folder with two installed packages, one removed with config
# files left, and one half installed
fake_admindir() {
  mkdir -p "$1/updates" "$1/info"
  cat >"$1/status" <<'EOF'
Package: zlib1g
Status: install ok installed
Priority: optional
Architecture: arm64
Multi-Arch: same
Version: 1:1.2.13.dfsg-1
Depends: libc6 (>= 2.17)
Breaks: libxml2 (<< 2.7.6.dfsg-2), texlive-binaries (<< 2009-12)
Maintainer: m
Description: z

Package: python3
Status: install ok installed
Architecture: arm64
Multi-Arch: allowed
Version: 3.11.2-1+b1
Provides: python3-profiler
Pre-Depends: python3-minimal (= 3.11.2-1+b1)
Depends: python3.11 (>= 3.11.2-1~), libpython3-stdlib (= 3.11.2-1+b1)
Conflicts: python3-distutils (<< 3.10)
Maintainer: m
Description: p

Package: bash
Status: install ok installed
Essential: yes
Architecture: arm64
Version: 5.2.15-2+b2
Maintainer: m
Description: b

Package: oldpkg
Status: deinstall ok config-files
Architecture: arm64
Version: 1.0
Description: o

Package: halfpkg
Status: install ok half-installed
Architecture: arm64
Version: 2.0
Description: h
EOF
}

# new_list <file> : a base list in the stanza format with bash and zlib1g (and a header comment)
new_list() {
  printf '# base packages of vm-arm64\nPackage: bash\nVersion: 5.2.15-2+b2\nArchitecture: arm64\n\nPackage: zlib1g\nVersion: 1:1.2.13.dfsg-1\nArchitecture: arm64\nMulti-Arch: same\n' >"$1"
}

@test "bundle_base_list: installed packages only, dpkg stanzas with the apt fields, sorted (C order)" {
  fake_admindir "$T/root/var/lib/dpkg"
  lib bundle_base_list "$T/root" "$T/base.list"
  [ "$status" -eq 0 ]
  [ "$(cat "$T/base.list")" = "Package: bash
Version: 5.2.15-2+b2
Architecture: arm64

Package: python3
Version: 3.11.2-1+b1
Architecture: arm64
Multi-Arch: allowed
Provides: python3-profiler
Depends: python3.11 (>= 3.11.2-1~), libpython3-stdlib (= 3.11.2-1+b1)
Pre-Depends: python3-minimal (= 3.11.2-1+b1)
Conflicts: python3-distutils (<< 3.10)

Package: zlib1g
Version: 1:1.2.13.dfsg-1
Architecture: arm64
Multi-Arch: same
Depends: libc6 (>= 2.17)
Breaks: libxml2 (<< 2.7.6.dfsg-2), texlive-binaries (<< 2009-12)" ]
}

@test "bundle_base_list: a root without a dpkg database fails" {
  mkdir -p "$T/root"
  lib bundle_base_list "$T/root" "$T/base.list"
  [ "$status" -ne 0 ]
  [ ! -e "$T/base.list" ]
}

@test "bundle_fake_status: the base list round-trips through dpkg-query --admindir with every field; comments are skipped" {
  fake_admindir "$T/root/var/lib/dpkg"
  lib bundle_base_list "$T/root" "$T/base.list"
  printf '# a comment\n' | cat - "$T/base.list" >"$T/c.list"
  mkdir -p "$T/adm/updates" "$T/adm/info"
  lib bundle_fake_status "$T/c.list" "$T/adm/status"
  [ "$status" -eq 0 ]
  local f='${db:Status-Status}|${Package}|${Version}|${Architecture}|${Multi-Arch}|${Provides}|${Depends}|${Pre-Depends}|${Breaks}|${Conflicts}\n'
  run dpkg-query --admindir="$T/adm" -W -f="$f"
  [ "$status" -eq 0 ]
  local want
  want=$(dpkg-query --admindir="$T/root/var/lib/dpkg" -W -f="$f" | grep '^installed|')
  [ "$output" = "$want" ]
  [[ $output == *"installed|python3|3.11.2-1+b1|arm64|allowed|python3-profiler|"* ]]
}

@test "bundle_fake_status: an entry without Version or Architecture is refused" {
  printf 'Package: bash\nVersion: 5.2\n' >"$T/base.list"
  lib bundle_fake_status "$T/base.list" "$T/status"
  [ "$status" -ne 0 ]
  [[ $stderr == *"bad entry"* ]]
}

@test "old base list format ('name version arch'): clear error in bundle_fake_status; bundle_list_old says yes" {
  printf '# old\nbash 5.2.15-2+b2 arm64\n' >"$T/old.list"
  lib bundle_fake_status "$T/old.list" "$T/status"
  [ "$status" -eq 2 ]
  [[ $stderr == *"The base package list has the old format. Build an image again and commit the new list."* ]]
  lib bundle_list_old "$T/old.list"
  [ "$status" -eq 0 ]
  new_list "$T/new.list"
  lib bundle_list_old "$T/new.list"
  [ "$status" -ne 0 ]
  printf '# comments only\n' >"$T/empty.list"
  lib bundle_list_old "$T/empty.list"
  [ "$status" -ne 0 ]
}

@test "bundle_list_ready: missing file, comments only, old format -> no; one stanza -> yes" {
  lib bundle_list_ready "$T/none.list"
  [ "$status" -ne 0 ]
  printf '# filled by the owner\n\n' >"$T/a.list"
  lib bundle_list_ready "$T/a.list"
  [ "$status" -ne 0 ]
  printf '# x\nbash 5.2 arm64\n' >"$T/a.list"
  lib bundle_list_ready "$T/a.list"
  [ "$status" -ne 0 ]
  new_list "$T/a.list"
  lib bundle_list_ready "$T/a.list"
  [ "$status" -eq 0 ]
}

@test "bundle_lists_same: comments and blank lines do not count, a version or a Depends change does" {
  new_list "$T/a.list"
  grep -v '^#' "$T/a.list" >"$T/b.list"
  printf '\n' >>"$T/b.list"
  lib bundle_lists_same "$T/a.list" "$T/b.list"
  [ "$status" -eq 0 ]
  sed 's/^Version: 5.2.15-2+b2$/Version: 5.2.15-3/' "$T/a.list" >"$T/b.list"
  lib bundle_lists_same "$T/a.list" "$T/b.list"
  [ "$status" -ne 0 ]
  { cat "$T/a.list"; printf 'Depends: libc6\n'; } >"$T/b.list"
  lib bundle_lists_same "$T/a.list" "$T/b.list"
  [ "$status" -ne 0 ]
}

@test "package/base-packages: one list per target; comment lines or the stanza format only" {
  local t
  for t in rpi4 vm-arm64 vm-amd64; do
    [ -f "$ROOT/package/base-packages/$t.list" ]
    run grep -vE '^(#.*|(Package|Version|Architecture|Multi-Arch|Provides|Depends|Pre-Depends|Breaks|Conflicts): .+|)$' "$ROOT/package/base-packages/$t.list"
    [ -z "$output" ]
    run bash -c '. "$1"; bundle_list_old "$2"' _ "$LIB" "$ROOT/package/base-packages/$t.list"
    [ "$status" -ne 0 ]
  done
}

# Real apt, isolated state (needs a Debian host with apt sources and internet, so it runs only with
# BUNDLE_REAL_APT=1; the base list is made from the host's own dpkg database)
@test "bundle-deps.sh with the real apt: python3 (Multi-Arch: allowed) in the base list meets python3:any, so it is not downloaded" {
  command -v apt-get >/dev/null && command -v dpkg-deb >/dev/null || skip "apt-get or dpkg-deb is missing"
  [ "${BUNDLE_REAL_APT:-}" = 1 ] || skip "needs internet; run with BUNDLE_REAL_APT=1"
  local arch
  arch=$(dpkg --print-architecture)
  # base list from the host itself (python3 must be installed there with Multi-Arch: allowed)
  [ "$(dpkg-query -W -f='${Multi-Arch}' python3 2>/dev/null)" = allowed ] || skip "python3 is not installed on this host"
  mkdir -p "$T/root/var/lib"
  ln -s /var/lib/dpkg "$T/root/var/lib/dpkg"
  lib bundle_base_list "$T/root" "$T/base.list"
  [ "$status" -eq 0 ]
  mkdir -p "$T/p/DEBIAN"
  printf 'Package: emulationstation-system\nVersion: 1.2.3\nArchitecture: %s\nMaintainer: T <t@example.org>\nDepends: python3:any, bash\nDescription: t\n' "$arch" >"$T/p/DEBIAN/control"
  dpkg-deb --build --root-owner-group "$T/p" "$T/emulationstation-system_1.2.3_$arch.deb" >/dev/null
  run bash "$ROOT/builder/bundle-deps.sh" "$T/emulationstation-system_1.2.3_$arch.deb" "$T/base.list" "$T/out"
  [ "$status" -eq 0 ]
  run ls -A "$T/out"
  [ -z "$output" ]
}

# --- bundle_make -----------------------------------------------------------------------------

@test "bundle_make: the bundle passes esu_list and esu_check_manifest; members in order, files only" {
  make_esu "$T/out.esu"
  esu esu_list "$T/out.esu"
  [ "$status" -eq 0 ]
  run tar -tf "$T/out.esu"
  [ "$output" = "manifest
debs/emulationstation-system_1.2.3_amd64.deb
debs/jq_1.6_all.deb" ]
  run bash -c 'LC_ALL=C tar -tvf "$1" | cut -c1 | sort -u' _ "$T/out.esu"
  [ "$output" = "-" ]
  mkdir "$T/x"
  esu esu_extract "$T/out.esu" "$T/x"
  [ "$status" -eq 0 ]
  esu esu_check_manifest "$T/x"
  [ "$status" -eq 0 ]
  esu esu_check_content "$T/x"
  [ "$status" -eq 0 ]
  grep -qx 'FORMAT=1' "$T/x/manifest"
  grep -qx 'TARGET=vm-amd64' "$T/x/manifest"
  grep -qx 'VERSION=1.2.3' "$T/x/manifest"
  grep -qE '^CREATED=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "$T/x/manifest"
  [ "$(grep -c '^FILE=' "$T/x/manifest")" -eq 2 ]
  # the bundle is an uncompressed tar (ustar magic)
  [ "$(dd if="$T/out.esu" bs=1 skip=257 count=5 2>/dev/null)" = ustar ]
}

@test "bundle_make: bad target, bad version, no system package, a bad name or a symlink are refused" {
  mkdeb "$T/debs" emulationstation-system 1.2.3
  lib bundle_make pc 1.2.3 "$T/debs" "$T/o.esu"
  [ "$status" -ne 0 ]
  lib bundle_make vm-amd64 'v1;x' "$T/debs" "$T/o.esu"
  [ "$status" -ne 0 ]
  mkdir -p "$T/d2"
  mkdeb "$T/d2" jq 1.6
  lib bundle_make vm-amd64 1.2.3 "$T/d2" "$T/o.esu"
  [ "$status" -ne 0 ]
  [[ $stderr == *"emulationstation-system"* ]]
  cp "$T/debs/emulationstation-system_1.2.3_amd64.deb" "$T/d2/"
  cp "$T/d2/jq_1.6_all.deb" "$T/d2/Bad Name.deb"
  lib bundle_make vm-amd64 1.2.3 "$T/d2" "$T/o.esu"
  [ "$status" -ne 0 ]
  rm "$T/d2/Bad Name.deb"
  ln -s "$T/d2/jq_1.6_all.deb" "$T/d2/link_1_all.deb"
  lib bundle_make vm-amd64 1.2.3 "$T/d2" "$T/o.esu"
  [ "$status" -ne 0 ]
  [ ! -e "$T/o.esu" ]
}

# --- bundle_sign -----------------------------------------------------------------------------

@test "bundle_sign: with a key file the signature verifies; a second sign is refused" {
  new_key release
  make_esu "$T/b.esu"
  lib bundle_sign "$T/b.esu" "$T/release"
  [ "$status" -eq 0 ]
  run tar -tf "$T/b.esu"
  [ "${lines[${#lines[@]} - 1]}" = manifest.sig ]
  esu esu_list "$T/b.esu"
  [ "$status" -eq 0 ]
  mkdir "$T/x"
  esu esu_extract "$T/b.esu" "$T/x"
  [ "$status" -eq 0 ]
  esu esu_check_manifest "$T/x"
  [ "$status" -eq 0 ]
  esu esu_verify_sig "$T/x" "$T/release.signers"
  [ "$status" -eq 0 ]
  [ "$output" = release ]
  local before
  before=$(sha256sum <"$T/b.esu")
  lib bundle_sign "$T/b.esu" "$T/release"
  [ "$status" -eq 2 ]
  [[ $stderr == *"already signed"* ]]
  [ "$(sha256sum <"$T/b.esu")" = "$before" ]
}

@test "bundle_sign: empty key uses the first key of the SSH agent" {
  command -v ssh-agent >/dev/null || skip "ssh-agent is missing"
  new_key agentkey
  make_esu "$T/b.esu"
  eval "$(ssh-agent -s -a "$T/agent.sock")" >/dev/null
  ssh-add -q "$T/agentkey" 2>/dev/null
  lib bundle_sign "$T/b.esu" ""
  local rc=$status
  ssh-agent -k >/dev/null
  [ "$rc" -eq 0 ]
  mkdir "$T/x"
  esu esu_extract "$T/b.esu" "$T/x"
  esu esu_verify_sig "$T/x" "$T/agentkey.signers"
  [ "$status" -eq 0 ]
  [ "$output" = agentkey ]
}

@test "bundle_sign: no agent key, a missing bundle or a failing ssh-keygen leave the bundle as it was" {
  make_esu "$T/b.esu"
  local before
  before=$(sha256sum <"$T/b.esu")
  SSH_AUTH_SOCK="$T/none.sock" lib bundle_sign "$T/b.esu" ""
  [ "$status" -ne 0 ]
  [[ $stderr == *"SSH agent"* ]]
  lib bundle_sign "$T/missing.esu" "$T/key"
  [ "$status" -ne 0 ]
  printf 'not a key\n' >"$T/badkey"
  chmod 600 "$T/badkey"
  lib bundle_sign "$T/b.esu" "$T/badkey"
  [ "$status" -ne 0 ]
  [ "$(sha256sum <"$T/b.esu")" = "$before" ]
  [ -z "$(find "$T" -maxdepth 1 -name 'b.esu.*')" ]
}

# --- bundle_images_get / bundle_image_ref ----------------------------------------------------

@test "bundle_image_ref: a pinned digest is accepted; the placeholder or a tag only is refused" {
  printf '# comment\nBUNDLE_IMAGE=debian:bookworm@sha256:%s\n' "$(printf 'a%.0s' {1..64})" >"$T/img.txt"
  lib bundle_image_ref "$T/img.txt"
  [ "$status" -eq 0 ]
  [ "$output" = "debian:bookworm@sha256:$(printf 'a%.0s' {1..64})" ]
  printf 'BUNDLE_IMAGE=debian:bookworm@sha256:PLACEHOLDER\n' >"$T/img.txt"
  lib bundle_image_ref "$T/img.txt"
  [ "$status" -eq 2 ]
  [[ $stderr == *"builder/bundle-images.txt"* ]]
  printf 'BUNDLE_IMAGE=debian:bookworm\n' >"$T/img.txt"
  lib bundle_image_ref "$T/img.txt"
  [ "$status" -eq 2 ]
}

@test "builder/bundle-images.txt: image pinned by digest, Raspberry Pi key URL and sha256" {
  lib bundle_image_ref "$ROOT/builder/bundle-images.txt"
  [ "$status" -eq 0 ]
  lib bundle_images_get "$ROOT/builder/bundle-images.txt" RPI_KEY_URL
  [ "$output" = https://archive.raspberrypi.com/debian/raspberrypi.gpg.key ]
  lib bundle_images_get "$ROOT/builder/bundle-images.txt" RPI_KEY_SHA256
  [[ $output =~ ^[0-9a-f]{64}$ ]]
}

@test "bundle_apt_add_rpi: key file and apt source with signed-by in the given root" {
  printf -- '-----BEGIN PGP PUBLIC KEY BLOCK-----\n' >"$T/key.asc"
  lib bundle_apt_add_rpi "$T/key.asc" "$T/r"
  [ "$status" -eq 0 ]
  cmp "$T/key.asc" "$T/r/etc/apt/keyrings/raspberrypi.asc"
  [ "$(cat "$T/r/etc/apt/sources.list.d/raspi.list")" = "deb [signed-by=/etc/apt/keyrings/raspberrypi.asc] http://archive.raspberrypi.com/debian/ bookworm main" ]
}

# --- bundle-deps.sh --------------------------------------------------------------------------

# apt_stub : an apt-get stub that logs its arguments; "install" puts two debs (one with an epoch
# in the name), our own deb, a lock file and a partial folder into Dir::Cache::archives
apt_stub() {
  mkdir -p "$T/stubs"
  cat >"$T/stubs/apt-get" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$CALLS"
arch=""
status=""
for a in "$@"; do
  case $a in
    Dir::Cache::archives=*) arch=${a#*=} ;;
    Dir::State::status=*) status=${a#*=} ;;
  esac
done
cp "$status" "$CALLS.status"
if [ "${1-}" != update ] && [[ " $* " == *" install "* ]]; then
  : >"$arch/jq_1.6-2_arm64.deb"
  : >"$arch/libjq1_1%3a1.6-2_arm64.deb"
  : >"$arch/emulationstation-system_1.2.3_arm64.deb"
  : >"$arch/lock"
  mkdir -p "$arch/partial"
fi
exit "${APT_EXIT:-0}"
EOF
  chmod +x "$T/stubs/apt-get"
}

@test "bundle-deps.sh: apt gets the fake status, --download-only and no recommends; only dependency debs stay" {
  apt_stub
  : >"$T/emulationstation-system_1.2.3_arm64.deb"
  new_list "$T/base.list"
  PATH="$T/stubs:$PATH" run bash "$ROOT/builder/bundle-deps.sh" "$T/emulationstation-system_1.2.3_arm64.deb" "$T/base.list" "$T/out"
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p "$CALLS" | grep -o ' update$')" = " update" ]
  local inst
  inst=$(sed -n 2p "$CALLS")
  [[ $inst == *"-o Dir::State::status="* ]]
  [[ $inst == *"-o Dir::State::Lists="* ]]
  [[ $inst == *"-o Dir::Cache::archives=$T/out"* ]]
  [[ $inst == *" install -y --download-only --no-install-recommends $T/emulationstation-system_1.2.3_arm64.deb" ]]
  grep -qx 'Package: bash' "$CALLS.status"
  grep -qx 'Status: install ok installed' "$CALLS.status"
  run ls -A "$T/out"
  [ "$output" = "jq_1.6-2_arm64.deb
libjq1_1.6-2_arm64.deb" ]
}

@test "bundle-deps.sh: the real apt state is never named; a failing apt stops it" {
  apt_stub
  : >"$T/e_1_all.deb"
  new_list "$T/base.list"
  APT_EXIT=100 PATH="$T/stubs:$PATH" run bash "$ROOT/builder/bundle-deps.sh" "$T/e_1_all.deb" "$T/base.list" "$T/out"
  [ "$status" -ne 0 ]
  run grep -E '=/var/lib/(dpkg|apt)' "$CALLS"
  [ "$status" -ne 0 ]
}

@test "bundle-deps.sh: wrong arguments, a missing list or a full out folder -> exit 2" {
  run bash "$ROOT/builder/bundle-deps.sh"
  [ "$status" -eq 2 ]
  : >"$T/e.deb"
  run bash "$ROOT/builder/bundle-deps.sh" "$T/e.deb" "$T/none.list" "$T/out"
  [ "$status" -eq 2 ]
  new_list "$T/base.list"
  mkdir -p "$T/out"
  : >"$T/out/old.deb"
  run bash "$ROOT/builder/bundle-deps.sh" "$T/e.deb" "$T/base.list" "$T/out"
  [ "$status" -eq 2 ]
}

@test "bundle-deps.sh --rpi-key: adds the Raspberry Pi source first (root given by BUNDLE_APT_ROOT)" {
  apt_stub
  : >"$T/e_1_all.deb"
  new_list "$T/base.list"
  printf 'KEY\n' >"$T/key.asc"
  BUNDLE_APT_ROOT="$T/r" PATH="$T/stubs:$PATH" run bash "$ROOT/builder/bundle-deps.sh" --rpi-key "$T/key.asc" "$T/e_1_all.deb" "$T/base.list" "$T/out"
  [ "$status" -eq 0 ]
  [ -f "$T/r/etc/apt/sources.list.d/raspi.list" ]
}

# --- bundle-install.sh -----------------------------------------------------------------------

@test "bundle-install.sh: checks the bundle, installs in order with dpkg -i; the wrong target is refused" {
  make_esu "$T/b.esu"
  mkdir -p "$T/stubs"
  printf '#!/usr/bin/env bash\nprintf "dpkg %%s\\n" "$*" >>"$CALLS"\n' >"$T/stubs/dpkg-stub"
  printf '#!/usr/bin/env bash\nexit 1\n' >"$T/stubs/dpkg-query-stub"
  chmod +x "$T/stubs"/*
  mkdir "$T/w"
  ESU_LIB="$ESU" ESU_DPKG="$T/stubs/dpkg-stub" ESU_DPKG_QUERY="$T/stubs/dpkg-query-stub" \
    run bash "$ROOT/builder/bundle-install.sh" "$T/b.esu" vm-amd64 "$T/w"
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "dpkg -i --force-confdef --force-confnew --force-confmiss $T/w/debs/emulationstation-system_1.2.3_amd64.deb $T/w/debs/jq_1.6_all.deb" ]
  rm -rf "$T/w2"
  mkdir "$T/w2"
  ESU_LIB="$ESU" ESU_DPKG="$T/stubs/dpkg-stub" ESU_DPKG_QUERY="$T/stubs/dpkg-query-stub" \
    run bash "$ROOT/builder/bundle-install.sh" "$T/b.esu" rpi4 "$T/w2"
  [ "$status" -ne 0 ]
  [[ $output == *"another device type"* ]]
}

# --- ./build.sh bundle and ./build.sh sign ---------------------------------------------------

# fake_repo : a copy of the parts of the repository that build.sh needs, with a docker stub that
# logs each call and makes the files the containers would make
fake_repo() {
  F="$T/repo"
  mkdir -p "$F/builder" "$F/package/base-packages" "$T/bin"
  cp "$ROOT/build.sh" "$F/"
  cp -r "$ROOT/builder/lib" "$ROOT/builder/host" "$F/builder/"
  cp "$ROOT/builder/bundle-images.txt" "$F/builder/"
  cat >"$T/bin/docker" <<'EOF'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >>"$CALLS"
cmd="" t=""
for a in "$@"; do
  if [ "$cmd" = next ]; then t=$a; break; fi
  case $a in bundle-deb | bundle-make) cmd=next; c=$a ;; esac
done
case "${c-}" in
  bundle-deb)
    mkdir -p "out/bundle-$t/debs"
    : >"out/bundle-$t/debs/emulationstation-system_1.2.3_arm64.deb"
    printf 'emulationstation-system_1.2.3_arm64.deb\n' >"out/bundle-$t/deb-name"
    ;;
  bundle-make)
    printf 'x\n' >"out/emustation-$t-1.2.3.esu"
    printf 'out/emustation-%s-1.2.3.esu\n' "$t" >"out/bundle-$t/esu-name"
    ;;
esac
exit 0
EOF
  chmod +x "$T/bin/docker"
  # binfmt is there, so no registration container is started
  mkdir -p "$T/binfmt"
  : >"$T/binfmt/qemu-aarch64"
  : >"$T/binfmt/qemu-x86_64"
}

# build_sh <args>... : runs the copied build.sh with the docker stub
build_sh() {
  (cd "$F" && PATH="$T/bin:$PATH" BINFMT_DIR="$T/binfmt" HOME="$T" run bash ./build.sh "$@" </dev/null && printf '%s\n' "$status" >"$T/rc" && printf '%s\n' "$output" >"$T/out")
  status=$(cat "$T/rc")
  output=$(cat "$T/out")
}

@test "./build.sh bundle: no committed base list -> exit 2 with a clear message; docker is not called" {
  fake_repo
  build_sh bundle vm-arm64
  [ "$status" -eq 2 ]
  [[ $output == *"package/base-packages/vm-arm64.list"* ]]
  [[ $output == *"out/base-packages-vm-arm64.list"* ]]
  [ ! -s "$CALLS" ]
  printf '# placeholder\n' >"$F/package/base-packages/vm-arm64.list"
  build_sh bundle vm-arm64
  [ "$status" -eq 2 ]
  [ ! -s "$CALLS" ]
  printf 'bash 5.2 arm64\n' >"$F/package/base-packages/vm-arm64.list"
  build_sh bundle vm-arm64
  [ "$status" -eq 2 ]
  [[ $output == *"The base package list has the old format. Build an image again and commit the new list."* ]]
  [ ! -s "$CALLS" ]
}

@test "./build.sh bundle: unknown or missing target, or a second argument -> exit 2" {
  fake_repo
  build_sh bundle
  [ "$status" -eq 2 ]
  build_sh bundle pc
  [ "$status" -eq 2 ]
  build_sh bundle rpi4 vm-amd64
  [ "$status" -eq 2 ]
  [ ! -s "$CALLS" ]
}

@test "./build.sh bundle: the image placeholder stops it before docker" {
  fake_repo
  new_list "$F/package/base-packages/vm-arm64.list"
  sed -i 's/^BUNDLE_IMAGE=.*/BUNDLE_IMAGE=debian:bookworm@sha256:PLACEHOLDER/' "$F/builder/bundle-images.txt"
  build_sh bundle vm-arm64
  [ "$status" -eq 2 ]
  [[ $output == *"bundle-images.txt"* ]]
  [ -z "$(grep -v 'docker info' "$CALLS" || true)" ]
}

@test "./build.sh bundle: on a tag build (GITHUB_REF_TYPE=tag) the version 0.0.0 is refused with exit 2 before docker" {
  fake_repo
  new_list "$F/package/base-packages/vm-arm64.list"
  GITHUB_REF_TYPE=tag build_sh bundle vm-arm64
  [ "$status" -eq 2 ]
  [[ $output == *"0.0.0"* ]]
  [[ $output == *"fetch-depth: 0"* ]]
  [ -z "$(grep -v 'docker info' "$CALLS" || true)" ]
}

@test "./build.sh bundle: a branch build (GITHUB_REF_TYPE=branch) may have the version 0.0.0" {
  fake_repo
  new_list "$F/package/base-packages/vm-arm64.list"
  GITHUB_REF_TYPE=branch build_sh bundle vm-arm64
  [ "$status" -eq 0 ]
}

@test "./build.sh bundle: on a tag build with a webui-v tag in the history it goes on" {
  fake_repo
  new_list "$F/package/base-packages/vm-arm64.list"
  git -C "$F" init -q
  git -C "$F" -c user.name=t -c user.email=t@t commit -q --allow-empty -m x
  git -C "$F" tag webui-v1.2.3
  GITHUB_REF_TYPE=tag build_sh bundle vm-arm64
  [ "$status" -eq 0 ]
}

@test "./build.sh bundle vm-arm64: builder (deb), target OS (deps, pinned image, read-only repo), builder (make); unsigned" {
  fake_repo
  new_list "$F/package/base-packages/vm-arm64.list"
  build_sh bundle vm-arm64
  [ "$status" -eq 0 ]
  [[ $output == *"not signed"* ]]
  local img
  img=$(sed -n 's/^BUNDLE_IMAGE=//p' "$ROOT/builder/bundle-images.txt")
  run grep -n 'docker run' "$CALLS"
  [ "${#lines[@]}" -eq 3 ]
  [[ ${lines[0]} == *"emulationstation-builder builder/run.sh bundle-deb vm-arm64"* ]]
  [[ ${lines[1]} == *"--platform linux/arm64"* ]]
  [[ ${lines[1]} == *"-v $F/builder:/work/builder:ro -v $F/package/base-packages:/work/package/base-packages:ro"* ]]
  [[ ${lines[1]} != *"-v $F:"* ]]
  [[ ${lines[1]} == *"-v $F/out/bundle-vm-arm64:/bundle"* ]]
  [[ ${lines[1]} == *"$img bash /work/builder/bundle-deps.sh /bundle/debs/emulationstation-system_1.2.3_arm64.deb /work/package/base-packages/vm-arm64.list /bundle/deps" ]]
  [[ ${lines[1]} != *"--privileged"* ]]
  [[ ${lines[2]} == *"emulationstation-builder builder/run.sh bundle-make vm-arm64"* ]]
  [[ ${lines[0]} != *"--privileged"* ]]
}

@test "./build.sh bundle rpi4: the target OS container gets the Raspberry Pi key" {
  fake_repo
  new_list "$F/package/base-packages/rpi4.list"
  build_sh bundle rpi4
  [ "$status" -eq 0 ]
  run grep 'bundle-deps.sh' "$CALLS"
  [[ $output == *"bundle-deps.sh --rpi-key /bundle/raspberrypi.asc /bundle/debs/"* ]]
}

@test "./build.sh bundle: UPDATE_SIGNING_KEY set -> the new bundle is signed on the host" {
  fake_repo
  new_list "$F/package/base-packages/vm-amd64.list"
  new_key owner
  printf 'UPDATE_SIGNING_KEY=%s\n' "$T/owner" >"$F/build.conf"
  # bundle_sign is replaced by a stub that logs (the stub esu is not a real bundle)
  printf '\nbundle_sign() { printf "sign %%s %%s\\n" "$1" "$2" >>"$CALLS"; }\n' >>"$F/builder/lib/bundle.sh"
  build_sh bundle vm-amd64
  [ "$status" -eq 0 ]
  grep -qx "sign out/emustation-vm-amd64-1.2.3.esu $T/owner" "$CALLS"
  # the key is never passed to a container
  run grep 'docker run.*owner' "$CALLS"
  [ "$status" -ne 0 ]
}

@test "./build.sh sign: signs on the host with UPDATE_SIGNING_KEY; no docker; bad key or file -> exit 2" {
  fake_repo
  new_key owner
  make_esu "$F/b.esu"
  printf 'UPDATE_SIGNING_KEY=%s\n' "$T/owner" >"$F/build.conf"
  build_sh sign b.esu
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS" ]
  mkdir "$T/x"
  esu esu_extract "$F/b.esu" "$T/x"
  esu esu_verify_sig "$T/x" "$T/owner.signers"
  [ "$status" -eq 0 ]
  build_sh sign b.esu
  [ "$status" -eq 2 ]
  build_sh sign missing.esu
  [ "$status" -eq 2 ]
  build_sh sign
  [ "$status" -eq 2 ]
  printf 'UPDATE_SIGNING_KEY=%s\n' "$T/nokey" >"$F/build.conf"
  make_esu "$F/c.esu"
  build_sh sign c.esu
  [ "$status" -eq 2 ]
}

@test "config_check_signing_key: ~/key with HOME unset or empty fails (never /key)" {
  run bash -c '. "$1/builder/lib/log.sh"; . "$1/builder/lib/config.sh"; HOME= config_check_signing_key "~/key"' _ "$ROOT"
  [ "$status" -ne 0 ]
  run bash -c '. "$1/builder/lib/log.sh"; . "$1/builder/lib/config.sh"; unset HOME; config_signing_key_path "~/key"' _ "$ROOT"
  [ "$output" != /key ]
}

# --- step 40 ---------------------------------------------------------------------------------

@test "step 40 main: base list before the build and install of the bundle, image-only scripts after" {
  cat >"$T/build.conf" <<EOF
USER_PASSWORD=x
RPI_IMAGE_URL=file:///nowhere/pi.img.xz
RPI_IMAGE_CHECKSUM=sha256:$(printf 'a%.0s' {1..64})
EOF
  : >"$T/base.img"
  run bash -c '
    . "$1/builder/steps/40-provision-app.sh"
    F=$2
    log() { printf "%s\n" "$1" >>"$CALLS"; }
    cache_base_path() { printf "%s\n" "$F/base.img"; }
    cache_work_path() { printf "%s\n" "$F/work.img"; }
    mount_target() { TARGET_MNT=$F/mnt; mkdir -p "$TARGET_MNT"; log mount; }
    chroot_prepare() { log chroot; }
    app_base_list() { log base-list; APP_BASE_LIST=$F/base.list; }
    app_stage_provision() { log stage; }
    app_install_tls() { log tls; }
    app_build_deb() { log deb; APP_DEB=$F/x.deb; }
    app_bundle_deps() { log "deps $2"; }
    app_make_bundle() { log make; APP_ESU=$F/x.esu; }
    app_install_bundle() { log "install $2"; }
    app_keep_bundle() { log "keep $1"; }
    app_copy_overlay() { log "overlay ${1##*/}"; }
    app_run_scripts() { log scripts; }
    cleanup_run() { log cleanup; }
    OUT_TMP=$F/tmp BUILD_CONFIG=$F/build.conf OUT_DIR=$F/out main rpi4
  ' _ "$ROOT" "$T"
  [ "$status" -eq 0 ]
  # cleanup_run runs once more from the EXIT trap
  [[ "$(tr '\n' ' ' <"$CALLS")" == "mount chroot base-list stage tls deb deps $T/base.list make install $T/x.esu keep $T/x.esu overlay overlay scripts cleanup "* ]]
}

# --- step 40 functions -----------------------------------------------------------------------

# load_step : sources step 40 without running main
load_step() {
  # shellcheck source=/dev/null
  . "$ROOT/builder/steps/40-provision-app.sh"
}

@test "app_base_list: writes out/base-packages-<target>.list; the committed list wins and a difference is a warning" {
  load_step
  chroot_run() { :; }
  fake_admindir "$T/root/var/lib/dpkg"
  TARGET_MNT="$T/root" OUT_DIR="$T/out"
  # a placeholder list without packages (own copy, the real lists of the repository may be full):
  # the new list is used, with a hint
  ROOT="$T/repo"
  mkdir -p "$ROOT/package/base-packages" "$ROOT/provision/common"
  : >"$ROOT/provision/common/purged-packages.list"
  printf '# Placeholder: no packages yet.\n' >"$ROOT/package/base-packages/vm-arm64.list"
  run app_base_list vm-arm64
  [ "$status" -eq 0 ]
  [[ $output == *"has no packages yet"* ]]
  [ "$(head -n 1 "$T/out/base-packages-vm-arm64.list")" = "Package: bash" ]
  app_base_list vm-arm64 2>/dev/null
  [ "$APP_BASE_LIST" = "$T/out/base-packages-vm-arm64.list" ]
  # a committed list with packages is used; a difference gives a warning
  cp "$T/out/base-packages-vm-arm64.list" "$ROOT/package/base-packages/vm-arm64.list"
  run app_base_list vm-arm64
  [[ $output != *"WARNING"* ]]
  sed -i 's/^Version: 5.2.15-2+b2$/Version: 5.2.15-1/' "$ROOT/package/base-packages/vm-arm64.list"
  run app_base_list vm-arm64
  [[ $output == *"WARNING"*"differs from package/base-packages/vm-arm64.list"* ]]
  app_base_list vm-arm64 2>/dev/null
  [ "$APP_BASE_LIST" = "$ROOT/package/base-packages/vm-arm64.list" ]
  # a committed list in the old format: a clear warning, and the new list is used
  printf 'bash 5.2.15-2+b2 arm64\n' >"$ROOT/package/base-packages/vm-arm64.list"
  run app_base_list vm-arm64
  [ "$status" -eq 0 ]
  [[ $output == *"The base package list has the old format. Build an image again and commit the new list."* ]]
  app_base_list vm-arm64 2>/dev/null
  [ "$APP_BASE_LIST" = "$T/out/base-packages-vm-arm64.list" ]
}

@test "app_purge_closure: the purged names plus what apt removes with them (apt-get -s in the chroot)" {
  load_step
  mkdir -p "$T/stubs"
  # rpcbind and avahi-daemon are installed, cups is not; apt removes nfs-common with rpcbind
  cat >"$T/stubs/dpkg-query" <<'STUB'
#!/bin/sh
for a in "$@"; do last=$a; done
case "$last" in rpcbind | avahi-daemon) echo installed ;; *) exit 1 ;; esac
STUB
  cat >"$T/stubs/apt-get" <<'STUB'
#!/bin/sh
echo "apt-get $*" >>"$CALLS"
echo "Purg nfs-common:arm64 [1:2.6.2-4]"
echo "Purg rpcbind [1.2.6-6]"
echo "Purg avahi-daemon [0.8-10]"
echo "Inst something"
STUB
  chmod +x "$T/stubs/"*
  chroot_run() { PATH="$T/stubs:$PATH" "$@"; }
  printf '# comment\nrpcbind\n\navahi-daemon\ncups\n' >"$T/names"
  app_purge_closure "$T/names" "$T/out"
  [ "$(tr '\n' ' ' <"$T/out")" = "avahi-daemon cups nfs-common rpcbind " ]
  [ "$(cat "$CALLS")" = "apt-get -s -o Debug::NoLocking=1 purge rpcbind avahi-daemon" ]
  # nothing installed: no apt call, only the names
  : >"$CALLS"
  printf 'cups\n' >"$T/names"
  app_purge_closure "$T/names" "$T/out"
  [ "$(cat "$T/out")" = cups ]
  [ ! -s "$CALLS" ]
  # a failing chroot_run is an error
  printf 'rpcbind\n' >"$T/names"
  chroot_run() { return 1; }
  run app_purge_closure "$T/names" "$T/out"
  [ "$status" -ne 0 ]
}

@test "app_stage_provision: the bundle scripts and their libraries are in /root/provision" {
  load_step
  mkdir -p "$T/mnt"
  CFG_USER_PASSWORD=x
  app_stage_provision "$T/mnt" rpi4
  local p="$T/mnt/root/provision"
  [ -f "$p/bundle-deps.sh" ] && [ -f "$p/bundle-install.sh" ]
  cmp "$p/lib/bundle.sh" "$ROOT/builder/lib/bundle.sh"
  cmp "$p/lib/esu.sh" "$ROOT/package/usr/lib/emulationstation/esu.sh"
}

@test "app_bundle_deps: bundle-deps.sh runs in the chroot; the deps and the package end in <debdir>" {
  load_step
  TARGET_MNT="$T/mnt"
  mkdir -p "$TARGET_MNT/root/provision"
  : >"$T/emulationstation-system_1.2.3_arm64.deb"
  new_list "$T/base.list"
  chroot_run() {
    printf '%s\n' "$*" >>"$CALLS"
    cmp "$T/base.list" "$TARGET_MNT/root/provision/bundle/base.list"
    mkdir -p "$TARGET_MNT/root/provision/bundle/deps"
    : >"$TARGET_MNT/root/provision/bundle/deps/jq_1.6_arm64.deb"
  }
  app_bundle_deps "$T/emulationstation-system_1.2.3_arm64.deb" "$T/base.list" "$T/d"
  [ "$(cat "$CALLS")" = "bash /root/provision/bundle-deps.sh /root/provision/bundle/emulationstation-system_1.2.3_arm64.deb /root/provision/bundle/base.list /root/provision/bundle/deps" ]
  run ls "$T/d"
  [ "$output" = "emulationstation-system_1.2.3_arm64.deb
jq_1.6_arm64.deb" ]
  [ ! -e "$TARGET_MNT/root/provision/bundle" ]
  chroot_run() { return 1; }
  run app_bundle_deps "$T/emulationstation-system_1.2.3_arm64.deb" "$T/base.list" "$T/d2"
  [ "$status" -ne 0 ]
  [[ $output == *"needs internet"* ]]
}

@test "app_install_bundle: bundle-install.sh in the chroot, then the package must be installed in the image" {
  load_step
  TARGET_MNT="$T/mnt"
  mkdir -p "$TARGET_MNT/root/provision" "$TARGET_MNT/var/lib/dpkg/updates" "$TARGET_MNT/var/lib/dpkg/info"
  : >"$TARGET_MNT/var/lib/dpkg/status"
  printf 'esu\n' >"$T/b.esu"
  chroot_run() {
    printf '%s\n' "$*" >>"$CALLS"
    [ -d "$TARGET_MNT/root/provision/bundle-x" ] && [ -f "$TARGET_MNT/root/provision/bundle.esu" ]
  }
  run app_install_bundle rpi4 "$T/b.esu"
  [ "$status" -ne 0 ]
  [[ $output == *"emulationstation-system is not installed"* ]]
  [ "$(head -n 1 "$CALLS")" = "bash /root/provision/bundle-install.sh /root/provision/bundle.esu rpi4 /root/provision/bundle-x" ]
  printf 'Package: emulationstation-system\nStatus: install ok installed\nMaintainer: m\nVersion: 1.2.3\nArchitecture: arm64\nDescription: d\n' >"$TARGET_MNT/var/lib/dpkg/status"
  run app_install_bundle rpi4 "$T/b.esu"
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET_MNT/root/provision/bundle-x" ] && [ ! -e "$TARGET_MNT/root/provision/bundle.esu" ]
  chroot_run() { return 1; }
  run app_install_bundle rpi4 "$T/b.esu"
  [ "$status" -ne 0 ]
  [[ $output == *"Installing the bundle failed"* ]]
}

@test "app_keep_bundle: current.esu 0600 in update/ 0700, state folder 0755, owner root" {
  load_step
  mkdir -p "$T/stubs"
  printf '#!/usr/bin/env bash\necho "chown $*" >>"$CALLS"\n' >"$T/stubs/chown"
  chmod +x "$T/stubs/chown"
  PATH="$T/stubs:$PATH"
  TARGET_MNT="$T/mnt"
  printf 'esu\n' >"$T/b.esu"
  app_keep_bundle "$T/b.esu"
  local d="$T/mnt/var/lib/emulationstation-system"
  cmp "$T/b.esu" "$d/update/current.esu"
  [ "$(stat -c %a "$d")" = 755 ]
  [ "$(stat -c %a "$d/update")" = 700 ]
  [ "$(stat -c %a "$d/update/current.esu")" = 600 ]
  grep -qx "chown root:root $d $d/update $d/update/current.esu" "$CALLS"
}

@test "app_make_bundle: out/emustation-<target>-<version>.esu from the debs" {
  load_step
  mkdeb "$T/debs" emulationstation-system 1.2.3 jq
  mkdeb "$T/debs" jq 1.6
  OUT_DIR="$T/out" APP_VERSION=1.2.3
  app_make_bundle vm-arm64 "$T/debs" 2>/dev/null
  [ "$APP_ESU" = "$T/out/emustation-vm-arm64-1.2.3.esu" ]
  esu esu_list "$APP_ESU"
  [ "$status" -eq 0 ]
}

@test "app_run_scripts: only the image-only scripts run (the package provisioning runs from postinst)" {
  load_step
  local root="$T/mnt"
  mkdir -p "$root/root/provision/common" "$root/root/provision/rpi4"
  : >"$root/root/provision/common/app-10-a.sh"
  TARGET_MNT=$root CFG_EPICNOIR_REF=abc
  chroot_run() { echo "$*" >>"$CALLS"; }
  app_run_scripts rpi4 rpi4 arm64 root/provision
  [ "$(wc -l <"$CALLS")" -eq 1 ]
  run ! grep -q 'provision/run.sh' "$CALLS"
}

@test "image-only app scripts install no packages any more (they come with the bundle), except locales" {
  [ ! -e "$ROOT/provision/common/app-12-tools.sh" ]
  run bash -c 'shopt -s nullglob; grep -l "apt-get install" "$1"/provision/common/app-*.sh "$1"/provision/rpi4/app-*.sh "$1"/provision/vm/app-*.sh' _ "$ROOT"
  [ "$output" = "$ROOT/provision/common/app-05-identity.sh" ]
}

@test "step 40 no longer installs the web binary or copies package/ into the image" {
  run grep -nE 'app_copy_overlay "\$ROOT/package"|usr/bin/emulationstation-web"$|PV_CHROOT=1' "$ROOT/builder/steps/40-provision-app.sh"
  [ "$status" -ne 0 ]
}

# --- the steps of ./build.sh bundle ----------------------------------------------------------

@test "bundle_fetch_rpi_key: the key with the pinned sha256 is kept; another file is refused" {
  mkdir -p "$T/stubs"
  printf '#!/usr/bin/env bash\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && { printf "KEY\\n" >"$2"; }; shift; done\n' >"$T/stubs/curl"
  chmod +x "$T/stubs/curl"
  printf 'RPI_KEY_URL=https://example.org/k\nRPI_KEY_SHA256=%s\n' "$(printf 'KEY\n' | sha256sum | cut -d' ' -f1)" >"$T/img.txt"
  PATH="$T/stubs:$PATH" lib bundle_fetch_rpi_key "$T/img.txt" "$T/k.asc"
  [ "$status" -eq 0 ]
  [ "$(cat "$T/k.asc")" = KEY ]
  rm "$T/k.asc"
  printf 'RPI_KEY_URL=https://example.org/k\nRPI_KEY_SHA256=%s\n' "$(printf 'a%.0s' {1..64})" >"$T/img.txt"
  PATH="$T/stubs:$PATH" lib bundle_fetch_rpi_key "$T/img.txt" "$T/k.asc"
  [ "$status" -ne 0 ]
  [ ! -e "$T/k.asc" ]
}

@test "step bundle-deb: package to out/bundle-<target>/debs and its name; rpi4 also gets the key" {
  run bash -c '
    . "$1/builder/steps/bundle-deb.sh"
    app_build_deb() { mkdir -p "$3"; APP_DEB=$3/emulationstation-system_1.2.3_arm64.deb; : >"$APP_DEB"; echo "deb $1 $2" >>"$CALLS"; }
    bundle_fetch_rpi_key() { echo "key $2" >>"$CALLS"; }
    OUT_DIR=$2/out OUT_TMP=$2/tmp bundle_deb_main rpi4' _ "$ROOT" "$T"
  [ "$status" -eq 0 ]
  [ "$(cat "$T/out/bundle-rpi4/deb-name")" = emulationstation-system_1.2.3_arm64.deb ]
  [ -f "$T/out/bundle-rpi4/debs/emulationstation-system_1.2.3_arm64.deb" ]
  [ "$(cat "$CALLS")" = "deb rpi4 arm64
key $T/out/bundle-rpi4/raspberrypi.asc" ]
  run bash "$ROOT/builder/steps/bundle-deb.sh" pc
  [ "$status" -eq 2 ]
}

@test "step bundle-make: the bundle from debs/ and deps/, the work folders removed, the name for the host" {
  local d="$T/out/bundle-vm-amd64"
  mkdeb "$d/debs" emulationstation-system 1.2.3+owner.1 jq
  mkdeb "$d/deps" jq 1.6
  printf 'emulationstation-system_1.2.3+owner.1_amd64.deb\n' >"$d/deb-name"
  OUT_DIR="$T/out" run bash "$ROOT/builder/steps/bundle-make.sh" vm-amd64
  [ "$status" -eq 0 ]
  [ "$(cat "$d/esu-name")" = "out/emustation-vm-amd64-1.2.3+owner.1.esu" ]
  esu esu_list "$T/out/emustation-vm-amd64-1.2.3+owner.1.esu"
  [ "$status" -eq 0 ]
  [ ! -e "$d/debs" ] && [ ! -e "$d/deps" ]
  OUT_DIR="$T/out" run bash "$ROOT/builder/steps/bundle-make.sh" vm-amd64
  [ "$status" -ne 0 ]
}

@test "builder/run.sh: bundle-deb and bundle-make need a known target" {
  run env OUT_DIR="$T/out" SECRETS_DIR="$T/secrets" bash "$ROOT/builder/run.sh" bundle-deb
  [ "$status" -eq 2 ]
  run env OUT_DIR="$T/out" SECRETS_DIR="$T/secrets" bash "$ROOT/builder/run.sh" bundle-make pc
  [ "$status" -eq 2 ]
  grep -q 'bundle-deb) run_step "$BUNDLE_TARGET" bundle-deb.sh' "$ROOT/builder/run.sh"
  grep -q 'bundle-make) run_step "$BUNDLE_TARGET" bundle-make.sh' "$ROOT/builder/run.sh"
}

@test "./build.sh bundle and sign: --rebuild-base and --base-only are refused (exit 2) before docker" {
  fake_repo
  new_list "$F/package/base-packages/vm-arm64.list"
  build_sh bundle vm-arm64 --rebuild-base
  [ "$status" -eq 2 ]
  [[ $output == *"bundle does not take --rebuild-base"* ]]
  build_sh sign x.esu --base-only
  [ "$status" -eq 2 ]
  [[ $output == *"sign does not take --base-only"* ]]
  [ ! -s "$CALLS" ]
}

@test "./build.sh sign: a key inside the repository is refused" {
  fake_repo
  make_esu "$F/b.esu"
  mkdir -p "$F/update-keys"
  ssh-keygen -q -t ed25519 -N '' -f "$F/update-keys/k"
  printf 'UPDATE_SIGNING_KEY=update-keys/k\n' >"$F/build.conf"
  build_sh sign b.esu
  [ "$status" -eq 2 ]
  [[ $output == *"outside this repository"* ]]
  run tar -tf "$F/b.esu"
  [[ $output != *manifest.sig* ]]
}

@test "bundle_list_without: drops the named packages (every arch), keeps the rest; app_base_list drops the purged packages" {
  printf '# head\nPackage: avahi-daemon\nVersion: 1\nArchitecture: arm64\n\nPackage: bash\nVersion: 5.2\nArchitecture: arm64\n\nPackage: cups\nVersion: 2\nArchitecture: arm64\n\nPackage: cups\nVersion: 2\nArchitecture: armhf\n' >"$T/b.list"
  printf '# c\navahi-daemon\ncups\n' >"$T/names"
  lib bundle_list_without "$T/b.list" "$T/names"
  [ "$status" -eq 0 ]
  [ "$(cat "$T/b.list")" = "# head
Package: bash
Version: 5.2
Architecture: arm64" ]
  # an empty names file keeps every stanza
  : >"$T/empty"
  lib bundle_list_without "$T/b.list" "$T/empty"
  [ "$(cat "$T/b.list")" = "# head
Package: bash
Version: 5.2
Architecture: arm64" ]
  load_step
  mkdir -p "$T/root/var/lib/dpkg"
  printf 'Package: avahi-daemon\nStatus: install ok installed\nArchitecture: arm64\nVersion: 0.8\nMaintainer: m\nDescription: d\n\nPackage: bash\nStatus: install ok installed\nArchitecture: arm64\nVersion: 5.2\nMaintainer: m\nDescription: d\n' >"$T/root/var/lib/dpkg/status"
  TARGET_MNT="$T/root" OUT_DIR="$T/out"
  chroot_run() { :; }
  app_base_list vm-arm64 2>/dev/null
  [ "$(cat "$T/out/base-packages-vm-arm64.list")" = "Package: bash
Version: 5.2
Architecture: arm64" ]
}

@test "purged-packages.list: the list that app-10-security.sh purges" {
  run grep -v '^#' "$ROOT/provision/common/purged-packages.list"
  [[ $output == *avahi-daemon* && $output == *exim4-daemon-light* && $output == *rpcbind* ]]
  grep -q 'purged-packages.list' "$ROOT/provision/common/app-10-security.sh"
}
