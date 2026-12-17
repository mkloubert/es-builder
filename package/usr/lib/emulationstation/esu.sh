#!/bin/bash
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

# Update bundle (.esu) library: check and install a bundle. Sourced only, never run.
# Spec 2026-12-17-update-bundle-design.md 4.4, 4.6, 4.7, 4.11. Used by step 40 (in the image
# chroot) and on the device by priv and update-install (as root).
# The input may come from an attacker (upload, USB stick, internet). Only the signature makes it
# trustworthy. Call the checks in this order:
#   esu_list -> esu_extract -> esu_check_manifest -> esu_verify_sig -> esu_check_target ->
#   esu_check_newer -> esu_check_content -> esu_install_order -> esu_dpkg_install
# esu_list, esu_extract and esu_check_manifest run on unsigned input and use only tar, grep, bash
# and sha256sum. dpkg-deb reads the debs only after the signature check (esu_check_content).
# Precondition: esu_list and esu_extract open the bundle path more than once. On a device call
# them only on a root-only copy of the bundle (priv makes that copy), never on a path that the
# web user or a USB stick can change.
# tar always reads the bundle from stdin: then GNU tar does not detect and unpack compression
# ("Archive is compressed"), so a small gzip cannot fill the disk.
# Return codes of all functions: 0 ok, 2 bad bundle, 1 other failure. Messages go to stderr.
# Test overrides, only honoured when not run as root: ESU_DPKG (a dpkg stub for dpkg -i) and
# ESU_DPKG_QUERY (a dpkg-query stub).
set -euo pipefail

ESU_MAX_BYTES=314572800 # 300 MB (300 * 1024 * 1024)
ESU_MAX_FILES=200
ESU_MANIFEST_MAX=65536
ESU_NAMESPACE=emustation-update
ESU_SYSTEM_PKG=emulationstation-system
ESU_DEB_RE='^[a-z0-9][a-z0-9.+~_-]*\.deb$' # in esu_list also at most 200 characters
ESU_PKG_RE='^[a-z0-9][a-z0-9+.-]+$'
ESU_KEYS_OFF="Updates are off. This image has no update key."
if [ "$(id -u)" -ne 0 ]; then
  ESU_DPKG_CMD=${ESU_DPKG:-dpkg}
  ESU_DPKG_QUERY_CMD=${ESU_DPKG_QUERY:-dpkg-query}
else
  ESU_DPKG_CMD=dpkg
  ESU_DPKG_QUERY_CMD=dpkg-query
fi

# _esu_err <text> : one error line on stderr
_esu_err() { printf 'esu: %s\n' "$*" >&2; }

# _esu_regular <path> : true if <path> is a regular file and not a symlink
_esu_regular() { [ -f "$1" ] && [ ! -L "$1" ]; }

