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

# Workflow checks (plan 15 Task 6): scripts/check-workflows.sh on fixture workflows, and the two
# real workflows in .github/workflows/.
# shellcheck disable=SC2154  # bats sets output, status

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  CHECK="$ROOT/scripts/check-workflows.sh"
  FX="$ROOT/test/fixtures/workflows"
}

@test "check-workflows: a good workflow passes" {
  run "$CHECK" "$FX/good.yml"
  [ "$status" -eq 0 ]
}

@test "check-workflows: env interpolation of github.event next to run is fine" {
  run "$CHECK" "$FX/event-env-ok.yml"
  [ "$status" -eq 0 ]
}

@test "check-workflows: an action without a full commit SHA fails" {
  run "$CHECK" "$FX/unpinned.yml"
  [ "$status" -eq 1 ]
  [[ "$output" == *"unpinned.yml"*"actions/checkout@v4"* ]]
}

@test "check-workflows: a SHA that is too long fails" {
  run "$CHECK" "$FX/long-sha.yml"
  [ "$status" -eq 1 ]
}

@test "check-workflows: a short (7 hex) SHA fails" {
  run "$CHECK" "$FX/short-hex.yml"
  [ "$status" -eq 1 ]
}

@test "check-workflows: uses docker:// is refused" {
  run "$CHECK" "$FX/docker.yml"
  [ "$status" -eq 1 ]
  [[ "$output" == *"docker://"* ]]
}

@test "check-workflows: a local action (uses ./...) is allowed" {
  run "$CHECK" "$FX/local.yml"
  [ "$status" -eq 0 ]
}

@test "check-workflows: top-level permissions write-all is refused" {
  run "$CHECK" "$FX/write-all.yml"
  [ "$status" -eq 1 ]
  [[ "$output" == *"write-all"* ]]
}

@test "check-workflows: github.head_ref and inputs inside run are refused" {
  run "$CHECK" "$FX/head-ref.yml"
  [ "$status" -eq 1 ]
  run "$CHECK" "$FX/inputs.yml"
  [ "$status" -eq 1 ]
}

@test "check-workflows: pull_request_target fails" {
  run "$CHECK" "$FX/target.yml"
  [ "$status" -eq 1 ]
  [[ "$output" == *"pull_request_target"* ]]
}

@test "check-workflows: no top-level permissions fails (a job-level key does not count)" {
  run "$CHECK" "$FX/no-permissions.yml"
  [ "$status" -eq 1 ]
  [[ "$output" == *"permissions"* ]]
}

@test "check-workflows: github.event inside a run block fails" {
  run "$CHECK" "$FX/event-block.yml"
  [ "$status" -eq 1 ]
  [[ "$output" == *"github.event"* ]]
}

@test "check-workflows: github.event in an inline run fails" {
  run "$CHECK" "$FX/event-inline.yml"
  [ "$status" -eq 1 ]
}

@test "check-workflows: one bad file among good ones fails and names the bad file" {
  run "$CHECK" "$FX/good.yml" "$FX/unpinned.yml"
  [ "$status" -eq 1 ]
  [[ "$output" == *"unpinned.yml"* ]]
  [[ "$output" != *"good.yml"* ]]
}

@test "check-workflows: no argument checks .github/workflows and the real workflows pass" {
  [ -f "$ROOT/.github/workflows/release.yml" ]
  [ -f "$ROOT/.github/workflows/test.yml" ]
  run "$CHECK"
  [ "$status" -eq 0 ]
}

@test "test.yml runs on branch pushes and pull requests, not on tag pushes (release.yml tests tags)" {
  local f="$ROOT/.github/workflows/test.yml"
  run sed -n '/^on:/,/^[a-z]/p' "$f"
  [[ "$output" == *"pull_request:"* ]]
  [[ "$output" == *"branches: ['**']"* ]]
  [[ "$output" != *"tags"* ]]
  grep -q 'webui-v' "$ROOT/.github/workflows/release.yml"
}

@test "check-workflows: a missing file is exit 2" {
  run "$CHECK" "$FX/nope.yml"
  [ "$status" -eq 2 ]
}

@test "actionlint: both real workflows are clean (skipped when actionlint is not installed)" {
  command -v actionlint >/dev/null || skip "actionlint is not installed here; it runs in the builder container"
  cd "$ROOT"
  run actionlint .github/workflows/release.yml .github/workflows/test.yml
  [ "$status" -eq 0 ]
}

# --- scripts/check-release-tag.sh -------------------------------------------------------------

# tag_repo <tag>... : a temp git repo with one commit; each argument is a tag on HEAD
tag_repo() {
  R="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$R"
  git -C "$R" init -q
  git -C "$R" -c user.name=t -c user.email=t@t commit -q --allow-empty -m x
  local t
  for t in "$@"; do git -C "$R" tag "$t"; done
}

@test "check-release-tag tag: the strict tag on HEAD passes" {
  tag_repo webui-v1.2.3
  run "$ROOT/scripts/check-release-tag.sh" tag "$R" webui-v1.2.3
  [ "$status" -eq 0 ]
}

@test "check-release-tag tag: rc suffix, leading zero or a wrong name fails" {
  tag_repo webui-v1.2.3-rc1 webui-v01.2.3 v1.2.3
  for t in webui-v1.2.3-rc1 webui-v01.2.3 v1.2.3 ""; do
    run "$ROOT/scripts/check-release-tag.sh" tag "$R" "$t"
    [ "$status" -eq 2 ]
  done
}

