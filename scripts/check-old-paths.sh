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

# Lists files that still name an old image path (one per line) and exits with 1 if there
# are any. Old paths:
#   /usr/local/lib/emulationstation
#   /usr/local/bin/emulationstation-web
# They moved to /usr/lib/emulationstation and /usr/bin/emulationstation-web.
#
# Scope: every file under the repository root except
#   .git, .superpowers, out, secrets, update-keys, node_modules, docs/, CLAUDE*.md,
#   webui/internal/web/static (vendor and generated files) and the allow-list below.
# Allow-list (these files name the old path on purpose):
#   webui/internal/priv/priv.go and its tests (LegacyHelper),
#   package/usr/lib/emulationstation/provision/migrate.sh (migration of old images) and its test
#   (test/bats/migrate.bats),
#   the image check that nothing is left at the old paths (test/lib/static-app.sh) and its test
#   (test/bats/static-app.bats),
#   package/usr/lib/emulationstation/update-install (reads the old firstboot.conf for the first
#   install over SSH) and its test (test/bats/update-install.bats),
#   this script and its test (test/bats/old-paths.bats).
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

PATTERN='/usr/local/(lib/emulationstation|bin/emulationstation-web)'

# allowed <file> : 0 if the file may name an old path
allowed() {
  case "$1" in
    webui/internal/priv/priv.go | webui/internal/priv/priv_test.go | webui/internal/priv/helperpath_test.go) return 0 ;;
    package/usr/lib/emulationstation/provision/migrate.sh | test/bats/migrate.bats) return 0 ;;
    test/lib/static-app.sh | test/bats/static-app.bats) return 0 ;;
    package/usr/lib/emulationstation/update-install | test/bats/update-install.bats) return 0 ;;
    scripts/check-old-paths.sh | test/bats/old-paths.bats) return 0 ;;
  esac
  return 1
}

found=0
while IFS= read -r f; do
  f=${f#./}
  allowed "$f" && continue
  if grep -Eq "$PATTERN" "$f" 2>/dev/null; then
    printf '%s\n' "$f"
    found=1
  fi
done < <(find . \( -path ./.git -o -path ./.superpowers -o -path ./out -o -path ./secrets \
  -o -path ./update-keys -o -path ./docs -o -path ./webui/internal/web/static \
  -o -name node_modules -o -name 'CLAUDE*.md' \) -prune -o -type f -print | LC_ALL=C sort)

exit "$found"
