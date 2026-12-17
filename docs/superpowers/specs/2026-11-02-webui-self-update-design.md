# EmuStation Builder – Self-update of the web UI – Design

License: AGPL-3.0-or-later, see LICENSE

As of: 2026-11-02 · Status: draft for approval

This spec adds to the main spec `2026-10-27-emulationstation-image-design.md` (web UI, root
helper and build config parts). Where the two disagree, this spec wins.

## 1. Goal and success criteria

The web UI can update itself from a Git repository. The owner does not need a new image for a new
web UI version.

1. `build.conf` has an optional repository URL for updates. HTTPS, SSH and local repositories
   (for example a mounted folder) work. The default is `https://github.com/mkloubert/es-builder`.
   An empty value turns the self-update off.
2. Every 4 hours the web service looks for tags of the form `webui-v<major>.<minor>.<patch>`
   (for example `webui-v0.1.2`). If the highest tag is newer than the running version, every page
   shows a short note, and the System page shows a button "Update now".
3. A click by the logged-in user starts a background job. It clones the tag into a temporary
   folder, builds a new binary on the device, swaps it in and restarts the service.
4. If the new binary does not come up, the old one is restored automatically.
5. Optional: the tag must have a valid SSH signature from a list of trusted keys.
6. No new port and no new listener. Only outgoing connections are added.

## 2. Decisions

| Topic | Decision | Reason |
|---|---|---|
| Go and Tailwind on the device | not in the image; the update job downloads them into its temp folder and deletes them after | the image stays small; a new tag can bring a newer Go version |
| Tool versions | read from `builder/Dockerfile` **of the cloned tag** (`GO_VERSION`, `GO_SHA256_*`, `TAILWIND_VERSION`, `TAILWIND_SHA256_*`), checked with sha256 | one place for the pins, same as the image build |
| Who builds | the web service as user `emulationstation`, in the `jobs` package | build code never runs as root |
| Who swaps the binary | `priv webui-install <version>`, which starts a transient systemd unit | `/usr` is read-only for the service and for `priv` (`ProtectSystem=full`, same mount namespace); a restart from inside the service would also kill `priv` |
| Check for new tags | `git ls-remote --tags` (no clone) | cheap, works for HTTPS, SSH and local |
| Version in the binary | `-ldflags "-X main.version=<x.y.z>"`; without a tag `0.0.0` | today the binary has no version |
| Signed tags | optional: if a signers file is set, `git verify-tag` must pass | protects against a changed repository; costs nothing when not used |
| SSH key | optional key and known_hosts from `build.conf`; without them `~/.ssh` of the user is used, and the owner can put a key there later | both ways the owner asked for |
| Rollback | automatic: health check after the restart, restore `.prev` on failure | the web UI is the only way to manage the device for most owners |
| Downgrade, auto-update without a click, image update | not part of this spec | YAGNI |

Ruling: a separate key `WEBUI_UPDATE_URL`, not `SOURCE_URL` — a fork may serve source and updates
from different places — cost if wrong: one extra line in `build.conf`.

Ruling: local repositories are allowed with `safe.directory` set to exactly that path — the code
from that repository is built and run as the same user anyway, so its config adds no new trust —
cost if wrong: a crafted repository config runs code as `emulationstation`. With a signers file,
git's upload-pack reads the repository before verify-tag runs, but it ignores exec-type repository
config, and hooks are off (core.hooksPath=/dev/null), so the risk stays low.

Ruling: the signers file protects against a changed repository, not against a changed device —
the web user can already change `web.conf` — cost if wrong: none beyond today's trust in the web
user.

Ruling: the Go default of `UPDATE_URL` is empty (off) — an old `web.conf` without the key must not
start to update by itself — cost if wrong: owners of old images must add the key by hand.

Ruling: the health check uses `curl -k` on `https://127.0.0.1:11944/healthz` — the server
certificate may not name 127.0.0.1, and the connection never leaves the device — cost if wrong:
none, the check only compares a version string.

## 3. Changes

### 3.1 Build config (`build.conf.example`, `builder/lib/config.sh`)

New keys, all optional:

