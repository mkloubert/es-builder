#!/usr/bin/env bats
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

# The package provisioning (spec 2026-12-17-update-bundle-design.md 4.3):
# package/usr/lib/emulationstation/provision/run.sh and its NN-*.sh scripts on a fake root.
# Review Focus 1: device data is never changed by the package scripts.
# shellcheck disable=SC2016,SC2030,SC2031,SC2034,SC2154

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  P="$ROOT/package/usr/lib/emulationstation/provision"
  T="$BATS_TEST_TMPDIR"
  R="$T/root"
  STUBS="$T/stubs"
  CALLS="$T/calls"
  FORBIDDEN="$T/forbidden"
  mkdir -p "$STUBS"
  : >"$CALLS"
  export CALLS FORBIDDEN
  local c
  for c in systemctl chown; do
    printf '#!/bin/bash\necho "%s $*" >>"$CALLS"\n' "$c" >"$STUBS/$c"
  done
  for c in nft sshd; do
    printf '#!/bin/bash\necho "%s $*" >>"$CALLS"\n' "$c" >"$STUBS/$c"
  done
  # runuser stub: writes the call down, then runs the command (a test cannot change the user)
  printf '#!/bin/bash\necho "runuser $*" >>"$CALLS"\nwhile [ "$1" != -- ]; do shift; done\nshift\nexec "$@"\n' >"$STUBS/runuser"
  # apt-get, apt and dpkg must never run: the call is written down and fails
  for c in apt-get apt dpkg; do
    printf '#!/bin/bash\necho "%s $*" >>"$FORBIDDEN"\nexit 1\n' "$c" >"$STUBS/$c"
  done
  chmod +x "$STUBS"/*
}

# pkg_root : a fake root with the package tree (like dpkg would unpack it) and a web binary
pkg_root() {
  mkdir -p "$R"
  (cd "$ROOT/package" && tar --exclude=./DEBIAN --exclude=./update-signers --exclude=./base-packages -cf - .) |
    tar -C "$R" -xpf -
  mkdir -p "$R/usr/bin" "$R/etc/emulationstation-system/signers"
  printf '#!/bin/sh\n' >"$R/usr/bin/emulationstation-web"
  chmod 0755 "$R/usr/bin/emulationstation-web"
  cp "$ROOT/package/update-signers" "$R/etc/emulationstation-system/signers/release"
}

# put <path> <content> [mode] : a device file with fixed content
put() {
  mkdir -p "$(dirname "$R$1")"
  printf '%s\n' "$2" >"$R$1"
  chmod "${3:-0644}" "$R$1"
}

# device_markers [kind] : device data of a running system, each with a marker value (kind rpi4|vm)
device_markers() {
  local kind=${1:-rpi4} boot=/boot/firmware
  [ "$kind" = rpi4 ] || boot=/boot/efi
  put /etc/emulationstation-web/web.conf $'WEB_USER=marker\nWEB_PASSWORD_HASH=marker\nSCREENSCRAPER_PASSWORD=marker\nSOURCE_URL=https://example.org/marker' 0600
  put /etc/emulationstation-web/tls/server.key marker-key 0600
  put /etc/emulationstation-web/tls/server.crt marker-crt
  put /etc/emulationstation-web/other marker-other
  chmod 0750 "$R/etc/emulationstation-web" "$R/etc/emulationstation-web/tls"
  put /etc/emulationstation-system/signers/device marker-signers
  put /etc/NetworkManager/system-connections/emulationstation-wifi.nmconnection marker-wifi 0600
  put /etc/NetworkManager/system-connections/emulationstation-hotspot.nmconnection marker-hotspot 0600
  put /etc/NetworkManager/system-connections/own.nmconnection marker-own 0600
  put /var/lib/emulationstation-system/firstboot.conf "$(printf 'TARGET_KIND=%s\nBOOT_DIR=%s\nWIFI_COUNTRY=DE' "$kind" "$boot")"
  put /var/lib/emulationstation-system/build-report.txt marker-report
  put /var/lib/emulationstation-system/update/current.esu marker-esu 0600
  chmod 0700 "$R/var/lib/emulationstation-system/update"
  put /etc/emulationstation-system/firstboot-extra marker
  put /etc/ssh/ssh_host_ed25519_key marker-host-key 0600
  put /etc/ssh/ssh_host_ed25519_key.pub marker-host-pub
  put /etc/sudoers.d/owner 'marker ALL=(ALL) ALL' 0440
  put /etc/hostname marker-host
  put /etc/systemd/system/emulationstation-firstboot.service.d/boot-dir.conf "$(printf '[Unit]\nRequiresMountsFor=%s' "$boot")"
  put /etc/systemd/system/emulationstation-firstboot.service.d/owner.conf marker
  put /var/lib/systemd/rfkill/platform-fe300000.mmcnr:wlan 1
  put /var/lib/NetworkManager/NetworkManager.state $'[main]\nWirelessEnabled=false'
  put /opt/retropie/configs/all/autostart.sh $'# my own start\nemulationstation --debug'
  put /boot/firmware/cmdline.txt marker-cmdline
  put /home/emulationstation/webui-custom/static/x.css marker-css
}

# snap : every path with type and mode, and the content hash of every file
snap() {
  (cd "$R" && find . -printf '%p %y %m\n' | LC_ALL=C sort && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum)
}

# run_pkg <target> <prev-version> : runs run.sh on the fake root with the stubs
run_pkg() {
  mkdir -p "$T/systemd-run"
  run env PATH="$STUBS:$PATH" PROVISION_ROOT="$R" CHOWN="$STUBS/chown" RUNUSER="$STUBS/runuser" \
    PV_TEST_LIVE="${LIVE:-}" PV_SYSTEMD_DIR="$T/systemd-run" EMUSTATION_TARGET="$1" PKG_PREV_VERSION="$2" \
    bash "$P/run.sh"
}

# MARKERS: the device files of device_markers (relative to the root)
MARKERS="etc/emulationstation-web/web.conf etc/emulationstation-web/tls/server.key etc/emulationstation-web/tls/server.crt
etc/emulationstation-web/other etc/emulationstation-system/signers/device
etc/NetworkManager/system-connections/emulationstation-wifi.nmconnection
etc/NetworkManager/system-connections/emulationstation-hotspot.nmconnection
etc/NetworkManager/system-connections/own.nmconnection var/lib/emulationstation-system/firstboot.conf
var/lib/emulationstation-system/build-report.txt var/lib/emulationstation-system/update/current.esu
etc/emulationstation-system/firstboot-extra etc/ssh/ssh_host_ed25519_key etc/ssh/ssh_host_ed25519_key.pub
etc/sudoers.d/owner etc/hostname etc/systemd/system/emulationstation-firstboot.service.d/boot-dir.conf
etc/systemd/system/emulationstation-firstboot.service.d/owner.conf var/lib/systemd/rfkill/platform-fe300000.mmcnr:wlan
var/lib/NetworkManager/NetworkManager.state opt/retropie/configs/all/autostart.sh boot/firmware/cmdline.txt
home/emulationstation/webui-custom/static/x.css etc/emulationstation-web etc/emulationstation-web/tls
var/lib/emulationstation-system/update"

# marker_state : type, mode, owner and content hash of every marker
marker_state() {
  local f
  for f in $MARKERS; do
    if [ -f "$R/$f" ]; then
      printf '%s %s %s\n' "$f" "$(stat -c '%F %a %u:%g' "$R/$f")" "$(sha256sum <"$R/$f" | cut -c1-64)"
    else
      printf '%s %s\n' "$f" "$(stat -c '%F %a %u:%g' "$R/$f")"
    fi
  done
}

# --- run.sh ------------------------------------------------------------------------

@test "run.sh: device data with markers is never changed (Review Focus 1): update, second run, vm first install, live" {
  local target prev live kind before after
  for case in "rpi4 1.0.0 ''" "vm-amd64 '' ''" "vm-arm64 2.0.0 1" "rpi4 '' 1"; do
    eval "set -- $case"
    target=$1 prev=$2 live=$3
    kind=rpi4
    [ "$target" = rpi4 ] || kind=vm
    rm -rf "$R"
    pkg_root
    device_markers "$kind"
    before=$(marker_state)
    LIVE=$live run_pkg "$target" "$prev"
    [ "$status" -eq 0 ] || { echo "$case: $output"; return 1; }
    after=$(marker_state)
    [ "$before" = "$after" ] || { echo "$case changed:"; diff <(echo "$before") <(echo "$after"); return 1; }
    # a second run changes nothing either
    LIVE=$live run_pkg "$target" "$prev"
    [ "$status" -eq 0 ]
    [ "$(marker_state)" = "$before" ] || { echo "$case: second run changed a marker"; return 1; }
  done
  [ ! -e "$FORBIDDEN" ]
}

@test "run.sh: a missing web.conf key is added with its default; the other lines stay" {
  pkg_root
  device_markers
  put /etc/emulationstation-web/web.conf $'WEB_USER=marker\nWEB_PASSWORD_HASH=marker' 0600
  run_pkg vm-amd64 1.0.0
  [ "$status" -eq 0 ]
  [ "$(cat "$R/etc/emulationstation-web/web.conf")" = $'WEB_USER=marker\nWEB_PASSWORD_HASH=marker\nSOURCE_URL=https://github.com/mkloubert/es-builder' ]
  [ "$(stat -c %a "$R/etc/emulationstation-web/web.conf")" = 600 ]
  # an empty value counts as set (it means "no source link")
  put /etc/emulationstation-web/web.conf $'SOURCE_URL=' 0600
  run_pkg vm-amd64 1.0.0
  [ "$(cat "$R/etc/emulationstation-web/web.conf")" = 'SOURCE_URL=' ]
  # a file without a final line break
  printf 'WEB_USER=x' >"$R/etc/emulationstation-web/web.conf"
  run_pkg vm-amd64 1.0.0
  [ "$(cat "$R/etc/emulationstation-web/web.conf")" = $'WEB_USER=x\nSOURCE_URL=https://github.com/mkloubert/es-builder' ]
  # no web.conf: none is made (the image makes it)
  rm "$R/etc/emulationstation-web/web.conf"
  run_pkg vm-amd64 1.0.0
  [ "$status" -eq 0 ]
  [ ! -e "$R/etc/emulationstation-web/web.conf" ]
  # a symlink is never followed
  printf 'X=1\n' >"$T/outside"
  ln -s "$T/outside" "$R/etc/emulationstation-web/web.conf"
  run_pkg vm-amd64 1.0.0
  [ "$status" -eq 0 ]
  [ "$(cat "$T/outside")" = X=1 ]
}

@test "run.sh: running twice gives the same tree (idempotent); no apt-get, no dpkg" {
  local t
  for t in rpi4 vm-amd64 vm-arm64; do
    rm -rf "$R"
    pkg_root
    device_markers
    rm "$R/var/lib/emulationstation-system/firstboot.conf"
    run_pkg "$t" ""
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    local a
    a=$(snap)
    run_pkg "$t" ""
    [ "$status" -eq 0 ]
    [ "$(snap)" = "$a" ] || { echo "not idempotent: $t"; return 1; }
    run_pkg "$t" 1.0.0
    [ "$(snap)" = "$a" ] || { echo "upgrade changed the tree: $t"; return 1; }
  done
  [ ! -e "$FORBIDDEN" ]
}

@test "run.sh: package files get owner and mode, units are enabled, listeners are masked" {
  pkg_root
  chmod 0644 "$R/etc/sudoers.d/emulationstation" "$R/usr/lib/emulationstation/priv" "$R/usr/lib/emulationstation/es-session" \
    "$R/usr/lib/emulationstation/firstboot"
  chmod 0600 "$R/usr/lib/emulationstation/nmwifi.sh"
  run_pkg rpi4 ""
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$R/etc/sudoers.d/emulationstation")" = 440 ]
  [ "$(stat -c %a "$R/usr/lib/emulationstation/priv")" = 755 ]
  [ "$(stat -c %a "$R/usr/lib/emulationstation/wifi-apply")" = 755 ]
  [ "$(stat -c %a "$R/usr/lib/emulationstation/es-session")" = 755 ]
  [ "$(stat -c %a "$R/usr/lib/emulationstation/firstboot")" = 755 ]
  [ "$(stat -c %a "$R/usr/lib/emulationstation/nmwifi.sh")" = 644 ]
  [ "$(stat -c %a "$R/usr/bin/emulationstation-web")" = 755 ]
  [ "$(stat -c %a "$R/etc/emulationstation-system/nftables.conf")" = 644 ]
  grep -q "chown root:root $R/etc/sudoers.d/emulationstation" "$CALLS"
  grep -q "chown root:root $R/etc/NetworkManager/conf.d/emulationstation.conf" "$CALLS"
  local u
  for u in ssh.service nftables.service fail2ban.service emulationstation-web.service \
    emulationstation-firstboot.service emulationstation-cpu.service; do
    grep -qx "systemctl enable $u" "$CALLS" || { echo "not enabled: $u"; return 1; }
  done
  grep -qx 'systemctl disable ssh.socket' "$CALLS"
  grep -q '^systemctl mask avahi-daemon.service' "$CALLS"
  # host keys are device data
  # services are not reloaded without a running systemd
  run ! grep -E '^systemctl (daemon-reload|try-|restart|reload)' "$CALLS"
}

@test "run.sh: firstboot.conf and the boot-dir drop-in per target; other lines stay" {
  pkg_root
  run_pkg vm-arm64 ""
  [ "$status" -eq 0 ]
  [ "$(cat "$R/var/lib/emulationstation-system/firstboot.conf")" = $'TARGET_KIND=vm\nBOOT_DIR=/boot/efi' ]
  [ "$(stat -c %a "$R/var/lib/emulationstation-system")" = 755 ]
  [ "$(stat -c %a "$R/var/lib/emulationstation-system/firstboot.conf")" = 644 ]
  [ "$(cat "$R/etc/systemd/system/emulationstation-firstboot.service.d/boot-dir.conf")" = $'[Unit]\nRequiresMountsFor=/boot/efi' ]
  printf 'TARGET_KIND=vm\nWIFI_COUNTRY=GB\nBOOT_DIR=/boot/efi\n' >"$R/var/lib/emulationstation-system/firstboot.conf"
  run_pkg rpi4 1.0.0
  [ "$status" -eq 0 ]
  [ "$(cat "$R/var/lib/emulationstation-system/firstboot.conf")" = $'TARGET_KIND=rpi4\nWIFI_COUNTRY=GB\nBOOT_DIR=/boot/firmware' ]
  [ "$(cat "$R/etc/systemd/system/emulationstation-firstboot.service.d/boot-dir.conf")" = $'[Unit]\nRequiresMountsFor=/boot/firmware' ]
  grep -qx 'systemctl enable emulationstation-firstboot.service' "$CALLS"
}

@test "run.sh: emulationstation-cpu.service is enabled on rpi4 only" {
  pkg_root
  run_pkg vm-amd64 ""
  [ "$status" -eq 0 ]
  run ! grep -q 'emulationstation-cpu' "$CALLS"
  run_pkg rpi4 ""
  grep -qx 'systemctl enable emulationstation-cpu.service' "$CALLS"
}

@test "run.sh: bad or missing target -> error, nothing runs" {
  pkg_root
  run_pkg "" ""
  [ "$status" -ne 0 ]
  [[ $output == *EMUSTATION_TARGET* ]]
  run_pkg 'rpi4;x' ""
  [ "$status" -ne 0 ]
  [ ! -s "$CALLS" ]
}

@test "run.sh: a failing script stops the run with an error" {
  pkg_root
  chmod 0644 "$R/etc/sudoers.d/emulationstation"
  printf 'emulationstation ALL=(root NOPASSWD\n' >"$R/etc/sudoers.d/emulationstation"
  run_pkg vm-amd64 ""
  [ "$status" -ne 0 ]
  [[ $output == *sudoers* ]]
  run ! grep -q 'emulationstation-web.service' "$CALLS"
}

@test "run.sh: a missing package file is an error" {
  pkg_root
  rm "$R/usr/lib/emulationstation/priv"
  run_pkg vm-amd64 ""
  [ "$status" -ne 0 ]
  [[ $output == *"/usr/lib/emulationstation/priv"* ]]
}

@test "45-cpu (was rpi4/app-10-cpu.sh): idempotent; dies without the unit on rpi4 only" {
  pkg_root
  rm "$R/lib/systemd/system/emulationstation-cpu.service"
  run_pkg vm-amd64 ""
  [ "$status" -eq 0 ]
  run_pkg rpi4 ""
  [ "$status" -ne 0 ]
  [[ $output == *"emulationstation-cpu.service"* ]]
  cp "$ROOT/package/lib/systemd/system/emulationstation-cpu.service" "$R/lib/systemd/system/"
  : >"$CALLS"
  run_pkg rpi4 ""
  [ "$status" -eq 0 ]
  run_pkg rpi4 ""
  [ "$status" -eq 0 ]
  [ "$(grep -c '^systemctl enable emulationstation-cpu.service$' "$CALLS")" -eq 2 ]
  [ ! -e "$ROOT/provision/rpi4/app-10-cpu.sh" ]
}

# --- Spec 4.3 rule 5: no root file work in the web user's folders on a live system ----------------

# link_root <ln-option> : web.conf, tls/server.crt and autostart.sh are links (ln -s or ln) to files
# outside the user folders; each target would be changed if a link was followed
link_root() {
  pkg_root
  device_markers rpi4
  mkdir -p "$T/outside"
  printf 'WEB_USER=x\n' >"$T/outside/web.conf"             # SOURCE_URL is missing: tempts a write
  printf 'crt\n' >"$T/outside/server.crt"                   # mode 0600: tempts a chmod 0644
  printf 'exec /old/es-session\n' >"$T/outside/autostart.sh" # our old form: tempts a rewrite
  chmod 0600 "$T/outside/web.conf" "$T/outside/server.crt" "$T/outside/autostart.sh"
  local f
  for f in etc/emulationstation-web/web.conf etc/emulationstation-web/tls/server.crt opt/retropie/configs/all/autostart.sh; do
    rm -f "$R/$f"
    ln $1 "$T/outside/${f##*/}" "$R/$f"
  done
}

