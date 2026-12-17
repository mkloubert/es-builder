# Update install, web UI, online download and release workflow – Implementation Plan

License: AGPL-3.0-or-later, see LICENSE

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A device installs a signed update bundle from an upload, a USB stick or the GitHub
releases, checks itself and rolls back on failure; a GitHub workflow builds and signs the bundles
on every `webui-vX.Y.Z` tag. The git self-update of the web UI is removed.

**Architecture:** The web service only stages and pre-checks a bundle. `priv update-install`
copies it to a root-only folder, checks it again with `esu.sh` (plan 14) and starts the root
script `update-install` in a transient systemd unit, which installs with dpkg, runs the health
check and rolls back. The web UI shows the status file. The online check asks the GitHub releases
API and downloads to the same staging path.

**Tech Stack:** Bash 5, dpkg, ssh-keygen, systemd-run, Go 1.26 (net/http, html/template, htmx),
GitHub Actions, actionlint, bats.

**Spec:** `docs/superpowers/specs/2026-12-17-update-bundle-design.md`

**Depends on:** plan 14 done (package tree, `esu.sh`, paths, bundle build).

## Global Constraints

- All Global Constraints of plan 14 apply (paths, names, bundle format, version rule, git read
  only, simple English, license headers, shellcheck, Bash 3.2 for `build.sh`).
- Fixed paths (exact): staging `/var/lib/emulationstation-web/update/incoming.esu` (web user,
  service `StateDirectory`); root copy `/var/lib/emulationstation-system/update/new.esu`; unpack
  folder `/var/lib/emulationstation-system/update/new.d/` (fresh each time); kept bundles
  `current.esu`, `previous.esu`; status `/run/emulationstation/update.status`, written by root
  **as `emulationstation`** (`runuser -u emulationstation`, temp file + `mv -T`); unit name
  `emulationstation-update`; root script `/usr/lib/emulationstation/update-install`.
- Status lines (exact): `running <version>`, `ok <version>`, `rolled-back <version>`,
  `failed <version>`.
- `priv update-install` takes **no argument**; any argument → exit 2. Exit codes: 0 started,
  1 busy or failed to start, 2 bad bundle or bad input, 3 cannot read state.
- Health check (exact, within 120 s): package status `install ok installed`; `visudo -cf
  /etc/sudoers.d/emulationstation`; `sshd -t`; `nft -c -f /etc/emulationstation-system/nftables.conf`;
  `systemctl is-active` = `active` for `ssh` or `ssh.socket`, `nftables`, `fail2ban`,
  `emulationstation-web`; `https://127.0.0.1:11944/healthz` → 200 (`curl -fsk`).
- Online check: every 4 h, first after 2 min; `GET https://api.github.com/repos/<owner>/<repo>/releases/latest`
  with `Accept: application/vnd.github+json`, no token; asset name
  `emustation-<target>-<version>.esu`; download HTTPS only, redirects only to `github.com`,
  `api.github.com`, `objects.githubusercontent.com`, `*.githubusercontent.com`; ≤ 300 MB; 15 min.
  Never installs by itself.
- UI texts (exact): "Updates are off. This image has no update key."; "This image cannot install
  updates yet. See the README."; "The update failed. The old version runs again."; "The update
  failed. Connect with SSH and look at journalctl -u emulationstation-update."; "Could not check
  for updates."; "This update needs a newer image." Other texts: short, simple English; never raw
  helper or Go error text.
- Removed: Go package `webui/internal/update`, its handlers and templates parts, `priv
  webui-install`, root script `webui-install`, web.conf keys `UPDATE_SSH_KEY_FILE`,
  `UPDATE_KNOWN_HOSTS_FILE` (ignored when read, dropped when saved), `UPDATE_SIGNERS_FILE`
  (ignored). Kept/new web.conf key: `UPDATE_URL` (Go default `https://github.com/mkloubert/es-builder`).
- Workflow: every `uses:` pinned to a 40-char commit SHA; `permissions: contents: read` at top,
  `contents: write` only in the `release` job; signing key only in the `release` job, environment
  `release`.

## Notes from plan 14

Findings of the plan 14 review that this plan must handle:

