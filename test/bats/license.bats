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
}

@test "all own source files carry the AGPL header" {
  run "$ROOT/scripts/check-license-headers.sh"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "check-license-headers reports a file without a header (exit 1)" {
  # Copy of the script in a throw-away repo, so the real files stay untouched
  mkdir -p "$BATS_TEST_TMPDIR/r/scripts"
  cp "$ROOT/scripts/check-license-headers.sh" "$BATS_TEST_TMPDIR/r/scripts/"
  cp "$ROOT/build.sh" "$BATS_TEST_TMPDIR/r/build.sh"
  printf '#!/usr/bin/env bash\necho hi\n' >"$BATS_TEST_TMPDIR/r/x.sh"
  run "$BATS_TEST_TMPDIR/r/scripts/check-license-headers.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"x.sh"* ]]
}

@test "check-license-headers skips webui-custom/ (the owner's own web UI files)" {
  mkdir -p "$BATS_TEST_TMPDIR/r/scripts" "$BATS_TEST_TMPDIR/r/webui-custom/static"
  cp "$ROOT/scripts/check-license-headers.sh" "$BATS_TEST_TMPDIR/r/scripts/"
  cp "$ROOT/build.sh" "$BATS_TEST_TMPDIR/r/build.sh"
  echo 'alert(1)' >"$BATS_TEST_TMPDIR/r/webui-custom/static/my.js"
  run "$BATS_TEST_TMPDIR/r/scripts/check-license-headers.sh"
  [ "$status" -eq 0 ]
}

@test "check-license-headers skips .work/ (local work files, git-ignored)" {
  mkdir -p "$BATS_TEST_TMPDIR/r/scripts" "$BATS_TEST_TMPDIR/r/.work/x"
  cp "$ROOT/scripts/check-license-headers.sh" "$BATS_TEST_TMPDIR/r/scripts/"
  cp "$ROOT/build.sh" "$BATS_TEST_TMPDIR/r/build.sh"
  echo 'echo hi' >"$BATS_TEST_TMPDIR/r/.work/x/tool.sh"
  echo 'a { color: red }' >"$BATS_TEST_TMPDIR/r/.work/x/a.css"
  run "$BATS_TEST_TMPDIR/r/scripts/check-license-headers.sh"
  [ "$status" -eq 0 ]
}

@test "check-license-headers skips the base package lists, but not other files in package/" {
  mkdir -p "$BATS_TEST_TMPDIR/r/scripts" "$BATS_TEST_TMPDIR/r/package/base-packages" "$BATS_TEST_TMPDIR/r/package/etc"
  cp "$ROOT/scripts/check-license-headers.sh" "$BATS_TEST_TMPDIR/r/scripts/"
  cp "$ROOT/build.sh" "$BATS_TEST_TMPDIR/r/build.sh"
  printf 'bash 5.2 arm64\n' >"$BATS_TEST_TMPDIR/r/package/base-packages/rpi4.list"
  run "$BATS_TEST_TMPDIR/r/scripts/check-license-headers.sh"
  [ "$status" -eq 0 ]
  printf 'x\n' >"$BATS_TEST_TMPDIR/r/package/etc/other.list"
  run "$BATS_TEST_TMPDIR/r/scripts/check-license-headers.sh"
  [ "$status" -eq 1 ]
  [[ $output == *"package/etc/other.list"* ]]
}

@test "check-license-headers reports a file with a truncated header (all file types)" {
  local r="$BATS_TEST_TMPDIR/r"
  mkdir -p "$r/scripts"
  cp "$ROOT/scripts/check-license-headers.sh" "$r/scripts/"
  cp "$ROOT/build.sh" "$r/build.sh"
  # a good header passes, in a line-comment file and in a block-comment file
  { sed -n 1,16p "$ROOT/build.sh"; echo 'echo hi'; } >"$r/ok.sh"
  { echo '/*'; sed -n 2,16p "$ROOT/build.sh" | sed 's/^# \{0,1\}//'; echo '*/'; echo 'a{}'; } >"$r/ok.css"
  run "$r/scripts/check-license-headers.sh"
  [ "$status" -eq 0 ]
  # the header stops before its last line, or has one space in the copyright line
  { sed -n 1,15p "$ROOT/build.sh"; echo; echo 'echo hi'; } >"$r/short.sh"
  { echo '/*'; sed -n 2,15p "$ROOT/build.sh" | sed 's/^# \{0,1\}//'; echo '*/'; echo 'a{}'; } >"$r/short.css"
  { sed -n 1,16p "$ROOT/build.sh" | sed 's/2026  Marcel/2026 Marcel/'; echo 'echo hi'; } >"$r/space.sh"
  run "$r/scripts/check-license-headers.sh"
  [ "$status" -eq 1 ]
  [[ $output == *"short.sh"* ]]
  [[ $output == *"short.css"* ]]
  [[ $output == *"space.sh"* ]]
  [[ $output != *"ok.sh"* ]]
  [[ $output != *"ok.css"* ]]
}
