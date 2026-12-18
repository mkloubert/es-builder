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

# Package build (Task 3): builder/lib/package.sh and the maintainer scripts.
# shellcheck disable=SC2016,SC2030,SC2031,SC2034,SC2154

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  # shellcheck source=/dev/null
  . "$ROOT/builder/lib/package.sh"
  unset CFG_BUNDLE_SUFFIX
  BIN="$BATS_TEST_TMPDIR/web"
  printf 'binary\n' >"$BIN"
}

# mk_tag_repo <dir> : git repo with one commit; tags are added by the test.
mk_tag_repo() {
  mkdir -p "$1"
  git -C "$1" init -q
  git -C "$1" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
}

# mode <file> : octal mode
mode() { stat -c '%a' "$1"; }

# --- pkg_version -------------------------------------------------------------------

@test "pkg_version: highest webui-v tag by number, other tags ignored" {
  local r="$BATS_TEST_TMPDIR/repo"
  mk_tag_repo "$r"
  git -C "$r" tag webui-v0.1.2
  git -C "$r" tag webui-v0.10.0
  git -C "$r" tag webui-v0.1.9
  git -C "$r" tag other-v9.0.0
  git -C "$r" tag webui-v1.2.3-rc1
  run pkg_version "$r"
  [ "$status" -eq 0 ]
  [ "$output" = "0.10.0" ]
}

@test "pkg_version: no tag -> 0.0.0" {
  local r="$BATS_TEST_TMPDIR/repo"
  mk_tag_repo "$r"
  run pkg_version "$r"
  [ "$status" -eq 0 ]
  [ "$output" = "0.0.0" ]
}

@test "pkg_version: no .git -> 0.0.0" {
  mkdir -p "$BATS_TEST_TMPDIR/plain"
  run pkg_version "$BATS_TEST_TMPDIR/plain"
  [ "$status" -eq 0 ]
  [ "$output" = "0.0.0" ]
}

@test "pkg_version: a tag that HEAD does not contain is ignored" {
  local r="$BATS_TEST_TMPDIR/repo"
  mk_tag_repo "$r"
  git -C "$r" tag webui-v0.1.2
  git -C "$r" checkout -q -b side
  git -C "$r" -c user.name=t -c user.email=t@t commit -q --allow-empty -m two
  git -C "$r" tag webui-v0.9.0
  git -C "$r" checkout -q -
  run pkg_version "$r"
  [ "$output" = "0.1.2" ]
}

@test "pkg_version: BUNDLE_SUFFIX is added with a plus sign" {
  local r="$BATS_TEST_TMPDIR/repo"
  mk_tag_repo "$r"
  git -C "$r" tag webui-v0.1.2
  git -C "$r" tag webui-v0.10.0
  CFG_BUNDLE_SUFFIX=own.1 run pkg_version "$r"
  [ "$status" -eq 0 ]
  [ "$output" = "0.10.0+own.1" ]
  CFG_BUNDLE_SUFFIX=own run pkg_version "$r"
  [ "$output" = "0.10.0+own" ]
}

@test "pkg_version: a bad suffix is an error" {
  local r="$BATS_TEST_TMPDIR/repo" s
  mk_tag_repo "$r"
  for s in Own own.x .1 a.b.c 'a b' 'a+b'; do
    CFG_BUNDLE_SUFFIX=$s run pkg_version "$r"
    [ "$status" -ne 0 ] || { echo "accepted: $s"; return 1; }
  done
}

@test "pkg_version_base: plain X.Y.Z even with a suffix; pkg_version has the suffix" {
  local r="$BATS_TEST_TMPDIR/repo"
  mk_tag_repo "$r"
  git -C "$r" tag webui-v0.10.0
  CFG_BUNDLE_SUFFIX=own.1 run pkg_version_base "$r"
  [ "$output" = "0.10.0" ]
  CFG_BUNDLE_SUFFIX=own.1 run pkg_version "$r"
  [ "$output" = "0.10.0+own.1" ]
  run pkg_version_base "$BATS_TEST_TMPDIR/none"
  [ "$output" = "0.0.0" ]
}

