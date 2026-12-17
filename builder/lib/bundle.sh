#!/usr/bin/env bash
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

# Update bundle build (spec 2026-12-17-update-bundle-design.md 4.4, 4.8, 4.13): base package list,
# fake dpkg status, the bundle file (.esu) and its signature.
# Sourced in three places, so it must stay Bash 3.2 compatible (no mapfile, no associative arrays,
# no ${var,,}):
#  - the builder container (step 40, bundle-make.sh): bundle_base_list, bundle_make,
#  - the target OS (image chroot or a Debian container, builder/bundle-deps.sh): bundle_fake_status,
#    bundle_apt_add_rpi,
#  - the host (build.sh, also macOS): bundle_sign, bundle_image_ref, bundle_list_ready. The private
#    key never leaves the host.
# set -euo pipefail comes from log.sh.

_BUNDLE_LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=builder/lib/log.sh
. "$_BUNDLE_LIB_DIR/log.sh"

BUNDLE_NAMESPACE=emustation-update
BUNDLE_MAX_BYTES=314572800 # 300 MB, the same limit as esu.sh
BUNDLE_MAX_DEBS=198        # 200 members minus manifest and manifest.sig
BUNDLE_DEB_RE='^[a-z0-9][a-z0-9.+~_-]*\.deb$'
BUNDLE_RPI_SOURCE='deb [signed-by=/etc/apt/keyrings/raspberrypi.asc] http://archive.raspberrypi.com/debian/ bookworm main'

BUNDLE_LIST_OLD_MSG='The base package list has the old format. Build an image again and commit the new list.'

# Base list format (spec 4.4): dpkg status stanzas with the fields Package, Version, Architecture,
# Multi-Arch, Provides, Depends, Pre-Depends, Breaks, Conflicts (empty fields left out), a blank
# line between packages, sorted by package. Lines that start with # are comments.

# bundle_list_lines <list> : prints the lines of a base list without comments and blank lines
bundle_list_lines() {
  grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$1" || true
}

# bundle_list_old <list> : true if the base list has the old format ("name version arch" lines):
# its first line that is not a comment or blank is not a "Field: value" line
bundle_list_old() {
  [ -f "$1" ] || return 1
  bundle_list_lines "$1" | awk 'NR == 1 { old = ($0 !~ /^[A-Za-z][A-Za-z0-9-]*:/) } END { exit !old }'
}

# bundle_list_ready <list> : true if the base list exists, has the stanza format and at least one
# package (the committed placeholder has comment lines only)
bundle_list_ready() {
  [ -f "$1" ] && ! bundle_list_old "$1" && bundle_list_lines "$1" | grep -q '^Package: '
}

# bundle_lists_same <a> <b> : true if both lists have the same field lines
bundle_lists_same() {
  [ "$(bundle_list_lines "$1")" = "$(bundle_list_lines "$2")" ]
}