| Key | Default | Meaning |
|---|---|---|
| `WEBUI_UPDATE_URL` | `https://github.com/mkloubert/es-builder` | repository for updates; empty = self-update off |
| `WEBUI_UPDATE_SIGNERS` | empty | path (relative to the repository root) to an `allowed_signers` file; set = tags must be signed |
| `WEBUI_UPDATE_SSH_KEY` | empty | path to a private SSH key without passphrase (a read-only deploy key) |
| `WEBUI_UPDATE_KNOWN_HOSTS` | empty | path to a `known_hosts` file for the SSH host |

- `config.sh` checks the URL with the same rules as the web service (section 3.4). A bad URL stops
  the build with a clear message.
- If `WEBUI_UPDATE_SSH_KEY` is set but `WEBUI_UPDATE_KNOWN_HOSTS` is empty, the build stops.
- The paths must be regular files inside the repository folder, not in `secrets/` and not in
  `out/`. The README suggests the folder `update-keys/`, which is added to `.gitignore`.

### 3.2 Image build

- `builder/steps/40-provision-app.sh` (`app_build_web`): the version is the highest tag
  `webui-v*` that is reachable from `HEAD` (`git -c safe.directory=/work describe --tags --match
  'webui-v*' --abbrev=0`). Without a tag or without `.git`, the version is `0.0.0`.
  `webui/scripts/build.sh` gets a third optional argument `<version>` and passes it with `-X`.
- `provision/common/app-30-webui.sh` writes into `web.conf`: `UPDATE_URL`,
  `UPDATE_SIGNERS_FILE`, `UPDATE_SSH_KEY_FILE`, `UPDATE_KNOWN_HOSTS_FILE` (empty when not set).
- Files (step 40 copies them into the provision folder, the script installs them):
  - signers → `/etc/emulationstation-web/update-signers` (root:root 0644),
  - SSH key → `/home/emulationstation/.ssh/webui-update` (emulationstation, 0600),
  - known_hosts → `/home/emulationstation/.ssh/webui-update-known_hosts` (emulationstation, 0600),
  - `.ssh/` is 0700. Existing files there are not touched.
- `50-finalize.sh`: `out/build-report.txt` gets one line "web UI version: x.y.z, self-update:
  <url or off>". The URL has no user info (`https://user:pw@…` is refused by section 3.4 anyway).

### 3.3 Binary (`cmd/emulationstation-web`)

- New subcommand `version`: prints `x.y.z` and exits 0.
- New route `GET /healthz`: answers only when the remote address is a loopback address, else 404.
  No login. Body: `{"version":"x.y.z"}`.

### 3.4 Package `internal/update` (new)

- `ParseTag(name) (Version, bool)`: only `^webui-v(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$`.
  Lines of `ls-remote` with `^{}` are folded into their tag. Compare is numeric per part.
- `CheckURL(s) (Kind, error)`: allowed forms:
  - `https://host[:port]/path` (no user info, no query, no fragment),
  - `ssh://[user@]host[:port]/path`,
  - `user@host:path` (scp form; host and user `^[A-Za-z0-9._-]+$`, path without `..`),
  - `file:///abs/path` and `/abs/path` (no `..` part, no `//`, must be a folder when used).
  Refused: anything else, for example `ext::`, `http://`, `git://`, a leading `-`, spaces,
  control characters, more than 512 bytes.
- Git always runs with: `GIT_TERMINAL_PROMPT=0`, `GIT_CONFIG_NOSYSTEM=1`, `GIT_ASKPASS=/bin/false`,
  `-c protocol.allow=never -c protocol.https.allow=always -c protocol.ssh.allow=always`
  (plus `protocol.file.allow=always` only for a local URL), `-c core.hooksPath=/dev/null`,
  `-c safe.directory=<path>` only for a local URL, and `--` before the URL.
  SSH: `GIT_SSH_COMMAND=ssh -o BatchMode=yes -o StrictHostKeyChecking=yes` plus, when set,
  `-i <key> -o IdentitiesOnly=yes -o UserKnownHostsFile=<file>`. Every git call has a timeout
  (ls-remote 60 s, clone 10 min).
- `Checker`: a ticker every 4 hours, the first run 2 minutes after the start, and on "Check now".
  It saves `{checked_at, latest, error}` to `/var/lib/emulationstation-web/update/check.json`
  (temp file + rename). Errors are short codes (`unreachable`, `auth`, `no-tags`), never raw git
  text in the UI.
