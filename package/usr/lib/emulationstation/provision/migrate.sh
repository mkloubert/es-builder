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

# Migration of an image from before the package (spec 2026-12-17-update-bundle-design.md 4.10).
# postinst configure runs it on the first install (no old version), before run.sh. It does nothing
# when /usr/local/lib/emulationstation is missing (a new image, or the migration is done). Steps:
#  1. old units /etc/systemd/system/emulationstation-{web,firstboot,cpu}.service and their *.wants/
#     links are removed, daemon-reload (live system only), the units that were enabled are enabled
#     again (now from /lib/systemd/system),
#  2. firstboot.conf and build-report.txt move to /var/lib/emulationstation-system/ (only when the
#     new file is missing),
#  3. the old signers file /etc/emulationstation-web/update-signers is copied to
#     /etc/emulationstation-system/signers/device (only when that file is missing, and only a file
#     that root made and that has only signer lines). The old file stays: the old
#     web UI (before the bundle update) reads it.
#  4. the old deploy key /home/emulationstation/.ssh/webui-update (+ -known_hosts) and the git update
#     work folders /var/lib/emulationstation-web/update/work.* are removed,
#  5. /usr/local/bin/emulationstation-web and our old files in /usr/local/lib/emulationstation are
#     removed (last, so a failed run starts again). Other files there stay, with a warning.
# Never touches other device data. Running it twice changes nothing.
# Spec 4.3 rule 5: in folders of the web user (/home/emulationstation, /etc/emulationstation-web,
# /var/lib/emulationstation-web) root does not remove or write files: rm runs as the web user. The
# old signers file is read by root with O_NOFOLLOW and O_NONBLOCK, and only when the opened file
# belongs to root (a file of the web user must not become a trusted key of the device).
# Environment: PROVISION_ROOT (path prefix, tests only). Test override, only honoured when not run
# as root: PV_TEST_ROOT_UID (the owner uid that counts as root), PV_TEST_SIGNERS_UID (the same, only
# for the old signers file). See lib.sh for the others.
set -euo pipefail

PV_NAME=migrate
# shellcheck source=package/usr/lib/emulationstation/provision/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

MG_ROOT_UID=0
MG_SIGNERS_UID=0
if [ "$PV_ROOT_RUN" = no ]; then
  MG_ROOT_UID=${PV_TEST_ROOT_UID:-0}
  MG_SIGNERS_UID=${PV_TEST_SIGNERS_UID:-$MG_ROOT_UID}
fi
OLD_LIB=/usr/local/lib/emulationstation
# our files in the old folder (the old overlay and the two device files)
OLD_LIB_FILES="es-session firstboot nmwifi.sh priv webui-install wifi-apply firstboot.conf build-report.txt"
STATE=/var/lib/emulationstation-system
SIGNERS_DIR=/etc/emulationstation-system/signers
OLD_SIGNERS=/etc/emulationstation-web/update-signers
UNITS="web firstboot cpu"

# mg_root_dir <path> : <path> is a folder (not a symlink) that belongs to root
mg_root_dir() {
  [ -d "$R$1" ] && [ ! -L "$R$1" ] && [ "$(stat -c %u -- "$R$1")" = "$MG_ROOT_UID" ]
}

# mg_state_dir : makes /var/lib/emulationstation-system (root 0755) when it is missing; fails when it
# is not a root folder
mg_state_dir() {
  if [ ! -e "$R$STATE" ] && [ ! -L "$R$STATE" ]; then
    install -d -m 0755 "$R$STATE"
    "$CHOWN" root:root "$R$STATE"
  fi
  mg_root_dir "$STATE"
}

