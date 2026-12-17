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

# shellcheck shell=bash
# Shared app-layer checks for test/rpi4-static.sh and test/vm-static.sh (spec 8): SSH, firewall,
# fail2ban, theme, units, first boot files and leftovers. Sourced by both scripts.
# The caller defines R (root of the image), BOOT (boot directory in the image without a leading
# slash, boot/firmware or boot/efi), and the helpers check, is_wanted, has_line, passwd_field and
# root_path.
# The predicates are called indirectly through check():
# shellcheck disable=SC2317

# ini_value <file> <section> <key> : value of "key = value" inside [section]
ini_value() {
  awk -v s="$2" -v k="$3" '
    /^[[:space:]]*\[/ { cur = $0; gsub(/[][[:space:]]/, "", cur); next }
    cur == s {
      line = $0
      sub(/^[[:space:]]+/, "", line)
      if (index(line, k) == 1) {
        rest = substr(line, length(k) + 1)
        if (rest ~ /^[[:space:]]*=/) {
          sub(/^[[:space:]]*=[[:space:]]*/, "", rest)
          sub(/[[:space:]]+$/, "", rest)
          print rest
          found = 1
        }
      }
    }
    END { exit !found }' "$1" 2>/dev/null
}
# ini_is <file> <section> <key> <expected>
ini_is() { [ "$(ini_value "$1" "$2" "$3" || true)" = "$4" ]; }
# jail_ok <jail> <port> <filter> : the jail has the values of the spec (section 5.3)
jail_ok() {
  local f=$R/etc/fail2ban/jail.d/emulationstation.conf
  ini_is "$f" "$1" enabled true &&
    ini_is "$f" "$1" filter "$3" &&
    ini_is "$f" "$1" port "$2" &&
    ini_is "$f" "$1" maxretry 5 &&
    ini_is "$f" "$1" findtime 1h &&
    ini_is "$f" "$1" bantime 1h
}
sshd_line() { has_line etc/ssh/sshd_config.d/10-emulationstation.conf "$1"; }
nft_conf_ok() {
  local f=$R/etc/emulationstation-system/nftables.conf
  [ -f "$f" ] &&
    grep -qE '^[[:space:]]*tcp dport \{ 11911, 11944 \} accept[[:space:]]*$' "$f" &&
    grep -qE 'hook input priority filter; policy drop;' "$f" &&
    [ "$(grep -c 'dport' "$f")" -eq 3 ]
}
# nft_hotspot_ok : the two hotspot lines (spec 2026-12-17-wifi-hotspot-design.md 4.4), in the input
# chain, and the forward chain still drops
nft_hotspot_ok() {
  local f=$R/etc/emulationstation-system/nftables.conf
  [ -f "$f" ] &&
    grep -qE '^[[:space:]]*iifname "wlan0" udp sport 68 udp dport 67 accept[[:space:]]*$' "$f" &&
    grep -qE '^[[:space:]]*iifname "wlan0" ip saddr 10\.42\.0\.0/24 meta l4proto \{ tcp, udp \} th dport 53 accept[[:space:]]*$' "$f" &&
    grep -qE 'hook forward priority filter; policy drop;' "$f"
}
es_theme_ok() {
  local dir
  dir=$(root_path /home/emulationstation/.emulationstation)
  [ -d "$dir/themes/es-epicnoir" ] && [ -n "$(find "$dir/themes/es-epicnoir" -maxdepth 1 -name 'theme.xml' -print -quit 2>/dev/null)" ]
}
es_themeset_ok() {
  local dir
  dir=$(root_path /home/emulationstation/.emulationstation)
  grep -q '<string name="ThemeSet" value="es-epicnoir" />' "$dir/es_settings.cfg" 2>/dev/null
}
# es_owned <path below ~/.emulationstation> : the path and everything below it belong to
# emulationstation (numbers from the image's passwd); the ~/.emulationstation symlink is followed
es_owned() {
  local dir uid gid
  dir=$(root_path /home/emulationstation/.emulationstation)
  uid=$(passwd_field emulationstation 3) && gid=$(passwd_field emulationstation 4) || return 1
  [ -e "$dir/$1" ] && [ -z "$(find "$dir/$1" \( ! -uid "$uid" -o ! -gid "$gid" \) -print -quit 2>/dev/null)" ]
}
# autostart_ok : RetroPie's autostart.sh is the "yes" form (only the es-session exec) or the "no"
# form (the off hint and no exec line), spec 2026-10-31-es-autostart-design.md 3.2
autostart_ok() {
  local f="$R/opt/retropie/configs/all/autostart.sh"
  [ -f "$f" ] || return 1
  [ "$(cat "$f")" = 'exec /usr/lib/emulationstation/es-session' ] && return 0
  grep -q 'EmulationStation autostart is off' "$f" && ! grep -qE '^[[:space:]]*exec[[:space:]]' "$f"
}
# webui_custom_ok : the custom web UI folder is a real folder, everything in it belongs to
# emulationstation and nothing is a symlink (spec 2026-10-31-webui-custom-design.md 3.2)
webui_custom_ok() {
  local d=$R/home/emulationstation/webui-custom uid gid
  uid=$(passwd_field emulationstation 3) && gid=$(passwd_field emulationstation 4) || return 1
  [ -d "$d" ] && [ ! -L "$d" ] &&
    [ -z "$(find "$d" \( -type l -o ! -uid "$uid" -o ! -gid "$gid" \) -print -quit 2>/dev/null)" ]
}
# cpu_unit_ok : the boot unit of the CPU speed limit is a oneshot that runs priv cpu-apply and
# opens nothing (spec 2026-10-31-cpu-limit-design.md 3.2)
cpu_unit_ok() {
  local f=$R/lib/systemd/system/emulationstation-cpu.service
  grep -qx 'Type=oneshot' "$f" 2>/dev/null &&
    grep -qx 'ExecStart=/usr/lib/emulationstation/priv cpu-apply' "$f" &&
    ! grep -qE 'Listen|Socket|Port' "$f"
}
# c64music_ok : when VICE's vsid is in the image, es_systems.cfg has the c64music system for .sid
# and runcommand starts vsid by default (spec 2026-10-31-c64-music-vm-systems-design.md 3.2).
# Without vsid there is nothing to check (a failed vice build is in the report).
c64music_ok() {
  local cfg=$R/etc/emulationstation/es_systems.cfg emu=$R/opt/retropie/configs/c64music/emulators.cfg
  [ -x "$R/opt/retropie/emulators/vice/bin/vsid" ] || return 0
  grep -q '<name>c64music</name>' "$cfg" 2>/dev/null &&
    grep -q '<extension>.sid .SID</extension>' "$cfg" &&
    grep -qx 'default = "vice-vsid"' "$emu" 2>/dev/null &&
    grep -qx 'vice-vsid = "/opt/retropie/emulators/vice/bin/vice.sh vsid %ROM%"' "$emu" &&
    [ -d "$R/home/emulationstation/RetroPie/roms/c64music" ]
}
# vice_joy_ok : when VICE is in the image, port 1 = keyset 2, port 2 = keyset 1, keysets on, and
# RETURN on pad button 2 (spec 2026-10-31-c64-music-vm-systems-design.md 3.2c)
vice_joy_ok() {
  local rc=$R/opt/retropie/configs/c64/sdl-vicerc
  [ -d "$R/opt/retropie/configs/c64" ] || return 0
  grep -qx 'JoyDevice1=3' "$rc" 2>/dev/null && grep -qx 'JoyDevice2=2' "$rc" &&
    grep -qx 'KeySetEnable=1' "$rc" && grep -qx 'KeySet1Fire=32' "$rc" && grep -qx 'KeySet2Fire=13' "$rc" &&
    grep -qx '0 1 2 2 0 1' "$R/opt/retropie/configs/c64/sdl-joymap-C64.vjm" 2>/dev/null
}
# wifi_apply_ok : the Wi-Fi root script is a root file with mode 0755 (spec
# 2026-12-17-wifi-hotspot-design.md 4.9). The owner is checked when the check runs as root.
wifi_apply_ok() {
  local f=$R/usr/lib/emulationstation/wifi-apply
  [ -f "$f" ] && [ ! -L "$f" ] && [ "$(stat -c %a "$f" 2>/dev/null)" = 755 ] || return 1
  [ "$(id -u)" -ne 0 ] || [ "$(stat -c %u:%g "$f")" = 0:0 ]
}
# webui_version_ok : "emulationstation-web version" prints x.y.z. The binary runs only if it fits the
# CPU of this host; for a foreign CPU the caller prints a SKIP line (see webui_version_runnable).
webui_version_ok() {
  local out
  out=$(timeout 10 "$R/usr/bin/emulationstation-web" version 2>/dev/null </dev/null) || return 1
  [[ $out =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}
# webui_version_runnable : true if the web binary is a script or an ELF file for the CPU of this host
webui_version_runnable() {
  local kind
  kind=$(file -b "$R/usr/bin/emulationstation-web" 2>/dev/null) || return 1
  case "$kind" in
    *ELF*)
      case "$(uname -m)" in
        x86_64) [[ $kind == *x86-64* ]] ;;
        aarch64 | arm64) [[ $kind == *aarch64* ]] ;;
        *) return 1 ;;
      esac
      ;;
    *) return 0 ;;
  esac
}
# nft_dropin_ok : the nftables drop-in resets and sets ExecStart and ExecReload to our firewall file
nft_dropin_ok() {
  local f=$R/etc/systemd/system/nftables.service.d/emulationstation.conf
  local cmd='/usr/sbin/nft -f /etc/emulationstation-system/nftables.conf'
  [ -f "$f" ] &&
    grep -qxF 'ExecStart=' "$f" && grep -qxF "ExecStart=$cmd" "$f" &&
    grep -qxF 'ExecReload=' "$f" && grep -qxF "ExecReload=$cmd" "$f"
}
# our_units_ok : the web and first boot units are in /lib/systemd/system
our_units_ok() {
  [ -f "$R/lib/systemd/system/emulationstation-web.service" ] &&
    [ -f "$R/lib/systemd/system/emulationstation-firstboot.service" ]
}
# package_installed : the image's dpkg status file has emulationstation-system as "install ok
# installed" (read with awk, so the check also works without dpkg on the host)
package_installed() {
  awk 'BEGIN { RS = ""; FS = "\n" }
    { p = 0; st = 0
      for (i = 1; i <= NF; i++) {
        if ($i == "Package: emulationstation-system") p = 1
        if ($i == "Status: install ok installed") st = 1
      }
      if (p && st) found = 1 }
    END { exit found ? 0 : 1 }' "$R/var/lib/dpkg/status" 2>/dev/null
}
# current_esu_ok : the image keeps its own bundle: update/current.esu is a plain file, mode 600, in
# update/ (mode 700)
current_esu_ok() {
  local d=$R/var/lib/emulationstation-system/update
  [ -d "$d" ] && [ ! -L "$d" ] && [ "$(stat -c %a "$d")" = 700 ] &&
    [ -f "$d/current.esu" ] && [ ! -L "$d/current.esu" ] && [ -s "$d/current.esu" ] &&
    [ "$(stat -c %a "$d/current.esu")" = 600 ]
}
# no_old_lib : nothing is left at the old paths below /usr/local
no_old_lib() {
  [ ! -e "$R/usr/local/lib/emulationstation" ] && [ ! -e "$R/usr/local/bin/emulationstation-web" ]
}
# update_install_ok : the update root script is a root file with mode 0755 (spec
# 2026-12-17-update-bundle-design.md 4.6). The owner is checked when the check runs as root.
update_install_ok() {
  local f=$R/usr/lib/emulationstation/update-install
  [ -f "$f" ] && [ ! -L "$f" ] && [ "$(stat -c %a "$f" 2>/dev/null)" = 755 ] || return 1
  [ "$(id -u)" -ne 0 ] || [ "$(stat -c %u:%g "$f")" = 0:0 ]
}
# checks_package : the package checks of the app layer (installed package, kept bundle, no old paths)
checks_package() {
  check "package emulationstation-system is installed (dpkg status)" package_installed
  check "bundle kept as /var/lib/emulationstation-system/update/current.esu (600, folder 700)" current_esu_ok
  check "update-install: root file, mode 755" update_install_ok
  check "no /usr/local/lib/emulationstation and no /usr/local/bin/emulationstation-web" no_old_lib
}
checks_webui_update() {
  check "web.conf: UPDATE_URL present" web_conf_key UPDATE_URL
  if webui_version_runnable; then
    check "emulationstation-web version prints x.y.z" webui_version_ok
  else
    echo "SKIP: emulationstation-web version (the binary is for another CPU than this host)"
  fi
}
ui_dir_set() { grep -qx 'UI_DIR=/home/emulationstation/webui-custom' "$R/etc/emulationstation-web/web.conf" 2>/dev/null; }
machine_id_unset() { [ "$(cat "$R/etc/machine-id" 2>/dev/null)" = uninitialized ]; }
no_host_keys() { ! compgen -G "$R/etc/ssh/ssh_host_*" >/dev/null; }
no_ssh_socket() { [ ! -e "$R/etc/systemd/system/sockets.target.wants/ssh.socket" ]; }
no_build_leftovers() {
  [ ! -e "$R/root/provision" ] &&
    [ -z "$(find "$R/root" "$R/tmp" "$R/var/tmp" "$R/home" "$R/etc" -name 'build.env' -print -quit 2>/dev/null)" ]
}
sudoers_ok() {
  local f=$R/etc/sudoers.d/emulationstation
  [ "$(stat -c %a "$f" 2>/dev/null)" = 440 ] &&
    grep -qxF 'emulationstation ALL=(root) NOPASSWD: /usr/sbin/reboot, /usr/sbin/poweroff, /usr/lib/emulationstation/priv' "$f"
}
boot_example_ok() {
  [ -s "$R/$BOOT/emulationstation.txt.example" ] &&
    cmp -s "$R/$BOOT/emulationstation.txt.example" "$ROOT/overlay/boot-template/emulationstation.txt.example"
}
firstboot_ok() {
  [ -x "$R/usr/lib/emulationstation/firstboot" ] &&
    [ -f "$R/var/lib/emulationstation-system/firstboot.conf" ] &&
    grep -qx "BOOT_DIR=/$BOOT" "$R/var/lib/emulationstation-system/firstboot.conf"
}
no_boot_user_file() { [ ! -e "$R/$BOOT/emulationstation.txt" ] && [ ! -e "$R/$BOOT/emulationstation.txt.applied" ]; }

