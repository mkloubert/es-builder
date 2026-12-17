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

# Step 40: provision the app layer (spec 2026-12-17-update-bundle-design.md 4.8). Copies the final
# base layer to the work image ($CACHE_DIR/work/<target>.img) and mounts it, then:
#  1. writes the base package list out/base-packages-<target>.list (before anything is installed),
#  2. stages provision/, controllers/, the bundle scripts and the build values in /root/provision,
#     and installs the TLS files (device data),
#  3. builds the web binary and the package emulationstation-system (.deb),
#  4. downloads the missing dependencies with apt in the chroot (bundle-deps.sh, needs internet)
#     and writes the unsigned bundle out/emustation-<target>-<version>.esu,
#  5. installs the bundle in the chroot with the checks of esu.sh (bundle-install.sh); the package's
#     postinst runs the package provisioning; the bundle is kept as
#     /var/lib/emulationstation-system/update/current.esu,
#  6. copies overlay/ (boot-template/) and runs the image-only scripts provision/common/app-*.sh and
#     provision/<kind>/app-*.sh (each sorted) in the chroot for the device data,
# then removes /root/provision and unmounts. The work image is finished by later steps.
# Usage: bash builder/steps/40-provision-app.sh <rpi4|vm-amd64|vm-arm64>; configuration from $BUILD_CONFIG.
#
# Secrets (ruling R18): passwords and keys are never passed as command-line arguments or
# environment variables. They are written to the 0600 file /root/provision/build.env and read
# by the app scripts with config_load (builder/lib/config.sh, copied to /root/provision/lib).
# The file is shredded and removed together with /root/provision, also when the step aborts.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
# shellcheck source=builder/lib/log.sh
. "$ROOT/builder/lib/log.sh"
# shellcheck source=builder/lib/config.sh
. "$ROOT/builder/lib/config.sh"
# shellcheck source=builder/lib/image.sh
. "$ROOT/builder/lib/image.sh"
# shellcheck source=builder/lib/chroot.sh
. "$ROOT/builder/lib/chroot.sh"
# shellcheck source=builder/lib/cache.sh
. "$ROOT/builder/lib/cache.sh"
# shellcheck source=builder/lib/tls.sh
. "$ROOT/builder/lib/tls.sh"
# shellcheck source=builder/lib/package.sh
. "$ROOT/builder/lib/package.sh"
# shellcheck source=builder/lib/bundle.sh
. "$ROOT/builder/lib/bundle.sh"

# Values the app scripts may need (all CFG_* keys without the upstream pins and image URLs).
APP_ENV_KEYS="USER_PASSWORD USER_SSH_PUBKEY WEB_USER WEB_PASSWORD SCREENSCRAPER_USER \
SCREENSCRAPER_PASSWORD HOSTNAME LOCALE TIMEZONE KEYMAP WIFI_SSID WIFI_PASSWORD WIFI_COUNTRY \
WIFI_MODE HOTSPOT_SSID HOTSPOT_PASSWORD TLS_EXTRA_SANS SOURCE_URL ES_AUTOSTART UPDATE_URL"

# app_write_env <file> : KEY="VALUE" lines, mode 0600 from the start. Values are always
# quoted: config_load removes exactly one pair of quotes, so a value that itself starts and
# ends with a quote stays intact.
app_write_env() {
  local file=$1 k var
  for k in $APP_ENV_KEYS; do
    var="CFG_$k"
    case "${!var-}" in
      *$'\n'* | *$'\r'*) die "$k must not contain a line break" ;;
    esac
  done
  (
    umask 077
    : >"$file"
    for k in $APP_ENV_KEYS; do
      var="CFG_$k"
      printf '%s="%s"\n' "$k" "${!var-}" >>"$file"
    done
  ) || return 1
  chmod 0600 "$file"
}

# app_shred_env <file> : overwrite build.env before it is deleted (ruling R24); the deleted
# blocks are also zeroed by 50-finalize.sh (zerofree)
app_shred_env() {
  if [ -e "$1" ]; then
    shred -u "$1" || rm -f "$1"
  fi
}