- **CI checkout:** `actions/checkout` needs `fetch-depth: 0` (and the tags), else
  `pkg_version_base` finds no `webui-v*` tag and the version is `0.0.0`. `./build.sh bundle` must
  refuse the version `0.0.0` when `GITHUB_REF_TYPE=tag` (exit 2, clear message). Test in
  `bundle.bats`.
- **CI signing key:** the job writes the secret to `$RUNNER_TEMP/release-key` (mode 0600, outside
  the checkout; a key inside the repository is refused) and a config file
  `$RUNNER_TEMP/sign.conf` with `UPDATE_SIGNING_KEY=$RUNNER_TEMP/release-key`, then runs
  `./build.sh sign <file> --config "$RUNNER_TEMP/sign.conf"`. Both files are removed in an
  `if: always()` step.
  Ruling: a config file, not a new environment override — `--config` and the absolute key path
  already work and are tested; no new input path into `build.sh` — cost if wrong: one more temp file
  in the job.
- **Rollback:** the image's own `current.esu` is unsigned (the build makes unsigned bundles), and
  a rollback installs `current.esu`. The rollback must not check the signature again (the file
  was checked, or built into the image, before it became `current.esu`; it is root-only).
- **`update-install` unit:** no `RootDirectory=`, `PrivateMounts=` or other namespace options in
  the `systemd-run` call: the provisioning scripts detect the image chroot with
  `systemd-detect-virt --chroot`, and a namespace could make a live device look like the build.
- **Update folder:** `priv` creates `/var/lib/emulationstation-system/update/` (root, 0700) when it
  is missing. Migrated devices (installed with `dpkg -i` over SSH) do not have it.
- **Reboot for network drop-ins:** changes to the NetworkManager and resolved drop-ins take effect
  only after a reboot (no reload). When a bundle changes one of them, the System page says
  "Restart the device to finish the update."
- **Install order:** `esu_install_order` queries `name:arch`. When that finds nothing, it must
  query the plain name as a fallback (some dpkg versions do not match `name:all`), so an installed
  newer dependency is still skipped.

## Review Focus

1. **Time-of-check/time-of-use:** the web user swaps `incoming.esu` after the web check. Expected:
   root uses only its own copy and checks everything again. Test: Task 1 (`priv` with a file that
   changes between web check and priv → priv checks the copy and refuses a bad one).
2. **Status file symlink:** `/run/emulationstation/update.status` is a symlink to `/etc/shadow`.
   Expected: root never writes through it. Test: Task 2 (runuser stub + symlink → target untouched).
3. **First install without `current.esu` and a failing health check.** Expected: status
   `failed <version>`, no endless loop, SSH still works (no unit stopped). Test: Task 2.
4. **Online answer with an asset for another target or an older version, or a redirect to a
   foreign host.** Expected: no note, no download. Test: Task 5 fake server rows.
5. **New web binary on an old image** (no `update-install` in priv; legacy helper path).
   Expected: Update section shows "This image cannot install updates yet. See the README.", every
   other page works. Test: Task 3.

---

### Task 1: `priv update-install` (root copy and check)

**Files:**
- Modify: `package/usr/lib/emulationstation/priv` (header, usage, new case), `test/bats/priv.bats`.
- Create: `test/lib/esu-fixtures.sh` (helpers that build signed test bundles with a temp key; reuse
  from `esu.bats` of plan 14 if it already has them, else move them here and source in both).

**Interfaces:**
- Consumes: `esu.sh` functions (plan 14 Task 5), signers paths.
- Produces: `priv update-install`: copies `incoming.esu` with `O_NOFOLLOW` semantics (refuse a
  symlink or non-regular file; `cp --no-dereference` is not enough — open via `exec 3<` after a
  `[ -L ]`/`[ -f ]` check and `stat` of the opened fd through `/proc/self/fd/3`), ≤ 300 MB, to
  `new.esu` (0600 root); `rm -rf new.d && mkdir -m 0700 new.d`; `esu_extract`, `esu_check_manifest`,
  `esu_verify_sig` with both signer files (no key in both → exit 2 "Updates are off…"),
  `esu_check_target` (`X-Emustation-Target` of the installed package), `esu_check_newer`,
  `esu_check_content`; then `systemd-run --unit=emulationstation-update --collect --no-block
  --property=Type=oneshot /usr/lib/emulationstation/update-install`; busy unit → exit 1.