# bundle_list_without <list> <names-file> : removes the stanzas of the packages named in
# <names-file> (one name per line, # comments; every architecture) from the base list <list>
# (in place). Comment lines outside the stanzas stay.
bundle_list_without() {
  local list=${1:?} names=${2:?} tmp
  [ -f "$names" ] || {
    log_error "File is missing: $names"
    return 1
  }
  tmp=$(mktemp "$list.XXXXXX") || return 1
  awk '
    function flush() {
      if (n > 0 && !(pkg in drop)) {
        if (out) print ""
        for (i = 1; i <= n; i++) print buf[i]
        out = 1
      }
      n = 0
      pkg = ""
    }
    FILENAME == ARGV[1] { if ($1 != "" && $1 !~ /^#/) drop[$1] = 1; next }
    /^[ \t]*$/ { flush(); next }
    /^#/ && n == 0 { print; next }
    { buf[++n] = $0; if ($0 ~ /^Package:/) { pkg = $0; sub(/^Package:[ \t]*/, "", pkg) } }
    END { flush() }
  ' "$names" "$list" >"$tmp" || {
    rm -f "$tmp"
    return 1
  }
  chmod 0644 "$tmp"
  mv -f "$tmp" "$list"
}

# bundle_base_list <root> <out> : writes the installed packages of <root> (its dpkg database) to
# <out> in the base list format (see above; "Multi-Arch: no" is the default and left out), sorted
# by package and architecture (C order).
# Packages that are removed, half installed or only have config files left are not listed.
bundle_base_list() {
  local root=${1:?} out=${2:?} tmp tab
  tab=$(printf '\t')
  [ -f "$root/var/lib/dpkg/status" ] || {
    log_error "No dpkg database in $root"
    return 1
  }
  tmp=$(mktemp "$out.XXXXXX") || return 1
  # shellcheck disable=SC2016  # the ${...} fields are for dpkg-query
  if ! dpkg-query --admindir="$root/var/lib/dpkg" -W \
    -f='${db:Status-Status}\t${Package}\t${Version}\t${Architecture}\t${Multi-Arch}\t${Provides}\t${Depends}\t${Pre-Depends}\t${Breaks}\t${Conflicts}\n' >"$tmp.raw"; then
    rm -f "$tmp" "$tmp.raw"
    log_error "dpkg-query failed for $root"
    return 1
  fi
  awk -F'\t' '$1 == "installed"' "$tmp.raw" | LC_ALL=C sort -t "$tab" -k2,2 -k4,4 | awk -F'\t' '
    BEGIN { split("Package Version Architecture Multi-Arch Provides Depends Pre-Depends Breaks Conflicts", name, " ") }
    {
      if (NR > 1) print ""
      for (i = 1; i <= 9; i++) {
        # "Multi-Arch: no" is the default, so it is left out like an empty field
        if ($(i + 1) == "" || (i == 4 && $(i + 1) == "no")) continue
        print name[i] ": " $(i + 1)
      }
    }
  ' >"$tmp"
  rm -f "$tmp.raw"
  chmod 0644 "$tmp"
  mv -f "$tmp" "$out"
}

# bundle_fake_status <list> <out> : writes a dpkg status file from the base list: each stanza gets
# "Status: install ok installed" (and a Maintainer and Description). apt reads it
# (Dir::State::status) and sees exactly the base layer as installed, with its Multi-Arch, Provides
# and relations. An old-format list or a stanza without Package, Version or Architecture is
# refused (exit 2).
bundle_fake_status() {
  local list=${1:?} out=${2:?}
  [ -f "$list" ] || {
    log_error "Base package list is missing: $list"
    return 1
  }
  if bundle_list_old "$list"; then
    log_error "$BUNDLE_LIST_OLD_MSG"
    return 2
  fi
  if ! awk '
    function flush() {
      if (!have) return
      if (pkg == "" || !ver || !arch) { bad = 1; return }
      print "Package: " pkg
      print "Status: install ok installed"
      for (i = 1; i <= n; i++) print buf[i]
      if (!maint) print "Maintainer: base layer"
      if (!desc) print "Description: package of the base layer"
      print ""
      have = 0; n = 0; pkg = ""; ver = 0; arch = 0; maint = 0; desc = 0
    }
    /^#/ { next }
    /^[ \t]*$/ { flush(); if (bad) exit 2; next }
    /^Status:/ { next }
    /^Package:/ { have = 1; pkg = $0; sub(/^Package:[ \t]*/, "", pkg); next }
    {
      have = 1
      buf[++n] = $0
      if ($0 ~ /^Version: ./) ver = 1
      if ($0 ~ /^Architecture: ./) arch = 1
      if ($0 ~ /^Maintainer:/) maint = 1
      if ($0 ~ /^Description:/) desc = 1
    }
    END { if (!bad) flush(); if (bad) exit 2 }
  ' "$list" >"$out.tmp"; then
    rm -f "$out.tmp"
    log_error "The base package list has a bad entry (Package, Version and Architecture are needed): $list"
    return 2
  fi
  mv -f "$out.tmp" "$out"
}

# bundle_apt_add_rpi <key-file> [root] : adds the Raspberry Pi OS apt source (bookworm main) and
# its key (armored, signed-by) below [root] (default /). Only for a throwaway target-OS container.
bundle_apt_add_rpi() {
  local key=${1:?} root=${2-}
  [ -f "$key" ] || {
    log_error "Raspberry Pi key is missing: $key"
    return 1
  }
  mkdir -p "$root/etc/apt/keyrings" "$root/etc/apt/sources.list.d"
  cp "$key" "$root/etc/apt/keyrings/raspberrypi.asc"
  chmod 0644 "$root/etc/apt/keyrings/raspberrypi.asc"
  printf '%s\n' "$BUNDLE_RPI_SOURCE" >"$root/etc/apt/sources.list.d/raspi.list"
}

# bundle_images_get <file> <KEY> : prints the value of KEY=VALUE in builder/bundle-images.txt
bundle_images_get() {
  local file=${1:?} key=${2:?} line
  [ -f "$file" ] || {
    log_error "File is missing: $file"
    return 1
  }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      "$key="*)
        printf '%s\n' "${line#*=}"
        return 0
        ;;
    esac
  done <"$file"
  log_error "$key is missing in $file"
  return 1
}

