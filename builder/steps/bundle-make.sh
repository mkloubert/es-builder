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

# Step bundle-make ("./build.sh bundle", last part, builder container): writes the unsigned bundle
# out/emustation-<target>-<version>.esu from the package (out/bundle-<target>/debs/) and the
# dependencies of the target OS container (out/bundle-<target>/deps/), removes both folders and
# writes the bundle path (out/...) to out/bundle-<target>/esu-name.
# Usage: bash builder/steps/bundle-make.sh <rpi4|vm-amd64|vm-arm64>
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
# shellcheck source=builder/lib/log.sh
. "$ROOT/builder/lib/log.sh"
# shellcheck source=builder/lib/bundle.sh
. "$ROOT/builder/lib/bundle.sh"

bundle_make_main() {
  local target=${1:-} out="${OUT_DIR:-$ROOT/out}" dir deb version esu
  case "$target" in
    rpi4 | vm-amd64 | vm-arm64) ;;
    *) die "Usage: $0 <rpi4|vm-amd64|vm-arm64>" 2 ;;
  esac
  dir="$out/bundle-$target"
  deb=$(cat "$dir/deb-name" 2>/dev/null) || die "The package is missing (step bundle-deb did not run): $dir/deb-name"
  [[ $deb =~ ^emulationstation-system_[A-Za-z0-9.+~]+_(arm64|amd64)\.deb$ ]] || die "Bad package name: $deb"
  [ -f "$dir/debs/$deb" ] || die "The package is missing: $dir/debs/$deb"
  [ -d "$dir/deps" ] || die "The dependencies are missing: $dir/deps"
  version=$(dpkg-deb -f "$dir/debs/$deb" Version) || die "Cannot read the package version"
  mv "$dir/debs/$deb" "$dir/deps/"
  esu="$out/emustation-$target-$version.esu"
  bundle_make "$target" "$version" "$dir/deps" "$esu" || die "Writing the bundle failed"
  rm -rf "${dir:?}/debs" "${dir:?}/deps" "$dir/raspberrypi.asc" "$dir/deb-name"
  printf 'out/%s\n' "${esu##*/}" >"$dir/esu-name"
  log_info "Bundle (not signed): out/${esu##*/}"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  bundle_make_main "$@"
fi