# app_copy_overlay <dir> <root> : copies the tree with owner root:root and the modes of
# the repository files. Existing directories in the target keep their owner and mode.
# Existing directory symlinks in the target stay (/lib is a link to /usr/lib on Debian 12 and
# Raspberry Pi OS 12, and the package tree has a lib/ folder).
# (tar: the repository checkout may belong to another user.)
app_copy_overlay() {
  local src=$1 dst=$2
  [ -d "$src" ] || die "overlay directory is missing: $src"
  tar -C "$src" --owner=0 --group=0 --numeric-owner --exclude=./update-signers -cf - . |
    tar -C "$dst" --no-overwrite-dir --keep-directory-symlink --numeric-owner -xpf -
}

# app_stage_provision <root> <kind> : <root>/root/provision with the scripts, the lib, build.env and
# controllers/ (templates and custom)
app_stage_provision() {
  local prov="${1:?}/root/provision" kind=${2:?}
  rm -rf "${prov:?}"
  mkdir -p "$prov/lib"
  chmod 0700 "$prov"
  cp -a "$ROOT/provision/common" "$prov/common"
  if [ -d "$ROOT/provision/$kind" ]; then
    cp -a "$ROOT/provision/$kind" "$prov/$kind"
  else
    mkdir -p "$prov/$kind"
  fi
  # the base scripts are not needed (and not run) in the app layer
  rm -f "${prov:?}"/common/base-*.sh "${prov:?}/${kind:?}"/base-*.sh
  # controller templates and own exports for app-50-controllers.sh
  mkdir -p "$prov/controllers"
  cp -a "$ROOT/controllers/templates" "$prov/controllers/templates"
  if [ -d "$ROOT/controllers/custom" ]; then
    cp -a "$ROOT/controllers/custom" "$prov/controllers/custom"
  else
    mkdir -p "$prov/controllers/custom"
  fi
  # the owner's own web UI files for app-30-webui.sh
  app_stage_webui_custom "$ROOT/webui-custom" "$prov/webui-custom"
  app_stage_update_files "$prov/update-files"
  cp "$ROOT/builder/lib/log.sh" "$ROOT/builder/lib/config.sh" "$ROOT/builder/lib/webconf.sh" "$prov/lib/"
  # the bundle scripts (dependencies and install in the chroot) with their libraries
  cp "$ROOT/builder/bundle-deps.sh" "$ROOT/builder/bundle-install.sh" "$prov/"
  cp "$ROOT/builder/lib/bundle.sh" "$ROOT/package/usr/lib/emulationstation/esu.sh" "$prov/lib/"
  app_write_env "$prov/build.env"
}

