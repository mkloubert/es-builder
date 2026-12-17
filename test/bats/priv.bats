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

# Root helper "priv" (Task 6): argument checks and the commands it runs, with stubs in PATH.
# The sudoers file is checked with visudo.
# shellcheck disable=SC2016,SC2034

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  PRIV="$ROOT/package/usr/lib/emulationstation/priv"
  STUBS="$BATS_TEST_TMPDIR/stubs"
  CALLS="$BATS_TEST_TMPDIR/calls"
  mkdir -p "$STUBS"
  : >"$CALLS"
  export CALLS
  # The helper ignores PATH; tests use PRIV_TEST_PATH (works only when not root).
  export PRIV_TEST_PATH="$STUBS:/usr/bin:/bin"
  MNT="$BATS_TEST_TMPDIR/usbmnt"
  export PRIV_TEST_MOUNT_DIR="$MNT"
}

need_nonroot() {
  [ "$(id -u)" -ne 0 ] || skip "PRIV_TEST_PATH is ignored for root"
}

stub() {
  printf '#!/bin/bash\nprintf "%s %%s\\n" "$*" >>"$CALLS"\n%s\n' "$1" "${2:-}" >"$STUBS/$1"
  chmod +x "$STUBS/$1"
}

@test "priv: f2b-unban rejects a shell injection, stub is not called" {
  need_nonroot
  stub fail2ban-client
  run "$PRIV" f2b-unban '1.2.3.4;id'
  [ "$status" -eq 2 ]
  [ ! -s "$CALLS" ]
}

@test "priv: f2b-unban accepts IPv4 and IPv6" {
  need_nonroot
  stub fail2ban-client
  run "$PRIV" f2b-unban 2001:db8::1
  [ "$status" -eq 0 ]
  run "$PRIV" f2b-unban 10.0.255.0
  [ "$status" -eq 0 ]
  run "$PRIV" f2b-unban ::1
  [ "$status" -eq 0 ]
  run "$PRIV" f2b-unban 1:2:3:4:5:6:7:8
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'fail2ban-client unban 2001:db8::1\nfail2ban-client unban 10.0.255.0\nfail2ban-client unban ::1\nfail2ban-client unban 1:2:3:4:5:6:7:8')" ]
}

@test "priv: f2b-unban rejects bad addresses with exit 2" {
  need_nonroot
  stub fail2ban-client
  local bad
  for bad in '' 256.1.1.1 1.2.3 1.2.3.4.5 01.2.3.4 ' 1.2.3.4' '1.2.3.4 ' -h --all 'a.b.c.d' \
    1::2::3 :::1 1:2:3:4:5:6:7 1:2:3:4:5:6:7:8:9 12345::1 ::g 1:2:3:4:5:6:7:8::  :1:2:3:4:5:6:7 \
    '::ffff:1.2.3.4' 'fe80::1%eth0' '1.2.3.4/24' $'1.2.3.4\nid'; do
    run "$PRIV" f2b-unban "$bad"
    [ "$status" -eq 2 ] || { echo "accepted: [$bad]"; return 1; }
  done
  run "$PRIV" f2b-unban
  [ "$status" -eq 2 ]
  [ ! -s "$CALLS" ]
}

@test "priv: journal allows three units and rejects others" {
  need_nonroot
  stub journalctl
  run "$PRIV" journal nginx
  [ "$status" -eq 2 ]
  [ ! -s "$CALLS" ]
  run "$PRIV" journal ssh.service
  [ "$status" -eq 2 ]
  run "$PRIV" journal -- -x
  [ "$status" -eq 2 ]
  local u
  for u in emulationstation-web ssh fail2ban; do
    run "$PRIV" journal "$u"
    [ "$status" -eq 0 ]
  done
  [ "$(cat "$CALLS")" = "$(printf 'journalctl -u emulationstation-web -n 500 --no-pager\njournalctl -u ssh -n 500 --no-pager\njournalctl -u fail2ban -n 500 --no-pager')" ]
}

@test "priv: f2b-list prints '<jail> <ip>' for each banned address" {
  need_nonroot
  cat >"$STUBS/fail2ban-client" <<'STUB'
#!/bin/bash
if [ $# -eq 1 ] && [ "$1" = status ]; then
  printf 'Status\n|- Number of jail:\t2\n`- Jail list:\temulationstation-web, sshd\n'
elif [ "$1 $2" = "status sshd" ]; then
  printf 'Status for the jail: sshd\n|- Filter\n|  `- Currently failed:\t0\n`- Actions\n   |- Currently banned:\t2\n   `- Banned IP list:\t1.2.3.4 2001:db8::5\n'
elif [ "$1 $2" = "status emulationstation-web" ]; then
  printf 'Status for the jail: emulationstation-web\n`- Actions\n   `- Banned IP list:\t\n'
else
  exit 1
fi
STUB
  chmod +x "$STUBS/fail2ban-client"
  run "$PRIV" f2b-list
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'sshd 1.2.3.4\nsshd 2001:db8::5')" ]
}

@test "priv: apt-update and apt-upgrade run through systemd-run with DEBIAN_FRONTEND" {
  need_nonroot
  stub systemd-run
  run "$PRIV" apt-update
  [ "$status" -eq 0 ]
  run "$PRIV" apt-upgrade
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf '%s\n%s' \
    'systemd-run --wait --pipe --collect --quiet --setenv=DEBIAN_FRONTEND=noninteractive -- apt-get update' \
    'systemd-run --wait --pipe --collect --quiet --setenv=DEBIAN_FRONTEND=noninteractive -- apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold upgrade')" ]
}

@test "priv: reboot and poweroff call systemctl" {
  need_nonroot
  stub systemctl
  run "$PRIV" reboot
  [ "$status" -eq 0 ]
  run "$PRIV" poweroff
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'systemctl reboot\nsystemctl poweroff')" ]
}

@test "priv: unknown command, no command and extra arguments -> exit 2 with a message" {
  need_nonroot
  stub systemctl
  run --separate-stderr "$PRIV" frobnicate
  [ "$status" -eq 2 ]
  [[ "$stderr" == *Usage* ]]
  run "$PRIV"
  [ "$status" -eq 2 ]
  run "$PRIV" reboot now
  [ "$status" -eq 2 ]
  [ ! -s "$CALLS" ]
}

@test "priv: does not trust PATH (a fake systemctl in PATH is not used)" {
  need_nonroot
  stub systemctl
  unset PRIV_TEST_PATH
  PATH="$STUBS:$PATH" run bash -c '"$0" f2b-unban 1.2.3.4 || true' "$PRIV"
  # The real fail2ban-client may be missing or fail; the stub dir must not matter
  [ ! -s "$CALLS" ]
}

@test "priv: fixed shebang, executable, bash -n" {
  [ "$(head -n1 "$PRIV")" = '#!/bin/bash' ]
  [ -x "$PRIV" ]
  bash -n "$PRIV"
  grep -qx 'set -euo pipefail' "$PRIV"
}

@test "sudoers: visudo accepts the file and the header lines are plain comments" {
  command -v visudo >/dev/null || skip "visudo is missing (runs in the builder container)"
  run visudo -cf "$ROOT/package/etc/sudoers.d/emulationstation"
  [ "$status" -eq 0 ]
  grep -qx 'emulationstation ALL=(root) NOPASSWD: /usr/sbin/reboot, /usr/sbin/poweroff, /usr/lib/emulationstation/priv' \
    "$ROOT/package/etc/sudoers.d/emulationstation"
}

