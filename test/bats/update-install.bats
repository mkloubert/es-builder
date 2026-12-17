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

# Root script "update-install" (spec 2026-12-17-update-bundle-design.md 4.6 step 4, 4.7): install,
# health check, rollback, status file, SSH mode. Stubs in PATH; dpkg -i is a stub (ESU_DPKG) that
# remembers the installed emulationstation-system version, and curl answers 200 only for the
# versions in $GOOD (one per line).
# shellcheck disable=SC2016,SC2034,SC2030,SC2031

bats_require_minimum_version 1.5.0

setup() {
  [ "$(id -u)" -ne 0 ] || skip "the test overrides are ignored for root"
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  SCRIPT="$ROOT/package/usr/lib/emulationstation/update-install"
  T="$BATS_TEST_TMPDIR"
  DEBS="$T/debs"
  STUBS="$T/stubs"
  CALLS="$T/calls"
  GOOD="$T/good-versions"
  STATE="$T/installed"
  mkdir -p "$DEBS" "$STUBS" "$T/system" "$T/run" "$T/signers.d"
  : >"$CALLS"
  : >"$GOOD"
  export CALLS GOOD STATE SCRIPT BATS_TEST_TMPDIR
  export PRIV_TEST_PATH="$STUBS:/usr/bin:/bin"
  export PRIV_TEST_SYSTEM_UPDATE="$T/system/update"
  export PRIV_TEST_SIGNERS="$T/signers.d"
  export PRIV_TEST_ESU="$ROOT/package/usr/lib/emulationstation/esu.sh"
  export PRIV_TEST_RUN="$T/run"
  export PRIV_TEST_USER=webuser
  export PRIV_TEST_ROOT="$T/fsroot"
  export PRIV_TEST_HEALTH_SECONDS=0
  export ESU_DPKG="$STUBS/dpkg-install"
  SYSUP="$PRIV_TEST_SYSTEM_UPDATE"
  STATUS="$T/run/update.status"
  mkdir -m 700 "$SYSUP"
  keys
  cp "$T/signers" "$PRIV_TEST_SIGNERS/release"
  stubs
}

# shellcheck source=test/lib/esu-fixtures.sh
. "$BATS_TEST_DIRNAME/../lib/esu-fixtures.sh"

# stubs : the commands of the script (each call is logged in $CALLS)
stubs() {
  # runuser -u <user> -- <cmd>...: logs the user and the last argument (the status line), runs <cmd>
  cat >"$STUBS/runuser" <<'S'
#!/bin/bash
[ "$1" = -u ] || exit 9
printf 'runuser %s [%s]\n' "$2" "${@: -1}" >>"$CALLS"
case $(readlink /proc/self/fd/9 2>/dev/null) in *.lock) echo 'runuser-fd9 open' >>"$CALLS" ;; esac
shift 2
[ "$1" = -- ] || exit 9
shift
exec "$@"
S
  # dpkg -i stub: logs the args (folder/name of each deb), remembers the emulationstation-system version
  cat >"$STUBS/dpkg-install" <<'S'
#!/bin/bash
case $(readlink /proc/self/fd/9 2>/dev/null) in *.lock) echo 'dpkg-fd9 open' >>"$CALLS" ;; esac
line=dpkg
for a in "$@"; do
  case $a in
    *.deb)
      line="$line $(basename "$(dirname "$(dirname "$a")")")/${a##*/}"
      if [ -z "${DPKG_NOWRITE:-}" ] && [ "$(dpkg-deb -f "$a" Package)" = emulationstation-system ]; then
        dpkg-deb -f "$a" Version >"$STATE"
      fi
      ;;
    *) line="$line $a" ;;
  esac
done
printf '%s [%s]\n' "$line" "${DEBIAN_FRONTEND-}" >>"$CALLS"
exit "${DPKG_RC:-0}"
S
  # dpkg: --print-architecture gives $ARCH, the rest is the real dpkg (--compare-versions)
  cat >"$STUBS/dpkg" <<'S'
#!/bin/bash
if [ "$1" = --print-architecture ]; then echo "${ARCH:-arm64}"; exit 0; fi
if [ "$1" = --audit ]; then echo 'audit-call' >>"$CALLS"; [ -n "${AUDIT_CLEAN:-}" ] || echo 'AUDIT: pkg is half-configured'; exit 0; fi
exec /usr/bin/dpkg "$@"
S
  # dpkg-query: health status, installed version + target (INST_VERSION/INST_TARGET, INST_NONE=1:
  # not installed); dependencies are never installed
  cat >"$STUBS/dpkg-query" <<'S'
