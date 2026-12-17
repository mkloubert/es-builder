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


# provision/common/app-15-network.sh (Wi-Fi from build.conf, Pi Wi-Fi country at build time)
# and the WIFI_COUNTRY line of provision/common/app-40-firstboot.sh, with a fake root.
# shellcheck disable=SC2016,SC2030,SC2031,SC2034

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  T="$BATS_TEST_TMPDIR"
  R="$T/root"
  STUBS="$T/stubs"
  CALLS="$T/calls"
  mkdir -p "$STUBS" "$R/usr/lib/emulationstation" "$R/boot/firmware" "$R/var/lib/systemd/rfkill"
  cp "$ROOT/package/usr/lib/emulationstation/nmwifi.sh" "$R/usr/lib/emulationstation/"
  printf 'console=serial0,115200 console=tty1 root=PARTUUID=abc-02 rootfstype=ext4 fsck.repair=yes rootwait\n' \
    >"$R/boot/firmware/cmdline.txt"
  printf '1\n' >"$R/var/lib/systemd/rfkill/platform-fe300000.mmcnr:wlan"
  printf '1\n' >"$R/var/lib/systemd/rfkill/platform-3f300000.mmcnr:wlan"
  printf '1\n' >"$R/var/lib/systemd/rfkill/platform-xyz:bluetooth"
  printf '#!/usr/bin/env bash\necho "chown $*" >>"$CALLS"\n' >"$STUBS/chown"
  chmod +x "$STUBS/chown"
  printf '#!/usr/bin/env bash\necho "apt-get $*" >>"$CALLS"\n' >"$STUBS/apt-get"
  chmod +x "$STUBS/apt-get"
  PATH="$STUBS:$PATH"
  : >"$CALLS"
  export CALLS
}

# net_env [KEY=VALUE...] : build.env like step 40 writes it (all values in double quotes)
net_env() {
  local kv
  : >"$T/build.env"
  for kv in "$@"; do printf '%s="%s"\n' "${kv%%=*}" "${kv#*=}" >>"$T/build.env"; done
}

run_net() {
  run env PROVISION_ROOT="$R" BUILD_ENV="$T/build.env" PROVISION_LIB="$ROOT/builder/lib" \
    CHOWN="$STUBS/chown" CFG_TARGET_KIND="${KIND:-rpi4}" bash "$ROOT/provision/common/app-15-network.sh"
}

nm() { echo "$R/etc/NetworkManager/system-connections/emulationstation-wifi.nmconnection"; }

@test "app-15: SSID and password -> 0600 connection, no password in the log" {
  net_env WIFI_SSID='My Net' WIFI_PASSWORD='pass word;#1' WIFI_COUNTRY=
  run_net
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$(nm)")" = 600 ]
  grep -qx 'ssid=My Net' "$(nm)"
  grep -qx 'psk=b69972308c12384c9d3acc55ad9c1da4a1d737f187513f97aa798599dc03864c' "$(nm)"
  grep -qx 'key-mgmt=wpa-psk' "$(nm)"
  grep -qx "chown root:root $(nm)" "$CALLS"
  [ "$(stat -c %a "$R/usr/lib/emulationstation/nmwifi.sh")" = 644 ]
  [[ $output != *"pass word"* ]]
}

@test "app-15: the same file as firstboot writes for the same values" {
  net_env WIFI_SSID=' lead;x#y\ ' WIFI_PASSWORD='  p;a#s\s\\ w  ' WIFI_COUNTRY=
  run_net
  [ "$status" -eq 0 ]
  local fr="$T/fb" boot="$T/boot"
  mkdir -p "$fr/etc/ssh" "$boot"
  : >"$fr/etc/ssh/ssh_host_ed25519_key"
  printf 'WIFI_SSID=" lead;x#y\\ "\nWIFI_PASSWORD="  p;a#s\\s\\\\ w  "\n' >"$boot/emulationstation.txt"
  run env ROOT="$fr" BOOT_DIR="$boot" TARGET_KIND=rpi4 RFKILL=true WIFI_COUNTRY_CMD=true \
    bash "$ROOT/package/usr/lib/emulationstation/firstboot"
  [ "$status" -eq 0 ]
  cmp "$(nm)" "$fr/etc/NetworkManager/system-connections/emulationstation-wifi.nmconnection"
}

