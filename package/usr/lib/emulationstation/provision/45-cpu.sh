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

# Package provisioning, Raspberry Pi 4: enables emulationstation-cpu.service, which applies the
# saved top CPU speed at boot (priv cpu-apply; spec 2026-10-31-cpu-limit-design.md 3.2). The VM
# images do not enable it. Idempotent.
set -euo pipefail

PV_NAME=45-cpu
# shellcheck source=package/usr/lib/emulationstation/provision/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

pv_target
[ "$PV_KIND" = rpi4 ] || exit 0
pv_set_file 0644 /lib/systemd/system/emulationstation-cpu.service
systemctl enable emulationstation-cpu.service
pv_log "emulationstation-cpu.service enabled"
