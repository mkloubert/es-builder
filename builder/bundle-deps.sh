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

# bundle-deps.sh [--rpi-key <key-file>] <deb> <base-list> <outdir> : downloads the dependencies of
# the package <deb> that the base layer does not have (spec 2026-12-17-update-bundle-design.md 4.4).
# Runs inside the target OS: the image chroot in step 40, or a Debian 12 container in
# "./build.sh bundle". Needs internet (apt-get update and the downloads).
# apt sees the base list as the installed packages (a fake dpkg status), so only the missing
# packages are downloaded. apt runs with its own lists, cache and status in a temp folder: the
# dpkg database and the apt state of the system are never changed.
# --rpi-key: first adds the Raspberry Pi OS apt source with this key (only in a throwaway
# container; BUNDLE_APT_ROOT, tests only: another root for the source files).
# At the end <outdir> (made here, must be empty or missing) holds only .deb files of the
# dependencies, with Debian pool names (no epoch). Exit codes: 0 ok, 1 apt failed, 2 bad input.
set -euo pipefail

DEPS_TMP=""
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=builder/lib/bundle.sh
. "$DIR/lib/bundle.sh"

# deps_usage : prints the usage and stops with exit code 2
deps_usage() {
  die "Usage: bundle-deps.sh [--rpi-key <key-file>] <deb> <base-list> <outdir>" 2
}

# deps_clean <outdir> : keeps only the dependency debs: removes apt's lock and partial/, our own
# package, and the epoch from file names (1%3a2.0 -> 2.0). Any other entry is an error.
deps_clean() {
  local out=$1 f name new
  rm -rf "${out:?}/partial" "$out/lock"
  rm -f "$out"/emulationstation-system_*.deb
  for f in "$out"/* "$out"/.[!.]*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    name=${f##*/}
    new=$(printf '%s\n' "$name" | sed -E 's/_[0-9]+%3a/_/')
    if [ -L "$f" ] || [ ! -f "$f" ] || ! [[ $new =~ $BUNDLE_DEB_RE ]]; then
      log_error "Unexpected file from apt: $name"
      return 1
    fi
    if [ "$new" != "$name" ]; then mv -n "$f" "$out/$new"; fi
  done
}

main() {
  local key="" deb list out tmp n
  if [ "${1-}" = --rpi-key ]; then
    [ $# -ge 2 ] || deps_usage
    key=$2
    shift 2
  fi
  [ $# -eq 3 ] || deps_usage
  deb=$1 list=$2 out=$3
  [ -f "$deb" ] || die "Package not found: $deb" 2
  [ -f "$list" ] || die "Base package list not found: $list" 2
  if [ -e "$out" ] && [ -n "$(find "$out" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
    die "The out folder is not empty: $out" 2
  fi
  deb=$(cd "$(dirname "$deb")" && pwd)/${deb##*/}
  mkdir -p "$out/partial"
  out=$(cd "$out" && pwd)
  if [ -n "$key" ]; then
    bundle_apt_add_rpi "$key" "${BUNDLE_APT_ROOT-}" || exit 2
  fi
  tmp=$(mktemp -d)
  DEPS_TMP=$tmp
  trap 'rm -rf "$DEPS_TMP"' EXIT
  mkdir -p "$tmp/lists/partial" "$tmp/cache" "$tmp/admin/updates" "$tmp/admin/info"
  bundle_fake_status "$list" "$tmp/admin/status" || exit 2
  : >"$tmp/extended_states"
  local opts=(
    -o "Dir::State::status=$tmp/admin/status"
    -o "Dir::State::Lists=$tmp/lists"
    -o "Dir::State::extended_states=$tmp/extended_states"
    -o "Dir::Cache=$tmp/cache"
    -o "Dir::Cache::archives=$out"
    -o "Debug::NoLocking=1"
    -o "APT::Sandbox::User=root"
    -o "APT::Install-Recommends=false"
  )
  export DEBIAN_FRONTEND=noninteractive
  log_info "apt-get update (own lists in a temp folder)"
  apt-get "${opts[@]}" update </dev/null || die "apt-get update failed" 1
  log_info "Downloading the dependencies of ${deb##*/}"
  apt-get "${opts[@]}" install -y --download-only --no-install-recommends "$deb" </dev/null ||
    die "apt could not resolve or download the dependencies" 1
  deps_clean "$out" || exit 1
  n=$(find "$out" -mindepth 1 -maxdepth 1 -name '*.deb' | wc -l)
  log_info "Dependencies downloaded: $n package(s)"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
