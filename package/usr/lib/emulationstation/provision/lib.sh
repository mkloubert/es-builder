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

# Shared helpers of the package provisioning scripts (sourced by run.sh and the NN-*.sh scripts,
# never run). Spec 2026-12-17-update-bundle-design.md 4.3. The scripts run from postinst on a live
# system and in the image chroot. They never write device data and never call apt-get.
# Environment: PROVISION_ROOT (path prefix, empty = this system), EMUSTATION_TARGET
# (rpi4|vm-amd64|vm-arm64), PKG_PREV_VERSION (the old package version, empty on the first install),
# PV_NAME (log prefix, set by the script).
# Spec 4.3 rule 5: on a live system root never writes, chmods or chowns inside a folder of the web
# user; that work runs as the web user (pv_as_user, pv_user_write, pv_user_chmod).
# Live or image build (fail closed): the image build is only seen when it is detected positively:
# PV_CHROOT=1 (for a run of run.sh by hand in a chroot; postinst removes it, so on a device it is
# never set) or "systemd-detect-virt --chroot" is true. Step 40 installs the package with dpkg in
# the image chroot, so there the image build is seen through systemd-detect-virt (/proc/1/root of
# the builder container is not the chroot root). Everything else counts as a live system; the
# image-only app-30-webui.sh then still gives the web files to the web user.
# Test overrides, only honoured when not run as root (postinst also removes them): CHOWN, RUNUSER
# (a runuser stub), PV_TEST_LIVE=1 (act as a live system; without it a test with a PROVISION_ROOT
# acts as the image build), PV_DETECT_VIRT (a systemd-detect-virt stub), PV_SYSTEMD_DIR (instead of
# /run/systemd/system).
set -euo pipefail

R=${PROVISION_ROOT:-}
PV_CHROOT=${PV_CHROOT:-}
if [ "$(id -u)" -ne 0 ]; then
  PV_ROOT_RUN=no
  CHOWN=${CHOWN:-chown}
  PV_RUNUSER=${RUNUSER:-runuser}
  PV_TEST_LIVE=${PV_TEST_LIVE:-}
  PV_DETECT_VIRT=${PV_DETECT_VIRT:-systemd-detect-virt}
  PV_SYSTEMD_DIR=${PV_SYSTEMD_DIR:-/run/systemd/system}
else
  PV_ROOT_RUN=yes
  CHOWN="chown"
  PV_RUNUSER="runuser"
  PV_TEST_LIVE=
  PV_DETECT_VIRT="systemd-detect-virt"
  PV_SYSTEMD_DIR=/run/systemd/system
fi
# largest user file (web.conf, autostart.sh) that is read, and the time limit for the read
PV_READ_MAX=1048576
PV_READ_SECONDS=10
PV_LIVE_STATE=""
# the private temp folder (pv_tmpdir); never taken from the environment
PV_TMP=
PV_NAME=${PV_NAME:-provision}
# shellcheck disable=SC2034  # used by the scripts that source this file
PV_USER=emulationstation

# pv_log <text> : one log line with the script name
pv_log() { printf '[%s] %s\n' "$PV_NAME" "$*" >&2; }

# pv_die <text> : log an error and stop with exit code 1
pv_die() {
  printf '[%s] ERROR: %s\n' "$PV_NAME" "$*" >&2
  exit 1
}

# pv_target : checks EMUSTATION_TARGET and sets PV_TARGET and PV_KIND (rpi4|vm)
# shellcheck disable=SC2034  # PV_KIND is used by the scripts that source this file
pv_target() {
  PV_TARGET=${EMUSTATION_TARGET:-}
  case "$PV_TARGET" in
    rpi4) PV_KIND=rpi4 ;;
    vm-amd64 | vm-arm64) PV_KIND=vm ;;
    *) pv_die "EMUSTATION_TARGET must be rpi4, vm-amd64 or vm-arm64 (got '$PV_TARGET')" ;;
  esac
}

# pv_set_file <mode> <path> : root:root and the given mode; the package file must exist and must
# not be a symlink
pv_set_file() {
  if [ ! -f "$R$2" ] || [ -L "$R$2" ]; then
    pv_die "Package file is missing: $2"
  fi
  "$CHOWN" root:root "$R$2"
  chmod "$1" "$R$2"
}

# pv_write_if_changed <file> <mode> : writes stdin to <file> (root:root, <mode>) with a temp file and
# rename, only when the content is new. An unchanged file is not touched.
pv_write_if_changed() {
  local file=$1 mode=$2 tmp
  tmp=$(mktemp "$file.XXXXXX") || return 1
  cat >"$tmp"
  if [ -f "$file" ] && [ ! -L "$file" ] && cmp -s "$tmp" "$file"; then
    rm -f "$tmp"
  else
    chmod "$mode" "$tmp"
    "$CHOWN" root:root "$tmp"
    mv -f "$tmp" "$file"
  fi
  chmod "$mode" "$file"
}

# pv_live : true unless this is the image build, detected positively (fail closed): PV_CHROOT=1 or
# "systemd-detect-virt --chroot". Tests (not root) with a PROVISION_ROOT are the image build unless
# PV_TEST_LIVE=1. The answer is kept.
pv_live() {
  if [ -z "$PV_LIVE_STATE" ]; then
    PV_LIVE_STATE=yes
    if [ "$PV_TEST_LIVE" = 1 ]; then
      PV_LIVE_STATE=yes
    elif [ "$PV_ROOT_RUN" = no ] && [ -n "$R" ]; then
      PV_LIVE_STATE=no
    elif [ "$PV_CHROOT" = 1 ]; then
      PV_LIVE_STATE=no
    elif "$PV_DETECT_VIRT" --chroot >/dev/null 2>&1; then
      PV_LIVE_STATE=no
    fi
  fi
  [ "$PV_LIVE_STATE" = yes ]
}

