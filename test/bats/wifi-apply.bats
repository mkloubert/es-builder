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

# Root script "wifi-apply" (spec 2026-12-17-wifi-hotspot-design.md 4.9): writes the two Wi-Fi
# keyfiles and starts the activation 3 seconds later. Stubs in PATH, keyfiles in a fake root.
# shellcheck disable=SC2016,SC2034

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  SCRIPT="$ROOT/overlay/usr/local/lib/emulationstation/wifi-apply"
  STUBS="$BATS_TEST_TMPDIR/stubs"
  CALLS="$BATS_TEST_TMPDIR/calls"
  mkdir -p "$STUBS"
  : >"$CALLS"
  export CALLS
  export PRIV_TEST_PATH="$STUBS:/usr/bin:/bin"
  export PRIV_TEST_NMWIFI="$ROOT/overlay/usr/local/lib/emulationstation/nmwifi.sh"
  export PRIV_TEST_ROOT="$BATS_TEST_TMPDIR/root"
  export PRIV_TEST_SYS_NET="$BATS_TEST_TMPDIR/sysnet"
  export PRIV_TEST_LOCK="$BATS_TEST_TMPDIR/wifi.lock"
  mkdir -p "$PRIV_TEST_ROOT" "$PRIV_TEST_SYS_NET/wlan0/wireless"
  export INVOCATION_ID=0123456789abcdef
  WS_ROOT=$PRIV_TEST_ROOT
  # shellcheck source=overlay/usr/local/lib/emulationstation/nmwifi.sh
  . "$PRIV_TEST_NMWIFI"
  # shellcheck source=test/lib/wifi-set-cases.sh
  . "$ROOT/test/lib/wifi-set-cases.sh"
  stub systemd-run
  stub nmcli
  stub flock
  stub systemctl
  stub sleep
}

# calls_of <cmd> : the recorded calls of one stub
calls_of() { grep "^$1 " "$CALLS" || true; }

WS_ACT='systemd-run --on-active=3 --collect --unit=emulationstation-wifi-activate -- /usr/local/lib/emulationstation/wifi-apply activate'
WS_UNITS='emulationstation-wifi-activate.timer emulationstation-wifi-activate.service'


need_nonroot() {
  [ "$(id -u)" -ne 0 ] || skip "PRIV_TEST_* is ignored for root"
}

stub() {
  printf '#!/bin/bash\nprintf "%s %%s\\n" "$*" >>"$CALLS"\n%s\n' "$1" "${2:-}" >"$STUBS/$1"
  chmod +x "$STUBS/$1"
}

# auto <file> : the autoconnect value of a keyfile
auto() { sed -n 's/^autoconnect=//p' "$1"; }

@test "wifi-apply: is a root script with the fixed bash path" {
  [ "$(head -n 1 "$SCRIPT")" = '#!/bin/bash' ]
  [ "$(stat -c %a "$SCRIPT")" = 755 ]
}

@test "wifi-apply write: new hotspot, client kept, autoconnect pair, activation 3 s later" {
  need_nonroot
  ws_fixture
  before=$(grep '^psk=' "$(ws_client_file)")
  ws_good >"$BATS_TEST_TMPDIR/in"
  run "$SCRIPT" write <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 0 ]
  [ "$(auto "$(ws_client_file)")" = true ]
  [ "$(auto "$(ws_hotspot_file)")" = false ]
  [ "$(grep '^psk=' "$(ws_client_file)")" = "$before" ]
  grep -qx "psk=$WS_KEY2" "$(ws_hotspot_file)"
  [ "$(nmwifi_ssid_read "$(ws_hotspot_file)")" = "$(nmwifi_str_to_hex 'Spiel-Zone äö')" ]
  [ "$(stat -c %a "$(ws_hotspot_file)")" = 600 ]
  [ "$(cat "$CALLS")" = "$(printf 'flock -w 30 9\nsystemctl stop %s\nsystemctl reset-failed %s\n%s' "$WS_UNITS" "$WS_UNITS" "$WS_ACT")" ]
  run ! grep -q '^nmcli' "$CALLS"
}

@test "wifi-apply write: hotspot mode turns the client off; new client key is written" {
  need_nonroot
  ws_fixture
  hs=$(nmwifi_str_to_hex 'Spiel-Zone äö')
  ws_lines hotspot "$WS_HOME" "$WS_KEY2" "$hs" "$WS_KEY1" >"$BATS_TEST_TMPDIR/in"
  run "$SCRIPT" write <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 0 ]
  [ "$(auto "$(ws_client_file)")" = false ]
  [ "$(auto "$(ws_hotspot_file)")" = true ]
  grep -qx "psk=$WS_KEY2" "$(ws_client_file)"
  [ "$(nmwifi_mode_get "$PRIV_TEST_ROOT")" = hotspot ]
}