outside_state() { (cd "$T/outside" && stat -c '%n %a %u:%g %h' -- * && sha256sum -- *); }

@test "rule 5: symlinks and hard links in place of web.conf, server.crt and autostart.sh are never followed (live)" {
  local opt before
  for opt in "" -s; do
    rm -rf "$R" "$T/outside"
    : >"$CALLS"
    link_root $opt
    before=$(outside_state)
    LIVE=1 run_pkg rpi4 1.0.0
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    [ "$(outside_state)" = "$before" ] || { echo "target changed (ln $opt)"; outside_state; return 1; }
    [[ $output == *"web.conf is not a plain file"* ]]
    [[ $output == *"autostart.sh is not a plain file"* ]]
    # live: no root chown to the web user at all
    run ! grep -q '^chown -h emulationstation' "$CALLS"
  done
}

@test "rule 5: live: the work in the web folders runs as the web user (runuser), no root chown" {
  pkg_root
  device_markers rpi4
  chmod 0755 "$R/etc/emulationstation-web"
  chmod 0644 "$R/etc/emulationstation-web/tls/server.key"
  put /etc/emulationstation-web/web.conf 'WEB_USER=x' 0600
  printf 'exec /old/es-session\n' >"$R/opt/retropie/configs/all/autostart.sh"
  : >"$CALLS"
  LIVE=1 run_pkg rpi4 1.0.0
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local w="$R/etc/emulationstation-web"
  grep -qxF "runuser -u emulationstation -- chmod 0750 -- $w" "$CALLS"
  grep -qxF "runuser -u emulationstation -- chmod 0600 -- $w/tls/server.key" "$CALLS"
  grep -qF "runuser -u emulationstation -- head -c 1048577 -- $w/web.conf" "$CALLS"
  grep -qF "runuser -u emulationstation -- sh -c " "$CALLS"
  grep -qF "sh $w/web.conf 0600" "$CALLS"
  grep -qF "sh $R/opt/retropie/configs/all/autostart.sh 0644" "$CALLS"
  # modes that are right already are not set again
  run ! grep -qF "chmod 0644 -- $w/tls/server.crt" "$CALLS"
  run ! grep -q '^chown -h emulationstation' "$CALLS"
  # the results
  [ "$(stat -c %a "$w")" = 750 ]
  [ "$(stat -c %a "$w/tls/server.key")" = 600 ]
  grep -qx 'SOURCE_URL=https://github.com/mkloubert/es-builder' "$w/web.conf"
  [ "$(stat -c %a "$w/web.conf")" = 600 ]
  [ "$(cat "$R/opt/retropie/configs/all/autostart.sh")" = 'exec /usr/lib/emulationstation/es-session' ]
  # services: configs checked, then reloaded
  grep -qx "nft -c -f $R/etc/emulationstation-system/nftables.conf" "$CALLS"
  grep -qx 'systemctl daemon-reload' "$CALLS"
}

