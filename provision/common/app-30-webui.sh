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

# App layer, in the chroot: web service, image-only part (spec 2026-12-17-update-bundle-design.md
# 4.3). Step 40 has already installed the TLS files (server.key, server.crt) in
# /etc/emulationstation-web/tls and the package with /usr/bin/emulationstation-web, and the package
# (provision/30-webui.sh) has set owner and mode of the binary and the unit and enabled the
# service. This script writes the device data:
#  - web.conf (emulationstation, 0600): WEB_USER and WEB_PASSWORD_HASH from "emulationstation-web
#    credentials" (the password goes through stdin, never as argument or environment), then the
#    ScreenScraper values, SOURCE_URL and UI_DIR. The work image is always a fresh copy of the base
#    layer, which has no web.conf, so the file is only made when it is missing (spec 4.3).
#    The Go defaults are already right for the image (TLS paths, HOME_DIR, ES_SYSTEMS_CFG, LISTEN),
#    and "credentials" writes all keys, so nothing else is set.
#  - update: web.conf gets UPDATE_URL. The signers file is device data, not a web.conf key.
#    The signers file comes from $PROVISION_DIR/update-files/signers (only when UPDATE_SIGNERS is
#    set) and goes to /etc/emulationstation-system/signers/device (root 0644, folder 0755). The old
#    SSH deploy key and known_hosts are not installed any more.
#  - /home/emulationstation/webui-custom: a copy of webui-custom/ from the provision folder (the
#    old content is removed), owned by emulationstation, folders 0755, files 0644,
#  - owner and mode of the web files: /etc/emulationstation-web and tls/ (emulationstation, 0750),
#    server.key (0600), server.crt (0644). The package does this too when it sees the image build
#    (provision/30-webui.sh); this script does it again, so the image is right even when the
#    package took the chroot for a live system (fail closed).
# jq and the other tools come with the bundle (dependencies of the package).
# The ScreenScraper password is stored as plain text in web.conf (file mode 0600; Plan 1 design).
# Idempotent. Test overrides: PROVISION_ROOT (path prefix), PROVISION_DIR, BUILD_ENV, PROVISION_LIB,
# WEB_BIN.
set -euo pipefail

PROVISION_DIR=${PROVISION_DIR:-/root/provision}
BUILD_ENV=${BUILD_ENV:-$PROVISION_DIR/build.env}
PROVISION_LIB=${PROVISION_LIB:-$PROVISION_DIR/lib}
# shellcheck source=builder/lib/log.sh
. "$PROVISION_LIB/log.sh"
# shellcheck source=builder/lib/config.sh
. "$PROVISION_LIB/config.sh"
# shellcheck source=builder/lib/webconf.sh
. "$PROVISION_LIB/webconf.sh"
config_load "$BUILD_ENV"

log() { printf '[app-30-webui] %s\n' "$*" >&2; }
die() {
  printf '[app-30-webui] ERROR: %s\n' "$*" >&2
  exit 1
}

R=${PROVISION_ROOT:-}
U=emulationstation
BIN=${WEB_BIN:-/usr/bin/emulationstation-web}
D=/etc/emulationstation-web
CONF=$R$D/web.conf
UI=/home/$U/webui-custom

[ -x "$R$BIN" ] || die "Web binary is missing: $BIN (step 40 installs it)"
[ -f "$R$D/tls/server.key" ] || die "TLS key is missing in $D/tls (step 40 installs it)"
[ -f "$R$D/tls/server.crt" ] || die "TLS certificate is missing in $D/tls (step 40 installs it)"

web_user=$CFG_WEB_USER
web_pw=$CFG_WEB_PASSWORD
[ -n "$web_user" ] || die "WEB_USER is empty"
[ -n "$web_pw" ] || die "WEB_PASSWORD is empty"
case "$web_pw$web_user" in
  *$'\n'* | *$'\r'*) die "Web user and password must not contain a line break" ;;
esac

