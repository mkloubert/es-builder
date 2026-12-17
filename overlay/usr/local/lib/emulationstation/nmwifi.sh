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

# Shared Wi-Fi helpers. Sourced (never run) by the first boot script (firstboot, same directory)
# and by provision/common/app-15-network.sh at build time. Bash 5. Only functions and constants.
# The values may be hostile (emulationstation.txt): they are only written as escaped text.

# NetworkManager connection made by the image (build.conf or emulationstation.txt)
# shellcheck disable=SC2034  # used by the scripts that source this file
NMWIFI_FILE=/etc/NetworkManager/system-connections/emulationstation-wifi.nmconnection
# NetworkManager hotspot connection made by the image or the web UI
# shellcheck disable=SC2034  # used by the scripts that source this file
NMHOTSPOT_FILE=/etc/NetworkManager/system-connections/emulationstation-hotspot.nmconnection

# nmwifi_glib_escape <string> : escapes a string for a GLib key file value (NetworkManager keyfile).
# GLib removes spaces around a value and reads \s \n \t \r \\ as escapes; so \ becomes \\,
# TAB becomes \t, and leading or trailing spaces become \s.
nmwifi_glib_escape() {
  local s=${1//\\/\\\\} pre='' post=''
  s=${s//$'\t'/\\t}
  while [[ $s == ' '* ]]; do s=${s# }; pre+='\s'; done
  while [[ $s == *' ' ]]; do s=${s% }; post+='\s'; done
  printf '%s' "$pre$s$post"
}

# nmwifi_ssid_value <ssid> : text after "ssid=". NetworkManager reads a value made only of digits
# and semicolons as a list of byte values, and GLib cannot read a text value that is not valid
# UTF-8 (spec 2026-12-17-wifi-hotspot-design.md 4.9). Such SSIDs are written as a byte list
# ("ssid=255;65;"), like NetworkManager does itself. The UTF-8 check uses iconv (libc-bin).
nmwifi_ssid_value() {
  local LC_ALL=C s=$1 n out=''
  if [[ $s =~ ^[0-9\;]+$ ]] || ! printf '%s' "$s" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1; then
    for n in $(printf '%s' "$s" | od -An -v -tu1); do out+="$n;"; done
    printf '%s' "$out"
  else
    nmwifi_glib_escape "$s"
  fi
}

# nmwifi_ssid_ok <ssid> : 1 to 32 bytes
nmwifi_ssid_ok() {
  local LC_ALL=C
  [ -n "$1" ] && [ "${#1}" -le 32 ]
}

# nmwifi_psk_ok <password> : 8 to 63 printable ASCII characters, or 64 hex digits
nmwifi_psk_ok() {
  local LC_ALL=C psk=$1
  [[ $psk =~ ^[0-9A-Fa-f]{64}$ ]] || { [ "${#psk}" -ge 8 ] && [ "${#psk}" -le 63 ] && [[ $psk != *[^\ -~]* ]]; }
}

# nmwifi_country_ok <code> : two capital letters (ISO 3166, for example DE, US, GB)
nmwifi_country_ok() { [[ $1 =~ ^[A-Z]{2}$ ]]; }

# nmwifi_hotspot_psk_ok <pass> : 8 to 63 printable ASCII characters, and not 64 hex digits
# (the hotspot has no raw hex key form, and non-ASCII would hash differently in other tools)
nmwifi_hotspot_psk_ok() {
  local LC_ALL=C psk=$1
  [ "${#psk}" -ge 8 ] && [ "${#psk}" -le 63 ] && [[ $psk != *[^\ -~]* ]] && ! [[ $psk =~ ^[0-9A-Fa-f]{64}$ ]]
}

# nmwifi_psk_hex <ssid> : reads the pass phrase from stdin (one line; a final newline is dropped)
# and prints the WPA key as 64 lowercase hex digits (PBKDF2-HMAC-SHA1, 4096 rounds, SSID as salt).
# A pass phrase of 64 hex digits is printed in lowercase without hashing. The pass phrase is never
# in an argument list: python3 gets the SSID in the environment and the pass phrase on stdin.
# Returns 1 on failure.
nmwifi_psk_hex() {
  NMWIFI_SSID=$1 python3 -I -c '
import hashlib, os, re, sys
ssid = os.environb[b"NMWIFI_SSID"]
phrase = sys.stdin.buffer.read()
if phrase.endswith(b"\n"):
    phrase = phrase[:-1]
if re.fullmatch(rb"[0-9A-Fa-f]{64}", phrase):
    print(phrase.decode().lower())
else:
    print(hashlib.pbkdf2_hmac("sha1", phrase, ssid, 4096, 32).hex())
' || return 1
}

# nmwifi_str_to_hex <string> : the bytes of the string as lowercase hex
nmwifi_str_to_hex() {
  local LC_ALL=C
  printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n'
}

# nmwifi_hex_to_str <hex> : the bytes of a hex string, printed as they are (no final newline)
nmwifi_hex_to_str() {
  local LC_ALL=C h=$1 i
  for ((i = 0; i + 1 < ${#h}; i += 2)); do
    # shellcheck disable=SC2059  # the format is built from two hex digits on purpose
    printf "\\x${h:i:2}"
  done
}

# nmwifi_write <file> <ssid> <hexkey> <autoconnect true|false> : writes the client WPA-PSK
# connection (DHCP, IPv6 auto) with mode 0600 through a temporary file. <hexkey> is the 64 hex
# digits of nmwifi_psk_hex; anything else returns 1 and writes nothing (a pass phrase can never
# reach the disk by a caller mistake). Returns 1 (and leaves no temporary file) on failure.
# The caller checks the values first (nmwifi_ssid_ok, nmwifi_psk_ok).
nmwifi_write() {
  local nm=$1 ssid=$2 key=$3 auto=$4 tmp
  [[ $key =~ ^[0-9a-f]{64}$ ]] || return 1
  mkdir -p "$(dirname "$nm")" || return 1
  tmp=$nm.new
  if ! (
    umask 077
    {
      printf '[connection]\nid=emulationstation-wifi\ntype=wifi\nautoconnect=%s\n\n' "$auto"
      printf '[wifi]\nssid=%s\n\n' "$(nmwifi_ssid_value "$ssid")"
      printf '[wifi-security]\nkey-mgmt=wpa-psk\npsk=%s\n\n' "$key"
      printf '[ipv4]\nmethod=auto\n\n[ipv6]\nmethod=auto\n'
    } >"$tmp"
  ) || ! chmod 0600 "$tmp" || ! mv -f "$tmp" "$nm"; then
    rm -f "$tmp"
    return 1
  fi
}

# nmwifi_hotspot_write <file> <ssid> <hexkey> <autoconnect true|false> : writes the hotspot
# connection (WPA2 access point on wlan0, 2.4 GHz channel 6, shared IPv4 10.42.0.1/24) with mode
# 0600 through a temporary file. <hexkey> must be exactly 64 lowercase hex digits, else it returns
# 1 and writes nothing. Returns 1 (and leaves no temporary file) on failure.
nmwifi_hotspot_write() {
  local nm=$1 ssid=$2 key=$3 auto=$4 tmp
  [[ $key =~ ^[0-9a-f]{64}$ ]] || return 1
  mkdir -p "$(dirname "$nm")" || return 1
  tmp=$nm.new
  if ! (
    umask 077
    {
      printf '[connection]\nid=emulationstation-hotspot\ntype=wifi\ninterface-name=wlan0\nautoconnect=%s\n\n' "$auto"
      printf '[wifi]\nmode=ap\nssid=%s\nband=bg\nchannel=6\n\n' "$(nmwifi_ssid_value "$ssid")"
      printf '[wifi-security]\nkey-mgmt=wpa-psk\nproto=rsn\npairwise=ccmp\ngroup=ccmp\npmf=1\npsk=%s\n\n' "$key"
      printf '[ipv4]\nmethod=shared\naddress1=10.42.0.1/24\n\n[ipv6]\nmethod=disabled\n'
    } >"$tmp"
  ) || ! chmod 0600 "$tmp" || ! mv -f "$tmp" "$nm"; then
    rm -f "$tmp"
    return 1
  fi
}

# nmwifi_set_autoconnect <file> <true|false> : rewrites only the autoconnect= line in [connection]
# (adds it at the end of that section if it is missing). Does nothing if the file is missing.
# Temp file + rename, mode 0600. Returns 1 on failure.
nmwifi_set_autoconnect() {
  local f=$1 val=$2 tmp=$1.new
  [ -f "$f" ] || return 0
  if ! (
    umask 077
    awk -v val="$val" '
      /^[[:space:]]*\[/ {
        if (inconn && !done) { print "autoconnect=" val; done = 1 }
        inconn = ($0 ~ /^[[:space:]]*\[connection\][[:space:]]*$/)
        print
        next
      }
      inconn && /^[[:space:]]*autoconnect[[:space:]]*=/ {
        if (!done) { print "autoconnect=" val; done = 1 }
        next
      }
      { print }
      END { if (inconn && !done) print "autoconnect=" val }' "$f" >"$tmp"
  ) || ! chmod 0600 "$tmp" || ! mv -f "$tmp" "$f"; then
    rm -f "$tmp"
    return 1
  fi
}

# nmwifi_ssid_read <file> : prints the SSID of a keyfile as lowercase hex. It reverses
# nmwifi_ssid_value: a byte list (digits and semicolons), or text with the GLib escapes
# \s \t \n \r \\. Returns 1 if the file or the ssid line is missing.
nmwifi_ssid_read() {
  local LC_ALL=C f=$1 line v='' out='' hex='' c n i insec=0 found=0
  [ -f "$f" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      '['*) [[ $line == '[wifi]'* ]] && insec=1 || insec=0 ;;
      ssid=*)
        if [ "$insec" = 1 ]; then v=${line#ssid=}; found=1; break; fi
        ;;
    esac
  done <"$f"
  [ "$found" = 1 ] || return 1
  v=${v#"${v%%[![:space:]]*}"}
  v=${v%"${v##*[![:space:]]}"}
  if [[ $v =~ ^[0-9\;]+$ ]]; then
    local IFS=';'
    for n in $v; do
      [ -n "$n" ] || continue
      hex+=$(printf '%02x' "$n")
    done
    printf '%s' "$hex"
    return 0
  fi
  for ((i = 0; i < ${#v}; i++)); do
    c=${v:i:1}
    if [ "$c" = "\\" ]; then
      i=$((i + 1))
      case "${v:i:1}" in
        s) out+=' ' ;;
        t) out+=$'\t' ;;
        n) out+=$'\n' ;;
        r) out+=$'\r' ;;
        "\\") out+="\\" ;;
        *) out+="\\${v:i:1}" ;;
      esac
    else
      out+=$c
    fi
  done
  nmwifi_str_to_hex "$out"
}

# nmwifi_mode_get <root> : prints "hotspot" if the hotspot file has autoconnect=true, else
# "client". <root> is a path prefix ("" = /).
nmwifi_mode_get() {
  if grep -qx 'autoconnect=true' "$1$NMHOTSPOT_FILE" 2>/dev/null; then
    echo hotspot
  else
    echo client
  fi
}

# nmwifi_state_on <file> : NetworkManager.state with WirelessEnabled=true in [main]. A missing
# file or [main] section is created; all other lines stay. Temp file + rename, mode 0644.
nmwifi_state_on() {
  local f=$1 tmp=$1.new
  mkdir -p "$(dirname "$f")" || return 1
  if [ -f "$f" ]; then
    awk '
      /^[[:space:]]*\[/ {
        if (inmain && !done) { print "WirelessEnabled=true"; done = 1 }
        inmain = ($0 ~ /^[[:space:]]*\[main\][[:space:]]*$/)
        if (inmain) seen = 1
        print
        next
      }
      inmain && /^[[:space:]]*WirelessEnabled[[:space:]]*=/ {
        if (!done) { print "WirelessEnabled=true"; done = 1 }
        next
      }
      { print }
      END {
        if (inmain && !done) { print "WirelessEnabled=true"; done = 1 }
        if (!seen) { print "[main]"; print "WirelessEnabled=true" }
      }' "$f" >"$tmp" || { rm -f "$tmp"; return 1; }
  else
    printf '[main]\nWirelessEnabled=true\n' >"$tmp" || { rm -f "$tmp"; return 1; }
  fi
  if ! chmod 0644 "$tmp" || ! mv -f "$tmp" "$f"; then
    rm -f "$tmp"
    return 1
  fi
}

# nmwifi_radio_on <root> : turns Wi-Fi on for the next start (spec 2026-10-31-rpi-wifi-on-design.md
# 4.1). Raspberry Pi OS starts every radio blocked (rfkill default_state=0) and its image has
# WirelessEnabled=false. So: "0" in every saved wlan rfkill state, plus the Pi 4 on-board Wi-Fi
# file, and WirelessEnabled=true. <root> is a path prefix ("" = /). Returns 1 on failure.
nmwifi_radio_on() {
  local root=$1 dir=$1/var/lib/systemd/rfkill f
  mkdir -p "$dir" || return 1
  for f in "$dir"/*:wlan "$dir/platform-fe300000.mmcnr:wlan"; do
    case "$f" in *'*:wlan') continue ;; esac
    if ! printf '0\n' >"$f" || ! chmod 0644 "$f"; then return 1; fi
  done
  nmwifi_state_on "$root/var/lib/NetworkManager/NetworkManager.state"
}

# nmwifi_ssid_hex_ok <hex> : 1 to 32 bytes as lowercase hex, without the bytes NUL, LF and CR
# (they would break the keyfile or the shell value)
nmwifi_ssid_hex_ok() {
  local h=$1 i
  [[ $h =~ ^([0-9a-f]{2}){1,32}$ ]] || return 1
  for ((i = 0; i < ${#h}; i += 2)); do
    case "${h:i:2}" in 00 | 0a | 0d) return 1 ;; esac
  done
}

# nmwifi_check_profile <file> <ssid-hex> <key> <wanted 0|1> : the rules for one profile of
# "wifi-set" input. An empty SSID removes the profile, so it is refused when the chosen mode needs
# it (<wanted> 1) and needs an empty key. An empty key keeps the stored key, so the profile must
# exist with the same SSID (the key is made from the SSID). Returns 1 on a broken rule.
nmwifi_check_profile() {
  local f=$1 ssid=$2 key=$3 wanted=$4 cur
  if [ -z "$ssid" ]; then
    [ "$wanted" = 0 ] && [ -z "$key" ]
    return
  fi
  nmwifi_ssid_hex_ok "$ssid" || return 1
  if [ -n "$key" ]; then
    [[ $key =~ ^[0-9a-f]{64}$ ]]
    return
  fi
  cur=$(nmwifi_ssid_read "$f") || return 1
  [ "$cur" = "$ssid" ]
}

# nmwifi_check_set_input <root> : reads the "wifi-set" lines from stdin and checks every rule
# (spec 2026-12-17-wifi-hotspot-design.md 4.9). Used by "priv wifi-set" and again by "wifi-apply
# write" (never trust the caller). <root> is the path prefix of the keyfiles ("" = /).
# Input: exactly the five lines MODE=, CLIENT_SSID_HEX=, CLIENT_PSK=, HOTSPOT_SSID_HEX=,
# HOTSPOT_PSK= (any order, each once), each ending with a newline and at most 200 bytes. At most
# 1005 bytes are read, with a 10 s time limit; more input, a NUL byte or a time out is refused.
# Sets SET_MODE, SET_CLIENT_SSID_HEX, SET_CLIENT_PSK, SET_HOTSPOT_SSID_HEX, SET_HOTSPOT_PSK.
# Returns 2 on any broken rule (the globals are then empty).
nmwifi_check_set_input() {
  local LC_ALL=C root=$1 data='' line key val n=0 seen=' ' want_c=0 want_h=0 rc=0
  local chars=$'^[A-Za-z0-9_=\n]+$'
  nmwifi_set_clear
  # read stops at a NUL byte or after 1006 bytes and then returns 0, and returns more than 128
  # on a time out; only the end of input (1) is fine
  IFS= read -r -d '' -n 1006 -t 10 data || rc=$?
  [ "$rc" -eq 1 ] || return 2
  [ "${#data}" -le 1005 ] && [[ $data == *$'\n' ]] && [[ $data =~ $chars ]] || return 2
  while IFS= read -r line; do
    n=$((n + 1))
    if [ "$n" -gt 5 ] || [ "${#line}" -gt 200 ]; then nmwifi_set_clear; return 2; fi
    [[ $line =~ ^([A-Z_]+)=([a-z0-9]*)$ ]] || { nmwifi_set_clear; return 2; }
    key=${BASH_REMATCH[1]} val=${BASH_REMATCH[2]}
    [[ $seen != *" $key "* ]] || { nmwifi_set_clear; return 2; }
    seen+="$key "
    case "$key" in
      MODE) SET_MODE=$val ;;
      CLIENT_SSID_HEX) SET_CLIENT_SSID_HEX=$val ;;
      CLIENT_PSK) SET_CLIENT_PSK=$val ;;
      HOTSPOT_SSID_HEX) SET_HOTSPOT_SSID_HEX=$val ;;
      HOTSPOT_PSK) SET_HOTSPOT_PSK=$val ;;
      *) nmwifi_set_clear; return 2 ;;
    esac
  done <<<"${data%$'\n'}"
  [ "$n" -eq 5 ] || { nmwifi_set_clear; return 2; }
  case "$SET_MODE" in
    client) want_c=1 ;;
    hotspot) want_h=1 ;;
    *) nmwifi_set_clear; return 2 ;;
  esac
  if ! nmwifi_check_profile "$root$NMWIFI_FILE" "$SET_CLIENT_SSID_HEX" "$SET_CLIENT_PSK" "$want_c" ||
    ! nmwifi_check_profile "$root$NMHOTSPOT_FILE" "$SET_HOTSPOT_SSID_HEX" "$SET_HOTSPOT_PSK" "$want_h"; then
    nmwifi_set_clear
    return 2
  fi
}

# nmwifi_set_clear : empties the SET_* globals of nmwifi_check_set_input
nmwifi_set_clear() {
  SET_MODE='' SET_CLIENT_SSID_HEX='' SET_CLIENT_PSK='' SET_HOTSPOT_SSID_HEX='' SET_HOTSPOT_PSK=''
}

# nmwifi_set_lines : prints the checked SET_* values as the five "wifi-set" lines
nmwifi_set_lines() {
  printf 'MODE=%s\nCLIENT_SSID_HEX=%s\nCLIENT_PSK=%s\nHOTSPOT_SSID_HEX=%s\nHOTSPOT_PSK=%s\n' \
    "$SET_MODE" "$SET_CLIENT_SSID_HEX" "$SET_CLIENT_PSK" "$SET_HOTSPOT_SSID_HEX" "$SET_HOTSPOT_PSK"
}