@test "rule 5: image chroot (not live): no runuser; root gives the web files to the user (chown -h)" {
  pkg_root
  device_markers rpi4
  put /etc/emulationstation-web/web.conf 'WEB_USER=x' 0600
  : >"$CALLS"
  run_pkg rpi4 ""
  [ "$status" -eq 0 ]
  local w="$R/etc/emulationstation-web"
  run ! grep -q '^runuser' "$CALLS"
  local f
  for f in "$w" "$w/web.conf" "$w/tls" "$w/tls/server.key" "$w/tls/server.crt"; do
    grep -qxF "chown -h emulationstation:emulationstation $f" "$CALLS" || { echo "no chown: $f"; return 1; }
  done
  run ! grep -qE '^(nft|sshd|systemctl daemon-reload)' "$CALLS"
}

# --- Wi-Fi radio: image build only (spec 4.3) ------------------------------------------------

@test "15-network: the radio is never touched (first install, update, vm)" {
  local t prev
  for t in rpi4 vm-amd64; do
    for prev in "" 1.0.0; do
      rm -rf "$R"
      pkg_root
      mkdir -p "$R/var/lib/systemd/rfkill" "$R/var/lib/NetworkManager"
      printf '1\n' >"$R/var/lib/systemd/rfkill/platform-3f300000.mmcnr:wlan"
      printf '[main]\nWirelessEnabled=false\n' >"$R/var/lib/NetworkManager/NetworkManager.state"
      run_pkg "$t" "$prev"
      [ "$status" -eq 0 ]
      [ ! -e "$R/var/lib/systemd/rfkill/platform-fe300000.mmcnr:wlan" ]
      [ "$(cat "$R/var/lib/systemd/rfkill/platform-3f300000.mmcnr:wlan")" = 1 ]
      grep -qx 'WirelessEnabled=false' "$R/var/lib/NetworkManager/NetworkManager.state"
    done
  done
  run ! grep -q nmwifi_radio_on "$P/15-network.sh"
}