@test "app-15: no SSID -> no connection; bad values stop the build" {
  net_env WIFI_SSID= WIFI_PASSWORD= WIFI_COUNTRY=
  run_net
  [ "$status" -eq 0 ]
  [ ! -e "$(nm)" ]
  net_env WIFI_SSID=Home WIFI_PASSWORD=short
  run_net
  [ "$status" -ne 0 ]
  [[ $output == *"WIFI_PASSWORD must have 8 to 63"* ]]
  net_env WIFI_SSID=Home WIFI_PASSWORD=
  run_net
  [ "$status" -ne 0 ]
  net_env WIFI_SSID= WIFI_PASSWORD=password123
  run_net
  [ "$status" -ne 0 ]
  net_env WIFI_SSID="$(printf 's%.0s' {1..33})" WIFI_PASSWORD=password123
  run_net
  [ "$status" -ne 0 ]
  [ ! -e "$(nm)" ]
}

@test "app-15 rpi4: WIFI_COUNTRY -> regdom in cmdline.txt (once, replaced), wlan unblocked; idempotent" {
  net_env WIFI_SSID= WIFI_PASSWORD= WIFI_COUNTRY=DE
  run_net
  [ "$status" -eq 0 ]
  [ "$(cat "$R/boot/firmware/cmdline.txt")" = 'console=serial0,115200 console=tty1 root=PARTUUID=abc-02 rootfstype=ext4 fsck.repair=yes rootwait cfg80211.ieee80211_regdom=DE' ]
  [ "$(cat "$R/var/lib/systemd/rfkill/platform-fe300000.mmcnr:wlan")" = 0 ]
  [ "$(cat "$R/var/lib/systemd/rfkill/platform-3f300000.mmcnr:wlan")" = 0 ]
  [ "$(cat "$R/var/lib/systemd/rfkill/platform-xyz:bluetooth")" = 1 ]
  run_net
  [ "$(grep -o 'regdom=' "$R/boot/firmware/cmdline.txt" | wc -l)" -eq 1 ]
  [ "$(wc -l <"$R/boot/firmware/cmdline.txt")" -eq 1 ]
  net_env WIFI_COUNTRY=US
  run_net
  [ "$status" -eq 0 ]
  grep -q ' rootwait cfg80211.ieee80211_regdom=US$' "$R/boot/firmware/cmdline.txt"
  run ! grep -q 'regdom=DE' "$R/boot/firmware/cmdline.txt"
}

@test "app-15 rpi4: a bad WIFI_COUNTRY stops the build, cmdline.txt stays" {
  local before bad
  before=$(cat "$R/boot/firmware/cmdline.txt")
  for bad in de DEU 'D1' 'DE x' '$(id)'; do
    net_env WIFI_COUNTRY="$bad"
    run_net
    [ "$status" -ne 0 ] || { echo "accepted: $bad"; return 1; }
  done
  [ "$(cat "$R/boot/firmware/cmdline.txt")" = "$before" ]
}

@test "app-15 rpi4: SSID without country -> warning, wlan unblocked, no regdom" {
  net_env WIFI_SSID=Home WIFI_PASSWORD=password123 WIFI_COUNTRY=
  run_net
  [ "$status" -eq 0 ]
  [[ $output == *"WIFI_COUNTRY is empty"* ]]
  [ "$(cat "$R/var/lib/systemd/rfkill/platform-fe300000.mmcnr:wlan")" = 0 ]
  run ! grep -q regdom "$R/boot/firmware/cmdline.txt"
}