# --- Owner and mode of the web files (ruling R10) ------------------------------------
# Root work in the image chroot only: nobody uses the image yet. The paths come from step 40, not
# from a user, and must be real folders and files (no symlinks).
for p in "$D" "$D/tls" "$D/tls/server.key" "$D/tls/server.crt"; do
  [ ! -L "$R$p" ] || die "$p must not be a symlink"
done
chown "$U:$U" "$R$D" "$R$D/tls" "$R$D/tls/server.key" "$R$D/tls/server.crt"
chmod 0750 "$R$D" "$R$D/tls"
chmod 0600 "$R$D/tls/server.key"
chmod 0644 "$R$D/tls/server.crt"

# --- web.conf --------------------------------------------------------------------
rm -f "$CONF"
# The binary path is taken inside the chroot. With PROVISION_ROOT (tests) the binary is run directly.
if [ -n "$R" ]; then
  run_bin=("$R$BIN")
else
  run_bin=("$BIN")
fi
printf '%s\n' "$web_pw" | "${run_bin[@]}" credentials --config "$CONF" --user "$web_user" --password-stdin ||
  die "'emulationstation-web credentials' failed (does the binary run? the arm64 binary needs binfmt on an amd64 host)"
[ -f "$CONF" ] || die "credentials did not create $CONF"
# Belt and braces: the file is already 0600, but the owner would be root.
chown "$U:$U" "$CONF"
chmod 0600 "$CONF"

sc_user=$CFG_SCREENSCRAPER_USER
sc_pw=$CFG_SCREENSCRAPER_PASSWORD
if [ -n "$sc_user" ]; then webconf_set "$CONF" SCREENSCRAPER_USER "$sc_user"; fi
if [ -n "$sc_pw" ]; then webconf_set "$CONF" SCREENSCRAPER_PASSWORD "$sc_pw"; fi
# Always written; an empty value means no source link in the footer (AGPL section 13).
webconf_set "$CONF" SOURCE_URL "$CFG_SOURCE_URL"
webconf_set "$CONF" UI_DIR "$UI"

# --- Update (URL and the device signers file) ----------------------------------------
# The device signers file (build.conf UPDATE_SIGNERS) is device data: it is not part of the
# package. The root helper reads it from $SIGNERS (the web UI does not need it).
UF=$PROVISION_DIR/update-files
SIGNERS_DIR=/etc/emulationstation-system/signers
SIGNERS=$SIGNERS_DIR/device
if [ -f "$UF/signers" ]; then
  mkdir -p "$R$SIGNERS_DIR"
  chown root:root "$R$SIGNERS_DIR"
  chmod 0755 "$R$SIGNERS_DIR"
  install -m 0644 "$UF/signers" "$R$SIGNERS"
  chown root:root "$R$SIGNERS"
fi
webconf_set "$CONF" UPDATE_URL "$CFG_UPDATE_URL"
chown "$U:$U" "$CONF"
chmod 0600 "$CONF"
webconf_hash_ok "$CONF" || die "WEB_PASSWORD_HASH in web.conf is not a bcrypt hash"
webconf_no_plain_password "$CONF" "$web_pw" || die "The web password is in web.conf as plain text"
log "web.conf written for user $web_user"

# --- Custom web UI files ----------------------------------------------------------
# The folder matches webui-custom/ of the repository after each build; it is owned by the user,
# so the owner can change the files over SSH (the System page reloads the templates).
rm -rf -- "$R$UI"
mkdir -p "$R$UI"
if [ -d "$PROVISION_DIR/webui-custom" ]; then
  cp -R -- "$PROVISION_DIR/webui-custom/." "$R$UI/"
fi
chown -R "$U:$U" "$R$UI"
find "$R$UI" -type d -exec chmod 0755 {} +
find "$R$UI" -type f -exec chmod 0644 {} +
log "custom web UI folder $UI ready ($(find "$R$UI" -type f | wc -l) files)"
