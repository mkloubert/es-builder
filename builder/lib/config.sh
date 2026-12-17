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

# Read build.conf without executing anything. Runs on the host (Bash 3.2) and in the container.
# Values are stored literally in CFG_<KEY>; the file is never read with `source` or eval.
# The callers read the CFG_* variables.
# shellcheck disable=SC2034
set -euo pipefail

CONFIG_KEYS="HOSTNAME LOCALE TIMEZONE KEYMAP USER_PASSWORD USER_SSH_PUBKEY WEB_USER WEB_PASSWORD \
WIFI_SSID WIFI_PASSWORD WIFI_COUNTRY WIFI_MODE HOTSPOT_SSID HOTSPOT_PASSWORD TLS_EXTRA_SANS SCREENSCRAPER_USER SCREENSCRAPER_PASSWORD \
RPI_IMAGE_URL RPI_IMAGE_CHECKSUM VM_IMAGE_URL_AMD64 VM_IMAGE_CHECKSUM_AMD64 \
VM_IMAGE_URL_ARM64 VM_IMAGE_CHECKSUM_ARM64 RETROPIE_SETUP_REF EPICNOIR_REF XPADNEO_REF SOURCE_URL \
ES_AUTOSTART UPDATE_URL UPDATE_SIGNERS UPDATE_SIGNING_KEY BUNDLE_SUFFIX \
WEBUI_UPDATE_URL WEBUI_UPDATE_SIGNERS WEBUI_UPDATE_SSH_KEY WEBUI_UPDATE_KNOWN_HOSTS"
# Old keys: WEBUI_UPDATE_SIGNERS is the old name of UPDATE_SIGNERS. The other three are removed.
# All four are still known, so a build.conf that has them gets a warning and no "unknown key".

CONFIG_FILE=""
# Repository root for the update file paths (tests may set CONFIG_ROOT).
_CONFIG_LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

_config_known() {
  local k
  for k in $CONFIG_KEYS; do
    [ "$k" = "$1" ] && return 0
  done
  return 1
}

# config_load <file>
config_load() {
  local file=$1 line key val first last k
  [ -f "$file" ] || { log_error "Configuration file not found: $file"; return 1; }
  CONFIG_FILE=$file

  for k in $CONFIG_KEYS; do
    printf -v "CFG_$k" '%s' ''
  done
  printf -v CFG_HOSTNAME '%s' emulationstation
  printf -v CFG_LOCALE '%s' de_DE.UTF-8
  printf -v CFG_TIMEZONE '%s' Europe/Berlin
  printf -v CFG_KEYMAP '%s' de
  printf -v CFG_WEB_USER '%s' zocken
  printf -v CFG_WEB_PASSWORD '%s' zocken
  printf -v CFG_WIFI_COUNTRY '%s' DE
  printf -v CFG_WIFI_MODE '%s' client
  printf -v CFG_SOURCE_URL '%s' https://github.com/mkloubert/es-builder
  printf -v CFG_ES_AUTOSTART '%s' no
  printf -v CFG_UPDATE_URL '%s' https://github.com/mkloubert/es-builder

  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    # remove leading spaces/tabs
    line=${line#"${line%%[![:space:]]*}"}
    case "$line" in
      "" | "#"*) continue ;;
    esac
    case "$line" in
      *=*) ;;
      *)
        log_warn "$file: line without '=' ignored"
        continue
        ;;
    esac
    key=${line%%=*}
    val=${line#*=}
    # remove white space around the key
    key=${key%"${key##*[![:space:]]}"}
    case "$key" in
      "" | [!A-Z]* | *[!A-Z0-9_]*)
        log_warn "$file: invalid key '$key' ignored"
        continue
        ;;
    esac
    if ! _config_known "$key"; then
      log_warn "$file: unknown key '$key' ignored"
      continue
    fi
    # remove exactly one pair of surrounding quotes
    if [ "${#val}" -ge 2 ]; then
      first=${val:0:1}
      last=${val: -1}
      if { [ "$first" = '"' ] && [ "$last" = '"' ]; } || { [ "$first" = "'" ] && [ "$last" = "'" ]; }; then
        val=${val:1:${#val}-2}
      fi
    fi
    printf -v "CFG_$key" '%s' "$val"
  done <"$file"

  # ES_AUTOSTART: only these two words (an empty value in the file is wrong too)
  case "$CFG_ES_AUTOSTART" in
    yes | no) ;;
    *)
      log_error "ES_AUTOSTART must be yes or no (found: $CFG_ES_AUTOSTART)"
      return 1
      ;;
  esac

  config_old_keys
  # An empty URL means: no online download.
  if [ -n "$CFG_UPDATE_URL" ] && ! config_check_update_url "$CFG_UPDATE_URL"; then
    log_error "UPDATE_URL is not allowed (use https://github.com/<owner>/<repo> or leave it empty)"
    return 1
  fi
  if [ -n "$CFG_BUNDLE_SUFFIX" ] && ! [[ $CFG_BUNDLE_SUFFIX =~ ^[a-z0-9]+(\.[0-9]+)?$ ]]; then
    log_error "BUNDLE_SUFFIX must be lower case letters and digits, with an optional .number (found: $CFG_BUNDLE_SUFFIX)"
    return 1
  fi
  config_check_update_files || return 1
}