# app_stage_update_files <dst> : copies the device signers file (CFG_UPDATE_SIGNERS) to <dst>/signers
# for app-30-webui.sh, which installs it as /etc/emulationstation-system/signers/device. Only a
# file that is set is copied. The path is relative to the repository (config.sh checked it). The
# folder is 0700 and the file keeps no owner. It is removed with the provision folder.
app_stage_update_files() {
  local dst=${1:?} f=${CFG_UPDATE_SIGNERS-}
  mkdir -p "$dst"
  chmod 0700 "$dst"
  [ -n "$f" ] || return 0
  f=${f#"$ROOT"/}
  if [ ! -f "$ROOT/$f" ] || [ -L "$ROOT/$f" ]; then
    die "UPDATE_SIGNERS: not a regular file: $f"
  fi
  cp -- "$ROOT/$f" "$dst/signers"
  chmod 0600 "$dst/signers"
}

# app_stage_webui_custom <src> <dst> : copies templates/ and static/ of the custom web UI folder
# <src> to <dst> (always created, empty when <src> is missing). .gitkeep and README.md at the top
# and dot files are skipped. Anything else at the top, a template that is not .html, or an entry
# that is not a regular file or a folder (for example a symlink) stops the build.
app_stage_webui_custom() {
  local src=${1:?} dst=${2:?} e name rel
  mkdir -p "$dst"
  [ -d "$src" ] || return 0
  shopt -s nullglob dotglob
  for e in "$src"/*; do
    name=${e##*/}
    case "$name" in
      .gitkeep | README.md | .*) continue ;;
      templates | static)
        if [ ! -d "$e" ] || [ -L "$e" ]; then
          die "webui-custom/$name: only templates/ and static/ are allowed."
        fi
        ;;
      *) die "webui-custom/$name: only templates/ and static/ are allowed." ;;
    esac
  done
  shopt -u nullglob dotglob
  while IFS= read -r -d '' e; do
    rel=${e#"$src"/}
    if [ -L "$e" ] || { [ ! -f "$e" ] && [ ! -d "$e" ]; }; then
      die "webui-custom/$rel must be a regular file."
    fi
    if [ -f "$e" ] && [[ "$rel" == templates/* ]] && [[ "$rel" != *.html ]]; then
      die "webui-custom/$rel: only .html files are allowed in templates/."
    fi
  done < <(find "$src/templates" "$src/static" -mindepth 1 -name '.*' -prune -o -print0 2>/dev/null)
  for name in templates static; do
    [ -d "$src/$name" ] || continue
    cp -a "$src/$name" "$dst/$name"
    find "$dst/$name" -name '.*' -exec rm -rf {} +
  done
}

# app_build_web <arch> <out> : builds the web binary from a temporary copy of webui/. The build
# writes internal/web/static/app.css; in the repository (a bind mount) that file would then belong
# to root on a Linux host, and a later local build would fail.
app_build_web() {
  local arch=${1:?} out=${2:?} tmp="${OUT_TMP:-$ROOT/out/tmp}" src
  mkdir -p "$tmp"
  src=$(mktemp -d "$tmp/webui-src.XXXXXX")
  cleanup_push rm -rf "$src"
  cp -a "$ROOT/webui/." "$src/"
  # Tailwind also scans the owner's templates (assets/input.css: @source "../custom/templates")
  mkdir -p "$src/custom/templates"
  if [ -d "$ROOT/webui-custom/templates" ]; then
    cp -a "$ROOT/webui-custom/templates/." "$src/custom/templates/"
  fi
  sh "$src/scripts/build.sh" "$arch" "$out" "$(pkg_version_base "$ROOT")" ||
    die "Building the web service failed (webui/scripts/build.sh $arch)"
  rm -rf "${src:?}"
}

# app_tls_sans <kind> <extra-sans> : the extra SANs for the web UI certificate. On rpi4 the hotspot
# address 10.42.0.1 is always added (spec 2026-12-17-wifi-hotspot-design.md 4.6), so a browser that
# trusts our CA shows no warning on the hotspot.
app_tls_sans() {
  local kind=${1:?} sans=${2-}
  if [ "$kind" = rpi4 ]; then
    sans="${sans:+$sans,}10.42.0.1"
  fi
  printf '%s' "$sans"
}

# app_install_tls <kind> : runs on the build host (builder container) before the package is installed.
# Makes (or reuses) the local CA in $ROOT/secrets, issues the server certificate for the host name
# into a temporary directory and installs server.key/server.crt in
# $TARGET_MNT/etc/emulationstation-web/tls; copies the CA certificate (not the key) to
# $ROOT/out/emulationstation-ca.crt. The package (provision/30-webui.sh) and app-30-webui.sh give
# the files to the web user (the user emulationstation does not exist on the host). The CA key is
# never copied to the target.
app_install_tls() {
  local kind=${1:?} tmp="${OUT_TMP:-$ROOT/out/tmp}" tlsdir tls_tmp
  local etc="${TARGET_MNT:?}/etc/emulationstation-web"
  mkdir -p "$tmp" "$ROOT/out"
  tls_ensure_ca "$ROOT/secrets"
  tls_tmp=$(mktemp -d "$tmp/tls.XXXXXX")
  tlsdir="$tls_tmp/out"
  cleanup_push rm -rf "$tls_tmp"
  tls_issue_server "$ROOT/secrets" "$tlsdir" "${CFG_HOSTNAME:?}" "$(app_tls_sans "$kind" "${CFG_TLS_EXTRA_SANS:-}")"
  install -d -m 0750 -o root -g root "$etc" "$etc/tls"
  install -m 0600 -o root -g root "$tlsdir/server.key" "$etc/tls/server.key"
  install -m 0644 -o root -g root "$tlsdir/server.crt" "$etc/tls/server.crt"
  rm -rf "${tls_tmp:?}"
  cp "$ROOT/secrets/ca.crt" "$ROOT/out/emulationstation-ca.crt"
  log_info "CA certificate for your browser or OS: out/emulationstation-ca.crt"
}

# app_build_deb <target> <arch> <dir> : builds the web binary for <arch> and the package
# emulationstation-system in <dir>. Sets APP_VERSION (pkg_version) and APP_DEB (the .deb path).
app_build_deb() {
  local target=${1:?} arch=${2:?} dir=${3:?} bin
  bin="$dir/emulationstation-web-$arch"
  log_info "Building the web service for $arch"
  app_build_web "$arch" "$bin"
  APP_VERSION=$(pkg_version "$ROOT") || die "Bad package version (check BUNDLE_SUFFIX)"
  rm -rf "${dir:?}/tree"
  pkg_tree "$target" "$bin" "$dir/tree" || die "Building the package tree failed"
  APP_DEB="$dir/emulationstation-system_${APP_VERSION}_$(pkg_arch "$target").deb"
  pkg_build "$dir/tree" "$APP_DEB" || die "Building the package failed"
  rm -rf "${dir:?}/tree"
  log_info "Package: ${APP_DEB##*/}"
}

# app_base_list <target> : writes out/base-packages-<target>.list from the work image, before the
# package is installed, without the packages that app-10-security.sh purges
# (provision/common/purged-packages.list; a finished image does not have them). Sets
# APP_BASE_LIST to the list that the dependencies use: the committed
# package/base-packages/<target>.list when it has packages (a warning when it differs from the new
# list), else the new list (with a hint to commit it; also when the committed list has the old
# format).
app_base_list() {
  local target=${1:?} out="${OUT_DIR:-$ROOT/out}" fresh committed
  fresh="$out/base-packages-$target.list"
  committed="$ROOT/package/base-packages/$target.list"
  mkdir -p "$out"
  bundle_base_list "${TARGET_MNT:?}" "$fresh" || die "Could not list the packages of the base layer"
  local purged
  purged=$(mktemp "$out/purged.XXXXXX")
  app_purge_closure "$ROOT/provision/common/purged-packages.list" "$purged" ||
    { rm -f "$purged"; die "Could not find the packages that app-10 removes"; }
  bundle_list_without "$fresh" "$purged" || { rm -f "$purged"; die "Could not remove the purged packages from the base list"; }
  rm -f "$purged"
  log_info "Base package list: out/base-packages-$target.list"
  if bundle_list_old "$committed"; then
    APP_BASE_LIST=$fresh
    log_warn "package/base-packages/$target.list: $BUNDLE_LIST_OLD_MSG This build uses the new list out/base-packages-$target.list."
  elif bundle_list_ready "$committed"; then
    APP_BASE_LIST=$committed
    if ! bundle_lists_same "$committed" "$fresh"; then
      log_warn "The base layer differs from package/base-packages/$target.list. The bundle uses the committed list. If the new base layer is the one to release, copy out/base-packages-$target.list to package/base-packages/$target.list and commit it."
    fi
  else
    APP_BASE_LIST=$fresh
    log_warn "package/base-packages/$target.list has no packages yet, so this build uses the new list. Copy out/base-packages-$target.list to package/base-packages/$target.list and commit it (./build.sh bundle needs it)."
  fi
}

# app_purge_closure <names-file> <out> : writes to <out> the names of <names-file> and every package
# that apt removes with them in the image (apt-get -s purge in the chroot; it changes nothing). app-10
# purges these packages, so the base list must not hold them: for example nfs-common goes away with
# rpcbind on Raspberry Pi OS, and a base list that keeps nfs-common without rpcbind is broken for apt.
app_purge_closure() {
  local names=${1:?} out=${2:?} pnames=()
  mapfile -t pnames < <(grep -Ev '^[[:space:]]*(#|$)' "$names" | awk '{print $1}')
  {
    if [ "${#pnames[@]}" -gt 0 ]; then
      printf '%s\n' "${pnames[@]}"
      # shellcheck disable=SC2016 # the script runs in the chroot
      chroot_run bash -c '
        set -o pipefail
        inst=()
        for n in "$@"; do
          if dpkg-query -W -f="\${db:Status-Status}\n" "$n" 2>/dev/null | grep -qx installed; then inst+=("$n"); fi
        done
        [ "${#inst[@]}" -eq 0 ] && exit 0
        apt-get -s -o Debug::NoLocking=1 purge "${inst[@]}" </dev/null | awk "/^Purg /{n=\$2; sub(/:.*/, \"\", n); print n}"
      ' _ "${pnames[@]}" || return 1
    fi
  } | sort -u >"$out"
}

# app_bundle_deps <deb> <base-list> <debdir> : runs bundle-deps.sh in the chroot (apt of the target
# OS, needs internet) and puts the dependency debs and <deb> itself into <debdir>
app_bundle_deps() {
  local deb=${1:?} list=${2:?} out=${3:?} b="${TARGET_MNT:?}/root/provision/bundle"
  rm -rf "${b:?}"
  mkdir -p "$b" "$out"
  cp "$deb" "$b/"
  cp "$list" "$b/base.list"
  log_info "Dependencies of the package (apt in the image chroot)"
  chroot_run bash /root/provision/bundle-deps.sh "/root/provision/bundle/${deb##*/}" \
    /root/provision/bundle/base.list /root/provision/bundle/deps ||
    die "Downloading the dependencies failed (the build needs internet)"
  find "$b/deps" -mindepth 1 -maxdepth 1 -type f -name '*.deb' -exec cp {} "$out/" \;
  cp "$deb" "$out/"
  rm -rf "${b:?}"
}

# app_make_bundle <target> <debdir> : writes the unsigned bundle out/emustation-<target>-<version>.esu
# (APP_VERSION from app_build_deb). Sets APP_ESU.
app_make_bundle() {
  local target=${1:?} debdir=${2:?} out="${OUT_DIR:-$ROOT/out}"
  APP_ESU="$out/emustation-$target-${APP_VERSION:?}.esu"
  bundle_make "$target" "$APP_VERSION" "$debdir" "$APP_ESU" || die "Writing the bundle failed"
  log_info "Bundle (not signed): out/${APP_ESU##*/}"
}

# app_install_bundle <target> <esu> : installs the bundle in the chroot with bundle-install.sh (the
# checks of esu.sh without signature and version, then dpkg -i), and checks that
# emulationstation-system is installed
app_install_bundle() {
  local target=${1:?} esu=${2:?} prov="${TARGET_MNT:?}/root/provision" st
  cp "$esu" "$prov/bundle.esu"
  chmod 0600 "$prov/bundle.esu"
  rm -rf "${prov:?}/bundle-x"
  mkdir -m 0700 "$prov/bundle-x"
  log_info "Installing the bundle in the image"
  chroot_run bash /root/provision/bundle-install.sh /root/provision/bundle.esu "$target" /root/provision/bundle-x ||
    die "Installing the bundle failed"
  rm -rf "${prov:?}/bundle-x" "$prov/bundle.esu"
  # shellcheck disable=SC2016  # the ${...} field is for dpkg-query
  st=$(dpkg-query --admindir="$TARGET_MNT/var/lib/dpkg" -W -f='${db:Status-Status}' emulationstation-system 2>/dev/null) || st=""
  [ "$st" = installed ] || die "emulationstation-system is not installed in the image (status: ${st:-none})"
}

# app_keep_bundle <esu> : copies the bundle to /var/lib/emulationstation-system/update/current.esu
# (root, file 0600, update/ 0700, the state folder 0755), so the first update can roll back
app_keep_bundle() {
  local esu=${1:?} d="${TARGET_MNT:?}/var/lib/emulationstation-system"
  mkdir -p "$d/update"
  chmod 0755 "$d"
  chmod 0700 "$d/update"
  cp "$esu" "$d/update/current.esu.tmp"
  chmod 0600 "$d/update/current.esu.tmp"
  mv -f "$d/update/current.esu.tmp" "$d/update/current.esu"
  chown root:root "$d" "$d/update" "$d/update/current.esu"
}

# app_run_scripts <target> <kind> <arch> <prov_rel> : runs in the chroot (TARGET_MNT) the image-only
# scripts <prov_rel>/common/app-*.sh and <prov_rel>/<kind>/app-*.sh, each sorted. The package
# provisioning already ran from postinst (app_install_bundle). Stops at the first error.
app_run_scripts() {
  local target=${1:?} kind=${2:?} arch=${3:?} prov_rel=${4:?} prov s scripts=()
  prov="${TARGET_MNT:?}/$prov_rel"
  shopt -s nullglob
  for s in "$prov"/common/app-*.sh; do scripts+=("common/${s##*/}"); done
  for s in "$prov/$kind"/app-*.sh; do scripts+=("$kind/${s##*/}"); done
  shopt -u nullglob
  for s in "${scripts[@]}"; do
    log_info "Provisioning: $s"
    chroot_run env "CFG_TARGET=$target" "CFG_TARGET_KIND=$kind" "CFG_TARGET_ARCH=$arch" \
      "CFG_EPICNOIR_REF=${CFG_EPICNOIR_REF:?}" "PROVISION_DIR=/$prov_rel" bash "/$prov_rel/$s" || die "Provisioning failed: $s"
  done
}

main() {
  export LC_COLLATE=C
  local target=${1:-} kind arch base work prov_rel=root/provision prov btmp
  [ -n "$target" ] || die "Usage: $0 <target>" 2
  [ -n "${BUILD_CONFIG:-}" ] || die "BUILD_CONFIG is not set" 2
  cleanup_install
  config_load "$BUILD_CONFIG"
  config_require USER_PASSWORD || die "USER_PASSWORD is required for the app layer"

  kind=$(target_kind "$target")
  arch=$(target_arch "$target")
  base=$(cache_base_path "$target")
  [ -f "$base" ] || die "base layer missing: $base (step 30-provision-base.sh)"

  work=$(cache_work_path "$target")
  mkdir -p "$(dirname "$work")"
  rm -f "${work:?}"
  log_info "Copying the base layer to $work"
  cp --sparse=always "$base" "$work"

  mount_target "$work" "$target"
  chroot_prepare "$TARGET_MNT"
  prov="${TARGET_MNT:?}/$prov_rel"
  # cleanup stack (LIFO): shred build.env, provision directory (also on abort), then chroot, then mounts
  cleanup_push rm -rf "$prov"
  cleanup_push app_shred_env "$prov/build.env"

  # 1. the base list, before anything is installed
  app_base_list "$target"
  # 2. staging and device TLS files (before the package, which sets their owner)
  app_stage_provision "$TARGET_MNT" "$kind"
  app_install_tls "$kind"
  # 3. + 4. package, dependencies and the unsigned bundle
  mkdir -p "${OUT_TMP:-$ROOT/out/tmp}"
  btmp=$(mktemp -d "${OUT_TMP:-$ROOT/out/tmp}/bundle-$target.XXXXXX")
  cleanup_push rm -rf "$btmp"
  app_build_deb "$target" "$arch" "$btmp"
  app_bundle_deps "$APP_DEB" "$APP_BASE_LIST" "$btmp/debs"
  app_make_bundle "$target" "$btmp/debs"
  # 5. install it like an update, keep it as current.esu
  app_install_bundle "$target" "$APP_ESU"
  app_keep_bundle "$APP_ESU"
  # 6. image-only files and scripts (device data)
  log_info "Copying overlay/"
  app_copy_overlay "$ROOT/overlay" "$TARGET_MNT"
  app_run_scripts "$target" "$kind" "$arch" "$prov_rel"

  # Tear down explicitly (provision directory with build.env, chroot, umount, loop)
  # shellcheck disable=SC2119  # without exit code: returns instead of exiting
  cleanup_run || die "Cleanup failed; the work image may still hold /root/provision"
  log_info "App layer ready: $work"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