@test "step 40 and 50 use pkg_version_base for the web binary and the report; pkg_version only for the package" {
  grep -q 'scripts/build.sh" "\$arch" "\$out" "\$(pkg_version_base "\$ROOT")"' "$ROOT/builder/steps/40-provision-app.sh"
  grep -q 'pkg_version_base "\$ROOT"' "$ROOT/builder/steps/50-finalize.sh"
  [ "$(grep -c 'pkg_version "\$ROOT"' "$ROOT/builder/steps/40-provision-app.sh")" -eq 1 ]
  grep -q '^  APP_VERSION=\$(pkg_version "\$ROOT")' "$ROOT/builder/steps/40-provision-app.sh"
}

@test "run_lintian: fails when lintian is missing" {
  # shellcheck source=/dev/null
  sed -n '/^run_lintian()/,/^}/p' "$ROOT/builder/run.sh" >"$BATS_TEST_TMPDIR/fn.sh"
  run env PATH="$BATS_TEST_TMPDIR/nobin:/usr/bin:/bin" ROOT="$ROOT" bash -c '
    command -v lintian >/dev/null && exit 77
    . "$ROOT/builder/lib/log.sh"; . "'"$BATS_TEST_TMPDIR"'/fn.sh"; run_lintian'
  [ "$status" -ne 77 ] || skip "lintian is installed here"
  [ "$status" -ne 0 ]
  [[ $output == *"lintian is missing"* ]]
}

@test "run_bats: as root it runs bats as the user tester; else it runs bats directly" {
  sed -n '/^run_bats()/,/^}/p' "$ROOT/builder/run.sh" >"$BATS_TEST_TMPDIR/fn.sh"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\necho "$FAKE_UID"\n' >"$BATS_TEST_TMPDIR/bin/id"
  printf '#!/bin/sh\necho "setpriv $*"\n' >"$BATS_TEST_TMPDIR/bin/setpriv"
  printf '#!/bin/sh\necho "bats $*"\n' >"$BATS_TEST_TMPDIR/bin/bats"
  printf '#!/bin/sh\necho "go $* in ${PWD##*/}"\n' >"$BATS_TEST_TMPDIR/bin/go"
  chmod +x "$BATS_TEST_TMPDIR/bin/"*
  mkdir -p "$BATS_TEST_TMPDIR/repo/webui"
  cd "$BATS_TEST_TMPDIR/repo"
  # as root: the Go modules are downloaded first, tester gets its own Go build cache
  run env PATH="$BATS_TEST_TMPDIR/bin:/usr/bin:/bin" FAKE_UID=0 bash -c '. "'"$BATS_TEST_TMPDIR"'/fn.sh"; run_bats'
  [ "$status" -eq 0 ]
  [ "$output" = "go mod download in webui
setpriv --reuid=tester --regid=tester --init-groups env HOME=/home/tester GOCACHE=/home/tester/.cache/go-build bats test/bats" ]
  # a failing download stops before bats
  printf '#!/bin/sh\nexit 1\n' >"$BATS_TEST_TMPDIR/bin/go"
  run env PATH="$BATS_TEST_TMPDIR/bin:/usr/bin:/bin" FAKE_UID=0 bash -c '. "'"$BATS_TEST_TMPDIR"'/fn.sh"; run_bats'
  [ "$status" -ne 0 ]
  [[ $output != *setpriv* ]]
  run env PATH="$BATS_TEST_TMPDIR/bin:/usr/bin:/bin" FAKE_UID=1000 bash -c '. "'"$BATS_TEST_TMPDIR"'/fn.sh"; run_bats'
  [ "$output" = "bats test/bats" ]
  grep -q '^RUN useradd -m -u 1000 -s /bin/bash tester$' "$ROOT/builder/Dockerfile"
}

@test "run_go: builds app.css in a temp copy, then vet and test there; the repository is not changed" {
  sed -n '/^run_go()/,/^}/p' "$ROOT/builder/run.sh" >"$BATS_TEST_TMPDIR/fn.sh"
  [ -s "$BATS_TEST_TMPDIR/fn.sh" ]
  mkdir -p "$BATS_TEST_TMPDIR/bin" "$BATS_TEST_TMPDIR/repo/webui/assets" "$BATS_TEST_TMPDIR/repo/webui/internal/web/static"
  # the stubs log their call and where they ran; tailwindcss writes its -o file like the real one
  printf '#!/bin/sh\necho "tailwindcss $* in ${PWD##*/} license=$(test -f ../LICENSE && echo yes)" >>"$LOG"\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && echo css >"$2"; shift; done\n' >"$BATS_TEST_TMPDIR/bin/tailwindcss"
  printf '#!/bin/sh\necho "go $* in ${PWD##*/} css=$(test -f internal/web/static/app.css && echo yes)" >>"$LOG"\nexit ${GO_EXIT:-0}\n' >"$BATS_TEST_TMPDIR/bin/go"
  chmod +x "$BATS_TEST_TMPDIR/bin/"*
  echo license >"$BATS_TEST_TMPDIR/repo/LICENSE"
  cd "$BATS_TEST_TMPDIR/repo"
  export LOG="$BATS_TEST_TMPDIR/log"
  mkdir -p "$BATS_TEST_TMPDIR/t"
  run env PATH="$BATS_TEST_TMPDIR/bin:/usr/bin:/bin" TMPDIR="$BATS_TEST_TMPDIR/t" bash -c '. "'"$BATS_TEST_TMPDIR"'/fn.sh"; run_go'
  [ "$status" -eq 0 ]
  [ "$(cat "$LOG")" = "tailwindcss -i assets/input.css -o internal/web/static/app.css --minify in webui license=yes
go vet ./... in webui css=yes
go test -race ./... in webui css=yes" ]
  # the repository got no app.css, and no temp folder is left
  [ ! -e webui/internal/web/static/app.css ]
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/t")" ]
  # a failing go is passed on
  : >"$LOG"
  run env PATH="$BATS_TEST_TMPDIR/bin:/usr/bin:/bin" TMPDIR="$BATS_TEST_TMPDIR/t" GO_EXIT=1 bash -c '. "'"$BATS_TEST_TMPDIR"'/fn.sh"; run_go'
  [ "$status" -ne 0 ]
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/t")" ]
  [ "$(grep -c '^go test' "$LOG")" -eq 0 ]
}