# config_old_keys : warns about the old update keys. WEBUI_UPDATE_SIGNERS moves to UPDATE_SIGNERS
# (unless that is set). The other old keys have no effect. Empty values give no warning.
config_old_keys() {
  local k
  if [ -n "$CFG_WEBUI_UPDATE_SIGNERS" ]; then
    log_warn "WEBUI_UPDATE_SIGNERS is the old name of UPDATE_SIGNERS. Please rename it."
    if [ -z "$CFG_UPDATE_SIGNERS" ]; then CFG_UPDATE_SIGNERS=$CFG_WEBUI_UPDATE_SIGNERS; fi
  fi
  for k in WEBUI_UPDATE_URL WEBUI_UPDATE_SSH_KEY WEBUI_UPDATE_KNOWN_HOSTS; do
    local var="CFG_$k"
    if [ -n "${!var}" ]; then log_warn "$k is not used any more. Please remove it from build.conf."; fi
  done
  return 0
}

# config_check_update_url <url> : returns 0 if the update URL is allowed: exactly
# https://github.com/<owner>/<repo> (owner and repo: letters, digits, _ . -; no .git, no more path).
# The Go check of plan 15 uses the same rules and rows. Keep both in line.
config_check_update_url() {
  local s=${1-} re='^https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$' owner repo
  [ -n "$s" ] && [ "${#s}" -le 512 ] || return 1
  [[ $s =~ $re ]] || return 1
  owner=${BASH_REMATCH[1]}
  repo=${BASH_REMATCH[2]}
  case "$owner" in . | ..) return 1 ;; esac
  case "$repo" in . | .. | *.git) return 1 ;; esac
  return 0
}