# bundle_image_ref <file> : prints BUNDLE_IMAGE of builder/bundle-images.txt. It must be pinned by
# digest (debian:bookworm@sha256:<64 hex>); the placeholder or a plain tag is refused (exit 2).
bundle_image_ref() {
  local v
  v=$(bundle_images_get "$1" BUNDLE_IMAGE) || return 2
  if ! printf '%s\n' "$v" | grep -Eq '^debian:bookworm@sha256:[0-9a-f]{64}$'; then
    log_error "BUNDLE_IMAGE in builder/bundle-images.txt must be debian:bookworm@sha256:<digest> (found: $v). Put in the digest of debian:bookworm (docker buildx imagetools inspect debian:bookworm)."
    return 2
  fi
  printf '%s\n' "$v"
}

# bundle_make <target> <version> <debdir> <out.esu> : writes the unsigned bundle: an uncompressed
# ustar tar with the members manifest, then debs/<name>.deb sorted (file entries only, no folder
# entry). <debdir> holds emulationstation-system and its dependencies. The file is written with a
# temp file and a rename.
bundle_make() {
  local target=${1:?} version=${2:?} debdir=${3:?} out=${4:?} stage f name n=0 sys="" epoch created
  local members=() tmp size
  case "$target" in
    rpi4 | vm-arm64 | vm-amd64) ;;
    *)
      log_error "Unknown target: $target"
      return 2
      ;;
  esac
  if ! [[ $version =~ ^[0-9][A-Za-z0-9.+~]{0,63}$ ]]; then
    log_error "Bad bundle version: $version"
    return 2
  fi
  [ -d "$debdir" ] || {
    log_error "Folder is missing: $debdir"
    return 1
  }
  stage=$(mktemp -d) || return 1
  mkdir "$stage/debs"
  epoch=$(date -u +%s)
  created=$(date -u -d "@$epoch" +%Y-%m-%dT%H:%M:%SZ)
  printf 'FORMAT=1\nTARGET=%s\nVERSION=%s\nCREATED=%s\n' "$target" "$version" "$created" >"$stage/manifest"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    name=${f##*/}
    if [ -L "$f" ] || [ ! -f "$f" ] || ! [[ $name =~ $BUNDLE_DEB_RE ]] || [ "${#name}" -gt 100 ]; then
      log_error "Not a plain deb file with a good name: $name"
      rm -rf "$stage"
      return 2
    fi
    case "$name" in emulationstation-system_*) sys=$name ;; esac
    ln -s "$(cd "$(dirname "$f")" && pwd)/$name" "$stage/debs/$name"
    printf 'FILE=%s debs/%s\n' "$(sha256sum <"$f" | cut -d' ' -f1)" "$name" >>"$stage/manifest"
    members+=("debs/$name")
    n=$((n + 1))
  done < <(find "$debdir" -mindepth 1 -maxdepth 1 -print | LC_ALL=C sort)
  if [ -z "$sys" ]; then
    log_error "The bundle needs the emulationstation-system package"
    rm -rf "$stage"
    return 2
  fi
  if [ "$n" -gt "$BUNDLE_MAX_DEBS" ]; then
    log_error "Too many packages for one bundle: $n (at most $BUNDLE_MAX_DEBS)"
    rm -rf "$stage"
    return 2
  fi
  mkdir -p "$(dirname "$out")"
  tmp=$(mktemp "$out.XXXXXX") || {
    rm -rf "$stage"
    return 1
  }
  # -h: the debs are symlinks in the stage folder, the tar gets the files
  if ! tar --format=ustar --owner=0 --group=0 --numeric-owner --mode=0644 --mtime="@$epoch" -h \
    -C "$stage" -cf "$tmp" manifest "${members[@]}"; then
    rm -rf "$stage" "$tmp"
    log_error "tar failed for $out"
    return 1
  fi
  rm -rf "$stage"
  size=$(stat -c %s "$tmp")
  if [ "$size" -gt "$BUNDLE_MAX_BYTES" ]; then
    rm -f "$tmp"
    log_error "The bundle is too big ($size bytes, at most 300 MB)"
    return 2
  fi
  chmod 0644 "$tmp"
  mv -f "$tmp" "$out"
}

