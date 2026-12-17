# Web UI self-update – Implementation Plan

License: AGPL-3.0-or-later, see LICENSE

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The web UI finds new `webui-vX.Y.Z` tags every 4 hours and, after a click, clones the
tag, builds a new binary on the device, swaps it in with a health check and rolls back on failure.

**Architecture:** A new Go package `internal/update` does all user-level work (tags, URL check,
git, tool download, build) inside the web service as `emulationstation`. Only the swap is root
work: `priv webui-install <version>` checks the staged file and starts a transient systemd unit
that runs the new root script `webui-install` (swap, restart, health check, rollback).

**Tech Stack:** Go 1.25 stdlib (no new modules), git, ssh-keygen, Bash 5, systemd-run, curl,
bats, html/template + htmx.

**Spec:** `docs/superpowers/specs/2026-11-02-webui-self-update-design.md`

## Global Constraints

- Simple English everywhere; AGPL header on every own source file (copy from a file of the same
  type); `scripts/check-license-headers.sh` must be clean.
- **Git read only.** No task commits. Each task ends with "owner commits".
- Only ports 11911/11944 + ping. No new listener. Sudoers does not change.
- No new Go module. `gofmt -l` empty, `go vet` and `go test -race` pass.
- Tag regex (exact): `^webui-v(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$`.
  Version regex in `priv`: the same without `webui-v`.
- Check every 4 h, first run 2 min after start. Free space ≥ 1.5 GB. Staged file ≤ 100 MB.
  Download limit 400 MB, 15 min. Build timeout 60 min. Health check 60 s. Clone 10 min,
  ls-remote 60 s.
- Paths (exact): staged binary `/var/lib/emulationstation-web/update/emulationstation-web`, work
  folders `/var/lib/emulationstation-web/update/work.XXXXXX`, state
  `/var/lib/emulationstation-web/update/check.json`, root copy
  `/var/lib/emulationstation-webui-install/new`, status `/run/emulationstation/webui-update.status`,
  signers `/etc/emulationstation-web/update-signers`, key `/home/emulationstation/.ssh/webui-update`,
  known_hosts `/home/emulationstation/.ssh/webui-update-known_hosts`.
- web.conf keys: `UPDATE_URL`, `UPDATE_SIGNERS_FILE`, `UPDATE_SSH_KEY_FILE`,
  `UPDATE_KNOWN_HOSTS_FILE` (Go default all empty). build.conf keys: `WEBUI_UPDATE_URL` (default
  `https://github.com/mkloubert/es-builder`), `WEBUI_UPDATE_SIGNERS`, `WEBUI_UPDATE_SSH_KEY`,
  `WEBUI_UPDATE_KNOWN_HOSTS`.
- Routes: `GET /healthz` (no auth, loopback only), `POST /system/webui-update/check`,
  `POST /system/webui-update/run`. (`/system/update` is apt and stays.)
- Exact UI texts: "Web UI version X.Y.Z is ready. Open System to update.", "Self-update is off.",
  "Tags are not checked for a signature.", "This takes 5 to 15 minutes. The web UI restarts at the
  end.", "The update is not signed by a trusted key.", "Web UI updated to X.Y.Z.", "The update
  failed. The old version runs again.", "Restarting…".
- Never show raw git, go or helper text in the UI. Never run the new binary as root.

## Review Focus

1. `ls-remote` lists a signed tag twice (`refs/tags/webui-v1.2.3` and `…^{}`) and has look-alikes
   (`webui-v1.2.3-rc1`, `webui-v01.2.3`, `xwebui-v9.9.9`) — only real tags count, no doubles.
   → Task 2 table rows.
2. "Update now" clicked twice, or "Check now" during a running update — the second request gets
   409 and nothing starts. → Task 4 and Task 6 tests.
3. The build fails late (out of memory, disk full, timeout) — the temp folder is gone and the
   running binary is untouched. → Task 4 test with a failing fake build at step 8.