# _config_update_file <KEY> : checks one file path of the update options. The path is relative to the
# repository root. It must be a regular file (no symlink, also not in the path) inside the root and
# not below secrets/ or out/.
_config_update_file() {
  local key=$1 var="CFG_$1" v root rel part cur
  local -a parts
  v=${!var}
  [ -n "$v" ] || return 0
  root=${CONFIG_ROOT:-$(cd "$_CONFIG_LIB_DIR/../.." && pwd)}
  rel=$v
  case "$rel" in
    /*)
      log_error "$key must be a path relative to the repository, not an absolute path (found: $v)"
      return 1
      ;;
  esac
  case "$rel" in
    secrets | secrets/* | out | out/* | "" | -*)
      log_error "$key must not be in secrets/ or out/ (found: $v)"
      return 1
      ;;
  esac
  cur=$root
  IFS=/ read -r -a parts <<<"$rel"
  for part in "${parts[@]}"; do
    case "$part" in
      "" | . | ..)
        log_error "$key must not contain . or .. (found: $v)"
        return 1
        ;;
    esac
    cur=$cur/$part
    if [ -L "$cur" ]; then
      log_error "$key must not use a symlink (found: $v)"
      return 1
    fi
  done
  if [ ! -f "$cur" ]; then
    log_error "$key is not a regular file: $v"
    return 1
  fi
}

# config_check_update_files : checks the file keys of the update options (paths relative to the repository).
config_check_update_files() {
  _config_update_file UPDATE_SIGNERS
}

# config_signing_key_path <path> : prints the host path of UPDATE_SIGNING_KEY. A leading ~ or ~/ is
# replaced by $HOME (nothing else is expanded, no eval). With HOME unset or empty, ~ paths print
# nothing (so the check fails; ~/key never becomes /key). Other paths are printed as they are
# (absolute, or relative to the current folder, which is the repository root: build.sh runs
# cd "$ROOT" first).
config_signing_key_path() {
  case "$1" in
    \~ | \~/*) [ -n "${HOME:-}" ] || return 0 ;;
  esac
  case "$1" in
    \~) printf '%s\n' "$HOME" ;;
    \~/*) printf '%s\n' "$HOME/${1#\~/}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# config_physical_path <file> : prints the physical path of an existing file: symlinks are
# followed (also a chain, at most 40 links) and the folder is taken with cd -P (Bash 3.2, no
# readlink -f on macOS)
config_physical_path() {
  local p=$1 t n=0 d
  while [ -L "$p" ]; do
    n=$((n + 1))
    [ "$n" -le 40 ] || return 1
    t=$(readlink "$p") || return 1
    case "$t" in
      /*) p=$t ;;
      *) p=$(dirname "$p")/$t ;;
    esac
  done
  d=$(cd -P "$(dirname "$p")" 2>/dev/null && pwd -P) || return 1
  printf '%s/%s\n' "$d" "$(basename "$p")"
}

# config_check_signing_key [path] : host only (build.sh sign, build.sh bundle). Returns 0 if the
# path is empty (the SSH agent is used) or a readable regular file (or a symlink to one) outside
# this repository: the image builds mount the whole repository into a container, so a key inside
# it would be visible there. The physical paths are compared (a symlink outside that points
# inside is refused too). Default: $CFG_UPDATE_SIGNING_KEY. CONFIG_REPO_ROOT (tests only): another
# repository folder. The key is never used in the container and never written to build.env.
config_check_signing_key() {
  local v=${1-${CFG_UPDATE_SIGNING_KEY-}} p repo phys
  [ -n "$v" ] || return 0
  p=$(config_signing_key_path "$v")
  if [ -z "$p" ] || [ ! -f "$p" ] || [ ! -r "$p" ]; then
    log_error "UPDATE_SIGNING_KEY is not a readable file: $v"
    return 1
  fi
  repo=${CONFIG_REPO_ROOT:-$(dirname "${BASH_SOURCE[0]}")/../..}
  repo=$(cd -P "$repo" 2>/dev/null && pwd -P) || return 1
  phys=$(config_physical_path "$p") || {
    log_error "UPDATE_SIGNING_KEY: cannot resolve the path: $v"
    return 1
  }
  case "$phys/" in
    "$repo"/*)
      log_error "Keep UPDATE_SIGNING_KEY outside this repository (for example ~/.ssh/emustation-release)."
      return 1
      ;;
  esac
  return 0
}

# config_require <KEY>... : fails (return 1) with a message if a value is empty.
config_require() {
  local k var missing=0
  for k in "$@"; do
    var="CFG_$k"
    if [ -z "${!var:-}" ]; then
      log_error "$k is missing in ${CONFIG_FILE:-build.conf} (see build.conf.example)"
      missing=1
    fi
  done
  return "$missing"
}