# --- USB import (spec 2026-10-28, section 5) ---
warn() { printf 'WARN: %s\n' "$1"; }
# usb_module_present <release> <module> : a module file or built into the kernel. modinfo reads
# modules.builtin(.modinfo) too; modules.builtin is checked as well for an older kmod.
usb_module_present() {
  modinfo -b "$R" -k "$1" "$2" >/dev/null 2>&1 ||
    grep -q "/$2\.ko" "$R/lib/modules/$1/modules.builtin" 2>/dev/null
}
# usb_reported <release> <module> : the line "usb <module> missing for kernel <release>" is in the
# module report (--report) or in the report that app-35-usb.sh wrote into the image
usb_reported() {
  local f line="usb $2 missing for kernel $1"
  for f in "$REPORT" "$R/var/lib/emulationstation-system/build-report.txt"; do
    if [ -n "$f" ] && [ -f "$f" ] && sed 's/^[[:space:]]*//; s/[[:space:]]*$//' "$f" | grep -qxF "$line"; then return 0; fi
  done
  return 1
}
# in_image <tool> : an executable file in a normal bin directory of the image
in_image() {
  local d
  for d in usr/local/bin usr/bin bin usr/sbin sbin; do
    if [ -f "$R/$d/$1" ] && [ -x "$R/$d/$1" ]; then return 0; fi
  done
  return 1
}
helper_has_usb_list() { grep -q 'usb-list' "$R/usr/lib/emulationstation/priv" 2>/dev/null; }

