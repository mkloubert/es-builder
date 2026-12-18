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

# Lists own source files without the full AGPL-3.0 header (one per line) and
# exits with 1 if there are any. The header must match the one of build.sh line by line (the
# comment marks of the file type are ignored), so a header that stops early is reported.
#
# Excluded: .git, .superpowers, out, secrets, vendor/, testdata/, fixtures/
# (content is checked by tests), controllers/custom/ (controller exports of the user),
# webui-custom/ (web UI files of the user), .work/ (local work files, git-ignored),
# webui/internal/web/static/fonts and icons.svg (third-party files),
# Markdown, JSON, go.mod/go.sum, LICENSE, the generated app.css, package/DEBIAN/control.in
# (a control file cannot have a header), the base package lists package/base-packages/*.list (data
# that a build writes; the owner copies them) and empty files.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

# wants_header <file> : 0 if the file needs a header according to the rules
wants_header() {
  local f=$1 base first
  base=${f##*/}
  [ -s "$f" ] || return 1
  case "$f" in
    ./package/base-packages/*.list) return 1 ;;
  esac
  case "$base" in
    LICENSE | go.mod | go.sum | app.css | control.in) return 1 ;;
    Dockerfile | .gitignore | .shellcheckrc) return 0 ;;
    *.go | *.sh | *.bats | *.html | *.css | *.js | *.xml | *.conf | *.list | *.example | \
      *.service | *.timer | *.target | *.path | *.mount | *.socket) return 0 ;;
    *.md | *.json) return 1 ;;
  esac
  case "$f" in
    ./overlay/* | ./package/*) return 0 ;;
  esac
  IFS= read -r first <"$f" || true
  case "$first" in
    "#!"*) return 0 ;;
  esac
  return 1
}

# header_text <file> : prints the first 40 lines without the comment marks (# and //) and
# without trailing blanks, so that every file type gives the same text (block comments such as
# /* ... */ and {{- /* ... */ -}} have no mark on the text lines)
header_text() {
  head -n 40 "$1" | sed -e 's/[[:space:]]*$//' -e 's|^#[[:space:]]\{0,1\}||' -e 's|^//[[:space:]]\{0,1\}||' -e 's|^#$||' -e 's|^//$||'
}

# REF_HEADER : the full header text. It is taken from build.sh (the reference file): from the
# line "EmuStation Builder" to the line "along with this program.  If not, ...".
REF_HEADER=$(header_text build.sh | sed -n '/^EmuStation Builder$/,/^along with this program\./p')
case "$REF_HEADER" in
  *"Copyright (C) 2026  Marcel Joachim Kloubert"*"GNU Affero General Public License as published by"*"http://www.gnu.org/licenses/>."*) ;;
  *)
    printf 'check-license-headers: build.sh has no full header (it is the reference)\n' >&2
    exit 2
    ;;
esac

# has_header <file> : 0 if the full header text is in the first 40 lines (all lines, in order,
# also the blank lines and the two spaces in the copyright line)
has_header() {
  local text
  text=$(header_text "$1")
  [[ $text == *"$REF_HEADER"* ]]
}

missing=0
while IFS= read -r f; do
  wants_header "$f" || continue
  if ! has_header "$f"; then
    printf '%s\n' "${f#./}"
    missing=1
  fi
done < <(find . \( -path ./.git -o -path ./.superpowers -o -path ./.impeccable -o -path ./out -o -path ./secrets -o -path ./controllers/custom -o -path ./webui-custom -o -path ./.work -o -path ./webui/internal/web/static/fonts -o -path ./webui/internal/web/static/icons.svg \
  -o -name vendor -o -name testdata -o -name fixtures -o -name node_modules \) -prune -o -type f -print | LC_ALL=C sort)

exit "$missing"
