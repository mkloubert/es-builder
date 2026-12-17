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


setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  FIX="$ROOT/test/fixtures"
  # shellcheck source=/dev/null
  . "$ROOT/builder/lib/log.sh"
  # shellcheck source=/dev/null
  . "$ROOT/builder/lib/config.sh"
}

@test "reads simple values, comments and empty lines are ignored" {
  config_load "$FIX/build.conf.simple"
  [ "$CFG_HOSTNAME" = "mybox" ]
  [ "$CFG_USER_PASSWORD" = "secret" ]
}

@test "surrounding quotes are removed" {
  config_load "$FIX/build.conf.simple"
  [ "$CFG_WEB_USER" = "webadmin" ]
  [ "$CFG_WIFI_SSID" = "My Wi-Fi" ]
}

@test "defaults apply when keys are missing" {
  config_load "$FIX/build.conf.simple"
  [ "$CFG_LOCALE" = "de_DE.UTF-8" ]
  [ "$CFG_TIMEZONE" = "Europe/Berlin" ]
  [ "$CFG_KEYMAP" = "de" ]
  [ "$CFG_WEB_PASSWORD" = "zocken" ]
  [ "$CFG_WIFI_COUNTRY" = "DE" ]
  [ -z "$CFG_USER_SSH_PUBKEY" ]
}

@test "CRLF is removed" {
  config_load "$FIX/build.conf.crlf"
  [ "$CFG_HOSTNAME" = "winbox" ]
  [ "$CFG_USER_PASSWORD" = "pw" ]
  [ "$CFG_TIMEZONE" = "UTC" ]
}

@test "malicious code in a value is taken literally, never executed" {
  rm -f /tmp/pwned-emulationstation-test
  config_load "$FIX/build.conf.evil" 2>/dev/null
  [ "$CFG_WIFI_PASSWORD" = 'a"b$(touch /tmp/pwned-emulationstation-test)`touch /tmp/pwned-emulationstation-test`' ]
  [ ! -e /tmp/pwned-emulationstation-test ]
}

@test "unknown keys: warning on stderr, ignored" {
  run bash -c ". '$ROOT/builder/lib/log.sh'; . '$ROOT/builder/lib/config.sh'; config_load '$FIX/build.conf.evil' 2>&1 >/dev/null"
  [ "$status" -eq 0 ]
  [[ "$output" == *NOT_A_KEY* ]]
  [[ "$output" == *lowercase* ]]
}

@test "missing file aborts" {
  run config_load "$FIX/does-not-exist"
  [ "$status" -ne 0 ]
}

@test "config_require without USER_PASSWORD: exit != 0 and 'USER_PASSWORD is missing'" {
  config_load "$FIX/build.conf.nopw"
  run config_require USER_PASSWORD
  [ "$status" -ne 0 ]
  [[ "$output" == *"USER_PASSWORD is missing"* ]]
}

@test "config_require with a set value succeeds" {
  config_load "$FIX/build.conf.simple"
  run config_require USER_PASSWORD HOSTNAME
  [ "$status" -eq 0 ]
}

@test "SOURCE_URL: default is the upstream repository, empty value allowed" {
  config_load "$FIX/build.conf.simple"
  [ "$CFG_SOURCE_URL" = "https://github.com/mkloubert/es-builder" ]
  printf 'SOURCE_URL=\n' >"$BATS_TEST_TMPDIR/empty.conf"
  config_load "$BATS_TEST_TMPDIR/empty.conf"
  [ -z "$CFG_SOURCE_URL" ]
  printf 'SOURCE_URL=https://example.org/src\n' >"$BATS_TEST_TMPDIR/own.conf"
  config_load "$BATS_TEST_TMPDIR/own.conf"
  [ "$CFG_SOURCE_URL" = "https://example.org/src" ]
}

@test "config_load: ES_AUTOSTART defaults to no" {
  config_load "$FIX/build.conf.simple"
  [ "$CFG_ES_AUTOSTART" = no ]
}

@test "config_load: ES_AUTOSTART yes, no and \"yes\" are accepted" {
  local f="$BATS_TEST_TMPDIR/c" v
  for v in yes no '"yes"'; do
    printf 'USER_PASSWORD=x\nES_AUTOSTART=%s\n' "$v" >"$f"
    config_load "$f"
    [ "$CFG_ES_AUTOSTART" = "${v//\"/}" ]
  done
}

