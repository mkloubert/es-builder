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

# shellcheck shell=bash
# Helpers that build test update bundles (.esu): tiny debs, a manifest, the tar and an SSH
# signature with a fresh ed25519 test key. Used by test/bats/esu.bats and test/bats/priv.bats.
# The caller sets T (a temp folder) and DEBS (a folder for the debs).
# Optional: BUNDLE_TARGET (manifest TARGET, default rpi4) and BUNDLE_VERSION (manifest VERSION,
# default 1.2.0).

# mkdeb <name> <version> [<Depends>] [<Pre-Depends>] [<Provides>] : builds $DEBS/<name>.deb.
# emulationstation-system gets Architecture SYS_ARCH (default arm64) and X-Emustation-Target
# SYS_TARGET (default rpi4, the manifest target of mkdir_bundle; SYS_TARGET=none: no field).
mkdeb() {
  local name=$1 ver=$2 dep=${3-} pre=${4-} prov=${5-} d="$T/pkg-$1" arch=all
  [ "$name" != emulationstation-system ] || arch=${SYS_ARCH:-arm64}
  mkdir -p "$d/DEBIAN" "$d/usr/share/doc/$name"
  {
    printf 'Package: %s\nVersion: %s\nArchitecture: %s\nMaintainer: Test <t@example.org>\n' "$name" "$ver" "$arch"
    if [ "$name" = emulationstation-system ] && [ "${SYS_TARGET:-rpi4}" != none ]; then
      printf 'X-Emustation-Target: %s\n' "${SYS_TARGET:-rpi4}"
    fi
    [ -z "$dep" ] || printf 'Depends: %s\n' "$dep"
    [ -z "$pre" ] || printf 'Pre-Depends: %s\n' "$pre"
    [ -z "$prov" ] || printf 'Provides: %s\n' "$prov"
    printf 'Description: test package\n'
  } >"$d/DEBIAN/control"
  printf '%s\n' "$name" >"$d/usr/share/doc/$name/README"
  dpkg-deb --build --root-owner-group "$d" "$DEBS/$name.deb" >/dev/null
}

# mkdir_bundle <dir> <deb-name>... : a bundle folder with manifest (TARGET BUNDLE_TARGET, VERSION
# BUNDLE_VERSION) and the named debs from $DEBS
mkdir_bundle() {
  local dir=$1 n
  shift
  mkdir -p "$dir/debs"
  {
    printf 'FORMAT=1\nTARGET=%s\nVERSION=%s\nCREATED=2026-12-17T10:00:00Z\n' "${BUNDLE_TARGET:-rpi4}" "${BUNDLE_VERSION:-1.2.0}"
    for n in "$@"; do
      cp "$DEBS/$n.deb" "$dir/debs/$n.deb"
      printf 'FILE=%s debs/%s.deb\n' "$(sha256sum "$dir/debs/$n.deb" | cut -d' ' -f1)" "$n"
    done
  } >"$dir/manifest"
}

# tar_bundle <dir> <out> : tar of a bundle folder with members manifest, [manifest.sig], debs/*
tar_bundle() {
  local dir=$1 out=$2 m=(manifest) d
  [ ! -e "$dir/manifest.sig" ] || m+=(manifest.sig)
  while IFS= read -r d; do m+=("$d"); done < <(cd "$dir" && find debs -type f | LC_ALL=C sort)
  (cd "$dir" && tar -cf "$out" "${m[@]}")
}

# good_esu <out> : a valid unsigned bundle with emulationstation-system (version BUNDLE_VERSION)
# and one dependency, in the folder $T/good
good_esu() {
  mkdeb emulationstation-system "${BUNDLE_VERSION:-1.2.0}" 'libfoo (>= 1)'
  mkdeb libfoo 1.0
  mkdir_bundle "$T/good" emulationstation-system libfoo
  tar_bundle "$T/good" "$1"
}

# keys : a test signing key and a signers file "release@test"
keys() {
  ssh-keygen -q -t ed25519 -N '' -C test -f "$T/key"
  printf 'release@test %s\n' "$(cut -d' ' -f1,2 "$T/key.pub")" >"$T/signers"
}

# sign <dir> [<namespace>] [<key>] : signs <dir>/manifest into <dir>/manifest.sig
sign() {
  local dir=$1 ns=${2:-emustation-update} key=${3:-$T/key}
  ssh-keygen -q -Y sign -f "$key" -n "$ns" "$dir/manifest" >/dev/null 2>&1
}