# esu_list <file> : checks the size and the tar member list of a bundle without unpacking it:
# only regular files, names exactly manifest, manifest.sig, debs/<deb-name>, each name once,
# manifest present, at most ESU_MAX_FILES members, file at most ESU_MAX_BYTES.
esu_list() {
  local f=${1-} size names listing name type base i sz total=0
  local -a n=() t=() z=()
  local -A seen=()
  if [ -z "$f" ] || ! _esu_regular "$f"; then
    _esu_err "The update file is missing."
    return 2
  fi
  size=$(stat -c %s -- "$f") || return 1
  if [ "$size" -gt "$ESU_MAX_BYTES" ]; then
    _esu_err "The update file is too big (more than 300 MB)."
    return 2
  fi
  # an uncompressed tar has "ustar" at byte 257 (this also refuses gzip and other compression)
  if ! cmp -s -n 5 -i 257:0 -- "$f" <(printf 'ustar'); then
    _esu_err "The update file is not a valid update bundle."
    return 2
  fi
  names=$(LC_ALL=C tar --quoting-style=escape -tf - <"$f" 2>/dev/null) || names=""
  listing=$(LC_ALL=C tar --quoting-style=escape --numeric-owner -tvf - <"$f" 2>/dev/null) || listing=""
  if [ -z "$names" ] || [ -z "$listing" ]; then
    _esu_err "The update file is not a valid update bundle."
    return 2
  fi
  mapfile -t n <<<"$names"
  # type = first char of the mode column, size = third column (owner/group are numeric)
  mapfile -t t < <(cut -c1 <<<"$listing")
  mapfile -t z < <(awk '{ print $3 }' <<<"$listing")
  if [ "${#n[@]}" -ne "${#t[@]}" ] || [ "${#n[@]}" -ne "${#z[@]}" ]; then
    _esu_err "The update file is not a valid update bundle."
    return 2
  fi
  if [ "${#n[@]}" -gt "$ESU_MAX_FILES" ]; then
    _esu_err "The update file has too many files (more than $ESU_MAX_FILES)."
    return 2
  fi
  for i in "${!n[@]}"; do
    name=${n[$i]} type=${t[$i]}
    if [ "$type" != "-" ]; then
      _esu_err "The update file has an entry that is not a plain file."
      return 2
    fi
    # tar prints control characters and other odd bytes as \-escapes: refuse every backslash
    if [[ $name == *\\* ]]; then
      _esu_err "The update file has a file with a bad name."
      return 2
    fi
    case $name in
      manifest | manifest.sig) ;;
      debs/*)
        base=${name#debs/}
        if [ "${#base}" -gt 200 ] || ! [[ $base =~ $ESU_DEB_RE ]]; then
          _esu_err "The update file has a file with a bad name."
          return 2
        fi
        ;;
      *)
        _esu_err "The update file has an unknown file."
        return 2
        ;;
    esac
    if [ -n "${seen[$name]+x}" ]; then
      _esu_err "The update file has a file more than once."
      return 2
    fi
    seen[$name]=1
    # a real member cannot be bigger than the file that holds it; this refuses sparse members
    # that would unpack to a huge file
    sz=${z[$i]}
    if ! [[ $sz =~ ^[0-9]{1,15}$ ]]; then
      _esu_err "The update file has a file that is too big."
      return 2
    fi
    total=$((total + 10#$sz))
    if [ "$total" -gt "$size" ]; then
      _esu_err "The update file has a file that is too big."
      return 2
    fi
  done
  if [ -z "${seen[manifest]+x}" ]; then
    _esu_err "The update file has no manifest."
    return 2
  fi
  return 0
}

# esu_extract <file> <empty-dir> : esu_list, then unpacks the bundle into <empty-dir> (a real,
# empty folder owned by the caller, root on a device) and checks that only the expected regular
# files came out (no links, no other folders).
esu_extract() {
  local f=${1-} dir=${2-} bad="" rel
  if [ -z "$dir" ] || [ ! -d "$dir" ] || [ -L "$dir" ] || [ ! -O "$dir" ]; then
    _esu_err "The folder for the update is missing or has the wrong owner."
    return 1
  fi
  if [ -n "$(find "$dir" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
    _esu_err "The folder for the update is not empty."
    return 1
  fi
  esu_list "$f" || return
  if ! (umask 077 && LC_ALL=C tar -xf - -C "$dir" --no-same-owner --no-same-permissions \
    --no-overwrite-dir <"$f" 2>/dev/null); then
    _esu_err "The update file could not be unpacked."
    return 2
  fi
  bad=$(find "$dir" -mindepth 1 \( \( -type d ! -path "$dir/debs" \) -o \( ! -type d ! -type f \) \
    -o \( -type f -links +1 \) \) -print -quit) || return 1
  if [ -n "$bad" ]; then
    _esu_err "The update file has unpacked something that is not allowed."
    return 2
  fi
  while IFS= read -r rel; do
    case $rel in
      manifest | manifest.sig) ;;
      debs/*) [[ ${rel#debs/} =~ $ESU_DEB_RE ]] || bad=$rel ;;
      *) bad=$rel ;;
    esac
  done < <(find "$dir" -mindepth 1 -type f -printf '%P\n')
  if [ -n "$bad" ]; then
    _esu_err "The update file has unpacked something that is not allowed."
    return 2
  fi
  return 0
}

# esu_manifest_get <dir> <KEY> : prints the value of a single-value manifest key (FORMAT, TARGET,
# VERSION, CREATED). The key must be there exactly once.
esu_manifest_get() {
  local dir=${1-} key=${2-} lines
  case $key in
    FORMAT | TARGET | VERSION | CREATED) ;;
    *)
      _esu_err "Unknown manifest key."
      return 2
      ;;
  esac
  if ! _esu_regular "$dir/manifest"; then
    _esu_err "The update has no manifest."
    return 2
  fi
  lines=$(LC_ALL=C grep -a -- "^$key=" "$dir/manifest") || lines=""
  if [ -z "$lines" ] || [ "$(printf '%s\n' "$lines" | wc -l)" -ne 1 ]; then
    _esu_err "The manifest must have $key exactly once."
    return 2
  fi
  printf '%s\n' "${lines#"$key"=}"
}

# esu_check_manifest <dir> : checks the unpacked manifest: printable ASCII lines only, known keys,
# FORMAT=1, TARGET, VERSION and CREATED exactly once and well formed, each FILE= line names an
# existing deb once, every deb has a FILE= line, and every sha256 matches.
esu_check_manifest() {
  local dir=${1-} m line key name sum p size
  local -A count=() files=()
  m="$dir/manifest"
  if ! _esu_regular "$m"; then
    _esu_err "The update has no manifest."
    return 2
  fi
  size=$(stat -c %s -- "$m") || return 1
  if [ "$size" -gt "$ESU_MANIFEST_MAX" ] || [ "$size" -eq 0 ]; then
    _esu_err "The manifest of the update has a bad size."
    return 2
  fi
  if LC_ALL=C grep -qaxv '[ -~]*' "$m"; then
    _esu_err "The manifest of the update has bad characters."
    return 2
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in
      FORMAT=* | TARGET=* | VERSION=* | CREATED=*)
        key=${line%%=*}
        count[$key]=$((${count[$key]:-0} + 1))
        ;;
      FILE=*)
        sum="" name=""
        if [[ ${line#FILE=} =~ ^([0-9a-f]{64})\ debs/([^/]+)$ ]]; then
          sum=${BASH_REMATCH[1]} name=${BASH_REMATCH[2]}
        fi
        if [ -z "$sum" ] || ! [[ $name =~ $ESU_DEB_RE ]]; then
          _esu_err "The manifest of the update has a bad FILE line."
          return 2
        fi
        if [ -n "${files[$name]+x}" ]; then
          _esu_err "The manifest of the update names a file more than once."
          return 2
        fi
        files[$name]=$sum
        ;;
      *)
        _esu_err "The manifest of the update has an unknown line."
        return 2
        ;;
    esac
  done <"$m"
  for key in FORMAT TARGET VERSION CREATED; do
    if [ "${count[$key]:-0}" -ne 1 ]; then
      _esu_err "The manifest must have $key exactly once."
      return 2
    fi
  done
  if [ "$(esu_manifest_get "$dir" FORMAT)" != "1" ]; then
    _esu_err "The update file has a format that this device does not know."
    return 2
  fi
  case $(esu_manifest_get "$dir" TARGET) in
    rpi4 | vm-arm64 | vm-amd64) ;;
    *)
      _esu_err "The manifest of the update has a bad TARGET."
      return 2
      ;;
  esac
  if ! [[ $(esu_manifest_get "$dir" VERSION) =~ ^[0-9][A-Za-z0-9.+~]{0,63}$ ]]; then
    _esu_err "The manifest of the update has a bad VERSION."
    return 2
  fi
  if ! [[ $(esu_manifest_get "$dir" CREATED) =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then
    _esu_err "The manifest of the update has a bad CREATED date."
    return 2
  fi
  for name in "${!files[@]}"; do
    p="$dir/debs/$name"
    if ! _esu_regular "$p"; then
      _esu_err "A file of the manifest is missing in the update."
      return 2
    fi
    sum=$(sha256sum -- "$p" | cut -d' ' -f1) || return 1
    if [ "$sum" != "${files[$name]}" ]; then
      _esu_err "A file of the update is damaged (wrong checksum)."
      return 2
    fi
  done
  if [ -d "$dir/debs" ]; then
    for p in "$dir"/debs/*; do
      [ -e "$p" ] || [ -L "$p" ] || continue
      if [ -z "${files[${p##*/}]+x}" ]; then
        _esu_err "The update has a file that is not in the manifest."
        return 2
      fi
    done
  fi
  return 0
}

