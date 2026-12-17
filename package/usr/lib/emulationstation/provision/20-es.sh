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

# Package provisioning: EmulationStation session.
#  - owner and mode of the session wrapper es-session, the tmpfiles.d file and the tty1 autologin
#    drop-in,
#  - RetroPie's autostart.sh: when it is in one of our two forms (start es-session, or the hint
#    "autostart is off"), it is written again in the same form with the current content. The
#    choice yes/no is device data (build.conf ES_AUTOSTART, made by the image build in
#    provision/common/app-20-es.sh), so a missing file is not made, and a file changed by hand stays.
#    The folder belongs to the web user: on a live system the file is read and written as that user.
# Idempotent. When sourced, only the functions load (the image build uses write_autostart).
set -euo pipefail

PV_NAME=20-es
# shellcheck source=package/usr/lib/emulationstation/provision/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SESSION=/usr/lib/emulationstation/es-session
PV_AUTOSTART=/opt/retropie/configs/all/autostart.sh
PV_AUTOSTART_OFF='# EmulationStation autostart is off (build.conf ES_AUTOSTART=no).'

# write_autostart <file> <yes|no> : RetroPie's autostart.sh (run with bash on tty1 at login).
# yes: start es-session; no: print a hint only. Temp file + rename, mode 0644.
write_autostart() {
  local file=$1 mode=$2 tmp
  case "$mode" in
    yes | no) ;;
    *) pv_die "ES_AUTOSTART must be yes or no (found: $mode)" ;;
  esac
  tmp=$(mktemp "$file.XXXXXX")
  if [ "$mode" = yes ]; then
    printf 'exec %s\n' "$SESSION" >"$tmp"
  else
    printf '%s\n' "$PV_AUTOSTART_OFF" \
      'echo "EmulationStation autostart is off. To start it, type:"' \
      "echo \"  exec $SESSION\"" >"$tmp"
  fi
  chmod 0644 "$tmp"
  mv -f "$tmp" "$file"
}

# autostart_form <file> : prints yes or no when <file> is in one of the forms of write_autostart
# (any path of es-session, also an old one); fails for any other content
autostart_form() {
  local file=$1 lines=() line
  while IFS= read -r line || [ -n "$line" ]; do lines+=("$line"); done <"$file"
  if [ "${#lines[@]}" -eq 1 ] && [[ ${lines[0]} =~ ^exec\ /[A-Za-z0-9/._-]*/es-session$ ]]; then
    echo yes
  elif [ "${#lines[@]}" -eq 3 ] && [ "${lines[0]}" = "$PV_AUTOSTART_OFF" ] &&
    [[ ${lines[1]} == echo\ * ]] && [[ ${lines[2]} =~ ^echo\ \"\ \ exec\ /[A-Za-z0-9/._-]*/es-session\"$ ]]; then
    echo no
  else
    return 1
  fi
}

# refresh_autostart : writes autostart.sh again in its form, only when the content is not current.
# The folder belongs to the web user, so the file is read and written with pv_as_user/pv_user_write
# (live: as the web user, spec 4.3 rule 5). A symlink or a file with more than one link stays.
refresh_autostart() {
  local f=$R$PV_AUTOSTART form tmp
  if [ ! -e "$f" ] && [ ! -L "$f" ]; then
    pv_log "No autostart.sh: left to the image build"
    return 0
  fi
  if ! pv_user_file_ok "$f"; then
    pv_log "WARNING: autostart.sh is not a plain file (link?): it stays as it is"
    return 0
  fi
  pv_tmpdir
  tmp=$PV_TMP/autostart
  mkdir -p "$tmp"
  if ! pv_user_read "$f" "$tmp/cur"; then
    pv_log "WARNING: cannot read autostart.sh (not readable, too big or too slow): it stays as it is"
    return 0
  fi
  if ! form=$(autostart_form "$tmp/cur"); then
    pv_log "autostart.sh was changed by hand: it stays as it is"
    return 0
  fi
  write_autostart "$tmp/new" "$form"
  if ! cmp -s "$tmp/new" "$tmp/cur"; then
    pv_user_write "$f" 0644 <"$tmp/new"
    pv_log "autostart.sh written again (autostart $form)"
  fi
}

es_main() {
  pv_set_file 0644 /etc/tmpfiles.d/emulationstation.conf
  pv_set_file 0644 /etc/systemd/system/getty@tty1.service.d/autologin.conf
  pv_set_file 0755 "$SESSION"
  refresh_autostart
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  es_main "$@"
fi