#!/bin/bash
printf 'dpkg-query %s\n' "$*" >>"$CALLS"
case "$*" in
  *'${Status}'*) printf '%s' "${PKG_STATUS-install ok installed}" ;;
  *'X-Emustation-Target'*)
    [ -z "${INST_NONE:-}" ] || exit 1
    v=$(cat "$STATE" 2>/dev/null) || v=${INST_VERSION-1.1.0}
    printf '%s\t%s\n' "$v" "${INST_TARGET-rpi4}" ;;
  *) exit 1 ;;
esac
S
  # systemctl: is-active prints active (inactive for the units in $INACTIVE); show: LoadState
  cat >"$STUBS/systemctl" <<'S'
#!/bin/bash
printf 'systemctl %s\n' "$*" >>"$CALLS"
if [ "$1" = is-active ]; then
  case " ${INACTIVE-} " in *" $2 "*) echo inactive; exit 3 ;; esac
  echo active
  exit 0
fi
if [ "$1" = show ]; then
  if [ -e "$BATS_TEST_TMPDIR/unit-loaded" ]; then echo loaded; else echo "${UNIT_LOAD:-not-found}"; fi
  exit 0
fi
exit 0
S
  # curl: 200 when the installed version is in $GOOD; CURL_FAILS=<n>: the first n calls fail
  cat >"$STUBS/curl" <<'S'
#!/bin/bash
printf 'curl %s\n' "$*" >>"$CALLS"
n=$(cat "$CALLS.curl" 2>/dev/null || echo 0)
echo $((n + 1)) >"$CALLS.curl"
if [ "$n" -lt "${CURL_FAILS:-0}" ]; then exit 7; fi
v=$(cat "$STATE" 2>/dev/null) || v=${INST_VERSION-1.1.0}
if grep -qxF "$v" "$GOOD"; then printf 200; exit 0; fi
printf 500
exit 22
S
  local c
  for c in visudo sshd nft; do
    printf '#!/bin/bash\nprintf "%s %%s\\n" "$*" >>"$CALLS"\nexit "${%s_RC:-0}"\n' "$c" "${c^^}" >"$STUBS/$c"
  done
  printf '#!/bin/bash\nprintf "sleep %%s\\n" "$*" >>"$CALLS"\n' >"$STUBS/sleep"
  # systemd-run: logs the argv and whether the caller still holds the lock (fd 9), then runs the
  # script in unit mode in the background (like the transient unit; it waits for the lock). While
  # it runs, $T/unit-loaded exists and systemctl show says "loaded". UNIT_HANG=1: the unit never ends.
  cat >"$STUBS/systemd-run" <<'S'