4. A local URL whose folder is not mounted, or a repo without any `webui-v` tag — the check stores
   `unreachable`/`no-tags`, no banner, no error page. → Task 3 tests.
5. The staged file is swapped for a symlink to `/etc/shadow` between the job and `priv` — `priv`
   refuses it and the copy in the root folder is checked, not the source. → Task 5 test.

---

### Task 1: Version in the binary

**Files:** Modify `webui/cmd/emulationstation-web/main.go`, `webui/cmd/emulationstation-web/main_test.go`,
`webui/scripts/build.sh`, `builder/steps/40-provision-app.sh`; Test `test/bats/app.bats`

**Interfaces:** Produces `var version = "0.0.0"` in package `main` (set with
`-ldflags "-X main.version=<v>"`), subcommand `emulationstation-web version` (prints `<v>\n`,
exit 0), `scripts/build.sh <GOARCH> <out> [<version>]`, Bash `app_web_version <repo>` (prints
`x.y.z`).

- [ ] Step 1: Go test `TestRunVersion`: `run([]string{"version"}, …)` returns 0 and stdout
  `"0.0.0\n"`; the usage text lists `version`. bats: `app_web_version` with a temp git repo with
  tags `webui-v0.1.2`, `webui-v0.1.10`, `other-v9.0.0` on HEAD's history → `0.1.10`; no tag →
  `0.0.0`; no `.git` → `0.0.0`; a tag not reachable from HEAD is ignored.
- [ ] Step 2: run `go test ./cmd/...` and `bats -f web_version test/bats/app.bats` → FAIL.
- [ ] Step 3: implement. `build.sh`: `-ldflags "-s -w -X main.version=${3:-0.0.0}"`.
  `app_web_version`: `git -c safe.directory="$1" -C "$1" tag --merged HEAD --list 'webui-v*'`,
  keep only lines that match the tag regex, sort with `sort -t. -k1,1n -k2,2n -k3,3n` on the
  stripped version, print the last or `0.0.0`. `app_build_web` passes it as the third argument.
- [ ] Step 4: tests pass; `shellcheck -x` clean. Owner commits.

### Task 2: `internal/update` – tags, versions, URLs

**Files:** Create `webui/internal/update/version.go`, `version_test.go`, `url.go`, `url_test.go`

**Interfaces:** Produces
`type Version struct{ Major, Minor, Patch int }`, `func (v Version) String() string` (`x.y.z`),
`func (v Version) Less(o Version) bool`, `func ParseVersion(s string) (Version, bool)` (`x.y.z`),
`func ParseTag(name string) (Version, bool)`,
`func LatestTag(lsRemote string) (Version, bool)` (parses `<sha>\trefs/tags/<name>[^{}]` lines),
`type Kind int` with `KindHTTPS, KindSSH, KindLocal`,
`func CheckURL(s string) (Kind, error)`,
`func LocalPath(s string) string` (the folder for `file://` or `/abs`, else "").

- [ ] Step 1: table tests. `ParseTag`: `webui-v0.1.2` ok; `webui-v1.10.0` > `webui-v1.9.9`;
  refused: `webui-v01.2.3`, `webui-v1.2`, `webui-v1.2.3-rc1`, `webui-v1.2.3 `, `xwebui-v1.2.3`,
  `webui-v1234567.0.0`. `LatestTag`: mixed output with `^{}` lines and other refs → highest,
  none → false. `CheckURL` ok: `https://github.com/mkloubert/es-builder`,
  `https://git.example:8443/a/b.git`, `ssh://git@host:2222/a/b.git`, `git@github.com:a/b.git`,
  `file:///mnt/repo`, `/media/usb/es-builder`. Refused: `""`, `http://h/x`, `git://h/x`,
  `ext::sh -c x`, `-oProxyCommand=x`, `https://u:p@h/x`, `https://h/x?y`, `https://h/x#y`,
  `/mnt/../etc`, `relative/path`, `//h/x`, `file://h/x`, `git@h:../x`, a space, `\n`, 513 bytes.