- `Job` (one at a time, a lock; it uses the `jobs` package for progress):
  1. Check free space under `/var/lib/emulationstation-web` with `statfs`: at least 1.5 GB.
  2. Temp folder `/var/lib/emulationstation-web/update/work.XXXXXX` (0700).
  3. `git clone --depth 1 --no-recurse-submodules --branch webui-vX.Y.Z` (for a local URL also
     `--no-local`). Then check that the tag points to `HEAD`.
  4. If a signers file is set: `git -c gpg.format=ssh -c gpg.ssh.allowedSignersFile=<file>
     verify-tag webui-vX.Y.Z`. On failure, stop with "The update is not signed by a trusted key."
     `clone --branch <tag>` keeps the tag object in `refs/tags/`; the real-git test checks this.
     A lightweight tag (no tag object) has no signature and is refused.
  5. Read the pins from `builder/Dockerfile` of the clone: `ARG NAME=value` lines only. Version
     `^[0-9]+\.[0-9]+\.[0-9]+$` (Go) and `^v[0-9]+\.[0-9]+\.[0-9]+$` (Tailwind), sha256
     `^[0-9a-f]{64}$`. The arch comes from `runtime.GOARCH` (`amd64` → Go `amd64`, Tailwind
     `x64`; `arm64` → `arm64`, `arm64`).
  6. Download with Go `net/http` (TLS check on, 15 min timeout, size limit 400 MB) from fixed URL
     patterns only: `https://go.dev/dl/go<v>.linux-<arch>.tar.gz` and
     `https://github.com/tailwindlabs/tailwindcss/releases/download/<v>/tailwindcss-linux-<arch>`.
     Check sha256. Unpack Go with `tar -xzf --no-same-owner` into the temp folder.
  7. Copy `templates/` of `UI_DIR` into `webui/custom/templates` of the clone (same as
     `app_build_web`).
  8. Build with `webui/scripts/build.sh <arch> <out> <version>` and the env `GOTOOLCHAIN=local`,
     `GOFLAGS=-mod=readonly -buildvcs=false -p=1`, `GOPATH`, `GOCACHE`, `GOMODCACHE` in the temp
     folder, `TAILWINDCSS=<downloaded file>`, under `nice -n 10`. Timeout 60 min.
  9. Run `<out> version` as the service user. It must print `X.Y.Z`.
  10. Move `<out>` to `/var/lib/emulationstation-web/update/emulationstation-web` (0755).
  11. Call `priv webui-install X.Y.Z`. The job ends with "Restarting…". The page waits for
      `/healthz` and then reloads.
  12. Always: remove the temp folder (`chmod -R u+w` first, the module cache is read-only).
- The job never shows raw tool output in the UI. The last 200 lines of build output go to the
  journal.

### 3.5 Root helper (`priv`) and install script

New `priv` command `webui-install <version>`:

- `<version>` must match `^(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$`, else
  exit 2.
- Source: the fixed path `/var/lib/emulationstation-web/update/emulationstation-web`. It must be a
  regular file (not a symlink), owned by `emulationstation`, with one link, at most 100 MB, else
  exit 2.
- It copies the file with `cp --no-dereference` to `/var/lib/emulationstation-webui-install/new`
  (folder root:root 0700) and checks the **copy** again: regular file, ELF for the own arch
  (`file -b`). Else exit 2.
- It starts `systemd-run --unit=emulationstation-webui-install --collect --no-block
  /usr/local/lib/emulationstation/webui-install <version>`. If that unit is already running, exit 1.
  Exit 0 after the start.
- Test overrides as for the other commands (only when not root).

New root script `overlay/usr/local/lib/emulationstation/webui-install` (not in sudoers, only run by
systemd):

1. `install -o root -g root -m 0755 new /usr/local/bin/emulationstation-web.new`.
2. `ln -f` the current binary to `emulationstation-web.prev`, then `mv -f …web.new …web`
   (rename, so the running file is never written).
3. `systemctl restart emulationstation-web.service`.
4. Up to 60 s: `curl -sk --max-time 3 https://127.0.0.1:11944/healthz`. The version must be
   `<version>`.
