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

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  T="$BATS_TEST_TMPDIR/r"
  mkdir -p "$T/scripts"
  cp "$ROOT/scripts/check-old-paths.sh" "$T/scripts/"
}

@test "check-old-paths: the real repository names no old path" {
  run "$ROOT/scripts/check-old-paths.sh"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "check-old-paths: a file with the old helper path is listed (exit 1)" {
  mkdir -p "$T/package"
  echo 'ExecStart=/usr/local/lib/emulationstation/priv' >"$T/package/x.service"
  run "$T/scripts/check-old-paths.sh"
  [ "$status" -eq 1 ]
  [ "$output" = "package/x.service" ]
}

@test "check-old-paths: a file with the old web binary path is listed (exit 1)" {
  echo '/usr/local/bin/emulationstation-web' >"$T/y.sh"
  run "$T/scripts/check-old-paths.sh"
  [ "$status" -eq 1 ]
  [ "$output" = "y.sh" ]
}

@test "check-old-paths: allow-listed files, docs/ and CLAUDE*.md are fine" {
  mkdir -p "$T/webui/internal/priv" "$T/docs" "$T/package/usr/lib/emulationstation/provision"
  echo '/usr/local/lib/emulationstation/priv' >"$T/webui/internal/priv/priv.go"
  echo '/usr/local/lib/emulationstation/priv' >"$T/package/usr/lib/emulationstation/provision/migrate.sh"
  echo '/usr/local/lib/emulationstation/priv' >"$T/docs/a.md"
  echo '/usr/local/lib/emulationstation/priv' >"$T/CLAUDE-new.md"
  mkdir -p "$T/test/lib" "$T/test/bats"
  echo '/usr/local/lib/emulationstation' >"$T/test/lib/static-app.sh"
  echo '/usr/local/lib/emulationstation' >"$T/test/bats/static-app.bats"
  echo '/usr/local/lib/emulationstation' >"$T/test/bats/migrate.bats"
  echo '/usr/local/lib/emulationstation/firstboot.conf' >"$T/package/usr/lib/emulationstation/update-install"
  echo '/usr/local/lib/emulationstation/firstboot.conf' >"$T/test/bats/update-install.bats"
  run "$T/scripts/check-old-paths.sh"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "check-old-paths: other /usr/local paths are not reported" {
  echo '/usr/local/share/ca-certificates/x.crt' >"$T/z.md"
  run "$T/scripts/check-old-paths.sh"
  [ "$status" -eq 0 ]
}