- Test overrides only when not root (`PRIV_TEST_*` pattern), including the state folder.

- [ ] **Step 1: Write failing tests:** good bundle → copy, checks, `systemd-run` argv exact; each
  bad case → exit 2 and no `systemd-run`: argument given, symlink staging file, FIFO, too big,
  bad signature, unknown key, wrong target, same version, older version, foreign package, no
  signer keys; Review Focus 1 (staging replaced after copy has no effect: the test swaps the file
  from a stub `cp`/hook and asserts priv's verdict is about the copy); busy (`systemd-run` stub
  exit 1) → exit 1.
- [ ] **Step 2:** implement. **Step 3: Run** `bats test/bats/priv.bats`, shellcheck. **Step 4:**
  owner commits.

### Task 2: Root script `update-install` (install, health check, rollback, SSH mode)

**Files:**
- Create: `package/usr/lib/emulationstation/update-install` (root:root 0755), `test/bats/update-install.bats`.
- Modify: package modes in `builder/lib/package.sh` if needed; static checks (file present 0755).

**Interfaces:**
- Consumes: `esu.sh`; the unpacked `new.d/` from Task 1.
- Produces:
  - Unit mode (`INVOCATION_ID` set, no arguments): status `running <v>`; `esu_install_order` +
    `esu_dpkg_install`; health check (Global Constraints); ok → `current.esu` → `previous.esu`,
    `new.esu` → `current.esu`, delete older, status `ok <v>`; fail → if `current.esu`: extract to a
    fresh folder, `esu_install_order` (with the old bundle, deps may be skipped) +
    `esu_dpkg_install`, health check, status `rolled-back <v>`; else or if that fails → status
    `failed <v>`; exit 0 ok, 1 rolled back or failed.
  - SSH mode: `update-install --file <bundle.esu>` (root, any shell): does Task 1's copy and checks
    itself, then the unit mode steps in the foreground, printing progress lines. When the package
    is not installed yet, the device target comes from `TARGET_KIND` in `firstboot.conf` (old or
    new path) plus `dpkg --print-architecture`: `rpi4`→`rpi4`, `vm`+`arm64`→`vm-arm64`,
    `vm`+`amd64`→`vm-amd64`; the "newer" check is skipped (nothing installed).
  - Status writes: function `status_write <line>` via `runuser -u emulationstation -- sh -c
    'printf … > tmp && mv -T tmp update.status'` in `/run/emulationstation` (test override for
    `runuser`).
  - Health check function `health_check` with injectable commands (test overrides when not root),
    polling up to 120 s, 2 s steps.

- [ ] **Step 1: Write failing tests:** install ok → dpkg argv order and flags, status lines in
  order, bundle files rotated; health fail with `current.esu` → second dpkg run with the old debs,
  `rolled-back`; health fail without `current.esu` → `failed`, no second dpkg run (Review Focus 3);
  rollback health fail → `failed`; Review Focus 2 (status symlink → not followed, target file
  unchanged); SSH mode with a bad bundle → exit 2, nothing installed; no `INVOCATION_ID` and no
  `--file` → exit 2.
- [ ] **Step 2:** implement. **Step 3: Run** the bats file, full bats, shellcheck. **Step 4:** owner
  commits.

### Task 3: Go: bundle pre-check, priv calls, remove the git self-update

**Files:**
- Create: `webui/internal/bundle/` (`bundle.go`, `bundle_test.go`): manifest parse, Debian version
  compare, limits, signature check through an injected runner (`ssh-keygen`), content rule light
  (exactly one `emulationstation-system` member name pattern; the full rule stays in root).
- Modify: `webui/internal/priv/priv.go` (`UpdateInstall(ctx) error`, `IsUsage` reuse),
  `webui/internal/config` (keys of Global Constraints), `webui/cmd/emulationstation-web` (remove
  update checker wiring, add the online checker of Task 5 later), `webui/internal/web/handlers_update.go`
  (rewrite: see Task 4), `webui/internal/legal`/About if they mention the old update.
- Delete: `webui/internal/update/`, `package/usr/lib/emulationstation/webui-install`,
  `test/bats/webui-install.bats`, the `webui-install` case in `priv` and its tests.