#!/bin/bash
printf 'systemd-run %s\n' "$*" >>"$CALLS"
case $(readlink /proc/self/fd/9 2>/dev/null) in *.lock) echo 'systemd-run-lock held' >>"$CALLS" ;; esac
[ -z "${RUN_FAIL:-}" ] || exit 1
: >"$BATS_TEST_TMPDIR/unit-loaded"
[ -z "${UNIT_HANG:-}" ] || exit 0
[ -z "${UNIT_NOOP:-}" ] || { rm -f "$BATS_TEST_TMPDIR/unit-loaded"; exit 0; }
( INVOCATION_ID=test "$SCRIPT"; rm -f "$BATS_TEST_TMPDIR/unit-loaded" ) 9>&- &
exit 0
S
  chmod +x "$STUBS"/*
}

# new_bundle : the signed bundle (1.2.0) that priv copied and unpacked (new.esu, new.d); a copy
# is kept in $T/new.copy
new_bundle() {
  BUNDLE_VERSION=1.2.0 good_esu "$T/unsigned-new.esu"
  sign "$T/good"
  tar_bundle "$T/good" "$SYSUP/new.esu"
  rm -rf "${T:?}/good"
  chmod 600 "$SYSUP/new.esu"
  cp "$SYSUP/new.esu" "$T/new.copy"
  mkdir -m 700 "$SYSUP/new.d"
  tar -xf "$SYSUP/new.esu" -C "$SYSUP/new.d"
}

# kept_bundle : the image's own unsigned bundle (1.1.0) as current.esu; a copy in $T/cur.copy
kept_bundle() {
  BUNDLE_VERSION=1.1.0 good_esu "$SYSUP/current.esu"
  rm -rf "${T:?}/good"
  chmod 600 "$SYSUP/current.esu"
  cp "$SYSUP/current.esu" "$T/cur.copy"
}

# ssh_bundle : a signed bundle (1.2.0) outside the root folder, as $T/bundle.esu
ssh_bundle() {
  BUNDLE_VERSION=1.2.0 good_esu "$T/unsigned-new.esu"
  sign "$T/good"
  tar_bundle "$T/good" "$T/bundle.esu"
}

# fresh_sysup : an empty root folder and no state
fresh_sysup() {
  rm -rf "${SYSUP:?}" "${GOOD:?}" "${STATE:?}"
  mkdir -m 700 "$SYSUP"
  : >"$CALLS"
  : >"$GOOD"
}

# good <version>... : the health check passes for these installed versions
good() { printf '%s\n' "$@" >>"$GOOD"; }

# dpkg_lines : the dpkg -i calls
dpkg_lines() { grep '^dpkg ' "$CALLS" || true; }

# status_lines : the status lines that were written, in order
status_lines() { sed -En 's/^runuser webuser \[((running|ok|rolled-back|failed) .*)\]$/\1/p' "$CALLS"; }

@test "update-install: no INVOCATION_ID and no --file exits 2" {
  new_bundle
  unset INVOCATION_ID
  run "$SCRIPT"
  [ "$status" -eq 2 ]
  [ -z "$(dpkg_lines)" ]
  [ -f "$SYSUP/new.esu" ]
}

@test "update-install: bad arguments exit 2" {
  new_bundle
  local args
  for args in "x" "--file" "--file a b" "--files a"; do
    # shellcheck disable=SC2086
    INVOCATION_ID=abc run "$SCRIPT" $args
    [ "$status" -eq 2 ] || { echo "$args: $status"; false; }
  done
  [ -z "$(dpkg_lines)" ]
}

@test "update-install: a good install runs dpkg once, writes the status and rotates the bundles" {
  new_bundle
  kept_bundle
  printf 'older\n' >"$SYSUP/previous.esu"
  printf 'stray\n' >"$SYSUP/old-1.0.esu"
  good 1.2.0
  INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(dpkg_lines)" = "dpkg -i --force-confdef --force-confnew --force-confmiss new.d/emulationstation-system.deb new.d/libfoo.deb [noninteractive]" ]
  [ "$(status_lines)" = "running 1.2.0
ok 1.2.0" ]
  [ "$(cat "$STATUS")" = "ok 1.2.0" ]
  cmp "$T/new.copy" "$SYSUP/current.esu"
  cmp "$T/cur.copy" "$SYSUP/previous.esu"
  [ "$(stat -c %a "$SYSUP/current.esu")" = 600 ]
  [ ! -e "$SYSUP/new.esu" ] && [ ! -e "$SYSUP/new.d" ] && [ ! -e "$SYSUP/old-1.0.esu" ]
  # the full health check ran
  grep -qx 'visudo -cf /etc/sudoers.d/emulationstation' "$CALLS"
  grep -qx 'sshd -t' "$CALLS"
  grep -qx 'nft -c -f /etc/emulationstation-system/nftables.conf' "$CALLS"
  local u
  for u in ssh nftables fail2ban emulationstation-web; do grep -qx "systemctl is-active $u" "$CALLS"; done
  grep -Eq '^curl .*-fsk.*--max-time [1-5] .*https://127.0.0.1:11944/healthz' "$CALLS"
  grep -q '^dpkg-query .*${Status}.* emulationstation-system' "$CALLS"
}

@test "update-install: the first install (no current.esu) keeps no previous.esu" {
  new_bundle
  good 1.2.0
  INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 0 ]
  cmp "$T/new.copy" "$SYSUP/current.esu"
  [ ! -e "$SYSUP/previous.esu" ]
}

@test "update-install: health fail with current.esu rolls back with the old debs" {
  new_bundle
  kept_bundle
  good 1.1.0
  INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 1 ] || { echo "$output"; false; }
  [ "$(dpkg_lines | wc -l)" -eq 2 ]
  dpkg_lines | sed -n 1p | grep -q ' new.d/emulationstation-system.deb'
  # the rollback installs the debs of the kept bundle (the unsigned image bundle is accepted)
  [ "$(dpkg_lines | sed -n 2p)" = "dpkg -i --force-confdef --force-confnew --force-confmiss old.d/emulationstation-system.deb old.d/libfoo.deb [noninteractive]" ]
  [ "$(cat "$STATE")" = 1.1.0 ]
  [ "$(status_lines)" = "running 1.2.0
rolled-back 1.2.0" ]
  cmp "$T/cur.copy" "$SYSUP/current.esu"
  [ ! -e "$SYSUP/previous.esu" ]
  [ ! -e "$SYSUP/new.esu" ] && [ ! -e "$SYSUP/new.d" ] && [ ! -e "$SYSUP/old.d" ]
}

@test "update-install: a dpkg failure rolls back" {
  new_bundle
  kept_bundle
  good 1.1.0 1.2.0
  # the first call fails, the second works
  cat >"$STUBS/dpkg-wrap" <<S
#!/bin/bash
if [ ! -e "$T/once" ]; then : >"$T/once"; DPKG_RC=1 exec "$STUBS/dpkg-install" "\$@"; fi
exec "$STUBS/dpkg-install" "\$@"
S
  chmod +x "$STUBS/dpkg-wrap"
  ESU_DPKG="$STUBS/dpkg-wrap" INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(dpkg_lines | wc -l)" -eq 2 ]
  [ "$(cat "$STATUS")" = "rolled-back 1.2.0" ]
}

@test "update-install: health fail without current.esu writes failed and runs dpkg once (no unit stopped)" {
  new_bundle
  INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(dpkg_lines | wc -l)" -eq 1 ]
  [ "$(status_lines)" = "running 1.2.0
failed 1.2.0" ]
  if grep -E '^systemctl (stop|disable|mask|kill)' "$CALLS"; then false; fi
  [ ! -e "$SYSUP/current.esu" ]
}

@test "update-install: a failed rollback writes failed and keeps current.esu" {
  new_bundle
  kept_bundle
  INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(dpkg_lines | wc -l)" -eq 2 ]
  [ "$(cat "$STATUS")" = "failed 1.2.0" ]
  cmp "$T/cur.copy" "$SYSUP/current.esu"
}

@test "update-install: dpkg fails but nothing changed and the system is healthy -> failed, no rollback" {
  new_bundle
  kept_bundle
  good 1.1.0
  AUDIT_CLEAN=1 DPKG_RC=1 DPKG_NOWRITE=1 INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(dpkg_lines | wc -l)" -eq 1 ]
  [ "$(cat "$STATUS")" = "failed 1.2.0" ]
  cmp "$T/cur.copy" "$SYSUP/current.esu"
}

@test "update-install: dpkg fails, nothing changed, but dpkg --audit reports -> a rollback is tried" {
  new_bundle
  kept_bundle
  good 1.1.0
  DPKG_RC=1 DPKG_NOWRITE=1 INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(dpkg_lines | wc -l)" -eq 2 ]
  [[ $output == *"rolling back to the kept bundle"* ]]
  [[ $output == *"AUDIT: pkg is half-configured"* ]]
}

@test "update-install: dpkg --audit is logged after a failed install and after a failed rollback" {
  new_bundle
  kept_bundle
  INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(grep -c '^audit-call$' "$CALLS")" -eq 2 ]
  [[ $output == *"AUDIT: pkg is half-configured"* ]]
}

@test "update-install: the lock (fd 9) is closed for dpkg and runuser" {
  new_bundle
  kept_bundle
  good 1.1.0
  INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(dpkg_lines | wc -l)" -eq 2 ]
  grep -q '^runuser ' "$CALLS"
  if grep -q 'fd9 open' "$CALLS"; then false; fi
}

@test "update-install: unit mode gives up when the lock stays held" {
  new_bundle
  good 1.2.0
  exec 8>"$SYSUP/.lock"
  flock 8
  PRIV_TEST_LOCK_SECONDS=1 INVOCATION_ID=abc run "$SCRIPT"
  exec 8>&-
  [ "$status" -eq 1 ]
  [ -z "$(dpkg_lines)" ]
  [ "$(status_lines)" = "failed 1.2.0" ]
}

@test "update-install: unit mode with new.d but no new.esu writes failed" {
  new_bundle
  rm -f "$SYSUP/new.esu"
  INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 2 ]
  [ -z "$(dpkg_lines)" ]
  [ "$(status_lines)" = "failed 1.2.0" ]
}

@test "update-install: unit mode without new.d only logs (no status)" {
  new_bundle
  rm -rf "$SYSUP/new.d"
  INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 2 ]
  [ -z "$(status_lines)" ]
  [[ $output == *"version is unknown"* ]]
}

@test "update-install: the health check never waits past its time limit" {
  new_bundle
  PRIV_TEST_HEALTH_SECONDS=1 INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 1 ]
  # every curl --max-time and every sleep is at most the time that is left (1 s)
  if grep -E '^curl .*--max-time ([2-9]|[0-9]{2,})' "$CALLS"; then false; fi
  if grep -E '^sleep ([2-9]|[0-9]{2,})' "$CALLS"; then false; fi
  grep -q '^curl .*--max-time 1 ' "$CALLS"
}

@test "update-install: a broken current.esu is not installed (failed)" {
  new_bundle
  printf 'broken\n' >"$SYSUP/current.esu"
  good 1.1.0
  INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(dpkg_lines | wc -l)" -eq 1 ]
  [ "$(cat "$STATUS")" = "failed 1.2.0" ]
}

@test "update-install: each failing health check leads to the rollback" {
  local e
  for e in VISUDO_RC=1 SSHD_RC=1 NFT_RC=1 'INACTIVE=fail2ban' 'INACTIVE=emulationstation-web' \
    'INACTIVE=nftables' 'INACTIVE=ssh ssh.socket' 'PKG_STATUS=install ok half-configured'; do
    fresh_sysup
    good 1.2.0
    new_bundle
    run env "$e" INVOCATION_ID=abc "$SCRIPT"
    [ "$status" -eq 1 ] || { echo "$e: $status"; false; }
    [ "$(cat "$STATUS")" = "failed 1.2.0" ] || { echo "$e: $(cat "$STATUS")"; false; }
  done
}

@test "update-install: ssh.socket active counts for ssh" {
  new_bundle
  good 1.2.0
  INACTIVE=ssh INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx 'systemctl is-active ssh.socket' "$CALLS"
}

@test "update-install: the health check polls every 2 s until it passes" {
  new_bundle
  good 1.2.0
  PRIV_TEST_HEALTH_SECONDS=60 CURL_FAILS=2 INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(grep -c '^sleep 2$' "$CALLS")" -eq 2 ]
  grep -q '^curl .*--max-time 5 ' "$CALLS"
  [ "$(cat "$STATUS")" = "ok 1.2.0" ]
}

@test "update-install: the status symlink is replaced, its target is not written (Review Focus 2)" {
  new_bundle
  good 1.2.0
  printf 'root:secret\n' >"$T/shadow"
  ln -s "$T/shadow" "$STATUS"
  INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat "$T/shadow")" = "root:secret" ]
  [ ! -L "$STATUS" ]
  [ "$(cat "$STATUS")" = "ok 1.2.0" ]
  [ -z "$(find "$T/run" -name '.update.status.*')" ]
}

@test "update-install: a missing or symlinked status folder skips the status, the install runs" {
  new_bundle
  good 1.2.0
  mv "$T/run" "$T/elsewhere"
  ln -s "$T/elsewhere" "$T/run"
  INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$(status_lines)" ]
  [ -z "$(ls -A "$T/elsewhere")" ]
  [[ $output == *"status"* ]]
  unlink "$T/run"
  fresh_sysup
  good 1.2.0
  new_bundle
  INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$T/run" ]
}

@test "update-install: unit mode without a checked bundle exits 2" {
  INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 2 ]
  [ -z "$(dpkg_lines)" ]
  [ -z "$(status_lines)" ]
}

@test "update-install: refuses a root folder that is a symlink" {
  mv "$SYSUP" "$T/real"
  ln -s "$T/real" "$SYSUP"
  INVOCATION_ID=abc run "$SCRIPT"
  [ "$status" -eq 1 ]
  [ -z "$(dpkg_lines)" ]
}

# --- SSH mode -----------------------------------------------------------------------------------

@test "update-install --file: copies, checks and installs in the foreground" {
  ssh_bundle
  kept_bundle
  good 1.2.0
  run "$SCRIPT" --file "$T/bundle.esu"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  # the install runs in the same transient unit as from the web UI, and the script waits for it
  [ "$(grep '^systemd-run ' "$CALLS")" = "systemd-run --unit=emulationstation-update --collect --no-block --property=Type=oneshot /usr/lib/emulationstation/update-install" ]
  # the lock is still held when the unit starts (priv's busy check sees the unit from then on)
  grep -qx 'systemd-run-lock held' "$CALLS"
  # the script polled until the unit was gone
  [ "$(grep -c '^systemctl show -p LoadState --value emulationstation-update$' "$CALLS")" -ge 1 ]
  [ ! -e "$T/unit-loaded" ]
  [[ $output == *"result: ok 1.2.0"* ]]
  [ "$(dpkg_lines | wc -l)" -eq 1 ]
  cmp "$T/bundle.esu" "$SYSUP/current.esu"
  cmp "$T/cur.copy" "$SYSUP/previous.esu"
  [ "$(stat -c %a "$SYSUP/current.esu")" = 600 ]
  [ "$(cat "$STATUS")" = "ok 1.2.0" ]
  [ -f "$T/bundle.esu" ]
  [[ $output == *"update-install:"* ]]
}

@test "update-install --file: a health fail rolls back in the unit" {
  ssh_bundle
  kept_bundle
  good 1.1.0
  run "$SCRIPT" --file "$T/bundle.esu"
  [ "$status" -eq 1 ]
  [ "$(dpkg_lines | wc -l)" -eq 2 ]
  [ "$(cat "$STATUS")" = "rolled-back 1.2.0" ]
  [[ $output == *"result: rolled-back 1.2.0"* ]]
}

@test "update-install --file: the unit cannot start -> exit 1, checked bundle stays" {
  ssh_bundle
  RUN_FAIL=1 run "$SCRIPT" --file "$T/bundle.esu"
  [ "$status" -eq 1 ]
  [ -z "$(dpkg_lines)" ]
  [[ $output == *"journalctl -u emulationstation-update"* ]]
}

@test "update-install --file: a unit that does not end in time -> exit 1 with the journal hint" {
  ssh_bundle
  PRIV_TEST_WAIT_SECONDS=4 UNIT_HANG=1 run "$SCRIPT" --file "$T/bundle.esu"
  [ "$status" -eq 1 ]
  [[ $output == *"still running"*"journalctl -u emulationstation-update"* ]]
  [ "$(grep -c '^sleep 2$' "$CALLS")" -eq 2 ]
}

@test "update-install --file: exit 0 only for ok; failed and a missing status give 1" {
  ssh_bundle
  run "$SCRIPT" --file "$T/bundle.esu"
  [ "$status" -eq 1 ]
  [[ $output == *"result: failed 1.2.0"* ]]
  # no status file (status folder missing): 1 with the hint, even if the unit worked
  fresh_sysup
  good 1.2.0
  mv "$T/run" "$T/run.off"
  run "$SCRIPT" --file "$T/bundle.esu"
  [ "$status" -eq 1 ]
  [[ $output == *"journalctl -u emulationstation-update"* ]]
}

@test "update-install --file: an old status line of another version is not taken as the result" {
  ssh_bundle
  printf 'ok 1.1.0\n' >"$STATUS"
  UNIT_NOOP=1 run "$SCRIPT" --file "$T/bundle.esu"
  [ "$status" -eq 1 ]
  [[ $output != *"result:"* ]]
  [[ $output == *"journalctl -u emulationstation-update"* ]]
}

@test "update-install: usage says the install runs as a unit" {
  run "$SCRIPT" --bad
  [ "$status" -eq 2 ]
  [[ $output == *"The install runs as a system unit; it goes on if the SSH connection drops. See journalctl -u emulationstation-update."* ]]
}

@test "update-install --file: a bad bundle exits 2 and installs nothing" {
  BUNDLE_VERSION=1.2.0 good_esu "$T/unsigned.esu"
  run "$SCRIPT" --file "$T/unsigned.esu"
  [ "$status" -eq 2 ]
  [ -z "$(dpkg_lines)" ]
  if grep -q '^systemd-run' "$CALLS"; then false; fi
  [ -z "$(status_lines)" ]
  [ ! -e "$SYSUP/new.esu" ] && [ ! -e "$SYSUP/new.d" ]
  # a wrong key
  ssh-keygen -q -t ed25519 -N '' -C other -f "$T/other"
  sign "$T/good" emustation-update "$T/other"
  tar_bundle "$T/good" "$T/other.esu"
  run "$SCRIPT" --file "$T/other.esu"
  [ "$status" -eq 2 ]
  [ -z "$(dpkg_lines)" ]
  [ ! -e "$SYSUP/new.esu" ] && [ ! -e "$SYSUP/new.d" ]
}

@test "update-install --file: refuses a symlink, a folder, a missing file, an old version, another target" {
  ssh_bundle
  ln -s "$T/bundle.esu" "$T/link.esu"
  mkdir "$T/dir.esu"
  local f
  for f in "$T/link.esu" "$T/dir.esu" "$T/missing.esu"; do
    run "$SCRIPT" --file "$f"
    [ "$status" -eq 2 ] || { echo "$f: $status"; false; }
    [[ $output == *"missing, too big, a symlink or not a plain file"* ]]
  done
  INST_VERSION=1.2.0 run "$SCRIPT" --file "$T/bundle.esu"
  [ "$status" -eq 2 ]
  INST_TARGET=vm-arm64 run "$SCRIPT" --file "$T/bundle.esu"
  [ "$status" -eq 2 ]
  [ -z "$(dpkg_lines)" ]
}

@test "update-install --file: first install takes the target from firstboot.conf and the arch" {
  mkdir -p "$PRIV_TEST_ROOT/usr/local/lib/emulationstation"
  printf 'TARGET_KIND=vm\nBOOT_DIR=/boot/efi\n' >"$PRIV_TEST_ROOT/usr/local/lib/emulationstation/firstboot.conf"
  SYS_ARCH=amd64 SYS_TARGET=vm-amd64 BUNDLE_TARGET=vm-amd64 BUNDLE_VERSION=0.1.0 good_esu "$T/u.esu"
  sign "$T/good"
  tar_bundle "$T/good" "$T/vm.esu"
  good 0.1.0
  # an old version is fine: nothing is installed, so "newer" is not checked
  INST_NONE=1 ARCH=amd64 run "$SCRIPT" --file "$T/vm.esu"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(dpkg_lines | wc -l)" -eq 1 ]
  # the new path comes first; vm on arm64 needs vm-arm64
  mkdir -p "$PRIV_TEST_ROOT/var/lib/emulationstation-system"
  printf 'TARGET_KIND=vm\n' >"$PRIV_TEST_ROOT/var/lib/emulationstation-system/firstboot.conf"
  INST_NONE=1 ARCH=arm64 run "$SCRIPT" --file "$T/vm.esu"
  [ "$status" -eq 2 ]
  printf 'TARGET_KIND=rpi4\n' >"$PRIV_TEST_ROOT/var/lib/emulationstation-system/firstboot.conf"
  INST_NONE=1 ARCH=amd64 run "$SCRIPT" --file "$T/vm.esu"
  [ "$status" -eq 2 ]
  [ "$(dpkg_lines | wc -l)" -eq 1 ]
}

@test "update-install --file: no firstboot.conf and no package exits 3" {
  ssh_bundle
  INST_NONE=1 run "$SCRIPT" --file "$T/bundle.esu"
  [ "$status" -eq 3 ]
  [ -z "$(dpkg_lines)" ]
}

@test "update-install --file: busy while another run holds the lock or the unit exists" {
  ssh_bundle
  good 1.2.0
  UNIT_LOAD=loaded run "$SCRIPT" --file "$T/bundle.esu"
  [ "$status" -eq 1 ]
  exec 8>"$SYSUP/.lock"
  flock 8
  run "$SCRIPT" --file "$T/bundle.esu"
  exec 8>&-
  [ "$status" -eq 1 ]
  [ -z "$(dpkg_lines)" ]
}

@test "update-install: uses fixed root paths (test overrides only when not root)" {
  grep -qx 'UP_DIR=/var/lib/emulationstation-system/update' "$SCRIPT"
  grep -qx 'RUN_DIR=/run/emulationstation' "$SCRIPT"
  grep -qx 'WEB_USER=emulationstation' "$SCRIPT"
  grep -qx 'UP_ESU_LIB=/usr/lib/emulationstation/esu.sh' "$SCRIPT"
  grep -qx 'UP_SIGNERS=/etc/emulationstation-system/signers' "$SCRIPT"
  grep -qx 'PATH=/usr/sbin:/usr/bin:/sbin:/bin' "$SCRIPT"
  grep -q '^if \[ "\$EUID" -ne 0 \]; then' "$SCRIPT"
}