@test "app-15 rpi4: Wi-Fi radio on without SSID and country (spec rpi-wifi-on 4.2)" {
  rm "$R/var/lib/systemd/rfkill/platform-fe300000.mmcnr:wlan"
  mkdir -p "$R/var/lib/NetworkManager"
  printf '[main]\nNetworkingEnabled=true\nWirelessEnabled=false\n' >"$R/var/lib/NetworkManager/NetworkManager.state"
  net_env WIFI_SSID= WIFI_PASSWORD= WIFI_COUNTRY=
  run_net
  [ "$status" -eq 0 ]
  [[ $output == *"Wi-Fi radio on"* ]]
  [ "$(cat "$R/var/lib/systemd/rfkill/platform-fe300000.mmcnr:wlan")" = 0 ]
  [ "$(cat "$R/var/lib/systemd/rfkill/platform-3f300000.mmcnr:wlan")" = 0 ]
  [ "$(cat "$R/var/lib/systemd/rfkill/platform-xyz:bluetooth")" = 1 ]
  [ "$(cat "$R/var/lib/NetworkManager/NetworkManager.state")" = "$(printf '[main]\nNetworkingEnabled=true\nWirelessEnabled=true')" ]
}

@test "nmwifi_state_on: missing file, no line, no [main], other lines stay, idempotent" {
  . "$ROOT/package/usr/lib/emulationstation/nmwifi.sh"
  local f="$T/nm/NetworkManager.state"
  nmwifi_state_on "$f"
  [ "$(cat "$f")" = "$(printf '[main]\nWirelessEnabled=true')" ]
  [ "$(stat -c %a "$f")" = 644 ]
  printf '[main]\nNetworkingEnabled=true\n[other]\nx=1\n' >"$f"
  nmwifi_state_on "$f"
  [ "$(cat "$f")" = "$(printf '[main]\nNetworkingEnabled=true\nWirelessEnabled=true\n[other]\nx=1')" ]
  printf '[other]\nx=1\n' >"$f"
  nmwifi_state_on "$f"
  nmwifi_state_on "$f"
  [ "$(cat "$f")" = "$(printf '[other]\nx=1\n[main]\nWirelessEnabled=true')" ]
  printf '[main]\nWirelessEnabled=false\nWirelessEnabled=false\nWWANEnabled=true\n' >"$f"
  nmwifi_state_on "$f"
  [ "$(cat "$f")" = "$(printf '[main]\nWirelessEnabled=true\nWWANEnabled=true')" ]
  [ ! -e "$f.new" ]
}

@test "app-15 vm: country ignored, cmdline.txt and rfkill untouched" {
  net_env WIFI_SSID=Home WIFI_PASSWORD=password123 WIFI_COUNTRY=DE
  KIND=vm run_net
  [ "$status" -eq 0 ]
  [ -f "$(nm)" ]
  run ! grep -q regdom "$R/boot/firmware/cmdline.txt"
  [ "$(cat "$R/var/lib/systemd/rfkill/platform-fe300000.mmcnr:wlan")" = 1 ]
  [ ! -e "$R/var/lib/NetworkManager/NetworkManager.state" ]
}

# --- app-40-firstboot.sh: the build's country in firstboot.conf -------------------------

fb_root() {
  mkdir -p "$R/lib/systemd/system" "$R/boot-template" "$R/var/lib/emulationstation-system"
  cp "$ROOT/overlay/boot-template/emulationstation.txt.example" "$R/boot-template/"
  # firstboot.conf as the package makes it (provision-pkg.bats)
  printf 'TARGET_KIND=%s\nBOOT_DIR=/boot/x\n' "${KIND:-rpi4}" >"$R/var/lib/emulationstation-system/firstboot.conf"
  printf '#!/usr/bin/env bash\n' >"$STUBS/systemctl"
  chmod +x "$STUBS/systemctl"
}

run_fb40() {
  run env PATH="$STUBS:$PATH" PROVISION_ROOT="$R" BUILD_ENV="$T/build.env" PROVISION_LIB="$ROOT/builder/lib" \
    CHOWN="$STUBS/chown" CFG_TARGET_KIND="${KIND:-rpi4}" bash "$ROOT/provision/common/app-40-firstboot.sh"
}

@test "app-40 rpi4: WIFI_COUNTRY of build.env goes to firstboot.conf; a bad one does not" {
  fb_root
  net_env WIFI_COUNTRY=GB
  run_fb40
  [ "$status" -eq 0 ]
  [ "$(cat "$R/var/lib/emulationstation-system/firstboot.conf")" = $'TARGET_KIND=rpi4\nBOOT_DIR=/boot/x\nWIFI_COUNTRY=GB' ]
  # once more: still one line; then a bad country removes the line
  run_fb40
  [ "$(grep -c WIFI_COUNTRY "$R/var/lib/emulationstation-system/firstboot.conf")" -eq 1 ]
  mkdir -p "$R/boot-template"
  cp "$ROOT/overlay/boot-template/emulationstation.txt.example" "$R/boot-template/"
  net_env 'WIFI_COUNTRY=G B'
  run_fb40
  [ "$status" -eq 0 ]
  run ! grep -q WIFI_COUNTRY "$R/var/lib/emulationstation-system/firstboot.conf"
}

