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
# Shared input cases for "priv wifi-set" and "wifi-apply write" (test/bats/priv.bats and
# test/bats/wifi-apply.bats), so both check the same rules (spec 2026-12-17-wifi-hotspot-design.md
# 4.9). The caller sets WS_ROOT (fake root) and sources nmwifi.sh first.
# shellcheck disable=SC2034

# Two keys from the test vectors of the plan
WS_KEY1=f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e
WS_KEY2=823f5252c6346c9ab5be36ba1eea46cd1348a6bae1b941bb85bbe595cf9f528d
# "Home"
WS_HOME=486f6d65

# ws_lines <mode> <client-ssid-hex> <client-psk> <hotspot-ssid-hex> <hotspot-psk> : the five lines
ws_lines() {
  printf 'MODE=%s\nCLIENT_SSID_HEX=%s\nCLIENT_PSK=%s\nHOTSPOT_SSID_HEX=%s\nHOTSPOT_PSK=%s\n' "$@"
}

# ws_client_file : the client keyfile in the fake root
ws_client_file() { echo "$WS_ROOT$NMWIFI_FILE"; }
# ws_hotspot_file : the hotspot keyfile in the fake root
ws_hotspot_file() { echo "$WS_ROOT$NMHOTSPOT_FILE"; }

# ws_fixture : client profile "Home" (key 1, autoconnect on), no hotspot profile
ws_fixture() {
  nmwifi_write "$(ws_client_file)" Home "$WS_KEY1" true
}

# ws_good : good input for the fixture: client mode, keep the client key, new hotspot "Spiel-Zone äö"
ws_good() {
  ws_lines client "$WS_HOME" '' "$(nmwifi_str_to_hex 'Spiel-Zone äö')" "$WS_KEY2"
}

# ws_bad_files <dir> : writes each bad input to its own file in <dir> (the name says what is wrong).
# Every case must be refused with exit 2 on the fixture of ws_fixture.
ws_bad_files() {
  local d=$1 hs k63 long
  mkdir -p "$d"
  hs=$(nmwifi_str_to_hex 'Spiel-Zone äö')
  k63=${WS_KEY1:0:63}
  long=$(printf 'a%.0s' {1..189})
  ws_lines client 486F6D65 '' "$hs" "$WS_KEY2" >"$d/uppercase-ssid-hex"
  ws_lines client "$WS_HOME" '' "$hs" "${WS_KEY2^^}" >"$d/uppercase-key"
  ws_lines client "$WS_HOME" '' "$hs" "$k63" >"$d/key-63-hex"
  ws_lines client "$WS_HOME" '' "$hs" "${WS_KEY2}a" >"$d/key-65-hex"
  ws_lines client "$WS_HOME" '' "$(printf '61%.0s' {1..33})" "$WS_KEY2" >"$d/ssid-33-bytes"
  ws_lines client "$WS_HOME" '' 616 "$WS_KEY2" >"$d/ssid-odd-hex"
  printf 'MODE=client\nCLIENT_SSID_HEX=%s\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=%s\nMODE=client\n' "$WS_HOME" "$hs" >"$d/duplicate-key"
  printf 'MODE=client\nCLIENT_SSID_HEX=%s\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=%s\nFOO=1\n' "$WS_HOME" "$hs" >"$d/unknown-key"
  { ws_lines client "$WS_HOME" '' "$hs" "$WS_KEY2"; printf 'FOO=1\n'; } >"$d/six-lines"
  { ws_lines client "$WS_HOME" '' "$hs" "$WS_KEY2"; printf '\n'; } >"$d/six-lines-empty"
  ws_lines client "$WS_HOME" '' "$hs" "$long" >"$d/line-201-bytes"
  ws_lines hotspot "$WS_HOME" '' '' '' >"$d/hotspot-mode-no-hotspot-ssid"
  ws_lines client '' '' "$hs" "$WS_KEY2" >"$d/client-mode-no-client-ssid"
  ws_lines client 486f6d6532 '' "$hs" "$WS_KEY2" >"$d/ssid-changed-no-key"
  ws_lines client "$WS_HOME" '' "$hs" '' >"$d/no-key-no-profile"
  ws_lines client "$WS_HOME" '' '' "$WS_KEY2" >"$d/key-without-ssid"
  ws_lines Client "$WS_HOME" '' "$hs" "$WS_KEY2" >"$d/mode-uppercase"
  ws_lines both "$WS_HOME" '' "$hs" "$WS_KEY2" >"$d/mode-unknown"
  ws_lines client "$WS_HOME" '' 410042 "$WS_KEY2" >"$d/ssid-nul-byte"
  ws_lines client "$WS_HOME" '' 410a42 "$WS_KEY2" >"$d/ssid-newline"
  ws_lines client "$WS_HOME" '' 410d42 "$WS_KEY2" >"$d/ssid-cr"
  printf 'MODE=client\nCLIENT_SSID_HEX=%s\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=\n' "$WS_HOME" >"$d/four-lines"
  : >"$d/empty"
  printf 'MODE=client\nCLIENT_SSID_HEX=%s\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=\nHOTSPOT_PSK=' "$WS_HOME" >"$d/no-final-newline"
  printf 'MODE=client\r\nCLIENT_SSID_HEX=%s\r\nCLIENT_PSK=\r\nHOTSPOT_SSID_HEX=\r\nHOTSPOT_PSK=\r\n' "$WS_HOME" >"$d/crlf"
  printf 'MODE=client\nCLIENT_SSID_HEX=%s\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=\nHOTSPOT_PSK=\n\0' "$WS_HOME" >"$d/nul-at-end"
  printf 'MODE=client\0\nCLIENT_SSID_HEX=%s\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=\nHOTSPOT_PSK=\n' "$WS_HOME" >"$d/nul-in-line"
  printf 'MODE=client\nCLIENT_SSID_HEX=%s\n\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=\nHOTSPOT_PSK=\n' "$WS_HOME" >"$d/empty-line"
  printf 'MODE = client\nCLIENT_SSID_HEX=%s\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=\nHOTSPOT_PSK=\n' "$WS_HOME" >"$d/spaces"
  printf 'mode=client\nCLIENT_SSID_HEX=%s\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=\nHOTSPOT_PSK=\n' "$WS_HOME" >"$d/lowercase-key"
  printf 'MODE=client\nCLIENT_SSID_HEX==%s\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=\nHOTSPOT_PSK=\n' "$WS_HOME" >"$d/double-equals"
  head -c 100000 /dev/zero | tr '\0' a >"$d/huge"
}