# --- usb-list, usb-mount, usb-umount ------------------------------------------------------------

# usb_stubs <fixture> [root-source] : lsblk prints the fixture, findmnt prints the root device
usb_stubs() {
  cp "$ROOT/test/fixtures/lsblk/$1.json" "$BATS_TEST_TMPDIR/lsblk.json"
  printf '#!/bin/bash\ncat "%s"\n' "$BATS_TEST_TMPDIR/lsblk.json" >"$STUBS/lsblk"
  printf '#!/bin/bash\necho "%s"\n' "${2:-/dev/mmcblk0p2}" >"$STUBS/findmnt"
  printf '#!/bin/bash\necho 1234\n' >"$STUBS/id"
  chmod +x "$STUBS/lsblk" "$STUBS/findmnt" "$STUBS/id"
  # install records its call and creates the directory (the last argument)
  printf '#!/bin/bash\nprintf "install %%s\\n" "$*" >>"$CALLS"\nmkdir -p "${@: -1}"\n' >"$STUBS/install"
  chmod +x "$STUBS/install"
  # The helper must never call chown or chmod (it uses install -d). These stubs only record a call,
  # so a test can show that none happened, and a real chown/chmod never runs on the test machine.
  stub chown
  stub chmod
  stub sync
  stub mount
  stub umount
  # mountpoint succeeds only when the file "mounted" exists
  printf '#!/bin/bash\n[ -e "%s/mounted" ]\n' "$BATS_TEST_TMPDIR" >"$STUBS/mountpoint"
  chmod +x "$STUBS/mountpoint"
}

@test "priv usb-list: a FAT32 stick gives one line in the exact TAB format" {
  need_nonroot
  usb_stubs usb-stick
  run "$PRIV" usb-list
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '/dev/sda1\tvfat\t15999000000\tRETRO')" ]
}

@test "priv usb-list: flat lsblk output (no NAME column, Debian 12) lists the stick (spec usb-import 9)" {
  need_nonroot
  usb_stubs flat-usb-stick /dev/vda1
  run "$PRIV" usb-list
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '/dev/sda1\tvfat\t2146435072\tMEINSTICK')" ]
}

@test "priv usb-list: flat lsblk output never lists the USB root disk, a bare stick is listed" {
  need_nonroot
  usb_stubs flat-usb-root /dev/sda2
  run "$PRIV" usb-list
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '/dev/sdb\texfat\t64023257088\tGAMES')" ]
}

@test "priv usb-list: the root disk on USB is never listed, other sticks are" {
  need_nonroot
  usb_stubs usb-root /dev/sda2
  run "$PRIV" usb-list
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '/dev/sdb1\texfat\t64000000000\tGAMES')" ]
}

@test "priv usb-list: root disk is excluded by findmnt even without mount points in lsblk" {
  need_nonroot
  usb_stubs usb-root /dev/sda2
  jq '(.. | objects | select(has("mountpoints")) | .mountpoints) = [null]' "$BATS_TEST_TMPDIR/lsblk.json" >"$BATS_TEST_TMPDIR/x.json"
  mv "$BATS_TEST_TMPDIR/x.json" "$BATS_TEST_TMPDIR/lsblk.json"
  run "$PRIV" usb-list
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '/dev/sdb1\texfat\t64000000000\tGAMES')" ]
}

@test "priv usb-list: a SATA disk is not listed; empty output and exit 0" {
  need_nonroot
  usb_stubs sata
  run "$PRIV" usb-list
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "priv usb-list: ext4 partitions are skipped; labels get ? for TAB and control characters, empty becomes -" {
  need_nonroot
  usb_stubs label-tab
  run "$PRIV" usb-list
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '/dev/sda1\tvfat\t15999000000\tA?B?C\n/dev/sda2\texfat\t1000000\t-\n/dev/sda4\tntfs\t2000000\tNT')" ]
}

@test "priv usb-list: a USB disk without partitions is listed" {
  need_nonroot
  usb_stubs no-partition
  run "$PRIV" usb-list
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '/dev/sda\texfat\t32000000000\tBARE')" ]
}

@test "priv usb-list: takes no argument" {
  need_nonroot
  run "$PRIV" usb-list x
  [ "$status" -eq 2 ]
}

@test "priv usb-mount: a FAT stick is mounted with the exact options" {
  need_nonroot
  usb_stubs usb-stick
  run "$PRIV" usb-mount /dev/sda1
  [ "$status" -eq 0 ]
  [ "$output" = "$MNT" ]
  grep -qx 'USB_MOUNT_DIR=/run/emulationstation-usb' "$PRIV"
  grep -qx "install -d -m 0755 -o root -g root $MNT" "$CALLS"
  grep -qx "mount -t vfat -o rw,nodev,nosuid,noexec,noatime,uid=1234,gid=1234,fmask=0137,dmask=0027 -- /dev/sda1 $MNT" "$CALLS"
  run ! grep -q '^umount' "$CALLS"
}

@test "priv usb-mount: ntfs uses ntfs3, exfat uses exfat" {
  need_nonroot
  usb_stubs label-tab
  run "$PRIV" usb-mount /dev/sda4
  [ "$status" -eq 0 ]
  grep -q '^mount -t ntfs3 -o .* -- /dev/sda4 ' "$CALLS"
  run "$PRIV" usb-mount /dev/sda2
  [ "$status" -eq 0 ]
  grep -q '^mount -t exfat -o .* -- /dev/sda2 ' "$CALLS"
}

@test "priv usb-mount: a device that is not listed gives exit 2 and no mount" {
  need_nonroot
  usb_stubs sata
  run "$PRIV" usb-mount /dev/sdb1
  [ "$status" -eq 2 ]
  run "$PRIV" usb-mount /dev/mmcblk0
  [ "$status" -eq 2 ]
  usb_stubs usb-root /dev/sda2
  run "$PRIV" usb-mount /dev/sda1
  [ "$status" -eq 2 ]
  run ! grep -q '^mount' "$CALLS"
}

@test "priv usb-mount: bad paths and wrong argument counts give exit 2" {
  need_nonroot
  usb_stubs usb-stick
  local bad
  for bad in '../dev/sda1' '/dev/sda1;x' '' '/dev/../dev/sda1' '/dev/sda1 ' '-o' '/dev/disk/by-label/RETRO'; do
    run "$PRIV" usb-mount "$bad"
    [ "$status" -eq 2 ]
  done
  run "$PRIV" usb-mount
  [ "$status" -eq 2 ]
  run "$PRIV" usb-mount /dev/sda1 /dev/sda1
  [ "$status" -eq 2 ]
  run ! grep -q '^mount' "$CALLS"
}

@test "priv usb-mount: something already mounted is unmounted first" {
  need_nonroot
  usb_stubs usb-stick
  mkdir -p "$MNT"; : >"$BATS_TEST_TMPDIR/mounted"
  run "$PRIV" usb-mount /dev/sda1
  [ "$status" -eq 0 ]
  grep -qx "umount $MNT" "$CALLS"
  [ "$(grep -n '^umount' "$CALLS" | cut -d: -f1)" -lt "$(grep -n '^mount' "$CALLS" | cut -d: -f1)" ]
}

