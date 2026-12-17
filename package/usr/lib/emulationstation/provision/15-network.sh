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

# Package provisioning: network. Owner and mode of the shared Wi-Fi helper
# /usr/lib/emulationstation/nmwifi.sh (root 0644; the first boot script and the image build source
# it) and of the NetworkManager drop-in.
# Wi-Fi and hotspot profiles, the Wi-Fi country and the Wi-Fi radio state are device data: the image
# build writes them (provision/common/app-15-network.sh), an update never changes them. Idempotent.
set -euo pipefail

PV_NAME=15-network
# shellcheck source=package/usr/lib/emulationstation/provision/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

pv_set_file 0644 /usr/lib/emulationstation/nmwifi.sh
pv_set_file 0644 /etc/NetworkManager/conf.d/emulationstation.conf