5. Success: write `ok <version>` to `/run/emulationstation/webui-update.status`. Failure: `mv -f
   .prev` back, restart, write `rolled-back <version>`.
6. Remove `new`. Log every step to the journal.

Sudoers does not change.

### 3.6 Web UI

- New `web.conf` keys with Go defaults (all empty) in `internal/config`, written back by the save
  code.
- Banner (in the layout, only when logged in and an update is known): "Web UI version X.Y.Z is
  ready. Open System to update."
- System page, new section "Web UI update":
  - "Version: <running>. Source: <URL>. Last check: <time>."
  - "Check now" (`POST /system/webui-update/check`).
  - "Update now" (`POST /system/webui-update/run`, only when newer), with the hint "This takes 5 to 15
    minutes. The web UI restarts at the end."
  - Without a signers file: "Tags are not checked for a signature."
  - Progress with the same SSE view as other jobs.
  - When `UPDATE_URL` is empty: "Self-update is off." and no buttons.
- After the restart the service reads `/run/emulationstation/webui-update.status` once and shows
  "Web UI updated to X.Y.Z." or "The update failed. The old version runs again."
- Both POST routes need the login and the CSRF check like the other System actions.

## 4. Tests

- Go, table tests:
  - `ParseTag`, ordering (`1.10.0 > 1.9.9`), bad tags, `^{}` lines.
  - `CheckURL`: every allowed form, and `ext::`, `http://`, `-oProxyCommand`, user info, `..`,
    spaces, control characters, too long.
  - Dockerfile pin parser: good file, missing pin, bad sha, extra spaces.
  - `Job` with fake runner, fake downloader and fake `statfs`: every step, cleanup after each
    failure, lock, too little space, wrong version from `version`.
  - Checker: state file, error codes, no raw git text.
  - `/healthz`: loopback ok, other addresses 404.
  - Handlers: banner, buttons, "off" text, status after the restart, CSRF.
- Go with real git (skipped if `git` or `ssh-keygen` is missing): a local bare repository with
  tags; `ls-remote` + clone via `file://`; a tag signed with `ssh-keygen` and a matching
  `allowed_signers` → ok; a wrong key and an unsigned tag → refused.
- bats `priv.bats` (stubs for `systemd-run`, `file`, `id`, `stat`): `webui-install` with a good
  file, a symlink, a hardlink (2 links), the wrong owner, too big, not ELF, a bad version, a busy
  unit.
- bats `webui-install.bats` (stubs for `systemctl`, `curl`, `install`): success, health check
  timeout → rollback, wrong version → rollback.
- bats `app-30-webui.bats`: new `web.conf` keys; key files and modes; SSH key without known_hosts
  stops the build. `config.bats`: URL check and path rules.
- Static (`test/lib/static-app.sh`): `webui-install` exists (root, 0755); `emulationstation-web
  version` prints a version; `.ssh/` modes when key files are set; `web.conf` has `UPDATE_URL`.
- `docs/hardware-checklist.md`: a real update on a Pi 4 (note the time and memory, also on a 1 GB
  model); a broken tag (binary exits at once) → rollback; an update from a USB stick or NFS repo;
  an SSH URL with a deploy key.

## 5. Docs

- `README.md`: section "Web UI self-update": the keys, how to make a tag (`git tag -s
  webui-v0.1.2` with `gpg.format=ssh`), `allowed_signers`, SSH deploy key, local repositories, the
  time it takes, and what the rollback does.
- `build.conf.example`: the four keys with short comments.
- `THIRD-PARTY-NOTICES`: no change. Go and Tailwind are only used to build, they are not embedded.
  Go's standard library is already in the binary today.
- Main spec: the helper command list gets `webui-install`.

## 6. Risks

- A build on a Pi 4 with 1 GB RAM can be slow or run out of memory. `-p=1` and `nice` help; the
  hardware checklist measures it. If it fails, the old binary keeps running.
- go.dev or GitHub may be down. The job stops with a clear message; nothing is changed.
- A new tag that needs new `web.conf` keys or a new `priv` command will not work with an old image.
  New web UI versions must start with the old `web.conf` and must check if a `priv` command exists.
  This rule goes into CLAUDE.md as a new gotcha (draft in `CLAUDE-new.md`).
- During the restart the web UI is gone for a few seconds.