@test "wifi-apply write: empty hotspot SSID removes it and turns client autoconnect on" {
  need_nonroot
  nmwifi_write "$(ws_client_file)" Home "$WS_KEY1" false
  nmwifi_hotspot_write "$(ws_hotspot_file)" Spiel "$WS_KEY2" true
  ws_lines client "$WS_HOME" '' '' '' >"$BATS_TEST_TMPDIR/in"
  run "$SCRIPT" write <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 0 ]
  [ ! -e "$(ws_hotspot_file)" ]
  [ "$(auto "$(ws_client_file)")" = true ]
  grep -qx "psk=$WS_KEY1" "$(ws_client_file)"
}

@test "wifi-apply write: empty client SSID removes the client profile in hotspot mode" {
  need_nonroot
  ws_fixture
  nmwifi_hotspot_write "$(ws_hotspot_file)" Spiel "$WS_KEY2" false
  ws_lines hotspot '' '' "$(nmwifi_str_to_hex Spiel)" '' >"$BATS_TEST_TMPDIR/in"
  run "$SCRIPT" write <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 0 ]
  [ ! -e "$(ws_client_file)" ]
  [ "$(auto "$(ws_hotspot_file)")" = true ]
  grep -qx "psk=$WS_KEY2" "$(ws_hotspot_file)"
}

@test "wifi-apply write: odd SSIDs survive hex -> keyfile -> hex" {
  need_nonroot
  local s hex
  for s in $'\xffA' $'caf\xe9' ' lead and trail ' '123;45' 'a=b\c' '%s %d \x41' 'Spiel-Zone äö' 'Emoji 🎮' $'tab\there' '"quoted" #'; do
    rm -f "$(ws_client_file)" "$(ws_hotspot_file)"
    hex=$(nmwifi_str_to_hex "$s")
    ws_lines client "$hex" "$WS_KEY1" "$hex" "$WS_KEY2" >"$BATS_TEST_TMPDIR/in"
    run "$SCRIPT" write <"$BATS_TEST_TMPDIR/in"
    [ "$status" -eq 0 ] || { echo "refused: [$s]"; return 1; }
    [ "$(nmwifi_ssid_read "$(ws_client_file)")" = "$hex" ] || { echo "client changed: [$s]"; return 1; }
    [ "$(nmwifi_ssid_read "$(ws_hotspot_file)")" = "$hex" ] || { echo "hotspot changed: [$s]"; return 1; }
  done
}

@test "wifi-apply write: every bad input -> exit 2, nothing written, no call" {
  need_nonroot
  ws_fixture
  nmwifi_hotspot_write "$(ws_hotspot_file)" Spiel "$WS_KEY2" false
  cp "$(ws_client_file)" "$BATS_TEST_TMPDIR/client.before"
  cp "$(ws_hotspot_file)" "$BATS_TEST_TMPDIR/hotspot.before"
  rm -f "$(ws_hotspot_file)"
  ws_bad_files "$BATS_TEST_TMPDIR/bad"
  local f
  for f in "$BATS_TEST_TMPDIR"/bad/*; do
    run "$SCRIPT" write <"$f"
    [ "$status" -eq 2 ] || { echo "not refused: ${f##*/} ($status)"; return 1; }
    cmp -s "$(ws_client_file)" "$BATS_TEST_TMPDIR/client.before" || { echo "changed: ${f##*/}"; return 1; }
    [ ! -e "$(ws_hotspot_file)" ] || { echo "hotspot written: ${f##*/}"; return 1; }
  done
  [ -z "$(grep -v '^flock ' "$CALLS")" ]
}

@test "wifi-apply write: no wlan0 -> exit 2, nothing written" {
  need_nonroot
  ws_fixture
  rm -rf "$PRIV_TEST_SYS_NET/wlan0"
  ws_good >"$BATS_TEST_TMPDIR/in"
  run "$SCRIPT" write <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 2 ]
  [ ! -e "$(ws_hotspot_file)" ]
  [ ! -s "$CALLS" ]
}

@test "wifi-apply write: a failing systemd-run -> exit 1" {
  need_nonroot
  ws_fixture
  stub systemd-run 'exit 1'
  ws_good >"$BATS_TEST_TMPDIR/in"
  run "$SCRIPT" write <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 1 ]
}

@test "wifi-apply activate: client mode -> reload, hotspot down, wifi up" {
  need_nonroot
  ws_fixture
  nmwifi_hotspot_write "$(ws_hotspot_file)" Spiel "$WS_KEY2" false
  stub nmcli '[ "$2" != down ] || exit 10'
  run "$SCRIPT" activate
  [ "$status" -eq 0 ]
  [ "$(calls_of flock)" = 'flock -w 30 9' ]
  [ "$(calls_of nmcli)" = "$(printf 'nmcli connection reload\nnmcli connection down emulationstation-hotspot\nnmcli connection up emulationstation-wifi')" ]
}

