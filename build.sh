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

# Entry point: ./build.sh <rpi4|vm-amd64|vm-arm64|all|cert|test> [--rebuild-base] [--base-only] [--config FILE]
#              ./build.sh bundle <target> [--config FILE]   ./build.sh sign <file.esu> [--config FILE]
# Runs on the host (Linux/macOS, Bash 3.2). builder/run.sh does the real work inside the container.
# "sign" runs only on the host: the private key never goes into a container.
set -euo pipefail

ORIG_PWD=$PWD
ROOT=$(cd "$(dirname "$0")" && pwd)
cd "$ROOT"

# shellcheck source=builder/lib/log.sh
. "$ROOT/builder/lib/log.sh"
# shellcheck source=builder/lib/config.sh
. "$ROOT/builder/lib/config.sh"
# shellcheck source=builder/host/detect.sh
. "$ROOT/builder/host/detect.sh"
# shellcheck source=builder/lib/bundle.sh
. "$ROOT/builder/lib/bundle.sh"
# shellcheck source=builder/lib/package.sh
. "$ROOT/builder/lib/package.sh"

usage() {
  cat >&2 <<'USAGE'
Usage: ./build.sh <target> [options]

Targets:
  rpi4        Raspberry Pi 4 image
  vm-amd64    UEFI VM image (amd64)
  vm-arm64    UEFI VM image (arm64)
  all         all three images, one after the other
  cert        issue a new server certificate from the existing CA
  test        shellcheck, bats and Go tests in the builder container
  bundle T    only the update bundle out/emustation-T-<version>.esu for target T
              (rpi4, vm-amd64 or vm-arm64; needs package/base-packages/T.list and internet);
              signed when UPDATE_SIGNING_KEY is set
  sign FILE   sign an update bundle with UPDATE_SIGNING_KEY (empty: the SSH agent). The key
              must be outside this repository; a relative key path is taken from the
              repository root (so only ../... works), a relative FILE from the current folder.

Options:
  --rebuild-base   rebuild the base layer in the cache
  --base-only      build only the base layer (development/tests)
  --config FILE    configuration file (default: ./build.conf)
USAGE
}

TARGET=""
ARG=""
CONFIG="$ROOT/build.conf"
PASS_OPTS=""

while [ $# -gt 0 ]; do
  case "$1" in
    -h | --help)
      usage
      exit 0
      ;;
    --rebuild-base | --base-only)
      PASS_OPTS="$PASS_OPTS $1"
      ;;
    --config)
      [ $# -ge 2 ] || { usage; die "--config needs a file name" 2; }
      CONFIG=$2
      shift
      ;;
    --config=*)
      CONFIG=${1#--config=}
      ;;
    -*)
      usage
      die "Unknown option: $1" 2
      ;;
    *)
      if [ -z "$TARGET" ]; then
        TARGET=$1
      elif [ -z "$ARG" ] && { [ "$TARGET" = bundle ] || [ "$TARGET" = sign ]; }; then
        ARG=$1
      else
        usage
        die "Only one target allowed (already '$TARGET')" 2
      fi
      ;;
  esac
  shift
done

case "$TARGET" in
  rpi4) NEED_GB=40 ;;
  vm-amd64 | vm-arm64) NEED_GB=20 ;;
  all) NEED_GB=80 ;;
  cert | test | bundle | sign) NEED_GB=0 ;;
  "")
    usage
    exit 2
    ;;
  *)
    usage
    die "Unknown target: $TARGET" 2
    ;;
esac

# Configuration (required only for image targets)
CONFIG_ABS=""
case "$TARGET" in
  rpi4 | vm-amd64 | vm-arm64 | all)
    [ -f "$CONFIG" ] || die "Configuration '$CONFIG' is missing. Please run 'cp build.conf.example build.conf' and edit it." 2
    config_load "$CONFIG" || exit 2
    config_require USER_PASSWORD || exit 2
    ;;
  cert | bundle | sign)
    if [ -f "$CONFIG" ]; then config_load "$CONFIG" || exit 2; fi
    ;;
esac
if [ -f "$CONFIG" ]; then
  CONFIG_ABS=$(cd "$(dirname "$CONFIG")" && pwd)/$(basename "$CONFIG")
fi

# signing_key : prints the host path of UPDATE_SIGNING_KEY (empty when it is not set)
signing_key() {
  if [ -n "${CFG_UPDATE_SIGNING_KEY:-}" ]; then
    config_signing_key_path "$CFG_UPDATE_SIGNING_KEY"
  fi
}