- [ ] Step 2: `go test ./internal/update/` → FAIL.
- [ ] Step 3: implement with `regexp` and `net/url` (for https/ssh: scheme exact, `User == nil`
  for https, `RawQuery == "" && Fragment == ""`, host `^[A-Za-z0-9.-]+$`).
- [ ] Step 4: pass with `-race`; `gofmt -l` empty. Owner commits.

### Task 3: `internal/update` – git and the checker

**Files:** Create `webui/internal/update/git.go`, `git_test.go`, `checker.go`, `checker_test.go`,
`realgit_test.go`

**Interfaces:**
- Consumes: Task 2.
- Produces:
  `type Settings struct{ URL, SignersFile, SSHKeyFile, KnownHostsFile string }`,
  `type Git struct{ R priv.Runner; S Settings }` (uses the existing `priv.Runner` interface),
  `func (g Git) LsRemote(ctx context.Context) (string, error)`,
  `func (g Git) Clone(ctx context.Context, tag, dir string) error` (clone + check tag points to
  HEAD + verify when `SignersFile != ""`),
  `var ErrUnsigned = errors.New("tag not signed by a trusted key")`,
  `func gitEnv(s Settings) []string` and `func gitArgs(s Settings, sub ...string) []string`
  (exact flags from spec 3.4),
  `type State struct{ CheckedAt time.Time; Latest string; Err string }` (JSON `checked_at`,
  `latest`, `error`),
  `type Checker struct{ Git Git; File string; Current Version; Now func() time.Time }`,
  `func (c *Checker) Check(ctx context.Context) State` (saves with temp file + rename),
  `func (c *Checker) Load() State`, `func (c *Checker) Run(ctx context.Context)` (2 min, then 4 h),
  `func (s State) Newer(cur Version) (Version, bool)`.
  Error codes (exact): `unreachable`, `auth`, `no-tags`, `bad-url`.

- [ ] Step 1: unit tests with a fake runner that records name/args/env: `gitArgs` for https has
  `protocol.allow=never`, `protocol.https.allow=always`, `core.hooksPath=/dev/null` and `--`
  before the URL, and no `safe.directory`; for a local URL it has `protocol.file.allow=always` and
  `safe.directory=<path>`; `gitEnv` has `GIT_TERMINAL_PROMPT=0`, `GIT_CONFIG_NOSYSTEM=1`,
  `GIT_ASKPASS=/bin/false`, and the SSH command with `-i`/`UserKnownHostsFile` only when set;
  a local URL whose folder is missing → `unreachable` without a git call; runner error with
  "Permission denied (publickey)" → `auth`; no matching tag → `no-tags`; `State.Err` never holds
  runner text; state file written and loaded; `Newer` true only when strictly higher.
- [ ] Step 2: real git test (`t.Skip` if `git` or `ssh-keygen` is missing): bare repo in
  `t.TempDir()` with commits and tags `webui-v0.1.0` (light), `webui-v0.2.0` (SSH-signed,
  `gpg.format=ssh`, `user.signingkey`), `webui-v0.3.0` (signed with another key). Tests:
  `LsRemote` via `file://` → latest `0.3.0`; `Clone` `webui-v0.2.0` with matching
  `allowed_signers` → ok and `refs/tags/webui-v0.2.0` is a tag object; `webui-v0.3.0` →
  `ErrUnsigned`; `webui-v0.1.0` → `ErrUnsigned`; without signers file all clone; repo owned by
  the same user still gets `safe.directory` (assert via args).
- [ ] Step 3: run → FAIL. Implement. `Clone` uses `clone --depth 1 --no-recurse-submodules
  --branch <tag>` (+ `--no-local` for local), then `rev-parse <tag>^{commit}` = `rev-parse HEAD`,
  then `verify-tag` with `-c gpg.format=ssh -c gpg.ssh.allowedSignersFile=<file>`. Timeouts with
  `context.WithTimeout` (60 s / 10 min).