@test "priv usb-mount: a failing mount gives exit 1" {
  need_nonroot
  usb_stubs usb-stick
  stub mount 'exit 32'
  run "$PRIV" usb-mount /dev/sda1
  [ "$status" -eq 1 ]
}

@test "priv usb-umount: nothing mounted -> exit 0 and no umount" {
  need_nonroot
  usb_stubs usb-stick
  run "$PRIV" usb-umount
  [ "$status" -eq 0 ]
  run ! grep -q '^umount' "$CALLS"
}

@test "priv usb-umount: syncs, then unmounts" {
  need_nonroot
  usb_stubs usb-stick
  mkdir -p "$MNT"; : >"$BATS_TEST_TMPDIR/mounted"
  run "$PRIV" usb-umount
  [ "$status" -eq 0 ]
  grep -qx "sync -f $MNT" "$CALLS"
  grep -qx "umount $MNT" "$CALLS"
  run ! grep -q '^umount -l' "$CALLS"
}

@test "priv usb-umount: when umount fails, umount -l is used" {
  need_nonroot
  usb_stubs usb-stick
  mkdir -p "$MNT"; : >"$BATS_TEST_TMPDIR/mounted"
  printf '#!/bin/bash\nprintf "umount %%s\\n" "$*" >>"$CALLS"\n[ "$1" = -l ]\n' >"$STUBS/umount"
  run "$PRIV" usb-umount
  [ "$status" -eq 0 ]
  grep -qx "umount -l $MNT" "$CALLS"
}

# --- app-30-webui.sh: web files in the app layer --------------------------------------------------------

