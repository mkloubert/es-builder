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

# read_autostart from provision/common/app-20-es.sh (ES_AUTOSTART from build.env). The tests of
# write_autostart moved with the function to provision-pkg.bats (package 20-es.sh).
# shellcheck disable=SC2016,SC2034

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  # shellcheck source=provision/common/app-20-es.sh
  . "$ROOT/provision/common/app-20-es.sh"
  F="$BATS_TEST_TMPDIR/autostart.sh"
}

@test "read_autostart: value from build.env; CFG_EPICNOIR_REF and die stay as they are" {
  local env="$BATS_TEST_TMPDIR/build.env"
  printf 'USER_PASSWORD="x"\nES_AUTOSTART="yes"\n' >"$env"
  CFG_EPICNOIR_REF=abc123
  PROVISION_LIB="$ROOT/builder/lib" read_autostart "$env"
  [ "$CFG_ES_AUTOSTART" = yes ]
  [ "$CFG_EPICNOIR_REF" = abc123 ]
  # still the die of app-20-es.sh (with its prefix), not the one of log.sh
  run die "x"
  [[ "$output" == *"[app-20-es] ERROR: x"* ]]
}

@test "read_autostart: missing key -> no; wrong value or missing file -> error" {
  local env="$BATS_TEST_TMPDIR/build.env"
  printf 'USER_PASSWORD="x"\n' >"$env"
  PROVISION_LIB="$ROOT/builder/lib" read_autostart "$env"
  [ "$CFG_ES_AUTOSTART" = no ]
  printf 'ES_AUTOSTART="maybe"\n' >"$env"
  PROVISION_LIB="$ROOT/builder/lib" run read_autostart "$env"
  [ "$status" -ne 0 ]
  PROVISION_LIB="$ROOT/builder/lib" run read_autostart "$BATS_TEST_TMPDIR/nothing"
  [ "$status" -ne 0 ]
}

@test "install_autostart: RetroPie autostart, then autostart.sh from the package's write_autostart" {
  local r="$BATS_TEST_TMPDIR/r" stubs="$BATS_TEST_TMPDIR/stubs"
  mkdir -p "$r/usr/lib/emulationstation" "$r/etc/systemd/system/getty@tty1.service.d" "$r/etc/profile.d" "$stubs"
  cp -a "$ROOT/package/usr/lib/emulationstation/provision" "$r/usr/lib/emulationstation/"
  printf '#!/bin/bash\necho "chown $*" >>"%s/calls"\n' "$BATS_TEST_TMPDIR" >"$stubs/chown"
  chmod +x "$stubs/chown"
  PATH="$stubs:$PATH"
  PROVISION_ROOT=$r
  R=$r
  # rp autostart enable: what RetroPie writes
  rp() {
    printf '[ "$(tty)" = "/dev/tty1" ]\n' >"$r/etc/profile.d/10-retropie.sh"
    printf '[Service]\nExecStart=-/sbin/agetty --autologin emulationstation --noclear %%I $TERM\n' \
      >"$r/etc/systemd/system/getty@tty1.service.d/autologin.conf"
  }
  CFG_ES_AUTOSTART=yes
  install_autostart
  [ "$(cat "$r/opt/retropie/configs/all/autostart.sh")" = 'exec /usr/lib/emulationstation/es-session' ]
  grep -qx "chown emulationstation:emulationstation $r/opt/retropie/configs/all/autostart.sh" "$BATS_TEST_TMPDIR/calls"
  CFG_ES_AUTOSTART=no
  install_autostart
  grep -qx '# EmulationStation autostart is off (build.conf ES_AUTOSTART=no).' "$r/opt/retropie/configs/all/autostart.sh"
}
