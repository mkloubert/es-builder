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

# Package provisioning: runs the NN-*.sh scripts of this folder in order (spec
# 2026-12-17-update-bundle-design.md 4.3), then reloads the services on a live system.
# postinst configure starts it with PROVISION_ROOT empty; the image build starts it in the chroot.
# Environment: EMUSTATION_TARGET (rpi4|vm-amd64|vm-arm64, required), PKG_PREV_VERSION (the old
# package version, empty on the first install), PROVISION_ROOT (path prefix, tests only).
# Stops at the first script that fails (exit code 1).
set -euo pipefail

PV_NAME=provision
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=package/usr/lib/emulationstation/provision/lib.sh
. "$DIR/lib.sh"

pv_target
export EMUSTATION_TARGET PKG_PREV_VERSION=${PKG_PREV_VERSION:-}
shopt -s nullglob
for s in "$DIR"/[0-9][0-9]-*.sh; do
  bash "$s" || pv_die "Script failed: ${s##*/}"
done
shopt -u nullglob
pv_reload_services
pv_log "Package provisioning done ($PV_TARGET${PKG_PREV_VERSION:+, update from $PKG_PREV_VERSION})"