# run_app30 <dpkg-exit> : runs app-30-webui.sh with stubs; apt-get calls go to $CALLS
run_app30() {
  local r="$BATS_TEST_TMPDIR/root" d="$BATS_TEST_TMPDIR/stubs30"
  mkdir -p "$d" "$r/usr/bin" "$r/etc/emulationstation-web/tls" "$r/lib/systemd/system"
  printf '#!/bin/bash\nprintf "%%s\\n" bcrypt >/dev/null\nprintf "WEB_USER=u\\nWEB_PASSWORD_HASH=\\$2a\\$10\\$abcdefghijklmnopqrstuuABCDEFGHIJKLMNOPQRSTUVWXYZ01234\\n" >"${@: 3:1}"\n' >"$r/usr/bin/emulationstation-web"
  chmod +x "$r/usr/bin/emulationstation-web"
  [ -L "$r/etc/emulationstation-web/tls/server.key" ] || : >"$r/etc/emulationstation-web/tls/server.key"
  : >"$r/etc/emulationstation-web/tls/server.crt"
  : >"$r/lib/systemd/system/emulationstation-web.service"
  printf 'WEB_USER=u\nWEB_PASSWORD=pw123456\n%s' "${APP30_ENV_EXTRA-}" >"$BATS_TEST_TMPDIR/build.env"
  local c
  printf '#!/bin/bash\nexit 0\n' >"$d/systemctl"
  printf '#!/bin/bash\nprintf "%%s\\n" "$*" >>"%s/chown.log"\n' "$BATS_TEST_TMPDIR" >"$d/chown"
  printf '#!/bin/bash\n[ "$1" = -s ] && [ "$2" = jq ] && exit %s\nexit 0\n' "$1" >"$d/dpkg"
  printf '#!/bin/bash\nprintf "apt-get %%s [DEBIAN_FRONTEND=%%s]\\n" "$*" "${DEBIAN_FRONTEND:-}" >>"$CALLS"\n' >"$d/apt-get"
  chmod +x "$d"/*
  mkdir -p "$BATS_TEST_TMPDIR/prov"
  PATH="$d:$PATH" PROVISION_ROOT="$r" PROVISION_DIR="$BATS_TEST_TMPDIR/prov" PROVISION_LIB="$ROOT/builder/lib" BUILD_ENV="$BATS_TEST_TMPDIR/build.env" \
    WEB_BIN=/usr/bin/emulationstation-web run bash "$ROOT/provision/common/app-30-webui.sh"
}

@test "app-30-webui.sh: no apt-get any more (jq comes with the bundle)" {
  run_app30 1
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS" ]
}

@test "app-30-webui.sh: web.conf, the folder and the TLS files belong to emulationstation (also when the package saw a live system)" {
  run_app30 0
  [ "$status" -eq 0 ]
  local r="$BATS_TEST_TMPDIR/root" d="$BATS_TEST_TMPDIR/root/etc/emulationstation-web"
  [ "$(stat -c %a "$d/web.conf")" = 600 ]
  grep -qx "emulationstation:emulationstation $d/web.conf" "$BATS_TEST_TMPDIR/chown.log"
  grep -qx "emulationstation:emulationstation $d $d/tls $d/tls/server.key $d/tls/server.crt" "$BATS_TEST_TMPDIR/chown.log"
  [ "$(stat -c %a "$d")" = 750 ]
  [ "$(stat -c %a "$d/tls")" = 750 ]
  [ "$(stat -c %a "$d/tls/server.key")" = 600 ]
  [ "$(stat -c %a "$d/tls/server.crt")" = 644 ]
}

@test "app-30-webui.sh: a symlink in place of a TLS file stops the script" {
  local r="$BATS_TEST_TMPDIR/root"
  mkdir -p "$r/etc/emulationstation-web/tls"
  : >"$BATS_TEST_TMPDIR/other"
  ln -s "$BATS_TEST_TMPDIR/other" "$r/etc/emulationstation-web/tls/server.key"
  run_app30 0
  [ "$status" -ne 0 ]
  [[ $output == *"must not be a symlink"* ]]
}

@test "app-30-webui.sh: custom web UI files go to the home folder (owner, modes, UI_DIR)" {
  local src="$BATS_TEST_TMPDIR/prov/webui-custom" ui="$BATS_TEST_TMPDIR/root/home/emulationstation/webui-custom"
  mkdir -p "$src/templates/partials" "$src/static"
  echo a >"$src/templates/partials/my.html"
  echo b >"$src/static/x.css"
  chmod 0600 "$src/static/x.css"
  mkdir -p "$ui/templates"
  echo old >"$ui/templates/old.html"
  run_app30 0
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(cat "$ui/templates/partials/my.html")" = a ]
  [ "$(cat "$ui/static/x.css")" = b ]
  [ ! -e "$ui/templates/old.html" ]
  [ "$(stat -c %a "$ui")" = 755 ]
  [ "$(stat -c %a "$ui/templates/partials")" = 755 ]
  [ "$(stat -c %a "$ui/static/x.css")" = 644 ]
  grep -qx -- "-R emulationstation:emulationstation $ui" "$BATS_TEST_TMPDIR/chown.log"
  grep -qx 'UI_DIR=/home/emulationstation/webui-custom' "$BATS_TEST_TMPDIR/root/etc/emulationstation-web/web.conf"
  # a second run gives the same result
  run_app30 0
  [ "$status" -eq 0 ]
  [ "$(cat "$ui/static/x.css")" = b ]
  [ "$(grep -c '^UI_DIR=' "$BATS_TEST_TMPDIR/root/etc/emulationstation-web/web.conf")" = 1 ]
}

@test "app-30-webui.sh: without custom files the folder is still created and empty" {
  local ui="$BATS_TEST_TMPDIR/root/home/emulationstation/webui-custom"
  run_app30 0
  [ "$status" -eq 0 ]
  [ -d "$ui" ]
  [ -z "$(ls -A "$ui")" ]
}

# --- app-30-webui.sh: online update source, signer keys and files (spec 2026-12-17-update-bundle-design.md) ---

@test "app-30-webui.sh: without a signers file web.conf has UPDATE_URL and an empty signers key, no file is made" {
  local r="$BATS_TEST_TMPDIR/root" c
  run_app30 0
  [ "$status" -eq 0 ]
  c="$r/etc/emulationstation-web/web.conf"
  grep -qx 'UPDATE_URL=https://github.com/mkloubert/es-builder' "$c"
  run ! grep -q 'UPDATE_SIGNERS_FILE' "$c"
  run ! grep -E 'UPDATE_(SSH_KEY|KNOWN_HOSTS)_FILE' "$c"
  [ ! -e "$r/etc/emulationstation-system/signers/device" ]
  [ ! -e "$r/home/emulationstation/.ssh" ]
}

@test "app-30-webui.sh: UPDATE_URL from build.env goes to web.conf; empty means off" {
  local r="$BATS_TEST_TMPDIR/root"
  APP30_ENV_EXTRA=$'UPDATE_URL=https://github.com/a/b\n' run_app30 0
  [ "$status" -eq 0 ]
  grep -qx 'UPDATE_URL=https://github.com/a/b' "$r/etc/emulationstation-web/web.conf"
  APP30_ENV_EXTRA=$'UPDATE_URL=\n' run_app30 0
  [ "$status" -eq 0 ]
  grep -qx 'UPDATE_URL=' "$r/etc/emulationstation-web/web.conf"
}

@test "app-30-webui.sh: the signers file goes to signers/device (root 0644, folder 0755); web.conf has no signers key" {
  local r="$BATS_TEST_TMPDIR/root" u="$BATS_TEST_TMPDIR/prov/update-files" c
  mkdir -p "$u"
  printf 'signers\n' >"$u/signers"
  run_app30 0
  [ "$status" -eq 0 ]
  c="$r/etc/emulationstation-web/web.conf"
  run ! grep -q 'UPDATE_SIGNERS_FILE' "$c"
  [ "$(stat -c %a "$r/etc/emulationstation-system/signers/device")" = 644 ]
  [ "$(stat -c %a "$r/etc/emulationstation-system/signers")" = 755 ]
  [ "$(cat "$r/etc/emulationstation-system/signers/device")" = signers ]
  grep -qx "root:root $r/etc/emulationstation-system/signers/device" "$BATS_TEST_TMPDIR/chown.log"
  grep -qx "root:root $r/etc/emulationstation-system/signers" "$BATS_TEST_TMPDIR/chown.log"
  # no SSH key and no old signers path any more
  [ ! -e "$r/etc/emulationstation-web/update-signers" ]
  [ ! -e "$r/home/emulationstation/.ssh" ]
}

@test "app-30-webui.sh: a stale SSH key file in the staging folder is not installed" {
  local r="$BATS_TEST_TMPDIR/root" u="$BATS_TEST_TMPDIR/prov/update-files"
  mkdir -p "$u"
  printf 'key\n' >"$u/ssh-key"
  printf 'hosts\n' >"$u/known_hosts"
  run_app30 0
  [ "$status" -eq 0 ]
  [ ! -e "$r/home/emulationstation/.ssh" ]
  [ ! -e "$r/etc/emulationstation-system/signers/device" ]
}

@test "priv usb-mount: an existing plain directory is not created or changed again" {
  need_nonroot
  usb_stubs usb-stick
  mkdir "$MNT"
  run "$PRIV" usb-mount /dev/sda1
  [ "$status" -eq 0 ]
  run ! grep -q '^install' "$CALLS"
  run ! grep -q '^chown' "$CALLS"
}

@test "priv usb-mount: the old mount is removed before the directory is checked or created" {
  need_nonroot
  usb_stubs usb-stick
  mkdir -p "$MNT"; : >"$BATS_TEST_TMPDIR/mounted"
  run "$PRIV" usb-mount /dev/sda1
  [ "$status" -eq 0 ]
  [ "$(grep -n '^umount' "$CALLS" | cut -d: -f1)" -lt "$(grep -n '^mount' "$CALLS" | cut -d: -f1)" ]
}

@test "priv usb-mount and usb-umount: a symlink at the mount point is refused, nothing is called" {
  need_nonroot
  usb_stubs usb-stick
  mkdir "$BATS_TEST_TMPDIR/target"
  ln -s "$BATS_TEST_TMPDIR/target" "$MNT"
  mkdir -p "$MNT"; : >"$BATS_TEST_TMPDIR/mounted"
  run "$PRIV" usb-mount /dev/sda1
  [ "$status" -eq 1 ]
  [[ $output == *"priv: mount point is a symbolic link"* ]]
  run "$PRIV" usb-umount
  [ "$status" -eq 1 ]
  [[ $output == *"priv: mount point is a symbolic link"* ]]
  [ ! -s "$CALLS" ]
}

@test "priv usb-mount and usb-umount: a regular file at the mount point is refused" {
  need_nonroot
  usb_stubs usb-stick
  : >"$MNT"
  run "$PRIV" usb-mount /dev/sda1
  [ "$status" -eq 1 ]
  [[ $output == *"priv: mount point is not a directory"* ]]
  run "$PRIV" usb-umount
  [ "$status" -eq 1 ]
  [[ $output == *"priv: mount point is not a directory"* ]]
  [ ! -s "$CALLS" ]
}

@test "priv usb-umount: a missing mount point means nothing is mounted (exit 0)" {
  need_nonroot
  usb_stubs usb-stick
  run "$PRIV" usb-umount
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS" ]
}

@test "priv usb-list: a partition that is mounted elsewhere (overlay root, USB SSD) is not listed" {
  need_nonroot
  usb_stubs usb-overlay overlay
  run "$PRIV" usb-list
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '/dev/sdb1\texfat\t64000000000\tGAMES')" ]
}

@test "priv usb-list: a partition mounted on the helper mount point is still listed" {
  need_nonroot
  usb_stubs usb-stick
  jq --arg m "$MNT" '(.blockdevices[1].children[0].mountpoints) = [$m]' "$BATS_TEST_TMPDIR/lsblk.json" >"$BATS_TEST_TMPDIR/x.json"
  mv "$BATS_TEST_TMPDIR/x.json" "$BATS_TEST_TMPDIR/lsblk.json"
  run "$PRIV" usb-list
  [ "$output" = "$(printf '/dev/sda1\tvfat\t15999000000\tRETRO')" ]
}

@test "priv usb-list: a USB root disk without partitions is not listed" {
  need_nonroot
  usb_stubs no-partition /dev/sda
  run "$PRIV" usb-list
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "priv usb-list and usb-mount: when findmnt fails, nothing is listed and the exit code is 3" {
  need_nonroot
  usb_stubs usb-stick
  printf '#!/bin/bash\nexit 1\n' >"$STUBS/findmnt"
  run "$PRIV" usb-list
  [ "$status" -eq 3 ]
  [[ $output == *"priv: could not find the root disk"* ]]
  [[ $output != *"/dev/sda1"* ]]
  # findmnt prints nothing: the root disk is unknown as well
  printf '#!/bin/bash\nexit 0\n' >"$STUBS/findmnt"
  run "$PRIV" usb-list
  [ "$status" -eq 3 ]
  [[ $output != *"/dev/sda1"* ]]
  run "$PRIV" usb-mount /dev/sda1
  [ "$status" -eq 3 ]
  [[ $output == *"priv: could not read the USB devices"* ]]
  run ! grep -q '^mount' "$CALLS"
}

@test "priv usb-mount: a failing lsblk or jq is a system error (exit 3), not an unusable stick" {
  need_nonroot
  usb_stubs usb-stick
  printf '#!/bin/bash\nexit 1\n' >"$STUBS/lsblk"
  run "$PRIV" usb-mount /dev/sda1
  [ "$status" -eq 3 ]
  [[ $output == *"priv: could not read the USB devices"* ]]
  [[ $output != *"not a usable USB stick"* ]]
  usb_stubs usb-stick
  printf '#!/bin/bash\ncat >/dev/null\nexit 5\n' >"$STUBS/jq"
  chmod +x "$STUBS/jq"
  run "$PRIV" usb-mount /dev/sda1
  [ "$status" -eq 3 ]
  [[ $output == *"priv: could not read the USB devices"* ]]
  run ! grep -q '^mount' "$CALLS"
}

@test "priv usb-umount: when umount and umount -l both fail, exit 1 with a message" {
  need_nonroot
  usb_stubs usb-stick
  mkdir -p "$MNT"; : >"$BATS_TEST_TMPDIR/mounted"
  stub umount 'exit 32'
  run "$PRIV" usb-umount
  [ "$status" -eq 1 ]
  [[ $output == *"priv: could not unmount the USB stick"* ]]
  grep -qx "umount -l $MNT" "$CALLS"
  run "$PRIV" usb-mount /dev/sda1
  [ "$status" -eq 1 ]
  [[ $output == *"priv: could not unmount the USB stick"* ]]
  run ! grep -q '^mount' "$CALLS"
}

# --- cpu-set / cpu-apply (spec 2026-10-31-cpu-limit-design.md 3.1) ---------------------------

# cpu_fake <model> <hwmax-khz> : a fake /proc and /sys below $SYSR, state folder $STATE
cpu_fake() {
  SYSR="$BATS_TEST_TMPDIR/sysroot"
  STATE="$BATS_TEST_TMPDIR/state/emulationstation-cpu"
  export PRIV_TEST_SYS="$SYSR" PRIV_TEST_STATE="$STATE"
  mkdir -p "$SYSR/proc/device-tree" "$SYSR/sys/devices/system/cpu/cpufreq/policy0"
  printf '%s\0' "$1" >"$SYSR/proc/device-tree/model"
  echo "$2" >"$SYSR/sys/devices/system/cpu/cpufreq/policy0/cpuinfo_max_freq"
  echo "$2" >"$SYSR/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq"
}
pol() { cat "$SYSR/sys/devices/system/cpu/cpufreq/policy$1/scaling_max_freq"; }

@test "priv cpu-set: 1200 writes the policy and saves the value" {
  need_nonroot
  cpu_fake "Raspberry Pi 4 Model B Rev 1.1" 1500000
  run "$PRIV" cpu-set 1200
  [ "$status" -eq 0 ]
  [ "$(pol 0)" = 1200000 ]
  [ "$(cat "$STATE/max-mhz")" = 1200 ]
  [ "$(stat -c %a "$STATE/max-mhz")" = 644 ]
  [ "$(stat -c %a "$STATE")" = 755 ]
}

@test "priv cpu-set: max uses the board top speed; every policy is written" {
  need_nonroot
  cpu_fake "Raspberry Pi 4 Model B Rev 1.4" 1800000
  mkdir -p "$SYSR/sys/devices/system/cpu/cpufreq/policy1"
  echo 1800000 >"$SYSR/sys/devices/system/cpu/cpufreq/policy1/scaling_max_freq"
  "$PRIV" cpu-set 600
  [ "$(pol 0)" = 600000 ]
  [ "$(pol 1)" = 600000 ]
  run "$PRIV" cpu-set max
  [ "$status" -eq 0 ]
  [ "$(pol 0)" = 1800000 ]
  [ "$(pol 1)" = 1800000 ]
  [ "$(cat "$STATE/max-mhz")" = max ]
}

@test "priv cpu-set: values outside the list are refused, nothing changes" {
  need_nonroot
  cpu_fake "Raspberry Pi 4 Model B Rev 1.1" 1500000
  local v
  for v in 1100 1200000 '' '1200;x' MAX ' 800' '800 '; do
    run "$PRIV" cpu-set "$v"
    [ "$status" -eq 2 ]
  done
  run "$PRIV" cpu-set
  [ "$status" -eq 2 ]
  run "$PRIV" cpu-set 800 600
  [ "$status" -eq 2 ]
  [ "$(pol 0)" = 1500000 ]
  [ ! -e "$STATE" ]
}

@test "priv cpu-set: a speed above the board top speed is refused" {
  need_nonroot
  cpu_fake "Raspberry Pi 4 Model B Rev 1.1" 1000000
  run "$PRIV" cpu-set 1200
  [ "$status" -eq 2 ]
  [ "$(pol 0)" = 1000000 ]
  run "$PRIV" cpu-set 1000
  [ "$status" -eq 0 ]
}

@test "priv cpu-set: another board is not supported" {
  need_nonroot
  cpu_fake "Raspberry Pi 5 Model B Rev 1.0" 2400000
  run "$PRIV" cpu-set 1200
  [ "$status" -eq 2 ]
  [[ $output == *"cpu limit is not supported on this device"* ]]
  [ "$(pol 0)" = 2400000 ]
  rm -rf "$SYSR/sys/devices/system/cpu/cpufreq/policy0"
  printf 'Raspberry Pi 4 Model B Rev 1.1\0' >"$SYSR/proc/device-tree/model"
  run "$PRIV" cpu-set 1200
  [ "$status" -eq 2 ]
}

@test "priv cpu-set: a policy that is a symlink, or a symlinked file, is not written" {
  need_nonroot
  cpu_fake "Raspberry Pi 4 Model B Rev 1.1" 1500000
  local out="$BATS_TEST_TMPDIR/outside"
  mkdir -p "$out/p"
  echo keep >"$out/p/scaling_max_freq"
  echo keep >"$out/file"
  ln -s "$out/p" "$SYSR/sys/devices/system/cpu/cpufreq/policy1"
  mkdir -p "$SYSR/sys/devices/system/cpu/cpufreq/policy2"
  ln -s "$out/file" "$SYSR/sys/devices/system/cpu/cpufreq/policy2/scaling_max_freq"
  run "$PRIV" cpu-set 800
  [ "$status" -eq 0 ]
  [ "$(pol 0)" = 800000 ]
  [ "$(cat "$out/p/scaling_max_freq")" = keep ]
  [ "$(cat "$out/file")" = keep ]
}

@test "priv cpu-apply: no file, a good file, a broken file, another board" {
  need_nonroot
  cpu_fake "Raspberry Pi 4 Model B Rev 1.1" 1500000
  run "$PRIV" cpu-apply
  [ "$status" -eq 0 ]
  [ "$(pol 0)" = 1500000 ]
  mkdir -p "$STATE"
  echo 800 >"$STATE/max-mhz"
  run "$PRIV" cpu-apply
  [ "$status" -eq 0 ]
  [ "$(pol 0)" = 800000 ]
  echo junk >"$STATE/max-mhz"
  echo 1500000 >"$SYSR/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq"
  run "$PRIV" cpu-apply
  [ "$status" -eq 0 ]
  [[ $output == *"saved cpu limit is not valid"* ]]
  [ "$(pol 0)" = 1500000 ]
  echo 800 >"$STATE/max-mhz"
  printf 'Raspberry Pi 3 Model B\0' >"$SYSR/proc/device-tree/model"
  run "$PRIV" cpu-apply
  [ "$status" -eq 0 ]
  [ "$(pol 0)" = 1500000 ]
  run "$PRIV" cpu-apply extra
  [ "$status" -eq 2 ]
}

@test "priv: usage lists cpu-set and cpu-apply" {
  run "$PRIV" nope
  [ "$status" -eq 2 ]
  [[ $output == *"cpu-set <max|1200|1000|800|600>"* ]]
  [[ $output == *"cpu-apply"* ]]
}

@test "priv cpu-throttled: prints only the checked hex value of vcgencmd" {
  need_nonroot
  cpu_fake "Raspberry Pi 4 Model B Rev 1.1" 1500000
  stub vcgencmd 'echo throttled=0x50005'
  run "$PRIV" cpu-throttled
  [ "$status" -eq 0 ]
  [ "$output" = 0x50005 ]
  grep -qx 'vcgencmd get_throttled' "$CALLS"
  run "$PRIV" cpu-throttled extra
  [ "$status" -eq 2 ]
}

@test "priv cpu-throttled: junk, extra text or a failing vcgencmd give exit 3" {
  need_nonroot
  cpu_fake "Raspberry Pi 4 Model B Rev 1.1" 1500000
  local out
  for out in 'echo throttled=junk' 'echo throttled=0x123456789' 'printf "throttled=0x0\nx\n"' 'echo "throttled=0x0;id"' 'exit 1'; do
    stub vcgencmd "$out"
    run "$PRIV" cpu-throttled
    [ "$status" -eq 3 ]
    [[ $output != *throttled=* ]]
  done
}

@test "priv cpu-throttled: another board is not supported, vcgencmd is not called" {
  need_nonroot
  cpu_fake "Raspberry Pi 5 Model B Rev 1.0" 2400000
  stub vcgencmd 'echo throttled=0x0'
  run "$PRIV" cpu-throttled
  [ "$status" -eq 2 ]
  [ ! -s "$CALLS" ]
}

# --- wifi-show / wifi-set (spec 2026-12-17-wifi-hotspot-design.md 4.9) ---

# wf_setup : fake root for the keyfiles, a fake wlan0, nmwifi.sh from the repo, the shared cases
wf_setup() {
  export PRIV_TEST_NMWIFI="$ROOT/package/usr/lib/emulationstation/nmwifi.sh"
  export PRIV_TEST_ROOT="$BATS_TEST_TMPDIR/root"
  export PRIV_TEST_SYS_NET="$BATS_TEST_TMPDIR/sysnet"
  mkdir -p "$PRIV_TEST_ROOT" "$PRIV_TEST_SYS_NET/wlan0/wireless"
  WS_ROOT=$PRIV_TEST_ROOT
  # shellcheck source=package/usr/lib/emulationstation/nmwifi.sh
  . "$PRIV_TEST_NMWIFI"
  # shellcheck source=test/lib/wifi-set-cases.sh
  . "$ROOT/test/lib/wifi-set-cases.sh"
  export STDIN_COPY="$BATS_TEST_TMPDIR/stdin"
  stub systemd-run 'cat >>"$STDIN_COPY"'
  stub nmcli
}

@test "priv: wifi-show without keyfiles -> client mode, empty SSIDs" {
  need_nonroot
  wf_setup
  run "$PRIV" wifi-show
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'WIFI_DEVICE=yes\nMODE=client\nCLIENT_SSID_HEX=\nHOTSPOT_SSID_HEX=\nHOTSPOT_ADDRESS=10.42.0.1')" ]
}

@test "priv: wifi-show with the client only; no wlan0 -> WIFI_DEVICE=no" {
  need_nonroot
  wf_setup
  ws_fixture
  run "$PRIV" wifi-show
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'WIFI_DEVICE=yes\nMODE=client\nCLIENT_SSID_HEX=486f6d65\nHOTSPOT_SSID_HEX=\nHOTSPOT_ADDRESS=10.42.0.1')" ]
  rm -rf "$PRIV_TEST_SYS_NET/wlan0"
  run "$PRIV" wifi-show
  [ "$status" -eq 0 ]
  [[ $output == WIFI_DEVICE=no$'\n'* ]]
}

@test "priv: wifi-show with both in hotspot mode, odd SSID, byte-list SSID; never a key" {
  need_nonroot
  wf_setup
  nmwifi_write "$(ws_client_file)" '123;45' "$WS_KEY1" false
  nmwifi_hotspot_write "$(ws_hotspot_file)" ' Spiel-Zone äö ' "$WS_KEY2" true
  run "$PRIV" wifi-show
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'WIFI_DEVICE=yes\nMODE=hotspot\nCLIENT_SSID_HEX=%s\nHOTSPOT_SSID_HEX=%s\nHOTSPOT_ADDRESS=10.42.0.1' \
    "$(nmwifi_str_to_hex '123;45')" "$(nmwifi_str_to_hex ' Spiel-Zone äö ')")" ]
  [[ $output != *"$WS_KEY1"* && $output != *"$WS_KEY2"* && $output != *psk* && $output != *PSK* ]]
}

@test "priv: wifi-show: a keyfile without SSID or not readable -> exit 3" {
  need_nonroot
  wf_setup
  mkdir -p "$(dirname "$(ws_client_file)")"
  printf '[connection]\nid=emulationstation-wifi\n' >"$(ws_client_file)"
  run "$PRIV" wifi-show
  [ "$status" -eq 3 ]
  ws_fixture
  chmod 000 "$(ws_client_file)"
  run "$PRIV" wifi-show
  [ "$status" -eq 3 ]
  run "$PRIV" wifi-show extra
  [ "$status" -eq 2 ]
}

@test "priv: wifi-set good input -> one systemd-run --wait --pipe call with the lines on stdin" {
  need_nonroot
  wf_setup
  ws_fixture
  ws_good >"$BATS_TEST_TMPDIR/in"
  run "$PRIV" wifi-set <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = 'systemd-run --wait --pipe --collect --quiet -- /usr/lib/emulationstation/wifi-apply write' ]
  cmp "$STDIN_COPY" "$BATS_TEST_TMPDIR/in"
  # priv writes nothing itself
  [ ! -e "$(ws_hotspot_file)" ]
  run ! grep -q '^nmcli' "$CALLS"
}

@test "priv: wifi-set passes the exit code of the unit on" {
  need_nonroot
  wf_setup
  ws_fixture
  stub systemd-run 'cat >/dev/null; exit 1'
  ws_good >"$BATS_TEST_TMPDIR/in"
  run "$PRIV" wifi-set <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 1 ]
  stub systemd-run 'cat >/dev/null; exit 2'
  run "$PRIV" wifi-set <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 2 ]
}

@test "priv: wifi-set every bad input -> exit 2, no systemd-run call" {
  need_nonroot
  wf_setup
  ws_fixture
  ws_bad_files "$BATS_TEST_TMPDIR/bad"
  local f
  for f in "$BATS_TEST_TMPDIR"/bad/*; do
    run "$PRIV" wifi-set <"$f"
    [ "$status" -eq 2 ] || { echo "not refused: ${f##*/} ($status)"; return 1; }
  done
  [ ! -s "$CALLS" ]
}

