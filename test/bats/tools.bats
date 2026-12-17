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

# Shell tools for the owner (spec 2026-10-31-c64-music-vm-systems-design.md 3.2a, 3.2b): mc and
# net-tools come with the bundle as dependencies of the package (spec 2026-12-17-update-bundle-design.md
# 4.3, app-12-tools.sh is gone), and the sbin PATH file of profile.d.
# shellcheck disable=SC2016,SC2034

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "mc and net-tools are dependencies of the package on every target" {
  local t
  for t in rpi4 vm-amd64 vm-arm64; do
    run bash -c '. "$1/builder/lib/package.sh"; pkg_depends "$2"' _ "$ROOT" "$t"
    [[ ", $output," == *", mc,"* ]]
    [[ ", $output," == *", net-tools,"* ]]
  done
}

# path_after <PATH> : PATH after the profile.d file is read by a POSIX shell
path_after() {
  env -i PATH="$1" sh -c '. "$0" && printf "%s" "$PATH"' "$ROOT/package/etc/profile.d/20-emulationstation-sbin.sh"
}

@test "profile.d: sbin folders are appended at the end" {
  [ "$(path_after /usr/local/bin:/usr/bin:/bin:/usr/games)" = "/usr/local/bin:/usr/bin:/bin:/usr/games:/usr/local/sbin:/usr/sbin:/sbin" ]
}

@test "profile.d: nothing is added twice and the old order stays" {
  [ "$(path_after /usr/sbin:/usr/bin:/sbin)" = "/usr/sbin:/usr/bin:/sbin:/usr/local/sbin" ]
  [ "$(path_after /usr/local/sbin:/usr/sbin:/sbin:/usr/bin)" = "/usr/local/sbin:/usr/sbin:/sbin:/usr/bin" ]
}

@test "profile.d: the helper variable is not left behind" {
  run env -i PATH=/usr/bin:/bin sh -c '. "$0"; [ -z "${_es_dir+x}" ]' "$ROOT/package/etc/profile.d/20-emulationstation-sbin.sh"
  [ "$status" -eq 0 ]
}
