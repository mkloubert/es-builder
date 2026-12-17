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

# Package build: version, architecture, dependencies, the package tree and the .deb.
# Host: the builder container (Bash 5). Needs dpkg-deb.
# set -euo pipefail comes from log.sh.

_PKG_LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
_PKG_ROOT=$(cd "$_PKG_LIB_DIR/../.." && pwd)
# shellcheck source=builder/lib/log.sh
. "$_PKG_LIB_DIR/log.sh"

# pkg_version_base <root> : prints the plain version X.Y.Z from the highest tag webui-vX.Y.Z that
# is reachable from HEAD, 0.0.0 without a tag or without git. The web binary uses this one
# (the web UI cannot parse a suffix). safe.directory is needed because the repository is a
# bind mount owned by another user.
pkg_version_base() {
  local repo=${1:?} v=""
  local re='^webui-v(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$'
  if [ -e "$repo/.git" ]; then
    v=$(git -c safe.directory="$repo" -C "$repo" tag --merged HEAD --list 'webui-v*' 2>/dev/null |
      grep -E "$re" | sed 's/^webui-v//' | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1) || v=""
  fi
  printf '%s\n' "${v:-0.0.0}"
}

# pkg_version <root> : prints the package and bundle version: pkg_version_base, plus
# +<suffix> with build.conf BUNDLE_SUFFIX (CFG_BUNDLE_SUFFIX). A bad suffix is an error.
pkg_version() {
  local repo=${1:?} suffix=${CFG_BUNDLE_SUFFIX-} v
  if [ -n "$suffix" ] && ! [[ $suffix =~ ^[a-z0-9]+(\.[0-9]+)?$ ]]; then
    log_error "BUNDLE_SUFFIX must be lower case letters and digits, with an optional .number"
    return 2
  fi
  v=$(pkg_version_base "$repo")
  printf '%s%s\n' "$v" "${suffix:++$suffix}"
}

# pkg_arch <target> : prints the Debian architecture of an image target
pkg_arch() {
  case "${1-}" in
    rpi4 | vm-arm64) printf 'arm64\n' ;;
    vm-amd64) printf 'amd64\n' ;;
    *)
      log_error "Unknown target: ${1-}"
      return 2
      ;;
  esac
}

# pkg_depends <target> : prints the Depends line (Debian 12 package names). Every external
# command that the scripts in package/usr/lib/emulationstation/ call is listed here:
#   systemd        systemctl, systemd-run, journalctl      jq              priv, firstboot
#   sudo           priv (sudoers), web UI                  openssh-server  ssh-keygen (+ openssh-client)
#   nftables       nft                                     fail2ban        fail2ban-client
#   network-manager nmcli, Wi-Fi profiles                  python3         nmwifi.sh
#   iw             iw reg set                              rfkill          rfkill unblock
#   e2fsprogs      resize2fs                               cloud-guest-utils growpart
#   openssl        firstboot (openssl x509)
#   curl           health checks (update-install)  mc, net-tools  owner tools
# iconv is in libc-bin; coreutils/sed/grep/awk and util-linux (lsblk, mount, findmnt, flock,
# logger) are essential: no entry (lintian: depends-on-essential-package-without-using-version). raspi-config and
# vcgencmd are optional (called only if present). dnsmasq-base is the hotspot DHCP (rpi4 only).
pkg_depends() {
  local d="systemd, network-manager, nftables, fail2ban, sudo, jq, openssh-server, python3, mc, net-tools, iw, rfkill, openssl, e2fsprogs, cloud-guest-utils, curl"
  case "${1-}" in
    rpi4) d="$d, dnsmasq-base" ;;
    vm-amd64 | vm-arm64) ;;
    *)
      log_error "Unknown target: ${1-}"
      return 2
      ;;
  esac
  printf '%s\n' "$d"
}