# esu_verify_sig <dir> <signers-file>... : checks manifest.sig over manifest (SSH signature,
# namespace emustation-update) against the joined signer files (missing files are skipped,
# comment lines are allowed) and prints the principal of the key.
esu_verify_sig() {
  local dir=${1-} s joined one line principal ok=""
  local -a principals=()
  shift || true
  if ! _esu_regular "$dir/manifest" || ! _esu_regular "$dir/manifest.sig"; then
    _esu_err "This update file is not signed."
    return 2
  fi
  joined=$(mktemp) || return 1
  # shellcheck disable=SC2064  # expand the path now
  trap "rm -f -- '$joined'; trap - RETURN" RETURN
  for s in "$@"; do
    _esu_regular "$s" || continue
    { cat -- "$s" && printf '\n'; } >>"$joined" || return 1
  done
  if ! grep -qv -e '^[[:space:]]*$' -e '^[[:space:]]*#' "$joined"; then
    _esu_err "$ESU_KEYS_OFF"
    return 2
  fi
  # find-principals stops at the first matching line, and that line may not allow our namespace
  # (for example namespaces="git"). So each key line is tried alone; the first that verifies wins.
  one=$(mktemp) || return 1
  # shellcheck disable=SC2064  # expand the paths now
  trap "rm -f -- '$joined' '$one'; trap - RETURN" RETURN
  while IFS= read -r line; do
    line=${line#"${line%%[![:space:]]*}"}
    case $line in '' | '#'*) continue ;; esac
    printf '%s\n' "$line" >"$one" || return 1
    principal=$(ssh-keygen -Y find-principals -s "$dir/manifest.sig" -f "$one" 2>/dev/null) ||
      principal=""
    principal=${principal%%$'\n'*}
    [ -n "$principal" ] || continue
    principals+=("$principal")
    if ssh-keygen -Y verify -f "$one" -I "$principal" -n "$ESU_NAMESPACE" \
      -s "$dir/manifest.sig" <"$dir/manifest" >/dev/null 2>&1; then
      ok=$principal
      break
    fi
  done <"$joined"
  if [ "${#principals[@]}" -eq 0 ]; then
    _esu_err "The update file is signed with an unknown key."
    return 2
  fi
  if [ -z "$ok" ]; then
    _esu_err "The signature of the update file is not valid."
    return 2
  fi
  printf '%s\n' "$ok"
}

