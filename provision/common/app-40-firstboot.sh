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

# App layer, in the chroot: first boot setup, image-only part (spec
# 2026-12-17-update-bundle-design.md 4.3). The package (provision/40-firstboot.sh) has already set
# up the script, the unit, the boot-dir drop-in and /var/lib/emulationstation-system/firstboot.conf
# (TARGET_KIND, BOOT_DIR) and enabled the unit. This script
#  - rpi4: puts the WIFI_COUNTRY of build.env into firstboot.conf (the first boot script uses it
#    when emulationstation.txt sets a Wi-Fi network without WIFI_COUNTRY); vm: no such line,
#  - copies the template /boot-template/emulationstation.txt.example (from overlay/boot-template) to
#    the boot partition (mounted at /boot/firmware for rpi4, /boot/efi for vm) and removes
#    /boot-template.
# The boot partition is FAT: the template is copied with cat, without chown or chmod.
# Idempotent. Needs CFG_TARGET_KIND (rpi4|vm, set by step 40).
# Test overrides: PROVISION_ROOT, CHOWN, BUILD_ENV, PROVISION_LIB.
set -euo pipefail

log() { printf '[app-40-firstboot] %s\n' "$*" >&2; }
die() {
  printf '[app-40-firstboot] ERROR: %s\n' "$*" >&2
  exit 1
}

R=${PROVISION_ROOT:-}
CHOWN=${CHOWN:-chown}
PROVISION_DIR=${PROVISION_DIR:-/root/provision}
BUILD_ENV=${BUILD_ENV:-$PROVISION_DIR/build.env}
PROVISION_LIB=${PROVISION_LIB:-$PROVISION_DIR/lib}
kind=${CFG_TARGET_KIND:-}
case "$kind" in
  rpi4) boot=/boot/firmware ;;
  vm) boot=/boot/efi ;;
  *) die "CFG_TARGET_KIND must be rpi4 or vm (got '$kind')" ;;
esac

conf=$R/var/lib/emulationstation-system/firstboot.conf
tpl=$R/boot-template/emulationstation.txt.example

if [ ! -f "$conf" ] || [ -L "$conf" ]; then
  die "firstboot.conf is missing: /var/lib/emulationstation-system/firstboot.conf (the package makes it)"
fi
[ -f "$tpl" ] || die "Template is missing: /boot-template/emulationstation.txt.example"
[ -d "$R$boot" ] || die "Boot partition is not mounted: $boot"

# rpi4: the Wi-Fi country of the build. Read in a subshell, so log.sh does not replace this
# script's log/die.
country=""
if [ "$kind" = rpi4 ] && [ -f "$BUILD_ENV" ]; then
  # shellcheck source=/dev/null
  country=$(
    . "$PROVISION_LIB/log.sh"
    . "$PROVISION_LIB/config.sh"
    config_load "$BUILD_ENV" >/dev/null
    printf '%s' "${CFG_WIFI_COUNTRY:-}"
  ) || die "Cannot read $BUILD_ENV"
  [[ $country =~ ^[A-Z]{2}$ ]] || country=""
fi

# firstboot.conf: the other lines stay; the WIFI_COUNTRY line is replaced (or removed when empty)
tmp=$(mktemp "$conf.XXXXXX")
grep -v '^WIFI_COUNTRY=' "$conf" >"$tmp" || true
if [ -n "$country" ]; then printf 'WIFI_COUNTRY=%s\n' "$country" >>"$tmp"; fi
chmod 0644 "$tmp"
"$CHOWN" root:root "$tmp"
mv -f "$tmp" "$conf"
log "firstboot.conf: WIFI_COUNTRY=${country:-(none)}"

cat "$tpl" >"$R$boot/emulationstation.txt.example"
rm -rf "$R/boot-template"
log "Template copied to $boot"