- [ ] Step 4: pass with `-race`. Owner commits.

### Task 4: `internal/update` – pins, download, build job

**Files:** Create `webui/internal/update/pins.go`, `pins_test.go`, `download.go`,
`download_test.go`, `job.go`, `job_test.go`

**Interfaces:**
- Consumes: Tasks 2–3; `jobs.Reporter` (`Progress(float64)`, `Logf`).
- Produces:
  `type Pins struct{ Go, GoSHA, Tailwind, TailwindSHA string }`,
  `func ParsePins(dockerfile []byte, goarch string) (Pins, error)`,
  `func ToolURLs(p Pins, goarch string) (goURL, twURL string)`,
  `type Fetcher interface{ Fetch(ctx context.Context, url, dst, sha string) error }`,
  `type HTTPFetcher struct{ Client *http.Client; Max int64 }` (sha256 check, temp + rename),
  `type Updater struct{ Git Git; Fetch Fetcher; R priv.Runner; Install func(ctx context.Context, v string) error; Statfs func(path string) (uint64, error); Base string; UIDir string; GOARCH string; mu sync.Mutex }`,
  `func (u *Updater) Busy() bool`,
  `func (u *Updater) Run(ctx context.Context, r jobs.Reporter, v Version) error`,
  `var ErrBusy`, `var ErrNoSpace`. User-facing messages come from
  `func Message(err error) string` (fixed texts, never `err.Error()`).

- [ ] Step 1: tests. `ParsePins` with the real `builder/Dockerfile` content (copy to
  `testdata/Dockerfile`) for `arm64` and `amd64`; missing `GO_SHA256_ARM64` → error; sha with 63
  chars or uppercase → error; `ARG GO_VERSION=1.26.10 # x` → error (no trailing text);
  `ToolURLs` amd64 → `https://go.dev/dl/go1.26.10.linux-amd64.tar.gz` and
  `…/releases/download/v4.3.3/tailwindcss-linux-x64`. `HTTPFetcher` with `httptest.NewTLSServer`:
  good sha → file; bad sha → error and no file; body > Max → error. `Updater.Run` with fakes:
  step order (statfs, clone, fetch×2, tar, build.sh with args `<arch> <out> <x.y.z>` and env
  `GOTOOLCHAIN=local`, `GOFLAGS=-mod=readonly -buildvcs=false -p=1`, `nice -n 10`, `<out>
  version`, move, Install); free 1 GB → `ErrNoSpace`, nothing else ran; `version` prints the wrong
  version → error, Install not called; failure at clone, fetch, build (Review Focus 3) → work
  folder removed, staged file absent, Install not called; read-only files in the work folder are
  still removed; second `Run` while one runs → `ErrBusy`; `UIDir/templates` copied to
  `webui/custom/templates`; `Message` never contains the fake error text.
- [ ] Step 2: run → FAIL. Implement. `ParsePins` accepts only lines `^ARG ([A-Z0-9_]+)=(\S+)$`.
  Progress: 0.05 clone, 0.15 verify, 0.3 tools, 0.4–0.9 build, 0.95 install.
- [ ] Step 3: pass with `-race`. Owner commits.

### Task 5: Root helper `webui-install` and the install script

**Files:** Modify `overlay/usr/local/lib/emulationstation/priv`; Create
`overlay/usr/local/lib/emulationstation/webui-install`, `test/bats/webui-install.bats`; Test
`test/bats/priv.bats`

**Interfaces:** Produces `priv webui-install <x.y.z>` (exit 0 started, 1 unit busy or start
failed, 2 bad input) and `webui-install <x.y.z>` (exit 0 ok, 1 rolled back). Test overrides, only
when not root: `PRIV_TEST_UPDATE` (instead of `/var/lib/emulationstation-web/update`),
`PRIV_TEST_INSTALL` (instead of `/var/lib/emulationstation-webui-install`), `PRIV_TEST_BIN`
(instead of `/usr/local/bin`), `PRIV_TEST_RUN` (instead of `/run/emulationstation`),
`PRIV_TEST_USER` (instead of `emulationstation`). `webui-install` also honours `PRIV_TEST_PATH`.