@test "app-40 vm: no WIFI_COUNTRY in firstboot.conf" {
  mkdir -p "$R/boot/efi"
  fb_root
  net_env WIFI_COUNTRY=GB
  KIND=vm run_fb40
  [ "$status" -eq 0 ]
  run ! grep -q WIFI_COUNTRY "$R/var/lib/emulationstation-system/firstboot.conf"
}

# --- nmwifi.sh: key, hotspot file, autoconnect, SSID read, mode ---------------------------


@test "nmwifi_psk_hex: both test vectors; 64 hex is only lowercased" {
  . "$ROOT/package/usr/lib/emulationstation/nmwifi.sh"
  [ "$(printf '%s' password | nmwifi_psk_hex IEEE)" = f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e ]
  [ "$(printf '%s\n' ' pa ss\# ' | nmwifi_psk_hex 'Spiel-Zone äö')" = 823f5252c6346c9ab5be36ba1eea46cd1348a6bae1b941bb85bbe595cf9f528d ]
  local hex=ABCDEF0123456789abcdef0123456789ABCDEF0123456789abcdef0123456789
  [ "$(printf '%s' "$hex" | nmwifi_psk_hex Home)" = "${hex,,}" ]
}

@test "nmwifi_psk_hex: the pass phrase is not in the python3 arguments" {
  . "$ROOT/package/usr/lib/emulationstation/nmwifi.sh"
  mkdir -p "$STUBS"
  local real
  real=$(command -v python3)
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" >>"%s/pyargs"\nexec %s "$@"\n' "$T" "$real" >"$STUBS/python3"
  chmod +x "$STUBS/python3"
  PATH="$STUBS:$PATH"
  [ "$(printf '%s' 'secretphrase99' | nmwifi_psk_hex Home)" != "" ]
  [ -s "$T/pyargs" ]
  run ! grep -q secretphrase99 "$T/pyargs"
}

@test "nmwifi_hotspot_psk_ok: 8 to 63 printable ASCII, no 64 hex, no non-ASCII" {
  . "$ROOT/package/usr/lib/emulationstation/nmwifi.sh"
  nmwifi_hotspot_psk_ok 'abcdefgh'
  nmwifi_hotspot_psk_ok ' a b#\c '
  run ! nmwifi_hotspot_psk_ok 'abcdefg'
  run ! nmwifi_hotspot_psk_ok "$(printf 'a%.0s' {1..64})"
  run ! nmwifi_hotspot_psk_ok "$(printf '0%.0s' {1..64})"
  run ! nmwifi_hotspot_psk_ok 'abcdefgäh'
}

@test "nmwifi_write: 4 arguments, hex key and autoconnect value" {
  . "$ROOT/package/usr/lib/emulationstation/nmwifi.sh"
  local k=$(printf 'ab%.0s' {1..32})
  nmwifi_write "$T/c.nm" 'My Net' "$k" false
  grep -qx 'autoconnect=false' "$T/c.nm"
  grep -qx "psk=$k" "$T/c.nm"
  grep -qx 'ssid=My Net' "$T/c.nm"
  [ "$(stat -c %a "$T/c.nm")" = 600 ]
  nmwifi_write "$T/c.nm" 'My Net' "$k" true
  grep -qx 'autoconnect=true' "$T/c.nm"
}