# --- pkg_arch, pkg_depends ------------------------------------------------------------

@test "pkg_arch: targets map to Debian architectures" {
  [ "$(pkg_arch rpi4)" = arm64 ]
  [ "$(pkg_arch vm-arm64)" = arm64 ]
  [ "$(pkg_arch vm-amd64)" = amd64 ]
  run pkg_arch vm
  [ "$status" -ne 0 ]
  run pkg_arch ""
  [ "$status" -ne 0 ]
}

@test "pkg_depends: common list; dnsmasq-base only on rpi4; no RetroPie packages" {
  local t d
  for t in rpi4 vm-amd64 vm-arm64; do
    d=$(pkg_depends $t)
    for p in network-manager nftables fail2ban sudo jq openssh-server openssl python3 mc net-tools iw rfkill systemd; do
      [[ ", $d, " == *", $p, "* ]] || { echo "$t: $p missing"; return 1; }
    done
  done
  [[ $(pkg_depends rpi4) == *dnsmasq-base* ]]
  [[ $(pkg_depends vm-amd64) != *dnsmasq-base* ]]
  [[ $(pkg_depends rpi4) != *retropie* ]]
  run pkg_depends other
  [ "$status" -ne 0 ]
}

# --- pkg_tree -----------------------------------------------------------------------

@test "pkg_tree: layout, modes, no old or excluded files" {
  local t="$BATS_TEST_TMPDIR/tree"
  pkg_tree rpi4 "$BIN" "$t"
  [ -x "$t/usr/bin/emulationstation-web" ]
  [ "$(mode "$t/usr/bin/emulationstation-web")" = 755 ]
  [ "$(mode "$t/etc/sudoers.d/emulationstation")" = 440 ]
  [ "$(mode "$t/usr/lib/emulationstation/priv")" = 755 ]
  [ "$(mode "$t/usr/lib/emulationstation/update-install")" = 755 ]
  [ "$(mode "$t/usr/lib/emulationstation/esu.sh")" = 644 ]
  [ "$(mode "$t/usr/lib/emulationstation/nmwifi.sh")" = 644 ]
  # the provisioning scripts run from postinst: executable; lib.sh is only sourced
  [ "$(mode "$t/usr/lib/emulationstation/provision/run.sh")" = 755 ]
  [ "$(mode "$t/usr/lib/emulationstation/provision/10-security.sh")" = 755 ]
  [ "$(mode "$t/usr/lib/emulationstation/provision/migrate.sh")" = 755 ]
  [ "$(mode "$t/usr/lib/emulationstation/provision/lib.sh")" = 644 ]
  [ "$(mode "$t/lib/systemd/system/emulationstation-web.service")" = 644 ]
  [ "$(mode "$t/etc/emulationstation-system/signers/release")" = 644 ]
  cmp "$t/etc/emulationstation-system/signers/release" "$ROOT/package/update-signers"
  for s in preinst postinst prerm postrm; do
    [ "$(mode "$t/DEBIAN/$s")" = 755 ]
  done
  [ ! -e "$t/usr/local" ]
  [ ! -e "$t/base-packages" ]
  [ ! -e "$t/update-signers" ]
  [ ! -e "$t/DEBIAN/control.in" ]
  [ -f "$t/usr/share/doc/emulationstation-system/copyright" ]
}