@test "priv: wifi-set without wlan0 or with arguments -> exit 2, no call" {
  need_nonroot
  wf_setup
  ws_fixture
  ws_good >"$BATS_TEST_TMPDIR/in"
  run "$PRIV" wifi-set x <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 2 ]
  rm -rf "$PRIV_TEST_SYS_NET/wlan0"
  run "$PRIV" wifi-set <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 2 ]
  [ ! -s "$CALLS" ]
}

@test "priv: the usage text lists wifi-show and wifi-set" {
  need_nonroot
  run --separate-stderr "$PRIV"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *wifi-show* ]]
  [[ "$stderr" == *wifi-set* ]]
}

@test "priv: nmwifi.sh path override is ignored for root (fixed path in the script)" {
  grep -qx 'NMWIFI_LIB=/usr/lib/emulationstation/nmwifi.sh' "$PRIV"
}

# --- update-install (spec 2026-12-17-update-bundle-design.md 4.6 step 3) ---

# shellcheck source=test/lib/esu-fixtures.sh
. "$BATS_TEST_DIRNAME/../lib/esu-fixtures.sh"

UP_UNIT_LINE='systemd-run --unit=emulationstation-update --collect --no-block --property=Type=oneshot /usr/lib/emulationstation/update-install'

# up_setup : sandbox folders (staging, root folder, signers), a test key in the release signers
# file, and stubs: dpkg-query (installed version INST_VERSION, target INST_TARGET), systemctl
# (LoadState UNIT_LOAD) and systemd-run
up_setup() {
  need_nonroot
  T="$BATS_TEST_TMPDIR"
  DEBS="$T/debs"
  mkdir -p "$DEBS"
  export PRIV_TEST_UPDATE="$T/web-update"
  export PRIV_TEST_SYSTEM_UPDATE="$T/system/update"
  export PRIV_TEST_SIGNERS="$T/signers.d"
  export PRIV_TEST_ESU="$ROOT/package/usr/lib/emulationstation/esu.sh"
  mkdir -p "$PRIV_TEST_UPDATE" "$T/system" "$PRIV_TEST_SIGNERS"
  STAGED="$PRIV_TEST_UPDATE/incoming.esu"
  SYSUP="$PRIV_TEST_SYSTEM_UPDATE"
  keys
  cp "$T/signers" "$PRIV_TEST_SIGNERS/release"
  stub dpkg-query 'printf "%s\t%s\n" "${INST_VERSION-1.1.0}" "${INST_TARGET-rpi4}"'
  stub systemctl 'printf "%s\n" "${UNIT_LOAD:-not-found}"'
  stub systemd-run
}

