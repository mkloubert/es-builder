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

# App layer, in the chroot: security, image-only part (spec 2026-12-17-update-bundle-design.md 4.3).
# The package (/usr/lib/emulationstation/provision/10-security.sh) has already set owner and mode,
# checked sudoers, enabled ssh/nftables/fail2ban and masked the listening services. This script
#  - removes the SSH host keys (every system makes its own at first boot with ssh-keygen -A),
#  - removes services that listen on the network (avahi, cups, rpcbind, triggerhappy, exim4; the
#    list is purged-packages.list next to this script, step 40 uses it too) with apt-get (the
#    package never calls apt-get), checks that emulationstation-system is still installed, then
#    masks them again (a purge can drop a mask).
# Only 11911 (SSH) and 11944 (web UI) may listen. The smoke test checks this on a real boot.
# Idempotent. PROVISION_ROOT (tests only): path prefix.
set -euo pipefail

log() { printf '[app-10-security] %s\n' "$*" >&2; }

R=${PROVISION_ROOT:-}
PURGE_LIST=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/purged-packages.list
[ -f "$PURGE_LIST" ] || {
  printf '[app-10-security] ERROR: %s is missing\n' "$PURGE_LIST" >&2
  exit 1
}

# No host keys in the image: every system makes its own at first boot (ssh-keygen -A).
rm -f "$R"/etc/ssh/ssh_host_*
log "No SSH host keys in the image"

# installed <package> : the package is installed (not only configuration files left)
installed() {
  dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q '^install ok installed$'
}

purge=()
while read -r p _; do
  case "$p" in '' | '#'*) continue ;; esac
  if installed "$p"; then purge+=("$p"); fi
done <"$PURGE_LIST"
if [ "${#purge[@]}" -gt 0 ]; then
  log "Removing: ${purge[*]}"
  apt-get -y purge "${purge[@]}"
fi
# The purge must not take our package with it (apt removes packages that depend on a purged one).
# shellcheck disable=SC2016  # the ${...} field is for dpkg-query
if [ "$(dpkg-query -W -f='${db:Status-Status}' emulationstation-system 2>/dev/null || true)" != installed ]; then
  printf '[app-10-security] ERROR: emulationstation-system is not installed any more (removed by the purge?)\n' >&2
  exit 1
fi

# shellcheck source=package/usr/lib/emulationstation/provision/10-security.sh
. "$R/usr/lib/emulationstation/provision/10-security.sh"
mask_listeners