# pv_systemd_running : systemd runs (sd_booted: /run/systemd/system exists), so services can be
# reloaded
pv_systemd_running() {
  [ -d "$PV_SYSTEMD_DIR" ]
}

# pv_as_user <command> [args...] : on a live system the command runs as the web user (runuser);
# in the image chroot it runs directly (root, the image is not in use yet)
pv_as_user() {
  pv_as_user_prefix
  "${PV_AS_USER_CMD[@]}" "$@"
}

# pv_as_user_prefix : sets PV_AS_USER_CMD to the command prefix of pv_as_user (live: runuser as the
# web user; image build: env, so the command runs directly)
pv_as_user_prefix() {
  if pv_live; then
    PV_AS_USER_CMD=("$PV_RUNUSER" -u "$PV_USER" --)
  else
    PV_AS_USER_CMD=(env)
  fi
}

# pv_nlinks <path> : the link count of <path> (lstat: a symlink is not followed)
pv_nlinks() { stat -c %h -- "$1"; }

# pv_tmpdir : sets PV_TMP to a private root temp folder (made once, removed at exit by a trap)
pv_tmpdir() {
  if [ -z "${PV_TMP:-}" ]; then
    PV_TMP=$(mktemp -d)
    trap 'rm -rf -- "$PV_TMP"' EXIT
  fi
}

# pv_user_read <file> <dst> : copies a file of the web user to <dst> (a root file), read by
# pv_as_user with a size limit (PV_READ_MAX) and a time limit (PV_READ_SECONDS), so a FIFO or a huge
# file cannot hang the update or fill the disk. Fails when the read fails or the file is too big.
pv_user_read() {
  local size
  pv_as_user_prefix
  timeout "$PV_READ_SECONDS" "${PV_AS_USER_CMD[@]}" head -c "$((PV_READ_MAX + 1))" -- "$1" >"$2" 2>/dev/null || return 1
  size=$(stat -c %s -- "$2")
  [ "$size" -le "$PV_READ_MAX" ]
}

# pv_user_file_ok <path> : <path> is a regular file, not a symlink and has one link only. Files in
# the web user's folders that fail this are left alone (a link could point to a root file).
pv_user_file_ok() {
  [ -f "$1" ] && [ ! -L "$1" ] && [ "$(pv_nlinks "$1")" = 1 ]
}

# pv_user_write <file> <mode> : writes stdin to <file> in a folder of the web user: temp file +
# rename, done by pv_as_user (live: as the web user, so a link in its place is only replaced). In
# the image chroot the new file is then given to the web user (chown -h).
pv_user_write() {
  local file=$1 mode=$2
  # shellcheck disable=SC2016  # the small script gets its values as arguments
  pv_as_user sh -c 'set -e; t=$(mktemp "$1.XXXXXX"); cat >"$t"; chmod "$2" "$t"; mv -fT "$t" "$1"' sh "$file" "$mode"
  if ! pv_live; then
    "$CHOWN" -h "$PV_USER:$PV_USER" "$file"
  fi
}

# pv_user_chmod <mode> <path> : sets <mode> on a file or folder of the web user. A symlink, or a file
# with more than one link, is skipped with a warning. Live: chmod as the web user, and only when the
# mode is not right yet; a failure is a warning (the user's own file). Image chroot: chown -h to the
# web user, then chmod.
pv_user_chmod() {
  local mode=$1 p=$R$2 cur
  if [ -L "$p" ]; then
    pv_log "WARNING: $2 is a symlink, left as it is"
    return 0
  fi
  [ -e "$p" ] || return 0
  if [ ! -d "$p" ] && [ "$(pv_nlinks "$p")" != 1 ]; then
    pv_log "WARNING: $2 has more than one link, left as it is"
    return 0
  fi
  if pv_live; then
    cur=$(stat -c %a -- "$p")
    [ "$cur" != "${mode#0}" ] || return 0
    pv_as_user chmod "$mode" -- "$p" || pv_log "WARNING: could not set mode $mode on $2"
    return 0
  fi
  "$CHOWN" -h "$PV_USER:$PV_USER" "$p"
  chmod "$mode" "$p"
}

# pv_check_configs : on a live system, before a reload: makes /run/sshd, then the firewall file and
# the sshd config are checked, so a bad file stops the update (dpkg rolls back) instead of cutting the network
pv_check_configs() {
  # sshd -t needs its privilege separation folder (root-owned /run, safe for root)
  install -d -m 0755 "$R/run/sshd"
  nft -c -f "$R/etc/emulationstation-system/nftables.conf" >/dev/null ||
    pv_die "The firewall file is not valid (nft -c). The update stops."
  sshd -t || pv_die "The SSH server config is not valid (sshd -t). The update stops."
}

# pv_reload_services : on a live system: checks the configs, daemon-reload, reload ssh, nftables and
# fail2ban (their config may be new), restart the web service when it runs. Without a running
# systemd: nothing. A failed check or reload is an error, so dpkg marks the package as not configured.
pv_reload_services() {
  if ! pv_live || ! pv_systemd_running; then
    pv_log "No running systemd: services are not reloaded"
    return 0
  fi
  pv_check_configs
  systemctl daemon-reload
  systemctl try-reload-or-restart ssh.service nftables.service fail2ban.service
  systemctl try-restart emulationstation-web.service
  pv_log "Services reloaded"
}