# mg_units : step 1 (old units and their enable links)
mg_units() {
  local u name old link target enabled=""
  shopt -s nullglob
  for u in $UNITS; do
    name=emulationstation-$u.service
    old=/etc/systemd/system/$name
    for link in "$R"/etc/systemd/system/*.wants/"$name"; do
      [ -L "$link" ] || continue
      target=$(readlink -- "$link")
      case "$target" in
        "$old" | "../$name")
          rm -f -- "$link"
          case " $enabled " in *" $u "*) ;; *) enabled="$enabled $u" ;; esac
          pv_log "Old enable link removed: ${link#"$R"}"
          ;;
      esac
    done
    if [ -L "$R$old" ]; then
      pv_log "WARNING: $old is a symlink (masked?), left as it is"
    elif [ -f "$R$old" ]; then
      rm -f -- "$R$old"
      pv_log "Old unit removed: $old"
    fi
  done
  shopt -u nullglob
  if pv_live && pv_systemd_running; then
    systemctl daemon-reload
  fi
  for u in $enabled; do
    name=emulationstation-$u.service
    if [ -L "$R/etc/systemd/system/$name" ]; then
      continue
    fi
    systemctl enable "$name"
    pv_log "$name enabled again"
  done
}

# mg_move_state <name> : step 2 for one file: moves $OLD_LIB/<name> to $STATE/<name> when the new
# file is missing. A symlink or other non-regular file is not moved.
mg_move_state() {
  local src=$R$OLD_LIB/$1 dst=$R$STATE/$1
  [ -e "$src" ] || [ -L "$src" ] || return 0
  if [ -L "$src" ] || [ ! -f "$src" ]; then
    pv_log "WARNING: $OLD_LIB/$1 is not a regular file, not moved"
    return 0
  fi
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    pv_log "$STATE/$1 exists already, the old copy is not moved"
    return 0
  fi
  mg_state_dir || pv_die "$STATE is not a folder of root"
  mv -fT -- "$src" "$dst"
  "$CHOWN" root:root "$dst"
  chmod 0644 "$dst"
  pv_log "Moved: $OLD_LIB/$1 -> $STATE/$1"
}

# mg_read_root_file <path> <dst> : copies the file <path> to <dst> when the opened file is a regular
# file of root with one link and at most PV_READ_MAX bytes. Opened with O_NOFOLLOW (a symlink is
# refused) and O_NONBLOCK (a FIFO cannot hang), with a time limit. Fails otherwise.
mg_read_root_file() {
  # shellcheck disable=SC2016  # perl code, not shell
  timeout "$PV_READ_SECONDS" perl -e '
    use strict; use Fcntl;
    my ($p, $max, $uid) = @ARGV;
    sysopen(my $f, $p, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY) or exit 3;
    my @s = stat($f) or exit 3;
    exit 4 unless -f _ && $s[4] == $uid && $s[3] == 1 && $s[7] <= $max;
    my $d = "";
    while (1) {
      my $n = sysread($f, my $b, 65536);
      exit 3 unless defined $n;
      last if $n == 0;
      $d .= $b;
      exit 4 if length($d) > $max;
    }
    print $d;
  ' "$1" "$PV_READ_MAX" "$MG_SIGNERS_UID" >"$2"
}

# mg_signers_ok <file> : the file has only signer lines (allowed_signers format: "principal
# [options] keytype base64 [comment]"), comment lines and blank lines, only printable ASCII and tabs,
# and at least one key line
mg_signers_ok() {
  local line keys=0
  local re='^[^[:space:]#][^[:space:]]*[[:space:]]+([^[:space:]]+[[:space:]]+)?(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)[[:space:]]+[A-Za-z0-9+/]+={0,2}([[:space:]].*)?$'
  [ "$(LC_ALL=C tr -d '\t\n -~' <"$1" | wc -c)" = 0 ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line#"${line%%[![:space:]]*}"}
    case $line in '' | '#'*) continue ;; esac
    [[ $line =~ $re ]] || return 1
    keys=$((keys + 1))
  done <"$1"
  [ "$keys" -gt 0 ]
}

# mg_signers : step 3 (old signers file -> signers/device, see the header)
mg_signers() {
  local dst=$R$SIGNERS_DIR/device tmp
  [ -e "$R$OLD_SIGNERS" ] || [ -L "$R$OLD_SIGNERS" ] || return 0
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    pv_log "$SIGNERS_DIR/device exists already, the old signers file is not copied"
    return 0
  fi
  pv_tmpdir
  if ! mg_read_root_file "$R$OLD_SIGNERS" "$PV_TMP/signers"; then
    pv_log "WARNING: $OLD_SIGNERS is not a regular file of root, not copied"
    return 0
  fi
  if ! mg_signers_ok "$PV_TMP/signers"; then
    pv_log "WARNING: $OLD_SIGNERS has lines that are not signer lines, not copied"
    return 0
  fi
  if [ ! -e "$R$SIGNERS_DIR" ] && [ ! -L "$R$SIGNERS_DIR" ]; then
    install -d -m 0755 "$R$SIGNERS_DIR"
    "$CHOWN" root:root "$R$SIGNERS_DIR"
  fi
  mg_root_dir "$SIGNERS_DIR" || pv_die "$SIGNERS_DIR is not a folder of root"
  tmp=$(mktemp "$dst.XXXXXX")
  cat -- "$PV_TMP/signers" >"$tmp"
  chmod 0644 "$tmp"
  "$CHOWN" root:root "$tmp"
  mv -fT -- "$tmp" "$dst"
  pv_log "Signers copied: $OLD_SIGNERS -> $SIGNERS_DIR/device"
}

# mg_user_rm <path>... : removes paths in folders of the web user, as the web user (rm -rf). A
# failure is a warning.
mg_user_rm() {
  pv_as_user rm -rf -- "$@" || pv_log "WARNING: could not remove: ${*#"$R"}"
}

# mg_user_files : step 4 (old deploy key and git update work folders)
mg_user_files() {
  local f
  local -a work
  for f in /home/emulationstation/.ssh/webui-update /home/emulationstation/.ssh/webui-update-known_hosts; do
    if [ -e "$R$f" ] || [ -L "$R$f" ]; then
      mg_user_rm "$R$f"
      pv_log "Old deploy key file removed: $f"
    fi
  done
  shopt -s nullglob
  work=("$R"/var/lib/emulationstation-web/update/work.*)
  shopt -u nullglob
  if [ "${#work[@]}" -gt 0 ]; then
    mg_user_rm "${work[@]}"
    pv_log "Old update work folders removed: ${#work[@]}"
  fi
}

# mg_old_files : step 5 (old web binary and our files in the old folder)
mg_old_files() {
  local f name left
  f=$R/usr/local/bin/emulationstation-web
  if [ -L "$f" ] || [ -f "$f" ]; then
    rm -f -- "$f"
    pv_log "Old web binary removed: /usr/local/bin/emulationstation-web"
  fi
  for name in $OLD_LIB_FILES; do
    f=$R$OLD_LIB/$name
    if [ -L "$f" ] || [ -f "$f" ]; then
      rm -f -- "$f"
    fi
  done
  if rmdir -- "$R$OLD_LIB" 2>/dev/null; then
    pv_log "Old folder removed: $OLD_LIB"
  else
    left=$(find "$R$OLD_LIB" -mindepth 1 -maxdepth 1 -printf '%f ')
    pv_log "WARNING: $OLD_LIB has other files, left as they are: $left"
  fi
}

if [ ! -e "$R$OLD_LIB" ] && [ ! -L "$R$OLD_LIB" ]; then
  exit 0
fi
if ! mg_root_dir "$OLD_LIB"; then
  pv_log "WARNING: $OLD_LIB is not a folder of root, no migration"
  exit 0
fi
pv_log "Image from before the package: moving to the new paths"
mg_units
mg_move_state firstboot.conf
mg_move_state build-report.txt
mg_signers
mg_user_files
mg_old_files
pv_log "Migration done"