checks_usb() {
  local d k m t
  for d in "$R"/lib/modules/*/; do
    [ -d "$d/kernel" ] || continue
    k=$(basename "$d")
    for m in vfat exfat ntfs3; do
      if usb_module_present "$k" "$m"; then
        pass "USB: kernel $k has $m"
      elif [ "$m" = ntfs3 ] && usb_reported "$k" "$m"; then
        warn "USB: kernel $k has no ntfs3, listed in the report (NTFS sticks do not work)"
      else
        fail "USB: kernel $k has $m"
      fi
    done
  done
  for t in lsblk jq findmnt mountpoint; do
    check "USB: $t is in the image" in_image "$t"
  done
  check "USB: the helper has usb-list" helper_has_usb_list
}

checks_security() {
  check "sshd drop-in: Port 11911" sshd_line "Port 11911"
  check "sshd drop-in: ListenAddress 0.0.0.0" sshd_line "ListenAddress 0.0.0.0"
  check "sshd drop-in: PermitRootLogin no" sshd_line "PermitRootLogin no"
  check "sshd drop-in: PasswordAuthentication yes" sshd_line "PasswordAuthentication yes"
  check "sshd drop-in: PubkeyAuthentication yes" sshd_line "PubkeyAuthentication yes"
  check "sshd drop-in: MaxAuthTries 5" sshd_line "MaxAuthTries 5"
  check "nftables.conf: policy drop, only tcp 11911 and 11944" nft_conf_ok
  check "nftables.conf: DHCP and DNS lines for the hotspot" nft_hotspot_ok
  check "nftables drop-in: ExecStart and ExecReload use /etc/emulationstation-system/nftables.conf" nft_dropin_ok
  check "wifi-apply: root file, mode 755" wifi_apply_ok
  check "NetworkManager drop-in: firewall-backend=none" has_line etc/NetworkManager/conf.d/emulationstation.conf firewall-backend=none
  check "fail2ban: backend systemd" ini_is "$R/etc/fail2ban/jail.d/emulationstation.conf" DEFAULT backend systemd
  check "fail2ban: banaction nftables-multiport" ini_is "$R/etc/fail2ban/jail.d/emulationstation.conf" DEFAULT banaction nftables-multiport
  check "fail2ban jail sshd (11911, 5 tries, 1h, 1h)" jail_ok sshd 11911 sshd
  check "fail2ban jail emulationstation-web (11944, 5 tries, 1h, 1h)" jail_ok emulationstation-web 11944 emulationstation-web
  check "fail2ban filter emulationstation-web exists" test -s "$R/etc/fail2ban/filter.d/emulationstation-web.conf"
  check "sudoers: NOPASSWD only for reboot, poweroff and the helper (mode 440)" sudoers_ok
  check "priv helper is executable" test -x "$R/usr/lib/emulationstation/priv"
  check "theme es-epicnoir is installed" es_theme_ok
  check "es_settings.cfg: ThemeSet es-epicnoir" es_themeset_ok
  check "es_settings.cfg: owner emulationstation (ES saves its settings)" es_owned es_settings.cfg
  check "theme es-epicnoir: owner emulationstation" es_owned themes/es-epicnoir
}

checks_units() {
  check "ssh.service enabled" is_wanted multi-user.target ssh.service
  check "units: emulationstation-web.service and emulationstation-firstboot.service in /lib/systemd/system" our_units_ok
  check "ssh.socket not enabled" no_ssh_socket
  check "nftables.service enabled" is_wanted multi-user.target nftables.service
  check "fail2ban.service enabled" is_wanted multi-user.target fail2ban.service
  check "emulationstation-firstboot.service enabled" is_wanted multi-user.target emulationstation-firstboot.service
  check "autostart.sh: es-session (yes) or the off hint (no)" autostart_ok
  check "webui-custom folder: emulationstation, no symlinks" webui_custom_ok
  check "web.conf: UI_DIR=/home/emulationstation/webui-custom" ui_dir_set
  check "emulationstation-cpu.service: oneshot priv cpu-apply" cpu_unit_ok
  check "c64music: .sid system with vsid (when VICE is installed)" c64music_ok
  check "VICE: keyset joysticks on both C64 ports, RETURN on pad button 2 (when VICE is installed)" vice_joy_ok
  check "shell tools: mc is in the image" in_image mc
  check "shell tools: ifconfig (net-tools) is in the image" in_image ifconfig
  check "profile.d: sbin folders in PATH for login shells" test -s "$R/etc/profile.d/20-emulationstation-sbin.sh"
  # shellcheck disable=SC2016  # the literal text of the profile.d file
  check "profile.d: emulationstation on tty1 starts the session" grep -q 'exec "${ES_SESSION:-/usr/lib/emulationstation/es-session}"' "$R/etc/profile.d/30-emulationstation-session.sh"
}

checks_firstboot() {
  check "first boot script installed and set to /$BOOT" firstboot_ok
  check "emulationstation.txt.example is on the boot partition (/$BOOT)" boot_example_ok
  check "no emulationstation.txt on the boot partition" no_boot_user_file
  check "machine-id is 'uninitialized' (set at first boot)" machine_id_unset
  check "no SSH host keys in the image" no_host_keys
  check "no /root/provision and no build.env left" no_build_leftovers
}