@test "wifi-apply activate: hotspot mode -> reload, hotspot up" {
  need_nonroot
  nmwifi_write "$(ws_client_file)" Home "$WS_KEY1" false
  nmwifi_hotspot_write "$(ws_hotspot_file)" Spiel "$WS_KEY2" true
  run "$SCRIPT" activate
  [ "$status" -eq 0 ]
  [ "$(calls_of nmcli)" = "$(printf 'nmcli connection reload\nnmcli connection up emulationstation-hotspot')" ]
}

@test "wifi-apply activate: a failing 'up' is passed on" {
  need_nonroot
  ws_fixture
  stub nmcli '[ "$2" != up ] || exit 4'
  run "$SCRIPT" activate
  [ "$status" -eq 4 ]
}

@test "wifi-apply: no INVOCATION_ID -> exit 2, nothing runs" {
  need_nonroot
  ws_fixture
  unset INVOCATION_ID
  ws_good >"$BATS_TEST_TMPDIR/in"
  run "$SCRIPT" write <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 2 ]
  run "$SCRIPT" activate
  [ "$status" -eq 2 ]
  [ ! -e "$(ws_hotspot_file)" ]
  [ ! -s "$CALLS" ]
}

@test "wifi-apply: no command, unknown command or extra arguments -> exit 2" {
  need_nonroot
  run "$SCRIPT"
  [ "$status" -eq 2 ]
  run "$SCRIPT" up
  [ "$status" -eq 2 ]
  run "$SCRIPT" activate now
  [ "$status" -eq 2 ]
  run "$SCRIPT" write x </dev/null
  [ "$status" -eq 2 ]
  [ ! -s "$CALLS" ]
}

@test "wifi-apply write: a held lock -> exit 1, nothing written, no unit" {
  need_nonroot
  ws_fixture
  cp "$(ws_client_file)" "$BATS_TEST_TMPDIR/client.before"
  stub flock 'exit 1'
  ws_good >"$BATS_TEST_TMPDIR/in"
  run "$SCRIPT" write <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 1 ]
  cmp "$(ws_client_file)" "$BATS_TEST_TMPDIR/client.before"
  [ ! -e "$(ws_hotspot_file)" ]
  [ -z "$(calls_of systemd-run)" ]
}

@test "wifi-apply write: the real lock serializes two writers" {
  need_nonroot
  ws_fixture
  rm -f "$STUBS/flock"
  ws_good >"$BATS_TEST_TMPDIR/in"
  # hold the lock for 2 s, the script waits for it (flock -w 30) and then writes
  flock "$PRIV_TEST_LOCK" sleep 2 &
  sleep_pid=$!
  /bin/sleep 0.3
  start=$(date +%s%N)
  run "$SCRIPT" write <"$BATS_TEST_TMPDIR/in"
  waited=$((($(date +%s%N) - start) / 1000000))
  wait "$sleep_pid"
  [ "$status" -eq 0 ]
  [ "$waited" -ge 1000 ]
  [ -e "$(ws_hotspot_file)" ]
}

@test "wifi-apply activate: a held lock -> exit 1, no nmcli" {
  need_nonroot
  ws_fixture
  stub flock 'exit 1'
  run "$SCRIPT" activate
  [ "$status" -eq 1 ]
  [ -z "$(calls_of nmcli)" ]
}

@test "wifi-apply write: first systemd-run fails, the retry works -> exit 0" {
  need_nonroot
  ws_fixture
  stub systemd-run '[ -e "$CALLS.once" ] && exit 0; : >"$CALLS.once"; exit 1'
  ws_good >"$BATS_TEST_TMPDIR/in"
  run "$SCRIPT" write <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 0 ]
  [ "$(calls_of systemd-run | wc -l)" -eq 2 ]
  [ "$(calls_of sleep)" = 'sleep 1' ]
}

@test "wifi-apply write: systemd-run fails twice -> exit 1" {
  need_nonroot
  ws_fixture
  stub systemd-run 'exit 1'
  ws_good >"$BATS_TEST_TMPDIR/in"
  run "$SCRIPT" write <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 1 ]
  [ "$(calls_of systemd-run | wc -l)" -eq 2 ]
}

@test "wifi-apply write: a failing systemctl stop is ignored" {
  need_nonroot
  ws_fixture
  stub systemctl 'exit 5'
  ws_good >"$BATS_TEST_TMPDIR/in"
  run "$SCRIPT" write <"$BATS_TEST_TMPDIR/in"
  [ "$status" -eq 0 ]
  [ "$(calls_of systemd-run)" = "$WS_ACT" ]
}
