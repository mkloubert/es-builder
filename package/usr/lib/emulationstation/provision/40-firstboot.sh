#!/bin/bash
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

# Package provisioning: first boot setup.
#  - owner and mode of the script /usr/lib/emulationstation/firstboot (root 0755) and its unit,
#  - the state folder /var/lib/emulationstation-system (root 0755),
#  - firstboot.conf in that folder: the lines TARGET_KIND and BOOT_DIR of this target (rpi4:
#    /boot/firmware, vm: /boot/efi). Each line is replaced in its place or added; other lines (for
#    example WIFI_COUNTRY of the image build) stay. The file is only written when it changes,
#  - the drop-in emulationstation-firstboot.service.d/boot-dir.conf with RequiresMountsFor=<BOOT_DIR>,
#  - enables the unit.
# The example file on the boot partition is made by the image build
# (provision/common/app-40-firstboot.sh). Idempotent.
set -euo pipefail

PV_NAME=40-firstboot
# shellcheck source=package/usr/lib/emulationstation/provision/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# conf_lines <file> <KEY=VALUE>... : prints <file> with the line of each KEY replaced in its place
# (only the first one; more lines of that KEY are dropped), and the missing keys added at the end.
# A missing file counts as empty.
conf_lines() {
  local file=$1 line k i
  shift
  local -a kvs=("$@") seen=()
  if [ -f "$file" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      k=${line%%=*}
      for i in "${!kvs[@]}"; do
        if [ "$line" != "$k" ] && [ "$k" = "${kvs[$i]%%=*}" ]; then
          [ -n "${seen[$i]:-}" ] || printf '%s\n' "${kvs[$i]}"
          seen[i]=1
          continue 2
        fi
      done
      printf '%s\n' "$line"
    done <"$file"
  fi
  for i in "${!kvs[@]}"; do
    [ -n "${seen[$i]:-}" ] || printf '%s\n' "${kvs[$i]}"
  done
}

pv_target
case "$PV_KIND" in
  rpi4) boot=/boot/firmware ;;
  *) boot=/boot/efi ;;
esac

pv_set_file 0755 /usr/lib/emulationstation/firstboot
pv_set_file 0644 /lib/systemd/system/emulationstation-firstboot.service

state=$R/var/lib/emulationstation-system
mkdir -p "$state"
"$CHOWN" root:root "$state"
chmod 0755 "$state"
[ ! -L "$state/firstboot.conf" ] || pv_die "firstboot.conf is a symlink"
conf_lines "$state/firstboot.conf" "TARGET_KIND=$PV_KIND" "BOOT_DIR=$boot" |
  pv_write_if_changed "$state/firstboot.conf" 0644

dropin=$R/etc/systemd/system/emulationstation-firstboot.service.d
mkdir -p "$dropin"
printf '[Unit]\nRequiresMountsFor=%s\n' "$boot" | pv_write_if_changed "$dropin/boot-dir.conf" 0644

systemctl enable emulationstation-firstboot.service
pv_log "emulationstation-firstboot.service enabled ($PV_KIND, $boot)"