@test "nmwifi_hotspot_write: exact values, mode 0600, no temp file" {
  . "$ROOT/package/usr/lib/emulationstation/nmwifi.sh"
  local k=$(printf 'cd%.0s' {1..32})
  nmwifi_hotspot_write "$T/h.nm" 'Spiel Zone' "$k" true
  [ "$(stat -c %a "$T/h.nm")" = 600 ]
  [ ! -e "$T/h.nm.new" ]
  local want
  want="[connection]
id=emulationstation-hotspot
type=wifi
interface-name=wlan0
autoconnect=true

[wifi]
mode=ap
ssid=Spiel Zone
band=bg
channel=6

[wifi-security]
key-mgmt=wpa-psk
proto=rsn
pairwise=ccmp
group=ccmp
pmf=1
psk=$k

[ipv4]
method=shared
address1=10.42.0.1/24

[ipv6]
method=disabled"
  [ "$(cat "$T/h.nm")" = "$want" ]
  [ "$NMHOTSPOT_FILE" = /etc/NetworkManager/system-connections/emulationstation-hotspot.nmconnection ]
}

@test "nmwifi_set_autoconnect: only that line changes; missing file is a no-op" {
  . "$ROOT/package/usr/lib/emulationstation/nmwifi.sh"
  local k=$(printf 'cd%.0s' {1..32})
  nmwifi_hotspot_write "$T/h.nm" 'H' "$k" true
  cp "$T/h.nm" "$T/before"
  nmwifi_set_autoconnect "$T/h.nm" false
  run diff "$T/before" "$T/h.nm"
  [[ $output == *"< autoconnect=true"* && $output == *"> autoconnect=false"* ]]
  [ "$(diff "$T/before" "$T/h.nm" | grep -c '^[<>]')" = 2 ]
  [ "$(stat -c %a "$T/h.nm")" = 600 ]
  nmwifi_set_autoconnect "$T/h.nm" true
  diff "$T/before" "$T/h.nm"
  nmwifi_set_autoconnect "$T/none.nm" true
  [ ! -e "$T/none.nm" ]
}

@test "nmwifi_ssid_read: round trip for odd SSIDs, client and hotspot file" {
  . "$ROOT/package/usr/lib/emulationstation/nmwifi.sh"
  local k=$(printf 'ab%.0s' {1..32}) s
  for s in 'My Net' ' spaced ' '123;45' 'a\b' 'Spiel-Zone äö' "$(printf 'x%.0s' {1..32})" 'a=b;c' '  ' $'tab\there'; do
    nmwifi_write "$T/c.nm" "$s" "$k" true
    [ "$(nmwifi_ssid_read "$T/c.nm")" = "$(nmwifi_str_to_hex "$s")" ]
    nmwifi_hotspot_write "$T/h.nm" "$s" "$k" true
    [ "$(nmwifi_ssid_read "$T/h.nm")" = "$(nmwifi_str_to_hex "$s")" ]
  done
  run nmwifi_ssid_read "$T/none.nm"
  [ "$status" -eq 1 ]
}

@test "nmwifi_hex_to_str and nmwifi_str_to_hex are byte exact" {
  . "$ROOT/package/usr/lib/emulationstation/nmwifi.sh"
  [ "$(nmwifi_str_to_hex 'äö a')" = c3a4c3b62061 ]
  [ "$(nmwifi_hex_to_str c3a4c3b62061)" = 'äö a' ]
  [ "$(nmwifi_hex_to_str 5c733b)" = '\s;' ]
}

@test "nmwifi_mode_get: no files, hotspot true, hotspot false" {
  . "$ROOT/package/usr/lib/emulationstation/nmwifi.sh"
  local k=$(printf 'ab%.0s' {1..32})
  [ "$(nmwifi_mode_get "$T/r")" = client ]
  mkdir -p "$T/r$(dirname "$NMHOTSPOT_FILE")"
  nmwifi_hotspot_write "$T/r$NMHOTSPOT_FILE" H "$k" true
  [ "$(nmwifi_mode_get "$T/r")" = hotspot ]
  nmwifi_hotspot_write "$T/r$NMHOTSPOT_FILE" H "$k" false
  [ "$(nmwifi_mode_get "$T/r")" = client ]
}

# --- hotspot (spec 2026-12-17-wifi-hotspot-design.md 4.1, 4.5, 4.7) ----------------------

hs() { echo "$R/etc/NetworkManager/system-connections/emulationstation-hotspot.nmconnection"; }
auto_of() { grep -x 'autoconnect=.*' "$1"; }

