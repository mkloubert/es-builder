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

# Step bundle-deb ("./build.sh bundle", first part, builder container): builds the web binary and
# the package emulationstation-system into out/bundle-<target>/debs/ and writes its file name to
# out/bundle-<target>/deb-name. For rpi4 it also downloads the Raspberry Pi OS archive key
# (checked by sha256) to out/bundle-<target>/raspberrypi.asc for the target OS container.
# Usage: bash builder/steps/bundle-deb.sh <rpi4|vm-amd64|vm-arm64>; build.conf from $BUILD_CONFIG
# when it exists (BUNDLE_SUFFIX).
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
# the functions of step 40 (app_build_web, app_build_deb); its main does not run
# shellcheck source=builder/steps/40-provision-app.sh
. "$ROOT/builder/steps/40-provision-app.sh"

bundle_deb_main() {
  local target=${1:-} dir work
  case "$target" in
    rpi4 | vm-amd64 | vm-arm64) ;;
    *) die "Usage: $0 <rpi4|vm-amd64|vm-arm64>" 2 ;;
  esac
  cleanup_install
  if [ -n "${BUILD_CONFIG:-}" ] && [ -f "$BUILD_CONFIG" ]; then
    config_load "$BUILD_CONFIG"
  fi
  dir="${OUT_DIR:-$ROOT/out}/bundle-$target"
  rm -rf "${dir:?}"
  mkdir -p "$dir/debs" "${OUT_TMP:-$ROOT/out/tmp}"
  work=$(mktemp -d "${OUT_TMP:-$ROOT/out/tmp}/bundle-deb.XXXXXX")
  cleanup_push rm -rf "$work"
  app_build_deb "$target" "$(target_arch "$target")" "$work"
  mv "$APP_DEB" "$dir/debs/"
  printf '%s\n' "${APP_DEB##*/}" >"$dir/deb-name"
  if [ "$target" = rpi4 ]; then
    bundle_fetch_rpi_key "$ROOT/builder/bundle-images.txt" "$dir/raspberrypi.asc" ||
      die "Could not get the Raspberry Pi OS archive key"
  fi
  # shellcheck disable=SC2119  # without exit code: returns instead of exiting
  cleanup_run
  log_info "Package ready: out/bundle-$target/debs/${APP_DEB##*/}"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  bundle_deb_main "$@"
fi