# signed_esu <out> : a good bundle (version BUNDLE_VERSION, default 1.2.0), signed with the test key
signed_esu() {
  good_esu "$T/unsigned.esu"
  sign "$T/good"
  tar_bundle "$T/good" "$1"
}

# no_unit : no systemd-run call was made
no_unit() {
  if grep -q '^systemd-run' "$CALLS"; then
    echo "systemd-run was called"
    return 1
  fi
}

# up_refused : the last run exited 2, no unit was started, and no copy is left
# shellcheck disable=SC2031  # bats sets status and output
up_refused() {
  [ "$status" -eq 2 ] || { echo "status $status: $output"; return 1; }
  no_unit
  [ ! -e "$SYSUP/new.esu" ]
  [ ! -e "$SYSUP/new.d" ]
}

@test "priv: update-install copies, checks and starts the unit" {
  up_setup
  signed_esu "$STAGED"
  run "$PRIV" update-install
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qxF "$UP_UNIT_LINE" "$CALLS"
  cmp "$STAGED" "$SYSUP/new.esu"
  [ "$(stat -c %a "$SYSUP")" = 700 ]
  [ "$(stat -c %a "$SYSUP/new.esu")" = 600 ]
  [ "$(stat -c %a "$SYSUP/new.d")" = 700 ]
  [ -f "$SYSUP/new.d/manifest" ] && [ -f "$SYSUP/new.d/debs/emulationstation-system.deb" ]
  # no temp file is left
  [ "$(find "$SYSUP" -maxdepth 1 -name '.*' ! -name . ! -name .lock | wc -l)" -eq 0 ]
  # the unit runs on the host, without a namespace or a root folder
  if grep -E '^systemd-run.*(RootDirectory|PrivateMounts|PrivateTmp|ProtectSystem)' "$CALLS"; then false; fi
}