@test "nmwifi_write and nmwifi_hotspot_write refuse a key that is not 64 lowercase hex" {
  . "$ROOT/package/usr/lib/emulationstation/nmwifi.sh"
  local bad
  for bad in '' 'password123' "$(printf 'a%.0s' {1..63})" "$(printf 'a%.0s' {1..65})" "$(printf 'A%.0s' {1..64})" "$(printf 'g%.0s' {1..64})"; do
    run nmwifi_write "$T/c.nm" Home "$bad" true
    [ "$status" -eq 1 ]
    run nmwifi_hotspot_write "$T/h.nm" Home "$bad" true
    [ "$status" -eq 1 ]
  done
  [ ! -e "$T/c.nm" ] && [ ! -e "$T/h.nm" ] && [ ! -e "$T/c.nm.new" ] && [ ! -e "$T/h.nm.new" ]
  nmwifi_write "$T/c.nm" Home "$(printf 'a%.0s' {1..64})" true
  nmwifi_hotspot_write "$T/h.nm" Home "$(printf '0%.0s' {1..64})" true
  [ -f "$T/c.nm" ] && [ -f "$T/h.nm" ]
}

@test "app-15 rpi4: client only -> client autoconnect=true, hex psk, no hotspot file" {
  net_env WIFI_SSID=Home WIFI_PASSWORD=password123 WIFI_COUNTRY=
  run_net
  [ "$status" -eq 0 ]
  [ "$(auto_of "$(nm)")" = autoconnect=true ]
  grep -qE '^psk=[0-9a-f]{64}$' "$(nm)"
  [ ! -e "$(hs)" ]
}

@test "app-15 rpi4: hotspot only with WIFI_MODE=hotspot -> SSID is the host name when empty" {
  net_env WIFI_MODE=hotspot HOSTNAME=retrobox HOTSPOT_PASSWORD='hotspot pass 1' WIFI_COUNTRY=
  run_net
  [ "$status" -eq 0 ]
  [ ! -e "$(nm)" ]
  [ "$(auto_of "$(hs)")" = autoconnect=true ]
  grep -qx 'ssid=retrobox' "$(hs)"
  grep -qx 'mode=ap' "$(hs)"
  grep -qE '^psk=[0-9a-f]{64}$' "$(hs)"
  [ "$(stat -c %a "$(hs)")" = 600 ]
  grep -qx "chown root:root $(hs)" "$CALLS"
  [[ $output == *"retrobox"* ]]
}

@test "app-15 rpi4: both profiles -> the autoconnect pair follows WIFI_MODE" {
  net_env WIFI_SSID=Home WIFI_PASSWORD=password123 HOTSPOT_SSID=Zone HOTSPOT_PASSWORD='hotspot pass 1' WIFI_MODE=client WIFI_COUNTRY=
  run_net
  [ "$status" -eq 0 ]
  [ "$(auto_of "$(nm)")" = autoconnect=true ]
  [ "$(auto_of "$(hs)")" = autoconnect=false ]
  grep -qx 'ssid=Zone' "$(hs)"
  net_env WIFI_SSID=Home WIFI_PASSWORD=password123 HOTSPOT_SSID=Zone HOTSPOT_PASSWORD='hotspot pass 1' WIFI_MODE=hotspot WIFI_COUNTRY=
  run_net
  [ "$status" -eq 0 ]
  [ "$(auto_of "$(nm)")" = autoconnect=false ]
  [ "$(auto_of "$(hs)")" = autoconnect=true ]
}