**Interfaces:**
- Produces (Go):
  - `bundle.Manifest{Format int; Target, Version string; Created time.Time; Files []File}`,
    `bundle.File{SHA256, Name string}`; `func Read(path string, maxSize int64) (Manifest, error)`
    (reads the tar directly, checks member rules like `esu_list`, does not extract).
  - `func CompareVersions(a, b string) int` (Debian order: epochs not used; `~` before empty;
    `+` suffix; table test against rows that `dpkg --compare-versions` gives:
    `1.3.0 < 1.3.0+own.1 < 1.3.1`, `0.10.0 > 0.9.9`, `1.0.0~rc1 < 1.0.0`).
  - `func VerifySignature(ctx, r priv.Runner, tarPath string, signerFiles []string) (principal string, err error)`
    (extracts `manifest`/`manifest.sig` to a temp dir, runs `ssh-keygen -Y find-principals` and
    `-Y verify`).
  - `type CheckResult{Manifest; Signer string; Packages []string; Size int64}`;
    `func Check(ctx, r, path, target, installed string, signerFiles []string) (CheckResult, error)`
    returning `*bundle.Problem{Msg string}` for user-facing reasons.
- Old image (Review Focus 5): `priv.HelperPath` (plan 14) picks the helper; `UpdateInstall` with
  `IsUsage` → the section text "This image cannot install updates yet. See the README."

