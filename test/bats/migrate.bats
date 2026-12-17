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

# Migration of an image from before the package (spec 2026-12-17-update-bundle-design.md 4.10):
# package/DEBIAN/preinst install, postrm abort-install, postinst (calls migrate.sh) and
# package/usr/lib/emulationstation/provision/migrate.sh on a fake root shaped like an old image.
# shellcheck disable=SC2016,SC2030,SC2031,SC2034,SC2154

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  M="$ROOT/package/usr/lib/emulationstation/provision/migrate.sh"
  D="$ROOT/package/DEBIAN"
  T="$BATS_TEST_TMPDIR"
  R="$T/root"
  STUBS="$T/stubs"
  CALLS="$T/calls"
  UID_ME=$(id -u)
  mkdir -p "$STUBS" "$R"
  : >"$CALLS"
  export CALLS
  local c
  for c in systemctl chown; do
    printf '#!/bin/bash\necho "%s $*" >>"$CALLS"\n' "$c" >"$STUBS/$c"
  done
  # runuser stub: writes the call down, then runs the command (a test cannot change the user)
  printf '#!/bin/bash\necho "runuser $*" >>"$CALLS"\nwhile [ "$1" != -- ]; do shift; done\nshift\nexec "$@"\n' >"$STUBS/runuser"
  # dpkg-query -S: no package owns the file, except the paths listed in $T/owned
  printf '#!/bin/bash\necho "dpkg-query $*" >>"$CALLS"\n[ "$1" = -S ] && grep -qxF -- "$2" "%s/owned" 2>/dev/null && { echo "x: $2"; exit 0; }\nexit 1\n' "$T" >"$STUBS/dpkg-query"
  chmod +x "$STUBS"/*
}

SIGNER='owner@example ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ1x4n+K2bq3q1j0v2kQx8m5Yc7mJ9o0r9pQ2rN3s4t5 owner'

# put <path> <content> [mode] : a file with fixed content
put() {
  mkdir -p "$(dirname "$R$1")"
  printf '%s\n' "$2" >"$R$1"
  chmod "${3:-0644}" "$R$1"
}

# OLD_ETC: the old overlay files in /etc (the list of preinst)
OLD_ETC="/etc/NetworkManager/conf.d/emulationstation.conf /etc/fail2ban/filter.d/emulationstation-web.conf
/etc/fail2ban/jail.d/emulationstation.conf /etc/profile.d/20-emulationstation-sbin.sh
/etc/profile.d/30-emulationstation-session.sh /etc/ssh/sshd_config.d/10-emulationstation.conf
/etc/sudoers.d/emulationstation /etc/systemd/resolved.conf.d/10-emulationstation.conf
/etc/systemd/system/fail2ban.service.d/after-nftables.conf /etc/systemd/system/getty@tty1.service.d/autologin.conf
/etc/systemd/system/nftables.service.d/keep-f2b.conf /etc/systemd/system/ssh.socket.d/10-emulationstation.conf
/etc/tmpfiles.d/emulationstation.conf"

# old_image <kind> : a fake root like an image from before the package (kind rpi4|vm), with device
# data markers. The package files are unpacked already (as dpkg does before postinst).
old_image() {
  local kind=${1:-rpi4} f u
  for f in es-session firstboot nmwifi.sh priv webui-install wifi-apply; do
    put "/usr/local/lib/emulationstation/$f" "old $f" 0755
  done
  put /usr/local/lib/emulationstation/firstboot.conf "TARGET_KIND=$kind"
  put /usr/local/lib/emulationstation/build-report.txt old-report
  put /usr/local/bin/emulationstation-web old-binary 0755
  put /usr/local/bin/owner-tool marker-tool 0755
  mkdir -p "$R/etc/systemd/system/multi-user.target.wants"
  for u in web firstboot cpu; do
    [ "$kind" = rpi4 ] || [ "$u" != cpu ] || continue
    put "/etc/systemd/system/emulationstation-$u.service" "old unit $u"
    ln -s "/etc/systemd/system/emulationstation-$u.service" \
      "$R/etc/systemd/system/multi-user.target.wants/emulationstation-$u.service"
  done
  for u in web firstboot cpu; do
    put "/lib/systemd/system/emulationstation-$u.service" "new unit $u"
  done
  ln -s /lib/systemd/system/ssh.service "$R/etc/systemd/system/multi-user.target.wants/ssh.service"
  for f in $OLD_ETC; do
    put "$f" "old $f"
  done
  put /etc/nftables.conf old-firewall
  put /home/emulationstation/.ssh/webui-update secret-key 0600
  put /home/emulationstation/.ssh/webui-update-known_hosts hosts 0600
  put /home/emulationstation/.ssh/authorized_keys marker-authorized 0600
  put /var/lib/emulationstation-web/update/work.ab12/repo/file x
  put /var/lib/emulationstation-web/update/work.cd34 x
  put /var/lib/emulationstation-web/update/staged marker-staged
  put /etc/emulationstation-web/update-signers "$(printf '# signers\n\n%s' "$SIGNER")"
  # device data
  put /etc/emulationstation-web/web.conf $'WEB_USER=marker\nWEB_PASSWORD_HASH=marker' 0600
  put /etc/emulationstation-web/tls/server.key marker-key 0600
  put /etc/NetworkManager/system-connections/emulationstation-wifi.nmconnection marker-wifi 0600
  put /etc/ssh/ssh_host_ed25519_key marker-host-key 0600
  put /etc/sudoers.d/owner 'marker ALL=(ALL) ALL' 0440
  put /opt/retropie/configs/all/autostart.sh marker-autostart
  put /etc/hostname marker-host
}

MARKERS="usr/local/bin/owner-tool home/emulationstation/.ssh/authorized_keys
var/lib/emulationstation-web/update/staged etc/emulationstation-web/web.conf
etc/emulationstation-web/tls/server.key etc/NetworkManager/system-connections/emulationstation-wifi.nmconnection
etc/ssh/ssh_host_ed25519_key etc/sudoers.d/owner opt/retropie/configs/all/autostart.sh etc/hostname
etc/nftables.conf etc/emulationstation-web/update-signers"

# marker_state : mode and content hash of every marker
marker_state() {
  local f
  for f in $MARKERS; do
    printf '%s %s %s\n' "$f" "$(stat -c '%F %a' "$R/$f")" "$(sha256sum <"$R/$f" | cut -c1-64)"
  done
}

# snap : every path with type, mode and link target, and the content hash of every file
snap() {
  (cd "$R" && find . -printf '%p %y %m %l\n' | LC_ALL=C sort && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum)
}

# run_migrate [live] : runs migrate.sh on the fake root with the stubs (live = 1: as a live system
# with a running systemd)
run_migrate() {
  local sd="$T/no-systemd"
  if [ "${1:-}" = 1 ]; then
    sd="$T/systemd-run"
    mkdir -p "$sd"
  fi
  run env PATH="$STUBS:$PATH" PROVISION_ROOT="$R" CHOWN="$STUBS/chown" RUNUSER="$STUBS/runuser" \
    PV_TEST_LIVE="${1:-}" PV_SYSTEMD_DIR="$sd" PV_TEST_ROOT_UID="${ROOT_UID:-$UID_ME}" \
    PV_TEST_SIGNERS_UID="${SIGNERS_UID:-$UID_ME}" EMUSTATION_TARGET=rpi4 bash "$M"
}

# run_preinst <args...> : runs preinst on the fake root
run_preinst() {
  run env PATH="$STUBS:$PATH" PKG_TEST_ROOT="$R" PKG_TEST_ROOT_UID="${ROOT_UID:-$UID_ME}" bash "$D/preinst" "$@"
}

# list_of <script> : the OLD_ETC list of a maintainer script, one path per line
list_of() {
  sed -n '/^OLD_ETC="/,/"$/p' "$D/$1" | tr -d '"' | sed 's/^OLD_ETC=//'
}

# --- preinst / postrm ---------------------------------------------------------------

@test "preinst and postrm have the same list; it covers every package /etc file except the new ones" {
  local f new
  [ -n "$(list_of preinst)" ]
  [ "$(list_of preinst)" = "$(list_of postrm)" ]
  [ "$(list_of preinst | tr '\n' ' ' | xargs)" = "$(echo "$OLD_ETC" | xargs)" ]
  # new in the package (no old file at that path): not in the list
  new="/etc/emulationstation-system/nftables.conf /etc/systemd/system/nftables.service.d/emulationstation.conf"
  while IFS= read -r f; do
    f=/${f#./}
    case " $new " in *" $f "*) continue ;; esac
    list_of preinst | grep -qxF -- "$f" || { echo "not in the list: $f"; return 1; }
  done < <(cd "$ROOT/package" && find ./etc -type f)
}

@test "preinst install (first install): old unowned files in root folders move to .pre-package" {
  old_image rpi4
  local f before
  before=$(marker_state)
  run_preinst install
  [ "$status" -eq 0 ]
  for f in $OLD_ETC; do
    [ ! -e "$R$f" ] || { echo "not moved: $f"; return 1; }
    [ "$(cat "$R$f.pre-package")" = "old $f" ]
  done
  [ "$(marker_state)" = "$before" ]
  # a second run changes nothing
  before=$(snap)
  run_preinst install
  [ "$status" -eq 0 ]
  [ "$(snap)" = "$before" ]
}

@test "preinst install: owned files, symlinks and folders of another user are left; upgrade and old config do nothing" {
  old_image rpi4
  printf '/etc/tmpfiles.d/emulationstation.conf\n' >"$T/owned"
  rm "$R/etc/profile.d/20-emulationstation-sbin.sh"
  printf 'outside\n' >"$T/outside"
  ln -s "$T/outside" "$R/etc/profile.d/20-emulationstation-sbin.sh"
  run_preinst install
  [ "$status" -eq 0 ]
  [ -f "$R/etc/tmpfiles.d/emulationstation.conf" ]
  [ ! -e "$R/etc/tmpfiles.d/emulationstation.conf.pre-package" ]
  [ -L "$R/etc/profile.d/20-emulationstation-sbin.sh" ]
  [ ! -e "$R/etc/profile.d/20-emulationstation-sbin.sh.pre-package" ]
  [ "$(cat "$T/outside")" = outside ]
  [ ! -e "$R/etc/sudoers.d/emulationstation" ]
  # folders that do not belong to root: nothing is moved
  rm -rf "$R"
  mkdir -p "$R"
  old_image rpi4
  ROOT_UID=0 run_preinst install
  [ "$status" -eq 0 ]
  [[ $output == *"left as it is"* ]]
  [ -f "$R/etc/sudoers.d/emulationstation" ]
  [ -z "$(find "$R" -name '*.pre-package')" ]
  # install with an old version (config files left from a removal), upgrade: nothing moves
  run_preinst install 1.0.0
  [ "$status" -eq 0 ]
  run_preinst upgrade 1.0.0
  [ "$status" -eq 0 ]
  [ -z "$(find "$R" -name '*.pre-package')" ]
}

@test "preinst install: an existing .pre-package file is kept; the file is left with a warning" {
  old_image rpi4
  put /etc/sudoers.d/emulationstation.pre-package older-copy
  run_preinst install
  [ "$status" -eq 0 ]
  [[ $output == *"emulationstation.pre-package exists already"* ]]
  [ "$(cat "$R/etc/sudoers.d/emulationstation.pre-package")" = older-copy ]
  [ "$(cat "$R/etc/sudoers.d/emulationstation")" = "old /etc/sudoers.d/emulationstation" ]
  # the other files are moved
  [ -f "$R/etc/tmpfiles.d/emulationstation.conf.pre-package" ]
}

@test "postrm abort-install: the old files come back when the package put none there" {
  old_image rpi4
  run_preinst install
  [ "$status" -eq 0 ]
  put /etc/tmpfiles.d/emulationstation.conf new-from-package
  run env PKG_TEST_ROOT="$R" bash "$D/postrm" abort-install
  [ "$status" -eq 0 ]
  [ "$(cat "$R/etc/sudoers.d/emulationstation")" = "old /etc/sudoers.d/emulationstation" ]
  [ ! -e "$R/etc/sudoers.d/emulationstation.pre-package" ]
  [ "$(cat "$R/etc/tmpfiles.d/emulationstation.conf")" = new-from-package ]
  [ -f "$R/etc/tmpfiles.d/emulationstation.conf.pre-package" ]
  # other actions do nothing
  run env PKG_TEST_ROOT="$R" bash "$D/postrm" remove
  [ "$status" -eq 0 ]
  [ -f "$R/etc/tmpfiles.d/emulationstation.conf.pre-package" ]
}

# --- migrate.sh ---------------------------------------------------------------------

@test "migrate.sh: preinst + migrate give the new state; markers unchanged; a second run is a no-op" {
  local before after
  old_image rpi4
  before=$(marker_state)
  run_preinst install
  [ "$status" -eq 0 ]
  run_migrate
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  # units: old files and their links are gone, enabled again (systemctl stub), no daemon-reload in a chroot
  for u in web firstboot cpu; do
    [ ! -e "$R/etc/systemd/system/emulationstation-$u.service" ]
    [ ! -L "$R/etc/systemd/system/multi-user.target.wants/emulationstation-$u.service" ]
    grep -qxF "systemctl enable emulationstation-$u.service" "$CALLS"
  done
  [ -L "$R/etc/systemd/system/multi-user.target.wants/ssh.service" ]
  run ! grep -q daemon-reload "$CALLS"
  # device files moved
  [ "$(cat "$R/var/lib/emulationstation-system/firstboot.conf")" = TARGET_KIND=rpi4 ]
  [ "$(cat "$R/var/lib/emulationstation-system/build-report.txt")" = old-report ]
  [ "$(stat -c %a "$R/var/lib/emulationstation-system")" = 755 ]
  # signers copied (the old file stays for the old self-update)
  [ "$(cat "$R/etc/emulationstation-system/signers/device")" = "$(cat "$R/etc/emulationstation-web/update-signers")" ]
  [ "$(stat -c %a "$R/etc/emulationstation-system/signers/device")" = 644 ]
  [ "$(stat -c %a "$R/etc/emulationstation-system/signers")" = 755 ]
  # old files gone
  [ ! -e "$R/usr/local/lib/emulationstation" ]
  [ ! -e "$R/usr/local/bin/emulationstation-web" ]
  [ ! -e "$R/home/emulationstation/.ssh/webui-update" ]
  [ ! -e "$R/home/emulationstation/.ssh/webui-update-known_hosts" ]
  [ -z "$(find "$R/var/lib/emulationstation-web/update" -name 'work.*')" ]
  after=$(marker_state)
  [ "$before" = "$after" ] || { diff <(echo "$before") <(echo "$after"); return 1; }
  # the second run (and preinst again) change nothing
  before=$(snap)
  : >"$CALLS"
  run_preinst install
  run_migrate
  [ "$status" -eq 0 ]
  [ "$(snap)" = "$before" ]
  run ! grep -q systemctl "$CALLS"
}

@test "migrate.sh: live system: user files removed as the web user, daemon-reload, units enabled again; vm has no cpu link" {
  old_image vm
  run_migrate 1
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qF "runuser -u emulationstation -- rm -rf -- $R/home/emulationstation/.ssh/webui-update" "$CALLS"
  grep -qF "runuser -u emulationstation -- rm -rf -- $R/var/lib/emulationstation-web/update/work." "$CALLS"
  grep -qxF 'systemctl daemon-reload' "$CALLS"
  # daemon-reload before enable
  [ "$(grep -n daemon-reload "$CALLS" | cut -d: -f1)" -lt "$(grep -n 'enable emulationstation-web' "$CALLS" | cut -d: -f1)" ]
  run ! grep -q 'enable emulationstation-cpu' "$CALLS"
  [ ! -e "$R/home/emulationstation/.ssh/webui-update" ]
  [ -f "$R/home/emulationstation/.ssh/authorized_keys" ]
}

@test "migrate.sh: a new image (no old folder) is not touched" {
  put /etc/emulationstation-web/update-signers "$SIGNER"
  put /home/emulationstation/.ssh/webui-update key 0600
  local before
  before=$(snap)
  run_migrate 1
  [ "$status" -eq 0 ]
  [ "$(snap)" = "$before" ]
  [ ! -s "$CALLS" ]
}

@test "migrate.sh: existing new files win; symlinks are not followed or moved" {
  old_image rpi4
  put /var/lib/emulationstation-system/firstboot.conf new-conf
  put /etc/emulationstation-system/signers/device new-signers
  rm "$R/usr/local/lib/emulationstation/build-report.txt"
  printf 'secret\n' >"$T/outside"
  ln -s "$T/outside" "$R/usr/local/lib/emulationstation/build-report.txt"
  # a masked old unit (symlink to /dev/null) is left and not enabled
  rm "$R/etc/systemd/system/emulationstation-cpu.service"
  ln -s /dev/null "$R/etc/systemd/system/emulationstation-cpu.service"
  # an enable link to the new unit path stays
  rm "$R/etc/systemd/system/multi-user.target.wants/emulationstation-web.service"
  ln -s /lib/systemd/system/emulationstation-web.service "$R/etc/systemd/system/multi-user.target.wants/emulationstation-web.service"
  run_migrate
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$R/var/lib/emulationstation-system/firstboot.conf")" = new-conf ]
  [ "$(cat "$R/etc/emulationstation-system/signers/device")" = new-signers ]
  [ ! -e "$R/var/lib/emulationstation-system/build-report.txt" ]
  [ "$(cat "$T/outside")" = secret ]
  [ -L "$R/etc/systemd/system/emulationstation-cpu.service" ]
  run ! grep -q 'enable emulationstation-cpu' "$CALLS"
  run ! grep -q 'enable emulationstation-web' "$CALLS"
  [ -L "$R/etc/systemd/system/multi-user.target.wants/emulationstation-web.service" ]
  [ ! -e "$R/usr/local/lib/emulationstation" ]
}

@test "migrate.sh: the old signers file is copied only when root made it and it has only signer lines" {
  local bad
  for bad in owner symlink hardlink fifo lines nokey binary big; do
    rm -rf "$R" "$T/second-link"
    mkdir -p "$R"
    old_image rpi4
    local s="$R/etc/emulationstation-web/update-signers" uid=$UID_ME
    case $bad in
      owner) uid=0 ;; # the test files do not belong to uid 0: like a file of the web user
      symlink) rm "$s" && printf '%s\n' "$SIGNER" >"$T/real" && ln -s "$T/real" "$s" ;;
      hardlink) ln "$s" "$T/second-link" ;;
      fifo) rm "$s" && mkfifo "$s" ;;
      lines) printf '%s\nrm -rf /\n' "$SIGNER" >"$s" ;;
      nokey) printf '# only a comment\n\n' >"$s" ;;
      binary) printf '%s\n\001\n' "$SIGNER" >"$s" ;;
      big) { printf '%s\n' "$SIGNER"; head -c 1100000 /dev/zero | tr '\0' '#'; } >"$s" ;;
    esac
    SIGNERS_UID=$uid run_migrate
    [ "$status" -eq 0 ] || { echo "$bad: $output"; return 1; }
    [ ! -e "$R/etc/emulationstation-system/signers/device" ] || { echo "$bad: copied"; return 1; }
    [[ $output == *"not copied"* ]] || { echo "$bad: $output"; return 1; }
  done
}

@test "migrate.sh: an unknown file in the old folder stays, with a warning" {
  old_image rpi4
  put /usr/local/lib/emulationstation/owner-note marker
  run_migrate
  [ "$status" -eq 0 ]
  [[ $output == *"left as they are: owner-note"* ]]
  [ "$(cat "$R/usr/local/lib/emulationstation/owner-note")" = marker ]
  [ ! -e "$R/usr/local/lib/emulationstation/priv" ]
  # a second run is a no-op
  local before
  before=$(snap)
  run_migrate
  [ "$status" -eq 0 ]
  [ "$(snap)" = "$before" ]
}

# --- postinst -----------------------------------------------------------------------

@test "postinst configure: migrate.sh runs before run.sh on the first install only, without test overrides" {
  local s
  for s in run migrate; do
    printf '#!/bin/bash\necho "%s root=[$PROVISION_ROOT] target=[$EMUSTATION_TARGET] uid=[${PV_TEST_ROOT_UID-unset}${PV_TEST_SIGNERS_UID-}${PV_TMP-}] runuser=[${RUNUSER-unset}] live=[${PV_TEST_LIVE-unset}]" >>"$CALLS"\n' "$s" >"$T/$s.sh"
    chmod +x "$T/$s.sh"
  done
  printf '#!/bin/bash\necho rpi4\n' >"$STUBS/dpkg-query"
  run env PATH="$STUBS:$PATH" PROVISION_RUN="$T/run.sh" PROVISION_MIGRATE="$T/migrate.sh" PV_TEST_ROOT_UID=5 PV_TEST_SIGNERS_UID=6 PV_TMP=/etc \
    RUNUSER=/bin/true PV_TEST_LIVE=1 bash "$D/postinst" configure
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = $'migrate root=[] target=[rpi4] uid=[unset] runuser=[unset] live=[unset]\nrun root=[] target=[rpi4] uid=[unset] runuser=[unset] live=[unset]' ]
  : >"$CALLS"
  run env PATH="$STUBS:$PATH" PROVISION_RUN="$T/run.sh" PROVISION_MIGRATE="$T/migrate.sh" bash "$D/postinst" configure 1.0.0
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = 'run root=[] target=[rpi4] uid=[unset] runuser=[unset] live=[unset]' ]
  # a failing migration stops postinst before run.sh
  : >"$CALLS"
  printf '#!/bin/bash\nexit 1\n' >"$T/migrate.sh"
  run env PATH="$STUBS:$PATH" PROVISION_RUN="$T/run.sh" PROVISION_MIGRATE="$T/migrate.sh" bash "$D/postinst" configure
  [ "$status" -ne 0 ]
  [ ! -s "$CALLS" ]
  # a missing migrate.sh is an error on the first install
  run env PATH="$STUBS:$PATH" PROVISION_RUN="$T/run.sh" PROVISION_MIGRATE="$T/none.sh" bash "$D/postinst" configure
  [ "$status" -ne 0 ]
  [[ $output == *"missing or not executable"* ]]
}

@test "postinst: the dpkg-maintscript-helper list is there (empty, with a how-to)" {
  grep -q 'dpkg-maintscript-helper rm_conffile' "$D/postinst"
  grep -q 'dpkg-maintscript-helper mv_conffile' "$D/postinst"
  run grep -E '^[^#]*dpkg-maintscript-helper' "$D/postinst"
  [ "$status" -eq 1 ]
}

@test "migrate.sh: a signers file with options and comment lines is copied" {
  old_image rpi4
  printf '# release keys\n  \n%s\nci@example namespaces="emustation-update" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA== ci\n' "$SIGNER" \
    >"$R/etc/emulationstation-web/update-signers"
  run_migrate
  [ "$status" -eq 0 ]
  cmp "$R/etc/emulationstation-web/update-signers" "$R/etc/emulationstation-system/signers/device"
}

@test "lib.sh: PV_TMP from the environment is not used; pv_tmpdir makes its own folder and removes it" {
  mkdir -p "$T/keep"
  : >"$T/keep/file"
  run env PV_TMP="$T/keep" bash -c '. "$1"; pv_tmpdir; echo "$PV_TMP"' sh "$ROOT/package/usr/lib/emulationstation/provision/lib.sh"
  [ "$status" -eq 0 ]
  [ "$output" != "$T/keep" ]
  [ ! -e "$output" ]
  [ -f "$T/keep/file" ]
}