# esu_check_target <dir> <target> : the manifest TARGET must be <target>
esu_check_target() {
  local dir=${1-} want=${2-} t
  t=$(esu_manifest_get "$dir" TARGET) || return
  if [ -z "$want" ] || [ "$t" != "$want" ]; then
    _esu_err "This update file is for another device type."
    return 2
  fi
}

# esu_check_newer <dir> <installed-version> : the manifest VERSION must be newer than the
# installed version (dpkg --compare-versions). An empty installed version is ok.
esu_check_newer() {
  local dir=${1-} inst=${2-} v
  v=$(esu_manifest_get "$dir" VERSION) || return
  [ -n "$inst" ] || return 0
  if ! dpkg --compare-versions "$v" gt "$inst" 2>/dev/null; then
    _esu_err "This update is not newer than the installed version."
    return 2
  fi
}

# _esu_dep_names <field-value> : prints the package names of a Depends, Pre-Depends or Provides
# value, one per line: every alternative of "a | b", without versions, arch lists and :qualifiers
_esu_dep_names() {
  local s=${1-} part
  local -a parts=()
  s=${s//$'\n'/ }
  s=$(sed -E 's/\([^)]*\)//g; s/\[[^]]*\]//g; s/<[^>]*>//g' <<<"$s")
  IFS=',|' read -ra parts <<<"$s"
  for part in "${parts[@]}"; do
    part=${part//[[:space:]]/}
    part=${part%%:*}
    if [ -n "$part" ]; then printf '%s\n' "$part"; fi
  done
}

# _esu_read_debs <dir> : reads the control fields of every deb into the caller's associative
# arrays _pkg (deb -> Package), _ver (deb -> Version), _dep (deb -> Depends + Pre-Depends),
# _pre (deb -> Pre-Depends), _prov (deb -> Provides), _arch (deb -> Architecture). Two debs of one package are refused.
_esu_read_debs() {
  local dir=${1-} deb p
  local -A have=()
  for deb in "$dir"/debs/*.deb; do
    [ -e "$deb" ] || continue
    if ! p=$(dpkg-deb -f "$deb" Package 2>/dev/null) || ! [[ $p =~ $ESU_PKG_RE ]]; then
      _esu_err "A package in the update file is broken."
      return 2
    fi
    if [ -n "${have[$p]+x}" ]; then
      _esu_err "The update file has the package $p more than once."
      return 2
    fi
    have[$p]=1
    _pkg[$deb]=$p
    _ver[$deb]=$(dpkg-deb -f "$deb" Version 2>/dev/null) || return 2
    _arch[$deb]=$(dpkg-deb -f "$deb" Architecture 2>/dev/null) || return 2
    _pre[$deb]=$(dpkg-deb -f "$deb" Pre-Depends 2>/dev/null) || return 2
    _dep[$deb]="$(dpkg-deb -f "$deb" Depends 2>/dev/null), ${_pre[$deb]}" || return 2
    _prov[$deb]=$(dpkg-deb -f "$deb" Provides 2>/dev/null) || return 2
  done
}

# esu_check_content <dir> : spec 4.4 content rule. Exactly one emulationstation-system package,
# and it fits the manifest (Version = VERSION, X-Emustation-Target = TARGET, Architecture of
# TARGET); every other deb must be needed by it: its name or a name in its Provides matches an entry (any
# alternative of "a | b") in the Depends/Pre-Depends closure, walked from emulationstation-system
# through the debs in the bundle. Run it only after esu_verify_sig.
esu_check_content() {
  local dir=${1-} deb sys="" n progress
  local -A _pkg=() _ver=() _dep=() _pre=() _prov=() _arch=() wanted=() done_=()
  _esu_read_debs "$dir" || return
  for deb in "${!_pkg[@]}"; do
    [ "${_pkg[$deb]}" != "$ESU_SYSTEM_PKG" ] || sys=$deb
  done
  if [ -z "$sys" ]; then
    _esu_err "The update file has no $ESU_SYSTEM_PKG package."
    return 2
  fi
  _esu_check_system_deb "$dir" "$sys" "${_ver[$sys]}" "${_arch[$sys]}" || return 2
  done_[$sys]=1
  while IFS= read -r n; do wanted[$n]=1; done < <(_esu_dep_names "${_dep[$sys]}")
  progress=1
  while [ "$progress" -eq 1 ]; do
    progress=0
    for deb in "${!_pkg[@]}"; do
      [ -z "${done_[$deb]+x}" ] || continue
      if [ -n "${wanted[${_pkg[$deb]}]+x}" ] || _esu_any_wanted "${_prov[$deb]}"; then
        done_[$deb]=1
        progress=1
        while IFS= read -r n; do wanted[$n]=1; done < <(_esu_dep_names "${_dep[$deb]}")
      fi
    done
  done
  for deb in "${!_pkg[@]}"; do
    if [ -z "${done_[$deb]+x}" ]; then
      _esu_err "The update file has a package that is not needed: ${_pkg[$deb]}"
      return 2
    fi
  done
  return 0
}

# _esu_check_system_deb <dir> <deb> <version> <arch> : the emulationstation-system deb must fit the
# manifest: its Version is VERSION, its X-Emustation-Target is TARGET, and its Architecture is
# the one of TARGET (arm64 for rpi4 and vm-arm64, amd64 for vm-amd64). Else exit code 2.
_esu_check_system_deb() {
  local dir=$1 deb=$2 ver=$3 arch=$4 mver mtarget want xt
  mver=$(esu_manifest_get "$dir" VERSION) || return 2
  mtarget=$(esu_manifest_get "$dir" TARGET) || return 2
  case "$mtarget" in
    rpi4 | vm-arm64) want=arm64 ;;
    vm-amd64) want=amd64 ;;
    *)
      _esu_err "The manifest of the update has a bad TARGET."
      return 2
      ;;
  esac
  xt=$(dpkg-deb -f "$deb" X-Emustation-Target 2>/dev/null) || xt=""
  if [ "$ver" != "$mver" ] || [ "$xt" != "$mtarget" ] || [ "$arch" != "$want" ]; then
    _esu_err "The $ESU_SYSTEM_PKG package does not fit the update file (version, target or architecture)."
    return 2
  fi
}

# _esu_any_wanted <provides-value> : true if a name of the value is in the caller's "wanted" array
_esu_any_wanted() {
  local n
  while IFS= read -r n; do
    if [ -n "${wanted[$n]+x}" ]; then return 0; fi
  done < <(_esu_dep_names "${1-}")
  return 1
}

# _esu_visit <pkg> : prints the Pre-Depends targets of <pkg> (from the caller's arrays) and then
# the deb of <pkg>, each deb once (used by esu_install_order)
_esu_visit() {
  local p=$1 deb n t
  [ -z "${seen[$p]+x}" ] || return 0
  seen[$p]=1
  deb=${pkgdeb[$p]}
  while IFS= read -r n; do
    t=""
    if [ -n "${pkgdeb[$n]+x}" ]; then
      t=$n
    elif [ -n "${provider[$n]+x}" ]; then
      t=${provider[$n]}
    fi
    if [ -n "$t" ]; then _esu_visit "$t"; fi
  done < <(_esu_dep_names "${_pre[$deb]}" | LC_ALL=C sort -u)
  printf '%s\n' "$deb"
}

# esu_install_order <dir> : prints the debs to install, one path per line. A dependency whose
# installed version is the same or newer is skipped (never downgrade); emulationstation-system is
# always installed. Pre-Depends targets come first, the rest is sorted by package name.
esu_install_order() {
  local dir=${1-} deb p q out st iv skip n t
  local -A _pkg=() _ver=() _dep=() _pre=() _prov=() _arch=() pkgdeb=() provider=() pretarget=() seen=()
  _esu_read_debs "$dir" || return
  for deb in "${!_pkg[@]}"; do
    p=${_pkg[$deb]}
    skip=no
    if [ "$p" != "$ESU_SYSTEM_PKG" ]; then
      # query the deb's own architecture (name:all works too), so another arch is not used
      q=$p
      if [[ ${_arch[$deb]} =~ ^[a-z0-9][a-z0-9-]*$ ]]; then q="$p:${_arch[$deb]}"; fi
      # shellcheck disable=SC2016  # the ${...} fields are for dpkg-query, not for the shell
      out=$("$ESU_DPKG_QUERY_CMD" -W -f='${db:Status-Status} ${Version}\n' "$q" 2>/dev/null) || out=""
      # some dpkg versions do not match name:all: then ask for the plain name
      if [ -z "$out" ] && [ "$q" != "$p" ]; then
        # shellcheck disable=SC2016  # the ${...} fields are for dpkg-query, not for the shell
        out=$("$ESU_DPKG_QUERY_CMD" -W -f='${db:Status-Status} ${Version}\n' "$p" 2>/dev/null) || out=""
      fi
      while read -r st iv; do
        if [ "$st" = installed ] && [ -n "$iv" ] &&
          dpkg --compare-versions "$iv" ge "${_ver[$deb]}" 2>/dev/null; then
          skip=yes
        fi
      done <<<"$out"
    fi
    [ "$skip" = no ] || continue
    pkgdeb[$p]=$deb
  done
  for p in "${!pkgdeb[@]}"; do
    while IFS= read -r n; do
      [ -n "${provider[$n]+x}" ] || provider[$n]=$p
    done < <(_esu_dep_names "${_prov[${pkgdeb[$p]}]}")
  done
  for p in "${!pkgdeb[@]}"; do
    while IFS= read -r n; do
      t=""
      if [ -n "${pkgdeb[$n]+x}" ]; then
        t=$n
      elif [ -n "${provider[$n]+x}" ]; then
        t=${provider[$n]}
      fi
      if [ -n "$t" ]; then pretarget[$t]=1; fi
    done < <(_esu_dep_names "${_pre[${pkgdeb[$p]}]}")
  done
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    _esu_visit "$p"
  done < <(printf '%s\n' "${!pretarget[@]}" | LC_ALL=C sort)
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    _esu_visit "$p"
  done < <(printf '%s\n' "${!pkgdeb[@]}" | LC_ALL=C sort)
}

# esu_dpkg_install <deb>... : installs the debs with one dpkg -i call, without questions; our
# conffiles are taken from the package (--force-confdef --force-confnew), and a conffile that the
# owner deleted comes back (--force-confmiss)
esu_dpkg_install() {
  if [ "$#" -eq 0 ]; then
    _esu_err "No package to install."
    return 1
  fi
  if ! DEBIAN_FRONTEND=noninteractive "$ESU_DPKG_CMD" -i --force-confdef --force-confnew --force-confmiss "$@"; then
    _esu_err "dpkg could not install the packages."
    return 1
  fi
}

# --- Device side: shared by priv update-install and update-install ------------------------------

# esu_state_dir <dir> <uid> : makes the root-only update folder (mode 0700) when it is missing;
# refuses a symlink, a non-folder or a folder of another owner than <uid>, and sets the mode to 0700
esu_state_dir() {
  local dir=${1-} uid=${2-}
  local -a owner=()
  if [ "$uid" = 0 ]; then owner=(-o root -g root); fi
  if [ ! -e "$dir" ] && [ ! -L "$dir" ]; then
    install -d -m 0700 "${owner[@]}" -- "$dir" || return 1
  fi
  if [ -L "$dir" ] || [ ! -d "$dir" ] || [ "$(stat -c %u -- "$dir")" != "$uid" ]; then
    _esu_err "The update folder is not a plain folder of root."
    return 1
  fi
  chmod 0700 -- "$dir"
}

# esu_copy <src-dir> <name> <dest> <seconds> : copies <src-dir>/<name> to <dest> (a root-only file
# that exists). The source folder is opened with O_DIRECTORY|O_NOFOLLOW, and the file is opened
# relative to that handle with O_NOFOLLOW (a symlink, as folder or as file, is refused) and
# O_NONBLOCK (a FIFO cannot hang). The opened file must be a regular file of at most ESU_MAX_BYTES,
# and the copy stops at that size too. Time limit <seconds>. Returns 2 for a missing or not allowed
# file, 1 when the copy failed.
esu_copy() {
  local rc=0
  # shellcheck disable=SC2016  # perl code, not shell
  timeout "${4:-300}" perl -e '
    use strict; use Fcntl;
    my ($dir, $name, $dst, $max) = @ARGV;
    exit 4 if $name eq "" || $name =~ m{/};
    sysopen(my $d, $dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) or exit 4;
    my $src = "/proc/self/fd/" . fileno($d) . "/" . $name;
    sysopen(my $in, $src, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY) or exit 4;
    my @s = stat($in) or exit 3;
    exit 4 unless -f _;
    exit 4 if $s[7] > $max;
    sysopen(my $out, $dst, O_WRONLY | O_TRUNC | O_NOFOLLOW) or exit 3;
    my $total = 0;
    while (1) {
      my $n = sysread($in, my $b, 1048576);
      exit 3 unless defined $n;
      last if $n == 0;
      $total += $n;
      exit 4 if $total > $max;
      my $off = 0;
      while ($off < $n) {
        my $w = syswrite($out, $b, $n - $off, $off);
        exit 3 unless defined $w;
        $off += $w;
      }
    }
    close($out) or exit 3;
  ' "${1-}" "${2-}" "${3-}" "$ESU_MAX_BYTES" || rc=$?
  case $rc in
    0) return 0 ;;
    4) return 2 ;;
    *) return 1 ;;
  esac
}

# esu_installed : prints "<version> <target>" of the installed emulationstation-system package;
# fails when it is not installed or the fields look wrong
esu_installed() {
  local out ver target
  # shellcheck disable=SC2016  # the ${...} fields are for dpkg-query, not for the shell
  out=$("$ESU_DPKG_QUERY_CMD" -W -f='${Version}\t${X-Emustation-Target}\n' "$ESU_SYSTEM_PKG" 2>/dev/null) ||
    return 1
  IFS=$'\t' read -r ver target <<<"$out" || return 1
  [[ $ver =~ ^[0-9][A-Za-z0-9.+~:-]{0,63}$ ]] || return 1
  [[ $target =~ ^(rpi4|vm-arm64|vm-amd64)$ ]] || return 1
  printf '%s %s\n' "$ver" "$target"
}

# esu_check_bundle <file> <empty-dir> <target> <installed-version> --no-sig|<signers-file>... :
# the full check of a root-only bundle copy, in the order of the list at the top: unpack into
# <empty-dir>, manifest, signature, target, "newer" (skipped when <installed-version> is empty),
# content. The signature check is skipped only with --no-sig (for the device's own kept bundle
# current.esu in a rollback). Without a signers file the bundle is refused.
esu_check_bundle() {
  local f=${1-} dir=${2-} target=${3-} inst=${4-}
  if [ "$#" -lt 4 ]; then
    _esu_err "esu_check_bundle needs a file, a folder, a target and a version."
    return 1
  fi
  shift 4
  esu_extract "$f" "$dir" || return
  esu_check_manifest "$dir" || return
  if [ "$#" -eq 1 ] && [ "$1" = --no-sig ]; then
    :
  else
    esu_verify_sig "$dir" "$@" >/dev/null || return
  fi
  esu_check_target "$dir" "$target" || return
  esu_check_newer "$dir" "$inst" || return
  esu_check_content "$dir"
}