@test "priv: update-install replaces an old unpack folder" {
  up_setup
  signed_esu "$STAGED"
  mkdir -p "$SYSUP/new.d/debs"
  printf 'old\n' >"$SYSUP/new.d/debs/old.deb"
  run "$PRIV" update-install
  [ "$status" -eq 0 ]
  [ ! -e "$SYSUP/new.d/debs/old.deb" ]
}

@test "priv: update-install takes no argument" {
  up_setup
  signed_esu "$STAGED"
  run "$PRIV" update-install /etc/shadow
  up_refused
  [ ! -s "$CALLS" ]
}

@test "priv: update-install refuses a symlink, a FIFO, a folder and a missing file" {
  up_setup
  signed_esu "$T/real.esu"
  ln -s "$T/real.esu" "$STAGED"
  run "$PRIV" update-install
  up_refused
  rm -f "$STAGED"
  mkfifo "$STAGED"
  run timeout 20 "$PRIV" update-install
  up_refused
  rm -f "$STAGED"
  mkdir "$STAGED"
  run "$PRIV" update-install
  up_refused
  rmdir "$STAGED"
  run "$PRIV" update-install
  up_refused
}

@test "priv: update-install refuses a staging folder that is a symlink" {
  up_setup
  mkdir -p "$T/elsewhere"
  signed_esu "$T/elsewhere/incoming.esu"
  rmdir "$PRIV_TEST_UPDATE"
  ln -s "$T/elsewhere" "$PRIV_TEST_UPDATE"
  run "$PRIV" update-install
  up_refused
  [ -z "$(find "$SYSUP" -name '.new.esu.*')" ]
}

@test "priv: update-install removes a temp copy left by a killed run" {
  up_setup
  signed_esu "$STAGED"
  mkdir -m 0700 "$SYSUP"
  printf 'old\n' >"$SYSUP/.new.esu.abc123"
  run "$PRIV" update-install
  [ "$status" -eq 0 ]
  [ ! -e "$SYSUP/.new.esu.abc123" ]
  [ -z "$(find "$SYSUP" -name '.new.esu.*')" ]
}