@test "pkg_tree: backup files are left out" {
  local src="$BATS_TEST_TMPDIR/src" t="$BATS_TEST_TMPDIR/tree"
  cp -a "$ROOT/package" "$src"
  : >"$src/etc/emulationstation-system/nftables.conf.orig"
  : >"$src/etc/emulationstation-system/nftables.conf~"
  PKG_SRC=$src pkg_tree vm-amd64 "$BIN" "$t"
  [ ! -e "$t/etc/emulationstation-system/nftables.conf.orig" ]
  [ ! -e "$t/etc/emulationstation-system/nftables.conf~" ]
  [ -f "$t/etc/emulationstation-system/nftables.conf" ]
}

@test "pkg_tree: conffiles lists exactly the regular files under etc/, sorted" {
  local t="$BATS_TEST_TMPDIR/tree"
  pkg_tree vm-amd64 "$BIN" "$t"
  (cd "$t" && find etc -type f | sed 's|^|/|' | LC_ALL=C sort) >"$BATS_TEST_TMPDIR/want"
  diff "$BATS_TEST_TMPDIR/want" "$t/DEBIAN/conffiles"
  grep -qx /etc/emulationstation-system/signers/release "$t/DEBIAN/conffiles"
  grep -qx /etc/sudoers.d/emulationstation "$t/DEBIAN/conffiles"
  run ! grep -q '^/usr' "$t/DEBIAN/conffiles"
}

@test "pkg_tree: control has all fields and the target" {
  local t="$BATS_TEST_TMPDIR/tree" f
  pkg_tree rpi4 "$BIN" "$t"
  for f in Package Version Architecture Maintainer Depends Description X-Emustation-Target; do
    grep -q "^$f: ." "$t/DEBIAN/control" || { echo "missing $f"; return 1; }
  done
  grep -qx 'Package: emulationstation-system' "$t/DEBIAN/control"
  grep -qx 'Architecture: arm64' "$t/DEBIAN/control"
  grep -qx 'X-Emustation-Target: rpi4' "$t/DEBIAN/control"
  # no @PLACEHOLDER@ is left (the Maintainer e-mail has an @ of its own)
  run ! grep -qE '@[A-Z_]+@' "$t/DEBIAN/control"
  pkg_tree vm-amd64 "$BIN" "$BATS_TEST_TMPDIR/tree2"
  grep -qx 'Architecture: amd64' "$BATS_TEST_TMPDIR/tree2/DEBIAN/control"
  grep -qx 'X-Emustation-Target: vm-amd64' "$BATS_TEST_TMPDIR/tree2/DEBIAN/control"
}

@test "pkg_tree: version with suffix is in the control file" {
  local t="$BATS_TEST_TMPDIR/tree"
  CFG_BUNDLE_SUFFIX=own.2 pkg_tree vm-amd64 "$BIN" "$t"
  grep -qE '^Version: [0-9]+\.[0-9]+\.[0-9]+\+own\.2$' "$t/DEBIAN/control"
}

@test "pkg_tree: copyright has the AGPL notice and the third-party notices" {
  local t="$BATS_TEST_TMPDIR/tree" c
  pkg_tree vm-amd64 "$BIN" "$t"
  c="$t/usr/share/doc/emulationstation-system/copyright"
  grep -q 'GNU Affero General Public License' "$c"
  grep -q '^Third-party notices:' "$c"
  tail -n +"$(($(grep -n '^Third-party notices:' "$c" | cut -d: -f1) + 2))" "$c" >"$BATS_TEST_TMPDIR/tp"
  cmp "$BATS_TEST_TMPDIR/tp" "$ROOT/webui/internal/legal/THIRD-PARTY-NOTICES"
}

