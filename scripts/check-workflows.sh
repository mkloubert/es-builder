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

# Checks GitHub workflow files. Usage: scripts/check-workflows.sh [file.yml ...]
# Without arguments it checks .github/workflows/*.yml and *.yaml. Rules:
#   1. every "uses:" has "@<40 hex>" (a full commit SHA; local "./" actions are allowed)
#   2. no "pull_request_target"
#   3. a top-level "permissions:" key, and it is not "write-all"
#   4. no "${{ github.event.", "github.head_ref" or "inputs." inside a "run:" script (put it in
#      env: and use the variable)
#   5. no "uses: docker://" (an image is not a commit SHA; a digest can be moved by its owner
#      only with a new digest, but we do not review images, so we refuse them)
# Prints each problem as "file: message". Exit 0 ok, 1 problems, 2 file missing.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# check_file <file> : prints the problems of one workflow file, returns 1 if there are any
check_file() {
  local f=$1 bad=0 line
  while IFS= read -r line; do
    printf '%s: action is not pinned to a 40 character commit SHA: %s\n' "$f" "$line"
    bad=1
  done < <(grep -E '^[[:space:]]*(-[[:space:]]+)?uses:' "$f" |
    sed -E 's/^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*//' |
    grep -Ev '^["'"'"']?\./' |
    grep -Ev '@[0-9a-f]{40}(["'"'"']?[[:space:]]*(#.*)?)?$' || true)
  if grep -Eq '^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*["'"'"']?docker://' "$f"; then
    printf '%s: uses docker:// is not allowed\n' "$f"
    bad=1
  fi
  if grep -Eq '^permissions:[[:space:]]*["'"'"']?write-all' "$f"; then
    printf '%s: permissions: write-all is not allowed\n' "$f"
    bad=1
  fi
  if grep -Ev '^[[:space:]]*#' "$f" | grep -q 'pull_request_target'; then
    printf '%s: pull_request_target is not allowed\n' "$f"
    bad=1
  fi
  if ! grep -Eq '^permissions:' "$f"; then
    printf '%s: no top-level permissions: key\n' "$f"
    bad=1
  fi
  while IFS= read -r line; do
    printf '%s: untrusted input (github.event, github.head_ref, inputs) inside a run script (use env: instead), line %s\n' "$f" "$line"
    bad=1
  done < <(awk '
    function indent(s) { match(s, /^ */); return RLENGTH }
    {
      if (inblock) {
        if ($0 ~ /^[[:space:]]*$/) next
        if (indent($0) > runindent) {
          if ($0 ~ /\$\{\{[[:space:]]*(github\.event\.|github\.head_ref|inputs\.)/) print NR
          next
        }
        inblock = 0
      }
      if ($0 ~ /^[[:space:]]*(-[[:space:]]+)?run:/) {
        runindent = indent($0)
        if ($0 ~ /^[[:space:]]*-/) runindent += 2
        rest = $0
        sub(/^[[:space:]]*(-[[:space:]]+)?run:[[:space:]]*/, "", rest)
        if (rest ~ /^[|>][-+0-9]*[[:space:]]*(#.*)?$/) inblock = 1
        else if (rest ~ /\$\{\{[[:space:]]*(github\.event\.|github\.head_ref|inputs\.)/) print NR
      }
    }' "$f")
  return "$bad"
}

main() {
  local files=() f rc=0
  if [ "$#" -gt 0 ]; then
    files=("$@")
  else
    for f in "$ROOT"/.github/workflows/*.yml "$ROOT"/.github/workflows/*.yaml; do
      [ -e "$f" ] && files+=("$f")
    done
  fi
  [ "${#files[@]}" -gt 0 ] || { printf 'No workflow files found\n' >&2; return 2; }
  for f in "${files[@]}"; do
    [ -f "$f" ] || { printf '%s: file not found\n' "$f" >&2; return 2; }
  done
  for f in "${files[@]}"; do
    check_file "$f" || rc=1
  done
  return "$rc"
}

main "$@"