# pkg_tree <target> <web-binary> <dst> : builds the package tree in <dst> (must not exist yet):
# a copy of package/ without DEBIAN/*.in, base-packages/, update-signers and backup files;
# update-signers as etc/emulationstation-system/signers/release; the web binary as
# usr/bin/emulationstation-web; DEBIAN/control, DEBIAN/conffiles, the copyright file with the
# third-party notices, the Debian changelog; and all modes. The sudoers files are checked with visudo -cf (skipped with a
# warning when visudo is missing). VISUDO (tests only): another visudo.
pkg_tree() {
  local target=${1:?} bin=${2:?} dst=${3:?} src="${PKG_SRC:-$_PKG_ROOT/package}" arch deps version f
  arch=$(pkg_arch "$target") || return 2
  deps=$(pkg_depends "$target") || return 2
  version=$(pkg_version "${PKG_REPO:-$_PKG_ROOT}") || return 2
  [ -f "$bin" ] || { log_error "Web binary not found: $bin"; return 1; }
  [ ! -e "$dst" ] || { log_error "Package tree exists already: $dst"; return 1; }
  mkdir -p "$dst"
  cp -a "$src/." "$dst/"
  rm -f "$dst/DEBIAN/control.in" "$dst/update-signers"
  rm -rf "$dst/base-packages"
  find "$dst" \( -name '*.orig' -o -name '*~' \) -exec rm -rf {} +
  if [ -f "$src/update-signers" ]; then
    install -d -m 0755 "$dst/etc/emulationstation-system/signers"
    install -m 0644 "$src/update-signers" "$dst/etc/emulationstation-system/signers/release"
  fi
  install -d -m 0755 "$dst/usr/bin"
  install -m 0755 "$bin" "$dst/usr/bin/emulationstation-web"
  sed -e "s|@VERSION@|$version|" -e "s|@ARCH@|$arch|" -e "s|@TARGET@|$target|" \
    -e "s|@DEPENDS@|$deps|" "$src/DEBIAN/control.in" >"$dst/DEBIAN/control"
  # copyright: the AGPL notice, then the third-party notices
  f="$dst/usr/share/doc/emulationstation-system/copyright"
  mkdir -p "${f%/*}"
  {
    printf '\nThird-party notices:\n\n'
    cat "$_PKG_ROOT/webui/internal/legal/THIRD-PARTY-NOTICES"
  } >>"$f"
  pkg_changelog "$version" "$target" "${f%/*}/changelog.gz" || return 1
  # modes
  find "$dst" -type d -exec chmod 0755 {} +
  find "$dst" -type f -exec chmod 0644 {} +
  find "$dst/DEBIAN" -type f \( -name preinst -o -name postinst -o -name prerm -o -name postrm \) \
    -exec chmod 0755 {} +
  if [ -d "$dst/usr/lib/emulationstation" ]; then
    find "$dst/usr/lib/emulationstation" -type f ! -name '*.sh' -exec chmod 0755 {} +
  fi
  # the provisioning scripts are run by postinst; their lib.sh is only sourced
  if [ -d "$dst/usr/lib/emulationstation/provision" ]; then
    find "$dst/usr/lib/emulationstation/provision" -type f -name '*.sh' ! -name lib.sh -exec chmod 0755 {} +
  fi
  chmod 0755 "$dst/usr/bin/emulationstation-web"
  if [ -d "$dst/etc/sudoers.d" ]; then
    find "$dst/etc/sudoers.d" -type f -exec chmod 0440 {} +
    # a broken sudoers file would lock out sudo on every device: check it before it is packed
    if command -v "${VISUDO:-visudo}" >/dev/null 2>&1; then
      for f in "$dst"/etc/sudoers.d/*; do
        [ -f "$f" ] || continue
        "${VISUDO:-visudo}" -cf "$f" >/dev/null || { log_error "sudoers file is invalid: ${f#"$dst"}"; return 1; }
      done
    else
      log_warn "visudo is missing here: the sudoers file is not checked (the builder container checks it)"
    fi
  fi
  # conffiles: every regular file under etc/, absolute paths, sorted
  if [ -d "$dst/etc" ]; then
    (cd "$dst" && find etc -type f | LC_ALL=C sort | sed 's|^|/|') >"$dst/DEBIAN/conffiles"
  else
    : >"$dst/DEBIAN/conffiles"
  fi
  chmod 0644 "$dst/DEBIAN/control" "$dst/DEBIAN/conffiles"
}

# pkg_changelog <version> <target> <out.gz> : writes the Debian changelog of the package (one
# entry, gzip -9n). The version has no "-", so the package is "native" and the file is
# changelog.gz. The date is SOURCE_DATE_EPOCH when set, else now.
pkg_changelog() {
  local version=${1:?} target=${2:?} out=${3:?} when
  when=$(LC_ALL=C date -u -R -d "@${SOURCE_DATE_EPOCH:-$(date -u +%s)}") || return 1
  {
    printf 'emulationstation-system (%s) stable; urgency=medium\n\n' "$version"
    printf '  * EmuStation Builder %s for %s.\n\n' "$version" "$target"
    printf ' -- EmuStation Builder <noreply@users.noreply.github.com>  %s\n' "$when"
  } | gzip -9n >"$out" || {
    log_error "Could not write $out"
    return 1
  }
}

# pkg_build <tree> <out.deb> : builds the .deb from a package tree
pkg_build() {
  local tree=${1:?} out=${2:?}
  [ -d "$tree/DEBIAN" ] || { log_error "Not a package tree: $tree"; return 1; }
  mkdir -p "$(dirname "$out")"
  dpkg-deb --build --root-owner-group -Zxz "$tree" "$out" >/dev/null ||
    { log_error "dpkg-deb failed for $tree"; return 1; }
}