@test "check-release-tag tag: a tag that is not on HEAD fails" {
  tag_repo webui-v1.2.3
  git -C "$R" -c user.name=t -c user.email=t@t commit -q --allow-empty -m y
  run "$ROOT/scripts/check-release-tag.sh" tag "$R" webui-v1.2.3
  [ "$status" -eq 2 ]
  [[ $output == *"HEAD"* ]]
}

@test "check-release-tag tag: a higher strict tag on HEAD makes the version differ -> fails" {
  tag_repo webui-v1.2.3 webui-v1.2.4
  run "$ROOT/scripts/check-release-tag.sh" tag "$R" webui-v1.2.3
  [ "$status" -eq 2 ]
  [[ $output == *"1.2.4"* ]]
}

@test "check-release-tag files: exactly the three bundles pass" {
  mkdir "$BATS_TEST_TMPDIR/out"
  for t in rpi4 vm-amd64 vm-arm64; do : >"$BATS_TEST_TMPDIR/out/emustation-$t-1.2.3.esu"; done
  run "$ROOT/scripts/check-release-tag.sh" files "$BATS_TEST_TMPDIR/out" 1.2.3
  [ "$status" -eq 0 ]
}

@test "check-release-tag files: a missing, extra or other-version bundle fails" {
  local o="$BATS_TEST_TMPDIR/out"
  mkdir "$o"
  for t in rpi4 vm-amd64 vm-arm64; do : >"$o/emustation-$t-1.2.3.esu"; done
  : >"$o/emustation-rpi4-1.2.2.esu"
  run "$ROOT/scripts/check-release-tag.sh" files "$o" 1.2.3
  [ "$status" -eq 2 ]
  rm "$o/emustation-rpi4-1.2.2.esu" "$o/emustation-vm-arm64-1.2.3.esu"
  run "$ROOT/scripts/check-release-tag.sh" files "$o" 1.2.3
  [ "$status" -eq 2 ]
}

@test "check-release-tag: bad usage is exit 2" {
  run "$ROOT/scripts/check-release-tag.sh"
  [ "$status" -eq 2 ]
}

# --- check-release-tag.sh signed / keys ------------------------------------------------------

# signed_setup : a signed bundle (key from esu-fixtures) in $T/out and a signers file in SIGNERS_FILE
signed_setup() {
  T="$BATS_TEST_TMPDIR"
  DEBS="$T/debs"
  mkdir -p "$DEBS" "$T/out"
  # shellcheck source=test/lib/esu-fixtures.sh
  . "$ROOT/test/lib/esu-fixtures.sh"
  keys
  good_esu "$T/unsigned.esu"
  sign "$T/good"
  tar_bundle "$T/good" "$T/out/emustation-rpi4-1.2.0.esu"
  export SIGNERS_FILE="$T/signers"
}

@test "check-release-tag keys: a signers file without a key line fails with the hint" {
  printf '# only a comment\n\n' >"$BATS_TEST_TMPDIR/s"
  SIGNERS_FILE="$BATS_TEST_TMPDIR/s" run "$ROOT/scripts/check-release-tag.sh" keys
  [ "$status" -eq 2 ]
  [[ $output == *"Add the public release key to package/update-signers first."* ]]
}

@test "check-release-tag signed: no key line fails" {
  signed_setup
  printf '# nothing\n' >"$T/signers"
  run "$ROOT/scripts/check-release-tag.sh" signed "$T/out"
  [ "$status" -eq 2 ]
  [[ $output == *"Add the public release key"* ]]
}

@test "check-release-tag signed: a bundle signed with an unknown key fails" {
  signed_setup
  ssh-keygen -q -t ed25519 -N '' -C other -f "$T/other"
  printf 'release@test %s\n' "$(cut -d' ' -f1,2 "$T/other.pub")" >"$T/signers"
  run "$ROOT/scripts/check-release-tag.sh" signed "$T/out"
  [ "$status" -eq 2 ]
  [[ $output == *"emustation-rpi4-1.2.0.esu"* ]]
}

@test "check-release-tag signed: an unsigned bundle fails" {
  signed_setup
  rm -f "$T/good/manifest.sig"
  tar_bundle "$T/good" "$T/out/emustation-rpi4-1.2.0.esu"
  run "$ROOT/scripts/check-release-tag.sh" signed "$T/out"
  [ "$status" -eq 2 ]
}

@test "check-release-tag signed: a good signed bundle passes" {
  signed_setup
  run "$ROOT/scripts/check-release-tag.sh" signed "$T/out"
  [ "$status" -eq 0 ]
  [[ $output == *"signature ok"* ]]
}

@test "check-release-tag signed: an empty folder fails" {
  signed_setup
  rm "$T/out"/*.esu
  run "$ROOT/scripts/check-release-tag.sh" signed "$T/out"
  [ "$status" -eq 2 ]
}

@test "release.yml: keys are checked before signing, signatures before the release, latest is set" {
  local f="$ROOT/.github/workflows/release.yml" k s v r
  k=$(grep -n 'check-release-tag.sh keys' "$f" | head -1 | cut -d: -f1)
  s=$(grep -n 'build.sh sign' "$f" | head -1 | cut -d: -f1)
  v=$(grep -n 'check-release-tag.sh signed out' "$f" | head -1 | cut -d: -f1)
  r=$(grep -n 'gh release create' "$f" | head -1 | cut -d: -f1)
  [ -n "$k" ] && [ "$k" -lt "$s" ]
  [ "$s" -lt "$v" ] && [ "$v" -lt "$r" ]
  grep -q -- '--latest=false' "$f"
}