@test "app-15 rpi4: bad hotspot values stop the build" {
  net_env WIFI_MODE=hotspot WIFI_COUNTRY=
  run_net
  [ "$status" -eq 1 ]
  [[ $output == *"HOTSPOT_PASSWORD"* ]]
  net_env WIFI_MODE=hotspot HOTSPOT_PASSWORD="$(printf 'a%.0s' {1..64})" WIFI_COUNTRY=
  run_net
  [ "$status" -eq 1 ]
  [[ $output == *"HOTSPOT_PASSWORD"* ]]
  net_env WIFI_MODE=foo WIFI_COUNTRY=
  run_net
  [ "$status" -eq 1 ]
  [[ $output == *"WIFI_MODE"* ]]
  net_env HOTSPOT_PASSWORD=short WIFI_COUNTRY=
  run_net
  [ "$status" -eq 1 ]
  net_env HOTSPOT_SSID="$(printf 's%.0s' {1..33})" HOTSPOT_PASSWORD='hotspot pass 1' WIFI_COUNTRY=
  run_net
  [ "$status" -eq 1 ]
  [[ $output == *"HOTSPOT_SSID"* ]]
  net_env HOTSPOT_PASSWORD='hotspot pass 1' HOSTNAME="$(printf 'h%.0s' {1..33})" WIFI_COUNTRY=
  run_net
  [ "$status" -eq 1 ]
  [[ $output == *"The host name is too long for the hotspot name. Set HOTSPOT_SSID."* ]]
  [[ $output != *"HOTSPOT_SSID is longer"* ]]
  net_env HOTSPOT_SSID=Zone WIFI_COUNTRY=
  run_net
  [ "$status" -eq 1 ]
  [ ! -e "$(hs)" ] && [ ! -e "$(nm)" ]
}

@test "app-15 rpi4: no apt-get (dnsmasq-base is a dependency of the rpi4 package)" {
  net_env WIFI_COUNTRY=
  run_net
  [ "$status" -eq 0 ]
  run ! grep -q '^apt-get' "$CALLS"
  run bash -c '. "$1/builder/lib/package.sh"; pkg_depends rpi4' _ "$ROOT"
  [[ $output == *"dnsmasq-base"* ]]
}

@test "app-15 vm: the hotspot keys are logged as ignored, nothing is written or installed" {
  net_env WIFI_MODE=hotspot HOTSPOT_SSID=Zone HOTSPOT_PASSWORD='hotspot pass 1' WIFI_COUNTRY=
  KIND=vm run_net
  [ "$status" -eq 0 ]
  [[ $output == *"WIFI_MODE is only used on the Raspberry Pi, ignored"* ]]
  [[ $output == *"HOTSPOT_SSID is only used on the Raspberry Pi, ignored"* ]]
  [[ $output == *"HOTSPOT_PASSWORD is only used on the Raspberry Pi, ignored"* ]]
  [[ $output != *"hotspot pass 1"* ]]
  [ ! -e "$(hs)" ]
  run ! grep -q dnsmasq "$CALLS"
  net_env WIFI_COUNTRY=
  KIND=vm run_net
  [[ $output != *"ignored"* ]]
}

@test "app-15 rpi4: no written file or output contains a pass phrase" {
  net_env WIFI_SSID=Home WIFI_PASSWORD='client pass 77' HOTSPOT_PASSWORD='hotspot pass 1' WIFI_MODE=hotspot WIFI_COUNTRY=
  run_net
  [ "$status" -eq 0 ]
  [[ $output != *"client pass 77"* && $output != *"hotspot pass 1"* ]]
  run grep -rF -e 'client pass 77' -e 'hotspot pass 1' "$R" "$CALLS"
  [ "$status" -eq 1 ]
}

@test "nmwifi_ssid_value: SSID bytes that are not UTF-8 become a byte list; UTF-8 stays text" {
  . "$ROOT/package/usr/lib/emulationstation/nmwifi.sh"
  local f="$BATS_TEST_TMPDIR/c.nmconnection" key
  key=$(printf 'a%.0s' {1..64})
  nmwifi_write "$f" "$(nmwifi_hex_to_str ff41)" "$key" true
  grep -qx 'ssid=255;65;' "$f"
  [ "$(nmwifi_ssid_read "$f")" = ff41 ]
  nmwifi_hotspot_write "$f" "$(nmwifi_hex_to_str 636166e9)" "$key" true
  grep -qx 'ssid=99;97;102;233;' "$f"
  [ "$(nmwifi_ssid_read "$f")" = 636166e9 ]
  nmwifi_write "$f" 'Spiel-Zone äö' "$key" true
  grep -qx 'ssid=Spiel-Zone äö' "$f"
  [ "$(nmwifi_ssid_read "$f")" = "$(nmwifi_str_to_hex 'Spiel-Zone äö')" ]
  nmwifi_write "$f" '12;3' "$key" true
  grep -qx 'ssid=49;50;59;51;' "$f"
}