@test "config_load: ES_AUTOSTART Yes, 1 or empty -> error with the value" {
  local f="$BATS_TEST_TMPDIR/c"
  printf 'ES_AUTOSTART=Yes\n' >"$f"
  run config_load "$f"
  [ "$status" -eq 1 ]
  [[ "$output" == *"ES_AUTOSTART must be yes or no (found: Yes)"* ]]
  printf 'ES_AUTOSTART=1\n' >"$f"
  run config_load "$f"
  [ "$status" -eq 1 ]
  printf 'ES_AUTOSTART=\n' >"$f"
  run config_load "$f"
  [ "$status" -eq 1 ]
  [[ "$output" == *"(found: )"* ]]
}

# --- Update bundle keys (spec 2026-12-17-update-bundle-design.md) ---

@test "config_load: UPDATE_URL defaults to the upstream repository, the other update keys are empty" {
  config_load "$FIX/build.conf.simple"
  [ "$CFG_UPDATE_URL" = https://github.com/mkloubert/es-builder ]
  [ -z "$CFG_UPDATE_SIGNERS" ]
  [ -z "$CFG_UPDATE_SIGNING_KEY" ]
  [ -z "$CFG_BUNDLE_SUFFIX" ]
}

@test "config_load: an empty UPDATE_URL is allowed (online download off)" {
  local f="$BATS_TEST_TMPDIR/c"
  printf 'UPDATE_URL=\n' >"$f"
  config_load "$f"
  [ -z "$CFG_UPDATE_URL" ]
}

# The same rows go into the Go check of plan 15.
@test "config_check_update_url: accepts only https://github.com/<owner>/<repo>" {
  local u
  for u in https://github.com/mkloubert/es-builder https://github.com/a/b https://github.com/A_b.c-1/r.e_p-o; do
    config_check_update_url "$u" || { echo "should pass: $u" >&2; return 1; }
  done
}

@test "config_check_update_url: refuses everything else" {
  local u
  local bad=("" http://github.com/a/b https://gitlab.com/a/b https://github.com/a https://github.com/ https://github.com
    https://github.com/a/b/c https://github.com/a/b/ https://github.com/a/b.git https://github.com//b https://github.com/a/
    https://GitHub.com/a/b HTTPS://github.com/a/b https://u@github.com/a/b https://github.com:443/a/b
    "https://github.com/a/b?x=1" "https://github.com/a/b#x" "https://github.com/a/b c" $'https://github.com/a/b\n'
    "https://github.com/a/b%20" "https://github.com/a/b(1)" "https://github.com/a/b'x" https://github.com/a/..
    ssh://git@github.com/a/b git@github.com:a/b.git file:///mnt/repo /mnt/repo ext::sh -c x)
  for u in "${bad[@]}"; do
    if config_check_update_url "$u"; then echo "should fail: $u" >&2; return 1; fi
  done
}

@test "config_load: a bad UPDATE_URL stops with a clear message" {
  local f="$BATS_TEST_TMPDIR/c"
  printf 'UPDATE_URL=https://gitlab.com/a/b\n' >"$f"
  run config_load "$f"
  [ "$status" -eq 1 ]
  [[ "$output" == *"UPDATE_URL is not allowed"* ]]
}

@test "config_load: the removed keys WEBUI_UPDATE_URL, _SSH_KEY and _KNOWN_HOSTS warn and are ignored" {
  local f="$BATS_TEST_TMPDIR/c"
  printf 'WEBUI_UPDATE_URL=ssh://git@host/a/b.git\nWEBUI_UPDATE_SSH_KEY=update-keys/key\nWEBUI_UPDATE_KNOWN_HOSTS=x\n' >"$f"
  run config_load "$f"
  [ "$status" -eq 0 ]
  [[ "$output" == *"WEBUI_UPDATE_URL is not used any more"* ]]
  [[ "$output" == *"WEBUI_UPDATE_SSH_KEY is not used any more"* ]]
  [[ "$output" == *"WEBUI_UPDATE_KNOWN_HOSTS is not used any more"* ]]
  config_load "$f" >/dev/null 2>&1
  [ "$CFG_UPDATE_URL" = https://github.com/mkloubert/es-builder ]
}

@test "config_load: an empty removed key does not warn" {
  local f="$BATS_TEST_TMPDIR/c"
  printf 'WEBUI_UPDATE_URL=\nWEBUI_UPDATE_SSH_KEY=\n' >"$f"
  run config_load "$f"
  [ "$status" -eq 0 ]
  [[ "$output" != *"not used any more"* ]]
}

@test "config_load: BUNDLE_SUFFIX follows the rule" {
  local f="$BATS_TEST_TMPDIR/c" v
  for v in test rc1 beta.2 a1.22; do
    printf 'BUNDLE_SUFFIX=%s\n' "$v" >"$f"
    config_load "$f"
    [ "$CFG_BUNDLE_SUFFIX" = "$v" ]
  done
  for v in Test -x a.b a.1.2 "a b" .1 a. 1.; do
    printf 'BUNDLE_SUFFIX=%s\n' "$v" >"$f"
    run config_load "$f"
    if [ "$status" -ne 1 ]; then echo "should fail: $v" >&2; return 1; fi
    [[ "$output" == *"BUNDLE_SUFFIX"* ]]
  done
}

# update_repo : a fake repository root with update-keys/ files, for CONFIG_ROOT
update_repo() {
  CONFIG_ROOT="$BATS_TEST_TMPDIR/repo"
  export CONFIG_ROOT
  mkdir -p "$CONFIG_ROOT/update-keys" "$CONFIG_ROOT/secrets" "$CONFIG_ROOT/out" "$CONFIG_ROOT/dir"
  printf 'x\n' >"$CONFIG_ROOT/update-keys/signers"
  printf 'x\n' >"$CONFIG_ROOT/update-keys/key"
  printf 'x\n' >"$CONFIG_ROOT/secrets/ca.crt"
  printf 'x\n' >"$CONFIG_ROOT/out/f"
  printf 'x\n' >"$BATS_TEST_TMPDIR/outside"
  ln -s signers "$CONFIG_ROOT/update-keys/link"
  ln -s ../update-keys "$CONFIG_ROOT/dirlink"
}

@test "config_load: UPDATE_SIGNERS and UPDATE_SIGNING_KEY are read" {
  update_repo
  local f="$BATS_TEST_TMPDIR/c"
  printf 'UPDATE_SIGNERS=update-keys/signers\nUPDATE_SIGNING_KEY=/abs/key\n' >"$f"
  run config_load "$f"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  config_load "$f"
  [ "$CFG_UPDATE_SIGNERS" = update-keys/signers ]
  [ "$CFG_UPDATE_SIGNING_KEY" = /abs/key ]
}

@test "config_check_signing_key: empty ok; absolute, ~ and relative paths ok; missing, folder, unreadable fail" {
  local k="$BATS_TEST_TMPDIR/key"
  printf 'k\n' >"$k"
  config_check_signing_key ""
  config_check_signing_key "$k"
  ln -s "$k" "$BATS_TEST_TMPDIR/klink"
  config_check_signing_key "$BATS_TEST_TMPDIR/klink"
  HOME="$BATS_TEST_TMPDIR" config_check_signing_key "~/key"
  [ "$(HOME=/h config_signing_key_path "~/a b")" = "/h/a b" ]
  [ "$(HOME=/h config_signing_key_path "~x/a")" = "~x/a" ]
  (cd "$BATS_TEST_TMPDIR" && config_check_signing_key key)
  run config_check_signing_key "$BATS_TEST_TMPDIR/missing"
  [ "$status" -eq 1 ]
  [[ "$output" == *"UPDATE_SIGNING_KEY is not a readable file"* ]]
  run config_check_signing_key "$BATS_TEST_TMPDIR"
  [ "$status" -eq 1 ]
  if [ "$(id -u)" -ne 0 ]; then
    chmod 000 "$k"
    run config_check_signing_key "$k"
    [ "$status" -eq 1 ]
  fi
}

@test "config_load: UPDATE_SIGNING_KEY is not checked in config_load (host only)" {
  local f="$BATS_TEST_TMPDIR/c"
  printf 'UPDATE_SIGNING_KEY=/does/not/exist\n' >"$f"
  config_load "$f"
}

@test "config_load: WEBUI_UPDATE_SIGNERS warns and still works (UPDATE_SIGNERS wins when both are set)" {
  update_repo
  printf 'y\n' >"$CONFIG_ROOT/update-keys/other"
  local f="$BATS_TEST_TMPDIR/c"
  printf 'WEBUI_UPDATE_SIGNERS=update-keys/signers\n' >"$f"
  run config_load "$f"
  [ "$status" -eq 0 ]
  [[ "$output" == *"WEBUI_UPDATE_SIGNERS is the old name of UPDATE_SIGNERS"* ]]
  config_load "$f" >/dev/null 2>&1
  [ "$CFG_UPDATE_SIGNERS" = update-keys/signers ]
  printf 'WEBUI_UPDATE_SIGNERS=update-keys/signers\nUPDATE_SIGNERS=update-keys/other\n' >"$f"
  config_load "$f" >/dev/null 2>&1
  [ "$CFG_UPDATE_SIGNERS" = update-keys/other ]
}

@test "config_load: update file paths in secrets/ or out/, outside the repo, symlinks, folders and missing files fail" {
  update_repo
  local f="$BATS_TEST_TMPDIR/c" p
  for p in secrets/ca.crt out/f "$BATS_TEST_TMPDIR/outside" ../outside update-keys/link dirlink/signers dir \
    update-keys/missing update-keys/../secrets/ca.crt; do
    printf 'UPDATE_SIGNERS=%s\n' "$p" >"$f"
    run config_load "$f"
    if [ "$status" -ne 1 ]; then echo "should fail: $p" >&2; return 1; fi
  done
  # an absolute path is refused, also one inside the repository (the container sees /work)
  printf 'UPDATE_SIGNERS=%s\n' "$CONFIG_ROOT/update-keys/signers" >"$f"
  run config_load "$f"
  [ "$status" -eq 1 ]
  [[ "$output" == *"relative to the repository"* ]]
}

@test "config_load: WIFI_MODE defaults to client; the hotspot keys reach build.env" {
  config_load "$FIX/build.conf.simple"
  [ "$CFG_WIFI_MODE" = client ]
  [ -z "$CFG_HOTSPOT_SSID" ]
  [ -z "$CFG_HOTSPOT_PASSWORD" ]
  printf 'USER_PASSWORD=x\nWIFI_MODE=hotspot\nHOTSPOT_SSID=Zone\nHOTSPOT_PASSWORD=secret pass\n' >"$BATS_TEST_TMPDIR/h.conf"
  config_load "$BATS_TEST_TMPDIR/h.conf"
  [ "$CFG_WIFI_MODE" = hotspot ]
  [ "$CFG_HOTSPOT_SSID" = Zone ]
  [ "$CFG_HOTSPOT_PASSWORD" = 'secret pass' ]
  # shellcheck source=/dev/null
  . "$ROOT/builder/steps/40-provision-app.sh"
  app_write_env "$BATS_TEST_TMPDIR/build.env"
  grep -qx 'WIFI_MODE="hotspot"' "$BATS_TEST_TMPDIR/build.env"
  grep -qx 'HOTSPOT_SSID="Zone"' "$BATS_TEST_TMPDIR/build.env"
  grep -qx 'HOTSPOT_PASSWORD="secret pass"' "$BATS_TEST_TMPDIR/build.env"
  [ "$(stat -c %a "$BATS_TEST_TMPDIR/build.env")" = 600 ]
}

@test "config_check_signing_key: a key inside the repository is refused, also through a symlink outside" {
  local repo="$BATS_TEST_TMPDIR/repo" out="$BATS_TEST_TMPDIR/outside"
  mkdir -p "$repo/update-keys" "$out"
  printf 'k\n' >"$repo/update-keys/key"
  printf 'k\n' >"$out/key"
  ln -s "$repo/update-keys/key" "$out/link-in"
  ln -s "$repo" "$out/repo-link"
  CONFIG_REPO_ROOT="$repo" run config_check_signing_key "$repo/update-keys/key"
  [ "$status" -eq 1 ]
  [[ $output == *"Keep UPDATE_SIGNING_KEY outside this repository (for example ~/.ssh/emustation-release)."* ]]
  CONFIG_REPO_ROOT="$repo" run config_check_signing_key "$out/link-in"
  [ "$status" -eq 1 ]
  CONFIG_REPO_ROOT="$repo" run config_check_signing_key "$out/repo-link/update-keys/key"
  [ "$status" -eq 1 ]
  (cd "$repo" && CONFIG_REPO_ROOT="$repo" run config_check_signing_key update-keys/key && [ "$status" -eq 1 ])
  CONFIG_REPO_ROOT="$repo" run config_check_signing_key "$out/key"
  [ "$status" -eq 0 ]
  # the real repository: a file in it is refused
  run config_check_signing_key "$ROOT/build.conf.example"
  [ "$status" -eq 1 ]
}