# _bundle_tar_append <tar> <dir> <name> : appends <dir>/<name> to the tar as a ustar file entry of
# root (GNU tar on Linux, bsdtar on macOS; COPYFILE_DISABLE stops macOS from adding ._ files)
_bundle_tar_append() {
  if tar --version 2>/dev/null | grep -q 'GNU tar'; then
    tar --format=ustar --owner=0 --group=0 --numeric-owner -rf "$1" -C "$2" "$3"
  else
    COPYFILE_DISABLE=1 tar --format ustar --uid 0 --gid 0 --uname root --gname root -rf "$1" -C "$2" "$3"
  fi
}

# bundle_sign <esu> <key-or-empty> : signs the manifest of the bundle (ssh-keygen -Y sign,
# namespace emustation-update) and appends manifest.sig. <key> is a private key file; empty uses
# the first key of the SSH agent (ssh-add -L, ssh-keygen -U). A bundle that already has a
# manifest.sig is refused (exit 2). The bundle is changed through a copy and a rename, so a
# failure leaves it as it was. Host only.
bundle_sign() {
  local esu=${1:-} key=${2-} tmp names copy last rc=0
  if [ -z "$esu" ] || [ ! -f "$esu" ] || [ -L "$esu" ]; then
    log_error "Bundle not found: $esu"
    return 2
  fi
  names=$(tar -tf - <"$esu" 2>/dev/null) || {
    log_error "Not a bundle (tar cannot read it): $esu"
    return 2
  }
  if printf '%s\n' "$names" | grep -qx 'manifest.sig'; then
    log_error "The bundle is already signed: $esu"
    return 2
  fi
  if ! printf '%s\n' "$names" | grep -qx 'manifest'; then
    log_error "The bundle has no manifest: $esu"
    return 2
  fi
  tmp=$(mktemp -d) || return 1
  tar -xOf - manifest <"$esu" >"$tmp/manifest" || rc=1
  if [ "$rc" -eq 0 ]; then
    if [ -n "$key" ]; then
      ssh-keygen -q -Y sign -n "$BUNDLE_NAMESPACE" -f "$key" "$tmp/manifest" >/dev/null || rc=1
    elif ! ssh-add -L 2>/dev/null | grep -E '^(ssh|ecdsa|sk-)' | head -n 1 >"$tmp/agent.pub" ||
      [ ! -s "$tmp/agent.pub" ]; then
      log_error "No key in the SSH agent. Start ssh-agent and run ssh-add, or set UPDATE_SIGNING_KEY."
      rc=1
    else
      ssh-keygen -q -Y sign -n "$BUNDLE_NAMESPACE" -U -f "$tmp/agent.pub" "$tmp/manifest" >/dev/null || rc=1
    fi
  fi
  if [ "$rc" -eq 0 ] && [ ! -s "$tmp/manifest.sig" ]; then rc=1; fi
  if [ "$rc" -ne 0 ]; then
    rm -rf "$tmp"
    log_error "Signing failed: $esu"
    return 1
  fi
  copy=$(mktemp "$esu.XXXXXX") || {
    rm -rf "$tmp"
    return 1
  }
  if cp "$esu" "$copy" && _bundle_tar_append "$copy" "$tmp" manifest.sig; then
    last=$(tar -tf - <"$copy" 2>/dev/null | tail -n 1) || last=""
  else
    last=""
  fi
  rm -rf "$tmp"
  if [ "$last" != manifest.sig ]; then
    rm -f "$copy"
    log_error "Could not add the signature to $esu"
    return 1
  fi
  chmod 0644 "$copy"
  mv -f "$copy" "$esu"
  log_info "Signed: $esu"
}

# bundle_fetch_rpi_key <images-file> <out> : downloads the Raspberry Pi OS archive key (RPI_KEY_URL)
# and checks it against RPI_KEY_SHA256 of builder/bundle-images.txt. Builder container only (curl).
bundle_fetch_rpi_key() {
  local file=${1:?} out=${2:?} url sum tmp got
  url=$(bundle_images_get "$file" RPI_KEY_URL) || return 1
  sum=$(bundle_images_get "$file" RPI_KEY_SHA256) || return 1
  tmp=$(mktemp "$out.XXXXXX") || return 1
  if ! curl -fsSL --retry 3 -o "$tmp" "$url"; then
    rm -f "$tmp"
    log_error "Download failed: $url"
    return 1
  fi
  got=$(sha256sum <"$tmp" | cut -d' ' -f1)
  if [ "$got" != "$sum" ]; then
    rm -f "$tmp"
    log_error "The Raspberry Pi key has another sha256 than builder/bundle-images.txt ($got)"
    return 1
  fi
  chmod 0644 "$tmp"
  mv -f "$tmp" "$out"
}