# cmd_sign <file.esu> : signs the bundle on the host (no Docker). A relative path is taken from the
# folder build.sh was started in. Exit 2 for a bad file, a bad key or a bundle that is signed.
cmd_sign() {
  local f=$1 rc=0
  [ -n "$f" ] || { usage; die "sign needs a bundle file: ./build.sh sign <file.esu>" 2; }
  case "$f" in /*) ;; *) f=$ORIG_PWD/$f ;; esac
  [ -f "$f" ] || die "Bundle not found: $1" 2
  config_check_signing_key "${CFG_UPDATE_SIGNING_KEY:-}" || exit 2
  [ -n "${CFG_UPDATE_SIGNING_KEY:-}" ] || log_info "UPDATE_SIGNING_KEY is empty: the SSH agent signs"
  bundle_sign "$f" "$(signing_key)" || rc=$?
  exit "$rc"
}

# bundle_check <target> : the checks of "./build.sh bundle" before Docker starts: a known target, a
# committed base list with packages, the pinned image, a good signing key. Sets BUNDLE_IMAGE.
bundle_check() {
  local t=$1 list
  case "$t" in
    rpi4 | vm-amd64 | vm-arm64) ;;
    "")
      usage
      die "bundle needs a target: ./build.sh bundle <rpi4|vm-amd64|vm-arm64>" 2
      ;;
    *)
      usage
      die "Unknown bundle target: $t" 2
      ;;
  esac
  # A release build (GitHub tag) must know its version. 0.0.0 means the checkout has no tags
  # (actions/checkout needs fetch-depth: 0).
  if [ "${GITHUB_REF_TYPE:-}" = tag ] && [ "$(pkg_version_base "$ROOT")" = 0.0.0 ]; then
    die "This is a tag build, but the version is 0.0.0: no webui-vX.Y.Z tag is reachable. Check out the tags (actions/checkout with fetch-depth: 0)." 2
  fi
  list="package/base-packages/$t.list"
  if bundle_list_old "$list"; then
    die "$list: $BUNDLE_LIST_OLD_MSG (./build.sh $t, then copy out/base-packages-$t.list to $list)" 2
  fi
  bundle_list_ready "$list" ||
    die "$list is missing or has no packages yet. Run a full image build (./build.sh $t), then copy out/base-packages-$t.list to $list and commit it." 2
  BUNDLE_IMAGE=$(bundle_image_ref "$ROOT/builder/bundle-images.txt") || exit 2
  config_check_signing_key "${CFG_UPDATE_SIGNING_KEY:-}" || exit 2
}

case "$TARGET" in
  bundle | sign)
    [ -z "$PASS_OPTS" ] || { usage; die "$TARGET does not take$PASS_OPTS (these options are for image builds)" 2; }
    ;;
esac
case "$TARGET" in
  sign) cmd_sign "$ARG" ;;
  bundle) bundle_check "$ARG" ;;
  *) [ -z "$ARG" ] || die "Only one target allowed (already '$TARGET')" 2 ;;
esac

require_docker || exit 1

HOST_ARCH=$(host_arch)
needs_arch=""
case "$TARGET" in
  rpi4 | vm-arm64) needs_arch="arm64" ;;
  vm-amd64) needs_arch="amd64" ;;
  all) needs_arch="arm64 amd64" ;;
  bundle) case "$ARG" in vm-amd64) needs_arch="amd64" ;; *) needs_arch="arm64" ;; esac ;;
esac
for a in $needs_arch; do
  if [ "$a" != "$HOST_ARCH" ]; then
    ensure_binfmt "$a" || exit 1
  fi
done

if [ "$NEED_GB" -gt 0 ]; then
  check_docker_space "$NEED_GB" || exit 1
fi

log_info "Building builder image 'emulationstation-builder' ..."
docker build -t emulationstation-builder builder/

mkdir -p out secrets

# HOST_UID/HOST_GID: run.sh gives out/ and secrets/ to this user at the end (Linux: the
# container writes as root). Numbers only, so the unquoted use below is safe.
# --init: a small init is PID 1 and passes Ctrl+C / docker stop on to run.sh, which passes it
# on to the running step, so the step can clean up (loop devices, mounts).
# -i -t only on a terminal: then Ctrl+C goes to the container like a normal program.
DOCKER_ARGS="--rm --privileged --init -e HOST_UID=$(id -u) -e HOST_GID=$(id -g)"
if [ -t 0 ] && [ -t 1 ]; then
  DOCKER_ARGS="$DOCKER_ARGS -i -t"
fi
RUN_ARGS=("$TARGET")
for o in $PASS_OPTS; do RUN_ARGS+=("$o"); done

# build.conf goes to /config, not below /run: the container's /run is bind-mounted into the
# chroot, and the build scripts of other projects must not see the secrets.
CONFIG_MOUNT=()
CONFIG_ARGS=()
if [ -n "$CONFIG_ABS" ]; then
  CONFIG_ARGS=(--config /config/build.conf)
  RUN_ARGS+=("${CONFIG_ARGS[@]}")
  CONFIG_MOUNT=(-v "$CONFIG_ABS:/config/build.conf:ro")
fi

# bundle_builder_run <run.sh args...> : builder/run.sh in the builder container for "bundle": no
# --privileged and no cache volume (no image is built). update-keys/ is hidden by an empty tmpfs,
# so no key file of the repository is visible in the container.
bundle_builder_run() {
  local args
  args="--rm --init -e HOST_UID=$(id -u) -e HOST_GID=$(id -g)"
  if [ -t 0 ] && [ -t 1 ]; then args="$args -i -t"; fi
  if [ -d "$ROOT/update-keys" ]; then args="$args --tmpfs /work/update-keys"; fi
  # shellcheck disable=SC2086
  docker run $args -v "$PWD:/work" -w /work \
    ${CONFIG_MOUNT[@]+"${CONFIG_MOUNT[@]}"} \
    emulationstation-builder builder/run.sh "$@" ${CONFIG_ARGS[@]+"${CONFIG_ARGS[@]}"}
}

# bundle_name <file> <regex> : prints the one line of <file> if it matches <regex>
bundle_name() {
  local v
  v=$(cat "$1" 2>/dev/null) || die "File is missing: $1" 1
  printf '%s\n' "$v" | grep -Eqx "$2" || die "Unexpected content in $1: $v" 1
  printf '%s\n' "$v"
}

# cmd_bundle <target> : "./build.sh bundle": the builder container builds the web binary and the
# package, a target OS container (pinned image) downloads the dependencies that the committed base
# list does not have, the builder container writes the bundle. With UPDATE_SIGNING_KEY the bundle
# is then signed on the host.
cmd_bundle() {
  local t=$1 arch=arm64 dir="out/bundle-$1" deb esu
  local rpi=()
  [ "$t" != vm-amd64 ] || arch=amd64
  [ "$t" != rpi4 ] || rpi=(--rpi-key /bundle/raspberrypi.asc)
  log_info "Bundle $t: building the package in the builder container ..."
  bundle_builder_run bundle-deb "$t" || die "Building the package failed ($t)" 1
  deb=$(bundle_name "$dir/deb-name" 'emulationstation-system_[A-Za-z0-9.+~]+_(arm64|amd64)\.deb')
  log_info "Bundle $t: dependencies in the target OS container ($BUNDLE_IMAGE) ..."
  docker run --rm --init --platform "linux/$arch" \
    -v "$ROOT/builder:/work/builder:ro" \
    -v "$ROOT/package/base-packages:/work/package/base-packages:ro" \
    -v "$ROOT/$dir:/bundle" \
    "$BUNDLE_IMAGE" bash /work/builder/bundle-deps.sh ${rpi[@]+"${rpi[@]}"} "/bundle/debs/$deb" \
    "/work/package/base-packages/$t.list" /bundle/deps </dev/null ||
    die "Downloading the dependencies failed ($t). The bundle build needs internet." 1
  log_info "Bundle $t: writing the bundle in the builder container ..."
  bundle_builder_run bundle-make "$t" || die "Writing the bundle failed ($t)" 1
  esu=$(bundle_name "$dir/esu-name" "out/emustation-$t-[A-Za-z0-9.+~]+\.esu")
  if [ -n "${CFG_UPDATE_SIGNING_KEY:-}" ]; then
    bundle_sign "$esu" "$(signing_key)" || die "Signing failed: $esu" 1
  else
    log_info "Bundle written (not signed): $esu. Sign it with: ./build.sh sign $esu"
  fi
}

if [ "$TARGET" = bundle ]; then
  cmd_bundle "$ARG"
  exit 0
fi

log_info "Starting target '$TARGET' in the builder container ..."
# ${CONFIG_MOUNT[@]+...}: Bash 3.2 treats an empty array as unset under set -u
# shellcheck disable=SC2086
exec docker run $DOCKER_ARGS \
  -v emulationstation-cache:/cache -v "$PWD:/work" -w /work \
  ${CONFIG_MOUNT[@]+"${CONFIG_MOUNT[@]}"} \
  emulationstation-builder builder/run.sh "${RUN_ARGS[@]}"
