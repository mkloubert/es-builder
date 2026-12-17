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

# Package provisioning: web service.
#  - owner and mode of the web binary (root 0755) and of the unit (root 0644); enables the unit,
#  - mode of the existing web files (ruling R10): /etc/emulationstation-web and tls/ 0750,
#    server.key 0600, server.crt 0644, web.conf 0600. The folder belongs to the web user, so on a
#    live system this runs as that user (spec 4.3 rule 5); only in the image chroot does root also
#    give the files to the user (chown -h). Symlinks and files with more than one link are skipped,
#  - web.conf: a missing key from WEBCONF_DEFAULTS is added with its default (temp file + rename,
#    mode and owner kept). Values that are there are never changed, and no web.conf is made: the
#    image build makes it (provision/common/app-30-webui.sh), with the password hash from build.conf.
# Idempotent.
set -euo pipefail

PV_NAME=30-webui
# shellcheck source=package/usr/lib/emulationstation/provision/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

D=/etc/emulationstation-web
# Keys with their defaults. Each default must equal the Go default (webui/internal/config), so
# adding the key never changes what the service does; the line only makes the value visible.
WEBCONF_DEFAULTS=(
  "SOURCE_URL=https://github.com/mkloubert/es-builder"
)

# webconf_has_key <file> <KEY> : the file has a line for KEY (also with an empty value)
webconf_has_key() {
  local line k
  while IFS= read -r line || [ -n "$line" ]; do
    k=${line%%=*}
    k=${k#"${k%%[![:space:]]*}"}
    k=${k%"${k##*[![:space:]]}"}
    [ "$line" = "${line#*=}" ] && continue
    [ "$k" != "$2" ] || return 0
  done <"$1"
  return 1
}

# webconf_add_missing <file> : appends each key of WEBCONF_DEFAULTS that the file does not have.
# The folder belongs to the web user: the file is read with pv_as_user and written with
# pv_user_write (live: as the web user; temp file + rename; mode 0600, the mode web.conf must have;
# the owner stays the web user). A symlink or a file with more than one link stays.
webconf_add_missing() {
  local file=$1 kv add=() tmp
  if [ ! -e "$file" ] && [ ! -L "$file" ]; then
    return 0
  fi
  if ! pv_user_file_ok "$file"; then
    pv_log "WARNING: web.conf is not a plain file (link?): it stays as it is"
    return 0
  fi
  pv_tmpdir
  tmp=$PV_TMP/webconf
  mkdir -p "$tmp"
  if ! pv_user_read "$file" "$tmp/cur"; then
    pv_log "WARNING: cannot read web.conf (not readable, too big or too slow): it stays as it is"
    return 0
  fi
  for kv in "${WEBCONF_DEFAULTS[@]}"; do
    webconf_has_key "$tmp/cur" "${kv%%=*}" || add+=("$kv")
  done
  [ "${#add[@]}" -gt 0 ] || return 0
  cp "$tmp/cur" "$tmp/new"
  if [ -s "$tmp/cur" ] && [ -n "$(tail -c 1 "$tmp/cur")" ]; then printf '\n' >>"$tmp/new"; fi
  printf '%s\n' "${add[@]}" >>"$tmp/new"
  pv_user_write "$file" 0600 <"$tmp/new"
  pv_log "web.conf: added ${add[*]%%=*}"
}

webui_main() {
  pv_set_file 0755 /usr/bin/emulationstation-web
  pv_set_file 0644 /lib/systemd/system/emulationstation-web.service
  # The folder belongs to the web user: spec 4.3 rule 5 (pv_user_chmod, pv_user_write). The files
  # inside are only changed when the folders are real folders, not symlinks.
  pv_user_chmod 0750 "$D"
  if [ -d "$R$D" ] && [ ! -L "$R$D" ]; then
    pv_user_chmod 0600 "$D/web.conf"
    webconf_add_missing "$R$D/web.conf"
    pv_user_chmod 0750 "$D/tls"
    if [ -d "$R$D/tls" ] && [ ! -L "$R$D/tls" ]; then
      pv_user_chmod 0600 "$D/tls/server.key"
      pv_user_chmod 0644 "$D/tls/server.crt"
    fi
  fi
  systemctl enable emulationstation-web.service
  pv_log "emulationstation-web.service enabled"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  webui_main "$@"
fi