@test "priv: update-install refuses a bad file with a short reason, not the usage line" {
  up_setup
  ln -s /etc/hostname "$STAGED"
  run --separate-stderr "$PRIV" update-install
  up_refused
  [[ "$stderr" == *"not a plain file"* ]]
  [[ "$stderr" != *Usage* ]]
}

@test "priv: update-install refuses a file bigger than 300 MB" {
  up_setup
  truncate -s 314572801 "$STAGED"
  run "$PRIV" update-install
  up_refused
}

@test "priv: update-install refuses an unsigned bundle, a bad signature and an unknown key" {
  up_setup
  good_esu "$STAGED"
  run "$PRIV" update-install
  up_refused
  # a signature over another manifest
  sign "$T/good"
  cp "$T/good/manifest.sig" "$T/old.sig"
  sed -i 's/^CREATED=.*/CREATED=2026-12-18T10:00:00Z/' "$T/good/manifest"
  cp "$T/old.sig" "$T/good/manifest.sig"
  tar_bundle "$T/good" "$STAGED"
  run "$PRIV" update-install
  up_refused
  # a key that is not in the signers files
  ssh-keygen -q -t ed25519 -N '' -C other -f "$T/key2"
  rm -f "$T/good/manifest.sig"
  sign "$T/good" emustation-update "$T/key2"
  tar_bundle "$T/good" "$STAGED"
  run "$PRIV" update-install
  up_refused
}

@test "priv: update-install accepts a key from the device signers file" {
  up_setup
  : >"$PRIV_TEST_SIGNERS/release"
  cp "$T/signers" "$PRIV_TEST_SIGNERS/device"
  signed_esu "$STAGED"
  run "$PRIV" update-install
  [ "$status" -eq 0 ]
  grep -qxF "$UP_UNIT_LINE" "$CALLS"
}

@test "priv: update-install without signer keys says that updates are off" {
  up_setup
  printf '# no keys\n' >"$PRIV_TEST_SIGNERS/release"
  signed_esu "$STAGED"
  run --separate-stderr "$PRIV" update-install
  up_refused
  [[ "$stderr" == *"Updates are off. This image has no update key."* ]]
}

@test "priv: update-install refuses another target, the same and an older version" {
  up_setup
  signed_esu "$STAGED"
  INST_TARGET=vm-amd64 run "$PRIV" update-install
  up_refused
  INST_VERSION=1.2.0 run "$PRIV" update-install
  up_refused
  INST_VERSION=1.3.0 run "$PRIV" update-install
  up_refused
}

@test "priv: update-install refuses a package that is not needed" {
  up_setup
  mkdeb emulationstation-system 1.2.0 'libfoo (>= 1)'
  mkdeb libfoo 1.0
  mkdeb evil 1.0
  mkdir_bundle "$T/evil" emulationstation-system libfoo evil
  sign "$T/evil"
  tar_bundle "$T/evil" "$STAGED"
  run "$PRIV" update-install
  up_refused
}

@test "priv: update-install refuses a bundle with a link member" {
  up_setup
  mkdir -p "$T/l/debs"
  printf 'FORMAT=1\n' >"$T/l/manifest"
  ln -s /etc/shadow "$T/l/debs/a.deb"
  (cd "$T/l" && tar -cf "$STAGED" manifest debs/a.deb)
  run "$PRIV" update-install
  up_refused
}

@test "priv: update-install exits 3 when the installed package cannot be read" {
  up_setup
  signed_esu "$STAGED"
  stub dpkg-query 'exit 1'
  run "$PRIV" update-install
  [ "$status" -eq 3 ]
  no_unit
  INST_TARGET='' run "$PRIV" update-install
  [ "$status" -eq 3 ]
  INST_TARGET='rpi4;id' run "$PRIV" update-install
  [ "$status" -eq 3 ]
  no_unit
}

# Review focus 1: the web user swaps the staged file after the copy. The timeout stub runs the
# copy and then swaps the file; the verdict must be about the copy.
@test "priv: update-install checks its own copy (good copy, bad file swapped in later)" {
  up_setup
  signed_esu "$T/good.esu"
  cp "$T/good.esu" "$STAGED"
  printf 'bad\n' >"$T/bad.esu"
  stub timeout '/usr/bin/timeout "$@"; rc=$?; cp "$SWAP" "$SWAP_TO"; exit "$rc"'
  SWAP="$T/bad.esu" SWAP_TO="$STAGED" run "$PRIV" update-install
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  cmp "$STAGED" "$T/bad.esu"
  cmp "$T/good.esu" "$SYSUP/new.esu"
  grep -qxF "$UP_UNIT_LINE" "$CALLS"
}

@test "priv: update-install checks its own copy (bad copy, good file swapped in later)" {
  up_setup
  good_esu "$STAGED"
  signed_esu "$T/good.esu"
  stub timeout '/usr/bin/timeout "$@"; rc=$?; cp "$SWAP" "$SWAP_TO"; exit "$rc"'
  SWAP="$T/good.esu" SWAP_TO="$STAGED" run "$PRIV" update-install
  up_refused
  cmp "$STAGED" "$T/good.esu"
}

@test "priv: update-install is busy while the unit exists" {
  up_setup
  signed_esu "$STAGED"
  mkdir -p "$SYSUP/new.d"
  printf 'running\n' >"$SYSUP/new.d/marker"
  UNIT_LOAD=loaded run "$PRIV" update-install
  [ "$status" -eq 1 ]
  no_unit
  # the files of the running install are not touched
  [ -f "$SYSUP/new.d/marker" ]
}

@test "priv: update-install exits 1 when the unit cannot start" {
  up_setup
  signed_esu "$STAGED"
  stub systemd-run 'exit 1'
  run "$PRIV" update-install
  [ "$status" -eq 1 ]
  grep -qxF "$UP_UNIT_LINE" "$CALLS"
}

@test "priv: update-install exits 3 when the unit state cannot be read" {
  up_setup
  signed_esu "$STAGED"
  stub systemctl 'exit 1'
  run "$PRIV" update-install
  [ "$status" -eq 3 ]
  no_unit
}

@test "priv: update-install refuses a root folder that is a symlink or a file" {
  up_setup
  signed_esu "$STAGED"
  mkdir -p "$T/other"
  ln -s "$T/other" "$SYSUP"
  run "$PRIV" update-install
  [ "$status" -eq 1 ]
  [ -z "$(ls -A "$T/other")" ]
  rm -f "$SYSUP"
  : >"$SYSUP"
  run "$PRIV" update-install
  [ "$status" -eq 1 ]
  no_unit
}

@test "priv: update-install fixes the mode of an existing root folder" {
  up_setup
  signed_esu "$STAGED"
  mkdir -m 0755 "$SYSUP"
  run "$PRIV" update-install
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$SYSUP")" = 700 ]
}

@test "priv: update-install uses fixed root paths (test overrides only when not root)" {
  grep -qx 'UP_ESU_LIB=/usr/lib/emulationstation/esu.sh' "$PRIV"
  grep -qx 'UP_DIR=/var/lib/emulationstation-system/update' "$PRIV"
  grep -qx 'UP_SIGNERS=/etc/emulationstation-system/signers' "$PRIV"
  grep -qx 'UP_STAGED=/var/lib/emulationstation-web/update/incoming.esu' "$PRIV"
}