# --- 20-es: autostart.sh ------------------------------------------------------------------

@test "20-es: autostart.sh in one of our two forms is written again; an own file stays" {
  pkg_root
  local f="$R/opt/retropie/configs/all/autostart.sh"
  mkdir -p "${f%/*}"
  printf 'exec /old/place/lib/emulationstation/es-session\n' >"$f"
  run_pkg vm-amd64 1.0.0
  [ "$status" -eq 0 ]
  [ "$(cat "$f")" = 'exec /usr/lib/emulationstation/es-session' ]
  grep -qx "chown -h emulationstation:emulationstation $f" "$CALLS"
  printf '%s\n' '# EmulationStation autostart is off (build.conf ES_AUTOSTART=no).' 'echo "old"' 'echo "  exec /old/es-session"' >"$f"
  run_pkg vm-amd64 1.0.0
  [ "$(sed -n 3p "$f")" = 'echo "  exec /usr/lib/emulationstation/es-session"' ]
  printf 'exec /usr/lib/emulationstation/es-session\nemulationstation\n' >"$f"
  run_pkg vm-amd64 1.0.0
  [ "$(cat "$f")" = $'exec /usr/lib/emulationstation/es-session\nemulationstation' ]
  [[ $output == *"autostart.sh was changed by hand"* ]]
  # no file: none is made (the image makes it from build.conf ES_AUTOSTART)
  rm "$f"
  run_pkg vm-amd64 1.0.0
  [ "$status" -eq 0 ]
  [ ! -e "$f" ]
}