- [ ] **Step 1: Write failing table tests** for `Read` (good; each bad tar like plan 14 Review Focus
  3), `CompareVersions` rows, `VerifySignature` with a real `ssh-keygen` in the test when
  available (skip otherwise) and with a fake runner, `Check` problems (wrong target → "This update
  is for another device."; not newer → "This version is already installed or older."; bad
  signature → "The update file is not signed by a trusted key."; too big → "The update file is too
  big.").
- [ ] **Step 2:** implement; delete the old update code; keep every other test green.
- [ ] **Step 3: Run** `cd webui && gofmt -l . && go vet ./... && go test -race -count=1 ./...`,
  bats (priv), `check-old-paths.sh`. **Step 4:** owner commits.

### Task 4: Web UI: Update section (upload, check, install, status) and USB

**Files:**
- Modify: `webui/internal/web/handlers_update.go` (rewrite), `templates/system.html` (section
  "Update"), `templates/layout.html` (note when an online update exists, Task 5),
  `handlers_usb.go` + `templates/usb.html` (`.esu` files), `webui/internal/usb` (list `*.esu` in
  the stick root, copy to staging without following symlinks, size limit), tests next to the code.

**Interfaces:**
- Routes: `GET /system` (section), `POST /system/update/upload` (multipart, field `bundle`,
  streamed to a temp file in the staging folder + rename, size limit), `POST /system/update/install`
  (calls `priv.UpdateInstall`), `POST /system/update/discard` (deletes the staged file),
  `GET /partials/update-status` (htmx polling every 2 s while `running`), `POST /usb/update`
  (field `name` = file name in the stick root, `^[^/]{1,200}\.esu$`).
- After every staging: `bundle.Check`; on a problem the staged file is deleted and the problem text
  shown; on success the section shows version, target, signer, package list, size and the button
  "Install update" (`hx-confirm`: "The device installs the update and restarts the web UI. This
  takes a few minutes.").
- Status display maps the status file to the exact texts of Global Constraints; `ok <v>` →
  "Version <v> is installed."; `running` → "The update is running …" and polling.

- [ ] **Step 1: Write failing tests:** upload good bundle → check result shown, nothing installed;
  upload with a problem → text and staged file gone; install → priv called once; old image
  (`IsUsage`) → exact text, other pages fine (Review Focus 5); no signer keys → exact "Updates are
  off…" text and no form; status rows; USB list shows `.esu` with the button; USB symlink `.esu`
  refused; CSRF covered like other POSTs.
- [ ] **Step 2:** implement. **Step 3: Run** the Go suite, gofmt/vet. **Step 4:** owner commits.

**Rulings (Task 4):**

- Ruling: the web UI decides "old image" first (`bundle.Installed` → `ErrNoPackage`, no runner, or
  the legacy helper path) and only then calls `UpdateInstall` — exit 2 means "bad bundle" and also
  "unknown command on an old image", so `IsUsage` alone cannot tell them apart — cost if wrong: an old
  image would show "not a valid update bundle" instead of the README hint.
- Ruling: the text "Restart the device to finish the update." is shown after every successful
  update (`ok <version>`) — the web UI cannot see which files a bundle changed, and the status
  file lives in `/run`, so a reboot clears it — cost if wrong: a needless hint after updates
  without network changes.

### Task 5: Online check and download (GitHub releases)

**Files:**
- Create: `webui/internal/release/` (`release.go`, `release_test.go`).
- Modify: `webui/cmd/emulationstation-web` (start the checker), `handlers_update.go` (button
  "Download update" → staging → `bundle.Check` → same flow), `layout.html` note.

**Interfaces:**
- `release.Checker{URL string; Target string; Installed func() string; Client *http.Client; Now func() time.Time}`;
  `func (c *Checker) Check(ctx) (Info, error)`; `Info{Version, AssetURL string; Size int64; CheckedAt time.Time}`;
  `func (c *Checker) Download(ctx, info Info, dst string) error` (temp file + rename, limits,
  redirect policy of Global Constraints); `func (c *Checker) Loop(ctx)` (2 min, then 4 h);
  `LastGood() (Info, time.Time, bool)`.
- Owner/repo come from `UPDATE_URL` (same rule rows as plan 14 Task 2's `config_check_update_url`;
  the Go test uses the same rows).

- [ ] **Step 1: Write failing tests** with `httptest.Server` (TLS) and an injected base URL:
  newer asset for this target → Info; same/older version → none; asset only for another target →
  none; release without assets → none; 403 rate limit → error, `LastGood` kept; redirect to a
  foreign host → refused (Review Focus 4); asset bigger than the limit → refused; download is
  written atomically; `UPDATE_URL` rows; empty URL → checker off.
- [ ] **Step 2:** implement. **Step 3: Run** the Go suite. **Step 4:** owner commits.

Rulings (Task 5):
- Ruling: after a failed check the last good answer (and the note on every page) stays, and the
  System page adds "Could not check for updates." — a rate limit or a short outage must not hide a
  known update — cost if wrong: an old note for up to one restart.
- Ruling: a file that is staged while a download runs is never replaced ("Discard the staged
  update file first.") — cost if wrong: one more click.
- Ruling: the checker and the note are off when there are no signer files — cost if wrong: none.

### Task 6: GitHub workflow (build, sign, release)

**Files:**
- Create: `.github/workflows/release.yml`, `.github/workflows/test.yml`, `scripts/check-workflows.sh`
  (every `uses:` has `@<40 hex>`; no `pull_request_target`; top-level `permissions` present),
  `test/bats/workflows.bats`.
- Modify: `builder/Dockerfile` (add `actionlint`, pinned version + sha256 like Go/Tailwind),
  `builder/run.sh` `run_tests` (run `actionlint` and `check-workflows.sh`), `package/update-signers`
  (placeholder comment: "Add the public release key here (ssh-ed25519 …).").

**Interfaces:**
- `test.yml`: on `push` and `pull_request`: job `test` runs `./build.sh test` on `ubuntu-24.04`.
- `release.yml`: on `push` tags `webui-v*.*.*` and `workflow_dispatch`:
  - job `test` (same as above);
  - job `bundle` (`needs: test`), matrix `{target: rpi4, runner: ubuntu-24.04-arm}`,
    `{vm-arm64, ubuntu-24.04-arm}`, `{vm-amd64, ubuntu-24.04}`: `./build.sh bundle ${{ matrix.target }}`
    with `UPDATE_SIGNING_KEY` empty; upload `out/emustation-*.esu` with `actions/upload-artifact`;
  - job `release` (`needs: bundle`, `environment: release`, only on tag push,
    `permissions: contents: write`): download artifacts; write the secret `UPDATE_SIGNING_KEY` to a
    0600 temp file; `./build.sh sign` each file; `gh release create <tag> --verify-tag
    out/*.esu` (`gh` is preinstalled on runners); remove the key file in an `if: always()` step.
- Owner setup (README): create the environment `release` with the owner as required reviewer,
  the secret `UPDATE_SIGNING_KEY` (private ed25519 key without passphrase), and add the public key
  to `package/update-signers`; commit the base lists.

- [ ] **Step 1: Write failing tests:** `check-workflows.sh` on fixture workflows (unpinned `uses`
  → 1; `pull_request_target` → 1; missing top-level `permissions` → 1; good → 0); `actionlint`
  clean on both real workflows (run in `./build.sh test`).
- [ ] **Step 2:** write the workflows. **Step 3: Run** `scripts/check-workflows.sh`, bats, and
  `actionlint` if available on the host. **Step 4:** owner commits.

### Task 7: Docs and final check

**Files:**
- Modify: README (section "Updates": three ways, signing, own bundles with `BUNDLE_SUFFIX` and own
  key, first install on an old image over SSH: copy the bundle, `tar -xf`, `sudo dpkg -i -G
  --force-confdef --force-confnew --force-confmiss debs/*.deb`; workflow setup; remove "Web UI self-update"),
  `docs/hardware-checklist.md` (spec section 5 items), `CLAUDE-new.md` (self-update gotcha
  replaced by the bundle; hard rule 6 without the deploy key; new paths, commands, packages
  `bundle`, `release`; workflows), spec status line.
- [ ] **Step 1:** docs. **Step 2: Run** full bats (baseline host-only `not ok` only), Go race
  suite, gofmt/vet, license check, `check-old-paths.sh`, `check-workflows.sh`, shellcheck.
- [ ] **Step 3:** report what was **not** run: `./build.sh test` in the container, image builds,
  `./build.sh bundle` with Docker, the workflow on GitHub, hardware. Owner commits.

---

## Execution record (2026-12-17)

All 7 tasks done, each with a task review (security fix rounds on Tasks 1, 2, 4, 5, 6), a
whole-plan review and one fix wave. Nothing is committed (the owner commits). Last host run
before the fix wave: bats 837 tests, only the 11 known host-only `not ok`; Go vet/race, gofmt,
strict license check, `check-old-paths.sh`, `check-workflows.sh` clean; the fix wave re-ran the
touched suites green. Verified against upstream: action SHAs (checkout v7.0.1, upload-artifact
v7.0.2, download-artifact v8.0.2), actionlint 1.7.12 sha256; Go `CompareVersions` vs
`dpkg --compare-versions` on 1500 random rows. Not run: `./build.sh test` in the container
(lintian, actionlint there), image builds, `./build.sh bundle` with Docker, the workflows on
GitHub, hardware.

Rulings made during execution (besides those in the task sections above):

- priv: busy = unit `LoadState` (not `is-active`); `flock -n`; perl `sysopen` with
  `O_DIRECTORY|O_NOFOLLOW` + `/proc/self/fd`; leftover `.new.esu.*` removed after the lock;
  `new.*` kept when `systemd-run` fails; stdout stays empty.
- update-install: rollback of `current.esu` without signature (`--no-sig`, root-only file);
  install-order plain-name fallback; the SSH mode starts the same unit (`--no-block`, lock held
  until loaded) and polls, so a dropped session does not stop the install; the result line must
  name this bundle's version; no rollback when dpkg failed, the version is unchanged, the health
  check passes and `dpkg --audit` is empty; health check capped at 120 s.
- Web UI: old image detected before `UpdateInstall`; exit 1 shows "running" only when the unit
  is loaded; staged file removed after a started install; USB copy gets its own 15 min and the
  unmount a fresh context; files over 300 MB on a stick are listed as too big; "Find update
  files" is a POST; restart hint after every ok.
- Online: last good note kept after a failed check; a file staged during a download is never
  replaced; checker off without signer keys; proxy from the environment; `UPDATE_URL` read once.
- CI: no build.conf in CI; release job only on a tag push; tag ↔ build version and exact file
  set checked; signed bundles verified against `package/update-signers`; `--latest=false` for a
  lower tag.

Open minor points (left on purpose): no test for the TERM trap path in priv; no test for an
unreadable `LoadState` in the SSH wait; one text for "unknown key" and "bad signature" in Go;
Go refuses ustar type 7; "Checking …" does not poll; test hooks are package globals; a
redundant loop block in `TestDownloadRedirect`; the rc1 workflow test row does not isolate the
regex; the `--latest` comparison does not filter non-strict tags; `SIGNERS_FILE` test override
in `check-release-tag.sh` could be limited to non-CI runs.