@test "pkg_tree: a Debian changelog (native: changelog.gz, gzip -9n) with the package version and target" {
  local t="$BATS_TEST_TMPDIR/tree" c
  CFG_BUNDLE_SUFFIX=local.2 PKG_REPO="$BATS_TEST_TMPDIR/none" SOURCE_DATE_EPOCH=1797500000 pkg_tree vm-arm64 "$BIN" "$t"
  c="$t/usr/share/doc/emulationstation-system/changelog.gz"
  [ -f "$c" ]
  [ "$(mode "$c")" = 644 ]
  [ ! -e "$t/usr/share/doc/emulationstation-system/changelog.Debian.gz" ]
  # gzip without a name or a time stamp (-n): bytes 4-7 (MTIME) are zero, no FNAME flag
  [ "$(od -An -tx1 -j3 -N5 "$c" | tr -d ' ')" = 0000000000 ]
  run gzip -dc "$c"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "emulationstation-system (0.0.0+local.2) stable; urgency=medium" ]
  [[ ${lines[1]} == "  * "*"vm-arm64"* ]]
  [ "${lines[2]}" = " -- EmuStation Builder <noreply@users.noreply.github.com>  $(LC_ALL=C date -u -R -d @1797500000)" ]
  # the same input gives the same bytes
  CFG_BUNDLE_SUFFIX=local.2 PKG_REPO="$BATS_TEST_TMPDIR/none" SOURCE_DATE_EPOCH=1797500000 pkg_tree vm-arm64 "$BIN" "$BATS_TEST_TMPDIR/t2"
  cmp "$c" "$BATS_TEST_TMPDIR/t2/usr/share/doc/emulationstation-system/changelog.gz"
}