# write_autostart (moved from es-autostart.bats): the two forms of RetroPie's autostart.sh

@test "write_autostart yes: exec line only" {
  . "$P/20-es.sh"
  local F="$T/autostart.sh"
  write_autostart "$F" yes
  [ "$(cat "$F")" = 'exec /usr/lib/emulationstation/es-session' ]
  [ "$(stat -c %a "$F")" = 644 ]
}

@test "write_autostart no: hint, no exec" {
  . "$P/20-es.sh"
  local F="$T/autostart.sh"
  write_autostart "$F" no
  [ "$(cat "$F")" = '# EmulationStation autostart is off (build.conf ES_AUTOSTART=no).
echo "EmulationStation autostart is off. To start it, type:"
echo "  exec /usr/lib/emulationstation/es-session"' ]
  run ! grep -q '^exec' "$F"
  run bash "$F"
  [ "$status" -eq 0 ]
  [ "$output" = 'EmulationStation autostart is off. To start it, type:
  exec /usr/lib/emulationstation/es-session' ]
}

@test "write_autostart: wrong or missing value -> error, no file" {
  . "$P/20-es.sh"
  local F="$T/autostart.sh"
  run write_autostart "$F" maybe
  [ "$status" -ne 0 ]
  [[ $output == *"[20-es] ERROR:"* ]]
  run write_autostart "$F" ""
  [ "$status" -ne 0 ]
  [ ! -e "$F" ]
  [ -z "$(ls "$T" | grep autostart)" ]
}

@test "write_autostart: second run gives the same file" {
  . "$P/20-es.sh"
  local F="$T/autostart.sh" a
  write_autostart "$F" no
  a=$(sha256sum <"$F")
  write_autostart "$F" no
  [ "$(sha256sum <"$F")" = "$a" ]
}

# --- lib.sh: live system and service reload --------------------------------------------------

# reload <env...> : pv_reload_services on the root $T/x as a live system (PV_TEST_LIVE=1), with a
# running systemd unless PV_SYSTEMD_DIR says otherwise
reload() {
  mkdir -p "$T/x" "$T/systemd-run"
  run env PATH="$STUBS:$PATH" PROVISION_ROOT="$T/x" PV_TEST_LIVE=1 PV_SYSTEMD_DIR="$T/systemd-run" "$@" PV_NAME=t \
    bash -c '. "$1"; pv_reload_services' _ "$P/lib.sh"
}

@test "pv_reload_services: live with systemd: /run/sshd, checks, daemon-reload, reload ssh/nftables/fail2ban, restart web" {
  reload
  echo "$output"
  [ "$status" -eq 0 ]
  [ -d "$T/x/run/sshd" ]
  [ "$(cat "$CALLS")" = "nft -c -f $T/x/etc/emulationstation-system/nftables.conf
sshd -t
systemctl daemon-reload
systemctl try-reload-or-restart ssh.service nftables.service fail2ban.service
systemctl try-restart emulationstation-web.service" ]
}

@test "pv_reload_services: no running systemd, or the image build -> nothing is reloaded" {
  reload PV_SYSTEMD_DIR="$T/none"
  [ "$status" -eq 0 ]
  [[ $output == *"not reloaded"* ]]
  [ ! -s "$CALLS" ]
  mkdir -p "$T/systemd-run"
  run env PATH="$STUBS:$PATH" PROVISION_ROOT="$T/x" PV_SYSTEMD_DIR="$T/systemd-run" PV_NAME=t \
    bash -c '. "$1"; pv_reload_services' _ "$P/lib.sh"
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS" ]
}

@test "pv_reload_services: a bad firewall file or sshd config stops before any reload" {
  printf '#!/bin/bash\nexit 1\n' >"$STUBS/nft"
  reload
  [ "$status" -ne 0 ]
  [[ $output == *"firewall file is not valid"* ]]
  run ! grep -qE 'daemon-reload|try-' "$CALLS"
  printf '#!/bin/bash\nexit 0\n' >"$STUBS/nft"
  printf '#!/bin/bash\nexit 1\n' >"$STUBS/sshd"
  reload
  [ "$status" -ne 0 ]
  [[ $output == *"SSH server config is not valid"* ]]
  run ! grep -qE 'daemon-reload|try-' "$CALLS"
}

@test "pv_reload_services: a failed reload is an error (dpkg rolls back)" {
  printf '#!/bin/bash\n[ "$1" = try-reload-or-restart ] && exit 1\nexit 0\n' >"$STUBS/systemctl"
  reload
  [ "$status" -ne 0 ]
}

# --- pv_live: fail closed ------------------------------------------------------------------------

# live_state <env...> : prints yes or no: pv_live with an empty PROVISION_ROOT (as postinst)
live_state() {
  env PATH="$STUBS:$PATH" PROVISION_ROOT= "$@" PV_NAME=t \
    bash -c '. "$1"; if pv_live; then echo yes; else echo no; fi' _ "$P/lib.sh"
}

@test "pv_live: only a positively detected image build is not live (fail closed)" {
  printf '#!/bin/bash\nexit 1\n' >"$STUBS/dv-no"
  printf '#!/bin/bash\n[ "$1" = --chroot ] && exit 0\nexit 1\n' >"$STUBS/dv-chroot"
  chmod +x "$STUBS"/dv-*
  # a device: no chroot detected, or no systemd-detect-virt at all -> live
  [ "$(live_state PV_DETECT_VIRT="$STUBS/dv-no")" = yes ]
  [ "$(live_state PV_DETECT_VIRT="$T/no-such-program")" = yes ]
  # also when systemd does not run (no /run/systemd/system): still live, only the reload is skipped
  [ "$(live_state PV_DETECT_VIRT="$STUBS/dv-no" PV_SYSTEMD_DIR="$T/none")" = yes ]
  # the image build: step 40's PV_CHROOT=1, or a detected chroot
  [ "$(live_state PV_DETECT_VIRT="$STUBS/dv-no" PV_CHROOT=1)" = no ]
  [ "$(live_state PV_DETECT_VIRT="$STUBS/dv-chroot")" = no ]
  # PV_CHROOT=0 or another value is not the image build
  [ "$(live_state PV_DETECT_VIRT="$STUBS/dv-no" PV_CHROOT=0)" = yes ]
}

@test "step 40 does not run run.sh itself (postinst does, without PV_CHROOT); app-30 fixes the web file owners" {
  run grep -q 'provision/run.sh' "$ROOT/builder/steps/40-provision-app.sh"
  [ "$status" -ne 0 ]
  grep -q -- '-u PV_CHROOT' "$ROOT/package/DEBIAN/postinst"
  grep -q 'chown "\$U:\$U" "\$R\$D" "\$R\$D/tls"' "$ROOT/provision/common/app-30-webui.sh"
}

# --- reading and writing user files -------------------------------------------------------------

@test "pv_user_write: mv -T: a folder in place of the target gets nothing inside" {
  mkdir -p "$T/u/web.conf"
  run env PATH="$STUBS:$PATH" PROVISION_ROOT="$T/u" CHOWN="$STUBS/chown" PV_NAME=t \
    bash -c '. "$1"; printf "x\n" | pv_user_write "$2" 0600' _ "$P/lib.sh" "$T/u/web.conf"
  [ "$status" -ne 0 ]
  [ -z "$(ls -A "$T/u/web.conf")" ]
}

@test "pv_user_read: size and time limit; a FIFO does not hang" {
  mkfifo "$T/fifo"
  head -c 2000 /dev/zero >"$T/big"
  printf 'ok\n' >"$T/small"
  run env PATH="$STUBS:$PATH" PROVISION_ROOT="$T/u" PV_NAME=t bash -c '
    . "$1"; PV_READ_MAX=1000; PV_READ_SECONDS=1
    pv_user_read "$2/small" "$2/o1" && echo small-ok
    pv_user_read "$2/big" "$2/o2" || echo big-refused
    start=$SECONDS; pv_user_read "$2/fifo" "$2/o3" || echo fifo-refused; echo "took $((SECONDS - start))"' _ "$P/lib.sh" "$T"
  echo "$output"
  [[ $output == *small-ok* && $output == *big-refused* && $output == *fifo-refused* ]]
  [[ $output == *"took "[0-2]* ]]
}

@test "run.sh: a web.conf over 1 MiB is skipped with a warning; no temp folder is left" {
  pkg_root
  device_markers rpi4
  { printf 'WEB_USER=x\n'; head -c 1100000 /dev/zero | tr '\0' 'a'; printf '\n'; } >"$R/etc/emulationstation-web/web.conf"
  local before
  before=$(sha256sum <"$R/etc/emulationstation-web/web.conf")
  mkdir -p "$T/tmp"
  TMPDIR="$T/tmp" LIVE=1 run_pkg rpi4 1.0.0
  [ "$status" -eq 0 ]
  [[ $output == *"cannot read web.conf"* ]]
  [ "$(sha256sum <"$R/etc/emulationstation-web/web.conf")" = "$before" ]
  [ -z "$(ls -A "$T/tmp")" ]
  # also after a write and after a failing run
  put /etc/emulationstation-web/web.conf 'WEB_USER=x' 0600
  printf 'exec /old/es-session\n' >"$R/opt/retropie/configs/all/autostart.sh"
  TMPDIR="$T/tmp" LIVE=1 run_pkg rpi4 1.0.0
  [ "$status" -eq 0 ]
  [ -z "$(ls -A "$T/tmp")" ]
  printf '#!/bin/bash\nexit 1\n' >"$STUBS/nft"
  TMPDIR="$T/tmp" LIVE=1 run_pkg rpi4 1.0.0
  [ "$status" -ne 0 ]
  [ -z "$(ls -A "$T/tmp")" ]
}

# --- postinst ---------------------------------------------------------------------------------

@test "postinst configure: runs run.sh with the target from dpkg and the old version" {
  local run_sh="$T/run.sh"
  printf '#!/bin/bash\necho "run root=[$PROVISION_ROOT] target=[$EMUSTATION_TARGET] prev=[$PKG_PREV_VERSION] chown=[${CHOWN-unset}] runuser=[${RUNUSER-unset}] live=[${PV_TEST_LIVE-unset}] chroot=[${PV_CHROOT-unset}]" >>"$CALLS"\n' >"$run_sh"
  chmod +x "$run_sh"
  printf '#!/bin/bash\necho "dpkg-query $*" >>"$CALLS"\necho vm-arm64\n' >"$STUBS/dpkg-query"
  chmod +x "$STUBS/dpkg-query"
  run env PATH="$STUBS:$PATH" PROVISION_RUN="$run_sh" PROVISION_ROOT=/x CHOWN=/bin/true RUNUSER=/bin/true PV_TEST_LIVE=1 PV_CHROOT=1 bash "$ROOT/package/DEBIAN/postinst" configure 1.2.0
  [ "$status" -eq 0 ]
  grep -qxF 'dpkg-query -W -f=${X-Emustation-Target} emulationstation-system' "$CALLS"
  grep -qxF 'run root=[] target=[vm-arm64] prev=[1.2.0] chown=[unset] runuser=[unset] live=[unset] chroot=[unset]' "$CALLS"
  : >"$CALLS"
  # first install: migrate.sh runs first (test/bats/migrate.bats); here a no-op stub
  printf '#!/bin/bash\nexit 0\n' >"$T/migrate.sh"
  chmod +x "$T/migrate.sh"
  run env PATH="$STUBS:$PATH" PROVISION_RUN="$run_sh" PROVISION_MIGRATE="$T/migrate.sh" bash "$ROOT/package/DEBIAN/postinst" configure
  [ "$status" -eq 0 ]
  grep -qxF 'run root=[] target=[vm-arm64] prev=[] chown=[unset] runuser=[unset] live=[unset] chroot=[unset]' "$CALLS"
  printf '#!/bin/bash\nexit 1\n' >"$run_sh"
  run env PATH="$STUBS:$PATH" PROVISION_RUN="$run_sh" PROVISION_MIGRATE="$T/migrate.sh" bash "$ROOT/package/DEBIAN/postinst" configure
  [ "$status" -ne 0 ]
}

@test "package scripts: header, bash shebang, set -euo pipefail, no apt-get and no build.env" {
  local f
  for f in "$P"/*.sh; do
    head -n 1 "$f" | grep -qx '#!/bin/bash' || { echo "shebang: $f"; return 1; }
    grep -q 'GNU Affero General Public License' "$f"
    grep -qx 'set -euo pipefail' "$f" || { echo "set: $f"; return 1; }
    run grep -nE '^[^#]*(apt-get|build\.env|config_load|/root/provision)' "$f"
    [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  done
  [ -f "$P/run.sh" ] && [ -f "$P/lib.sh" ]
  for f in 10-security 15-network 20-es 30-webui 40-firstboot 45-cpu; do
    [ -f "$P/$f.sh" ] || { echo "missing $f"; return 1; }
  done
}