- [ ] Step 1: `priv.bats`: good file → `systemd-run` stub called with `--unit=emulationstation-webui-install
  --collect --no-block /usr/local/lib/emulationstation/webui-install 1.2.3`, copy present; refused
  with exit 2 and no `systemd-run` call: version `1.2`, `01.2.3`, `1.2.3;x`, empty; source missing;
  source a symlink; hardlink count 2; wrong owner (stub `stat`); 101 MB; `file` stub says "ASCII
  text"; ELF for the wrong arch; source replaced by a symlink after the copy step is skipped
  because only the copy is checked (Review Focus 5: make the source a symlink to a fake shadow
  file → exit 2, the fake file is not in the install folder); `systemctl is-active` stub says
  active → exit 1. Usage text lists `webui-install <version>`.
- [ ] Step 2: `webui-install.bats` with stubs `systemctl`, `curl`, `sleep`: curl returns
  `{"version":"1.2.3"}` → new binary in place, `.prev` is the old one, status `ok 1.2.3`, `new`
  removed; curl always fails → old binary back, status `rolled-back 1.2.3`, exit 1; curl returns
  `1.2.2` → rollback; restart order checked from the stub log.
- [ ] Step 3: run both → FAIL. Implement (fixed `PATH`, `set -euo pipefail`, no `eval`, ELF
  check with `file -b` matching `ELF 64-bit LSB` and `x86-64`/`ARM aarch64` from `uname -m`). The
  health loop: 20 × (`curl -sk --max-time 3 …/healthz`, `sleep 3`). Header comments updated.
- [ ] Step 4: `bats test/bats/priv.bats test/bats/webui-install.bats` → 0 not ok; `shellcheck -x`
  clean; `visudo -cf` test still passes. Owner commits.

### Task 6: Web service – config, `/healthz`, priv call, UI

**Files:** Modify `webui/internal/config/config.go` (+ test), `webui/internal/priv/priv.go`
(+ test), `webui/internal/web/server.go`, `webui/internal/web/handlers_system.go`,
`webui/internal/web/templates/layout.html`, `webui/internal/web/templates/system.html`,
`webui/cmd/emulationstation-web/main.go`; Create `webui/internal/web/update_test.go`

**Interfaces:**
- Consumes: Tasks 1–5.
- Produces: `Config.UpdateURL, UpdateSignersFile, UpdateSSHKeyFile, UpdateKnownHostsFile string`
  (keys from Global Constraints, loaded and saved), `func (p Priv) WebUIInstall(ctx context.Context, version string) error`
  (checks `update.ParseVersion` first), `Deps.Update *update.Updater`, `Deps.Checker *update.Checker`,
  `Deps.Version string`, `func ReadInstallStatus(runDir string) (ok bool, v string, found bool)`
  (reads and then removes `webui-update.status`; the web user may remove it because
  `/run/emulationstation` is writable).

- [ ] Step 1: tests. Config: keys round-trip, missing keys → empty, `UPDATE_URL` default empty.
  `WebUIInstall("1.2")` → error without a runner call; `"1.2.3"` → `sudo -n <helper>
  webui-install 1.2.3`. `/healthz` from `127.0.0.1:1234` and `[::1]:1234` → 200
  `{"version":"x.y.z"}` without login; from `192.0.2.1:1234` → 404; it is registered outside
  `auth.Middleware`. Banner shown only when logged in and `State.Newer`; System page shows
  version, source, last check, "Check now", "Update now" only when newer, the signer hint when
  `UpdateSignersFile == ""`, "Self-update is off." and no buttons when `UpdateURL == ""`.
  `POST /system/webui-update/run` without a newer version → 409; while `Updater.Busy()` → 409
  (Review Focus 2); ok → job submitted with kind `webui-update`. `POST …/check` while busy → 409.
  Cross-origin POST → 403 (existing protection). Status file `ok 1.2.3` → flash "Web UI updated
  to 1.2.3." once, then gone; `rolled-back 1.2.3` → "The update failed. The old version runs
  again."; junk → nothing.
