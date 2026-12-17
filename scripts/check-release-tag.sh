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

# Release checks for the GitHub workflow. Usage:
#   check-release-tag.sh tag <repo> <ref-name>   the tag is webui-vX.Y.Z (strict), points at HEAD,
#                                                and is the version the build will use
#   check-release-tag.sh files <dir> <version>   <dir> has exactly the three bundles of <version>
#   check-release-tag.sh keys                    package/update-signers has a public key line
#   check-release-tag.sh signed <dir>            every <dir>/*.esu is a good bundle that is signed
#                                                by a key of package/update-signers
# Exit 0 ok, 2 refused (with a message).
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=builder/lib/package.sh
. "$ROOT/builder/lib/package.sh"

# check_tag <repo> <ref-name> : see above
check_tag() {
  local repo=${1:-} ref=${2:-} ver
  local re='^webui-v(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$'
  [ -n "$repo" ] || return 2
  if ! [[ $ref =~ $re ]]; then
    log_error "The tag '$ref' is not webui-vX.Y.Z (numbers only, no leading zero, no suffix)."
    return 2
  fi
  if ! git -c safe.directory="$repo" -C "$repo" tag --points-at HEAD 2>/dev/null | grep -qxF "$ref"; then
    log_error "The tag '$ref' does not point at the checked out commit (HEAD)."
    return 2
  fi
  ver=$(pkg_version_base "$repo")
  if [ "$ver" != "${ref#webui-v}" ]; then
    log_error "The tag is ${ref#webui-v}, but the build version is $ver (a higher webui-v tag is reachable from this commit)."
    return 2
  fi
}

# check_files <dir> <version> : see above
check_files() {
  local dir=${1:-} ver=${2:-} f t want have
  [ -d "$dir" ] && [ -n "$ver" ] || return 2
  want=$(for t in rpi4 vm-amd64 vm-arm64; do printf 'emustation-%s-%s.esu\n' "$t" "$ver"; done | LC_ALL=C sort)
  have=$(for f in "$dir"/*.esu; do [ -e "$f" ] && basename "$f"; done | LC_ALL=C sort) || true
  if [ "$have" != "$want" ]; then
    log_error "The bundles in $dir are not exactly: $(printf '%s' "$want" | tr '\n' ' ')"
    return 2
  fi
}

# SIGNERS_FILE is package/update-signers (SIGNERS_FILE in the environment overrides it for tests)
SIGNERS_FILE=${SIGNERS_FILE:-$ROOT/package/update-signers}

# check_keys : package/update-signers has at least one line that is not empty or a comment
check_keys() {
  if ! grep -qv -e '^[[:space:]]*$' -e '^[[:space:]]*#' -- "$SIGNERS_FILE" 2>/dev/null; then
    log_error "Add the public release key to package/update-signers first."
    return 2
  fi
}

# check_signed <dir> : see above (list, unpack, manifest, signature with the signers file)
check_signed() {
  local dir=${1:-} f work n=0 rc=0
  [ -d "$dir" ] || return 2
  check_keys || return 2
  # shellcheck source=package/usr/lib/emulationstation/esu.sh
  . "$ROOT/package/usr/lib/emulationstation/esu.sh"
  for f in "$dir"/*.esu; do
    [ -e "$f" ] || continue
    n=$((n + 1))
    work=$(mktemp -d) || return 2
    chmod 0700 "$work"
    if esu_list "$f" && esu_extract "$f" "$work" && esu_check_manifest "$work" &&
      esu_verify_sig "$work" "$SIGNERS_FILE"; then
      log_info "signature ok: $(basename "$f")"
    else
      log_error "The bundle $(basename "$f") is not a good bundle signed by a key in package/update-signers."
      rc=2
    fi
    rm -rf -- "$work"
  done
  if [ "$n" -eq 0 ]; then
    log_error "No bundle (*.esu) in $dir."
    return 2
  fi
  return "$rc"
}

main() {
  case "${1:-}" in
    tag) check_tag "${2:-}" "${3:-}" ;;
    files) check_files "${2:-}" "${3:-}" ;;
    keys) check_keys ;;
    signed) check_signed "${2:-}" ;;
    *)
      log_error "Usage: check-release-tag.sh tag <repo> <ref-name> | files <dir> <version> | keys | signed <dir>"
      return 2
      ;;
  esac
}

main "$@"