@test "lintian overrides: only the accepted tags, each with a comment, pointed at our paths" {
  local t="$BATS_TEST_TMPDIR/tree" o
  pkg_tree vm-amd64 "$BIN" "$t"
  o="$t/usr/share/lintian/overrides/emulationstation-system"
  [ -f "$o" ]
  [ "$(mode "$o")" = 644 ]
  run grep -vE '^(#.*|)$' "$o"
  [ "$output" = "emulationstation-system: aliased-location [lib/*]
emulationstation-system: misplaced-systemd-tmpfiles [etc/tmpfiles.d/emulationstation.conf]
emulationstation-system: statically-linked-binary [usr/bin/emulationstation-web]" ]
  # every override line has a comment line right above it (lintian keeps it as the reason)
  run awk '/^emulationstation-system: / && prev !~ /^# ./ { print } { prev = $0 }' "$o"
  [ -z "$output" ]
  # the paths exist in the tree
  [ -d "$t/lib/systemd/system" ]
  [ -f "$t/etc/tmpfiles.d/emulationstation.conf" ]
  # not a conffile
  run grep -c lintian "$t/DEBIAN/conffiles"
  [ "$output" = 0 ]
}

@test "pkg_tree: refuses a bad target, a missing binary and an existing folder" {
  run pkg_tree vm "$BIN" "$BATS_TEST_TMPDIR/a"
  [ "$status" -ne 0 ]
  run pkg_tree rpi4 "$BATS_TEST_TMPDIR/none" "$BATS_TEST_TMPDIR/b"
  [ "$status" -ne 0 ]
  mkdir "$BATS_TEST_TMPDIR/c"
  run pkg_tree rpi4 "$BIN" "$BATS_TEST_TMPDIR/c"
  [ "$status" -ne 0 ]
}

@test "pkg_tree: the sudoers file is checked with visudo; a broken one stops; no visudo -> warning" {
  local src="$BATS_TEST_TMPDIR/pkg"
  cp -a "$ROOT/package" "$src"
  chmod u+w "$src/etc/sudoers.d/emulationstation"
  printf 'emulationstation ALL=(root NOPASSWD\n' >"$src/etc/sudoers.d/emulationstation"
  run env PKG_SRC="$src" bash -c '. "$1/builder/lib/package.sh"; pkg_tree vm-amd64 "$2" "$3"' _ "$ROOT" "$BIN" "$BATS_TEST_TMPDIR/t1"
  [ "$status" -ne 0 ]
  [[ $output == *"sudoers file is invalid"* ]]
  run env PKG_SRC="$src" VISUDO=no-such-visudo bash -c '. "$1/builder/lib/package.sh"; pkg_tree vm-amd64 "$2" "$3"' _ "$ROOT" "$BIN" "$BATS_TEST_TMPDIR/t2"
  [ "$status" -eq 0 ]
  [[ $output == *"visudo is missing"* ]]
  # the real file passes
  run pkg_tree vm-amd64 "$BIN" "$BATS_TEST_TMPDIR/t3"
  [ "$status" -eq 0 ]
}

@test "maintainer scripts: header, set -e, postinst fails when run.sh is missing" {
  local s
  for s in preinst postinst prerm postrm; do
    head -n 1 "$ROOT/package/DEBIAN/$s" | grep -q '^#!/bin/bash$'
    grep -q 'GNU Affero General Public License' "$ROOT/package/DEBIAN/$s"
    grep -qx 'set -e' "$ROOT/package/DEBIAN/$s"
    [ -x "$ROOT/package/DEBIAN/$s" ]
    bash -n "$ROOT/package/DEBIAN/$s"
  done
  # no run.sh in this sandbox path: configure fails with a clear message (a broken package must
  # not end "configured"); other actions exit 0
  run env -u PROVISION_RUN bash "$ROOT/package/DEBIAN/postinst" configure
  [ "$status" -ne 0 ]
  [[ $output == *"missing or not executable"* ]]
  : >"$BATS_TEST_TMPDIR/run.sh"
  run env PROVISION_RUN="$BATS_TEST_TMPDIR/run.sh" bash "$ROOT/package/DEBIAN/postinst" configure
  [ "$status" -ne 0 ]
  run bash "$ROOT/package/DEBIAN/postinst" abort-upgrade
  [ "$status" -eq 0 ]
  for s in preinst prerm postrm; do
    run env PKG_TEST_ROOT="$BATS_TEST_TMPDIR/empty-root" bash "$ROOT/package/DEBIAN/$s" install
    [ "$status" -eq 0 ]
  done
}

# --- pkg_build ----------------------------------------------------------------------

@test "pkg_build: deb has root/root owners and the tree's files" {
  command -v dpkg-deb >/dev/null || skip "dpkg-deb is not installed"
  local t="$BATS_TEST_TMPDIR/tree" d="$BATS_TEST_TMPDIR/out/x.deb"
  pkg_tree rpi4 "$BIN" "$t"
  pkg_build "$t" "$d"
  [ -f "$d" ]
  dpkg-deb -I "$d" >"$BATS_TEST_TMPDIR/info"
  grep -q 'Package: emulationstation-system' "$BATS_TEST_TMPDIR/info"
  grep -q 'X-Emustation-Target: rpi4' "$BATS_TEST_TMPDIR/info"
  dpkg-deb -c "$d" >"$BATS_TEST_TMPDIR/list"
  # every member belongs to root/root (the list must not be empty)
  [ -s "$BATS_TEST_TMPDIR/list" ]
  [ -z "$(awk '{print $2}' "$BATS_TEST_TMPDIR/list" | grep -v '^root/root$')" ]
  (cd "$t" && find . -mindepth 1 -not -path './DEBIAN*' | sed 's|^\./||' | LC_ALL=C sort) >"$BATS_TEST_TMPDIR/want"
  awk '{print $6}' "$BATS_TEST_TMPDIR/list" | sed 's|^\./||; s|/$||' | grep -v '^$' | LC_ALL=C sort >"$BATS_TEST_TMPDIR/got"
  diff "$BATS_TEST_TMPDIR/want" "$BATS_TEST_TMPDIR/got"
  [ "$(dpkg-deb -f "$d" Depends)" = "$(pkg_depends rpi4)" ]
  dpkg-deb -e "$d" "$BATS_TEST_TMPDIR/ctl"
  diff "$t/DEBIAN/conffiles" "$BATS_TEST_TMPDIR/ctl/conffiles"
}

@test "pkg_build: lintian shows no error tag" {
  command -v lintian >/dev/null || skip "lintian is not installed here; run_tests runs it in the builder container"
  local t="$BATS_TEST_TMPDIR/tree" d="$BATS_TEST_TMPDIR/x.deb" out
  pkg_tree rpi4 "$BIN" "$t"
  pkg_build "$t" "$d"
  out=$(lintian --no-tag-display-limit "$d" 2>&1 || true)
  printf '%s\n' "$out" >&3
  run ! grep -q '^E:' <<<"$out"
}