- [ ] Step 2: run → FAIL. Implement. In `main.go`: build `Settings` from the config, start
  `Checker.Run` in a goroutine with the serve context only when `UpdateURL != ""`, pass
  `version`. The job page waits for `/healthz` (small addition in `static/app.js`: after the job
  ends with link `#restart`, poll `/healthz` every 2 s, then reload).
- [ ] Step 3: `go vet`, `go test -race ./...`, `gofmt -l` clean. Owner commits.

### Task 7: Build config, image, checks, docs

**Files:** Modify `build.conf.example`, `builder/lib/config.sh`, `builder/steps/40-provision-app.sh`,
`provision/common/app-30-webui.sh`, `builder/steps/50-finalize.sh`, `.gitignore`,
`test/lib/static-app.sh`, `test/bats/config.bats`, `test/bats/app.bats`, `test/bats/finalize.bats`,
`README.md`, `docs/hardware-checklist.md`, `docs/superpowers/specs/2026-10-27-emulationstation-image-design.md`;
Create `CLAUDE-new.md` (full new CLAUDE.md draft)

**Interfaces:** Consumes: Task 1 (`app_web_version`), Task 2 rules (same URL check in Bash:
`config_check_update_url <url>`). Produces `CFG_WEBUI_UPDATE_URL`, `CFG_WEBUI_UPDATE_SIGNERS`,
`CFG_WEBUI_UPDATE_SSH_KEY`, `CFG_WEBUI_UPDATE_KNOWN_HOSTS`.

- [ ] Step 1: bats. `config.bats`: default URL; empty allowed; the Task 2 good/bad URL list
  (same rows); key set without known_hosts → fail; path in `secrets/`, in `out/`, outside the
  repo, a symlink, a folder → fail. `app.bats` (`app-30-webui.sh` with `PROVISION_ROOT`):
  `web.conf` has the four keys; with files → signers 0644 root, key and known_hosts 0600
  emulationstation, `.ssh` 0700; existing other files in `.ssh` stay; without files → no files
  made. `finalize.bats`: report line `web UI version: 0.1.2, self-update: <url>` and `… off`.
- [ ] Step 2: run → FAIL. Implement. Step 40 copies the set files to `$prov/update-files/`.
  `.gitignore` gets `update-keys/`. `build.conf.example` gets the four keys with one comment line
  each.
- [ ] Step 3: static check in `test/lib/static-app.sh`: `webui-install` root 0755;
  `emulationstation-web version` prints `^[0-9]+\.[0-9]+\.[0-9]+$` (run with qemu like the other
  binary checks); `web.conf` has `UPDATE_URL=`; `.ssh` modes when key files exist.
- [ ] Step 4: docs: README section "Web UI self-update" (keys, `git tag -s webui-v0.1.2` with
  `gpg.format=ssh`, `allowed_signers` format, deploy key, local repos, time, rollback); main spec
  helper list gets `webui-install`; hardware checklist: real update on Pi 4 (time, memory, also
  1 GB model), broken tag → rollback, update from USB/NFS repo, SSH URL with deploy key;
  `CLAUDE-new.md`: new gotcha "A new web UI version must start with an old `web.conf` and must
  check that a `priv` command exists before it uses it (self-update runs new code on old
  images)" and `update` in the package list.
- [ ] Step 5: `./build.sh test` → green (or: bats 0 not ok, go vet, go test -race, gofmt, license
  check). Report what was not run (image build, VM smoke, hardware). Owner commits.
