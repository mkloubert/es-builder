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

# bundle-install.sh <esu> <target> <workdir> : installs an update bundle into this system with the
# checks of esu.sh (spec 2026-12-17-update-bundle-design.md 4.8 step 3). Step 40 runs it in the
# image chroot; there is no health check and no systemd part. The signature and the "newer" check
# are skipped: the build made the bundle itself, and the image has no package yet.
# <workdir> must be an empty folder of the caller. ESU_LIB (default: lib/esu.sh next to this
# script, step 40 copies it there from the package): the path of esu.sh.
# Exit codes: 0 ok, 1 install failed, 2 bad bundle or input.
set -euo pipefail

ESU_LIB=${ESU_LIB:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/esu.sh}
# shellcheck source=package/usr/lib/emulationstation/esu.sh
. "$ESU_LIB"

main() {
  local esu=${1-} target=${2-} dir=${3-} order line
  local debs=()
  if [ $# -ne 3 ]; then
    printf 'Usage: bundle-install.sh <esu> <target> <workdir>\n' >&2
    exit 2
  fi
  esu_extract "$esu" "$dir"
  esu_check_manifest "$dir"
  esu_check_target "$dir" "$target"
  esu_check_content "$dir"
  order=$(esu_install_order "$dir")
  while IFS= read -r line; do
    [ -z "$line" ] || debs+=("$line")
  done <<<"$order"
  printf 'bundle-install: installing %s package(s)\n' "${#debs[@]}" >&2
  esu_dpkg_install "${debs[@]}"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
