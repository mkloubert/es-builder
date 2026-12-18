# CLAUDE.md — EmuStation Builder

Bash builder that makes ready-to-boot EmulationStation images (Debian 12 "bookworm" + RetroPie +
EpicNoir theme) for the **Raspberry Pi 4** and for **UEFI VMs (amd64/arm64)**. Each image contains a
Go web UI (`webui/`) on HTTPS port 11944 to manage ROMs, BIOS files, controllers and the system.
Our system files (web UI, root helpers, units, `/etc` configs) are one Debian package,
`emulationstation-system`, shipped in an update bundle (`.esu`); every image build installs it from
that bundle (spec `2026-12-17-update-bundle-design.md`). `README.md` is the user guide. The specs in `docs/superpowers/specs/` are the binding design.

## Hard rules (always)

1. **Git: read only.** Never run a git command that writes (`add`, `commit`, `stash`, `checkout`,
   `reset`, `restore`, `rebase`, `merge`, `tag`, `push`, `clean`, `rm`, `mv`, `worktree add`, …).
   Read-only commands like `status`, `diff`, `log` and `show` are allowed. The owner commits.
2. **Language.** Code, comments, log lines, UI texts and docs are written in **simple English**:
   short sentences and common words. Talk to the owner in German.
3. **License header.** Every own source file starts with the AGPL-3.0-or-later header. Copy it
   from an existing file of the same type, e.g. `build.sh`, a `.go` or an `.html` file. Do not change
   the text, and keep the two spaces in `Copyright (C) 2026  Marcel Joachim Kloubert`.
   `scripts/check-license-headers.sh` decides which files need the header. Markdown, JSON,
   go.mod/go.sum, `app.css`, fixtures and testdata do not.
4. **Ports.** Only TCP 11911 (SSH) and 11944 (web UI, HTTPS only) may be open, plus ping. Do not
   add ports, listeners or services that are reachable from outside. Exception: DHCP (UDP 67) and
   DNS (53, only for 10.42.0.0/24) on `wlan0` for the hotspot (spec 2026-12-17-wifi-hotspot-design.md).
5. **Names.** The user, home, units and paths use `emulationstation`. Never use "emulatorstation".
   The product name is "EmuStation Builder", and `SOURCE_URL` defaults to
   `https://github.com/mkloubert/es-builder`.
6. **Secrets.** Never write passwords into an image as plain text. The one exception is the
   ScreenScraper password, which is stored in `web.conf` (mode 0600) by design. The web password is
   stored only as a hash (`WEB_PASSWORD_HASH`). `builder/lib/webconf.sh` makes the build fail if the
   plain web password appears in `web.conf`. Never put `secrets/` (the CA key), the bundle signing
   key (`UPDATE_SIGNING_KEY`, kept outside the repository and never put into a container) or any
   other private key into an image or a package. The package never holds device data (passwords,
   keys, TLS files, Wi-Fi profiles, `web.conf` values, `signers/device`).
7. **Spec first.** For new features or changes to behaviour, change or add a spec in
   `docs/superpowers/specs/` first, then a plan in `docs/superpowers/plans/`. If the code and the
   spec disagree, the spec wins, unless the owner decides otherwise.
8. **Third-party licenses (AGPL compatibility).** Before you add outside code, a font, an icon,
   an image or another asset, check its license. Allowed: permissive licenses (MIT, BSD, ISC,
   0BSD, Apache-2.0), OFL-1.1 for fonts, and GPL-3/AGPL-3 code. Not allowed in our code or the web
   binary: non-commercial (NC), no-derivatives (ND), or unclear or missing licenses. EpicNoir
   (CC BY-NC-SA) is only an aggregate in the image, so never copy its files, images or fonts into
   our code. Everything embedded must be listed with its full license text in
   `THIRD-PARTY-NOTICES` and shown on the web UI page "About & licenses". Keep vendor files
   unchanged. Fonts are not subset, so OFL Reserved Font Names cause no trouble. Assets are always
   embedded and never loaded from the internet. The AGPL legal notices (copyright, no warranty,
   license link, and the source link per section 13) must be reachable from every web UI page.

## Commands

```bash
cp build.conf.example build.conf   # once; set USER_PASSWORD (required)
./build.sh test                    # shellcheck + license headers + bats + go vet + go test -race (in the container)
./build.sh rpi4                    # also: vm-amd64 | vm-arm64 | all | cert
./build.sh rpi4 --rebuild-base     # ignore the cached base layer
./build.sh vm-amd64 --base-only    # build only the base layer
./build.sh bundle rpi4             # only the update bundle out/emustation-<target>-<version>.esu
./build.sh sign out/emustation-rpi4-<version>.esu   # sign a bundle on the host (UPDATE_SIGNING_KEY)

# Static checks of a finished image (read only)
test/rpi4-static.sh --stage app out/emulationstation-rpi4-<date>.img.xz
test/vm-static.sh  --stage app out/emulationstation-vm-amd64-<date>.qcow2

# VM smoke test (QEMU on the host)
./build.sh vm-amd64 --config test/fixtures/build.conf.smoke
test/vm-smoke.sh out/emulationstation-vm-amd64-<date>.qcow2
```

Quick checks on the host, if the tools are installed:

```bash
bats test/bats                                   # or a single file: bats test/bats/priv.bats
(cd webui && go vet ./... && go test -race -count=1 ./...)
gofmt -l webui                                   # must print nothing
scripts/check-license-headers.sh                 # prints files without the full header
scripts/check-old-paths.sh                       # prints files that still name /usr/local paths
```

`./build.sh test` is the reference. Tests that pass only on the host are not enough.

### Claude's work container (no Docker)

Claude Code runs inside a Docker container (Debian 12, arm64, user `node`, no root, no `sudo`).
So Docker, `./build.sh` and image builds do not work there. Claude may change `CLAUDE.md` and may
install other tools it needs in this container, but only in the user's own folders
(`~/.local`, the scratchpad), never system-wide, and with the versions and sha256 sums that
`builder/Dockerfile` pins. Git stays read only (hard rule 1).

- **Resources first:** at the start of bigger work, check what the container has:
  `nproc`, `cat /sys/fs/cgroup/cpu.max /sys/fs/cgroup/memory.max` (the real limits; `nproc`
  and `free` show the host), `free -h`, `df -h /workspace /tmp ~`. Use it: run independent
  steps in parallel, set `go test -p`/`GOMAXPROCS` and the number of parallel agents or browser
  pages to the CPU limit, and keep big temp data off `/tmp` when it is small. The resources
  change between sessions and are not guaranteed: check them again each session and never rely
  on numbers from an earlier run.

- **Go and Tailwind:** download `go<GO_VERSION>.linux-arm64.tar.gz` and
  `tailwindcss-linux-arm64` (`TAILWIND_VERSION`), check the sha256 from `builder/Dockerfile`,
  unpack Go to `~/.local/opt/go`, and put `go` and `tailwindcss` into `~/.local/bin` (add it to
  `PATH`). `~/.cache/go-build` is not writable: set `GOCACHE`, `GOPATH` and `GOMODCACHE` to
  folders you own.
- **bats and shellcheck:** the same Debian packages as the builder image. `builder/Dockerfile`
  starts `FROM debian:trixie`, so take them from trixie (now `bats` 1.11.1, `shellcheck`
  0.10.0; the CI log of `./build.sh test` shows the versions). Take `Filename:` and `SHA256:`
  from `https://deb.debian.org/debian/dists/trixie/main/binary-arm64/Packages.xz`, check the
  sha256, `dpkg-deb -x` to `~/.local/opt/<name>` and link `usr/bin/<name>` into `~/.local/bin`.
  If the Dockerfile moves to another Debian release, update them. Tests that need root tools of the builder image
  (`visudo`, `lintian`, `dpkg-deb` as root, …) can still fail here; `./build.sh test` decides.
- **Browser:** `npx playwright install chromium` works, but Chromium lacks system libraries.
  `apt-get download` fails (no apt lists, no root). Fetch the index of the work container's own
  release (Debian 12: `https://deb.debian.org/debian/dists/bookworm/main/binary-arm64/Packages.xz`), find each
  package's `Filename:`, download the `.deb` and unpack it with `dpkg-deb -x` into
  `~/.local/chromelibs`. Needed: libnspr4 libnss3 libatk1.0-0 libatk-bridge2.0-0 libatspi2.0-0
  libdbus-1-3 libxcomposite1 libxdamage1 libxfixes3 libxrandr2 libxi6 libgbm1 libxkbcommon0
  libasound2 libwayland-server0 libdrm2 libxshmfence1 libcups2 libavahi-client3
  libavahi-common3. Then run with
  `LD_LIBRARY_PATH=~/.local/chromelibs/lib/aarch64-linux-gnu:~/.local/chromelibs/usr/lib/aarch64-linux-gnu`
  and check with `ldd <chrome> | grep 'not found'`. The Playwright MCP tools want
  `/opt/google/chrome/chrome` and do not work. Use the `playwright` npm package from a script
  in the scratchpad instead (`httpCredentials`, `ignoreHTTPSErrors: true`).
- **Web UI dev server:** never change the repo for this. Copy `webui/` to the scratchpad, point
  `runDir` and `stateDir` in the copy of `internal/config/config.go` at scratch folders, run
  `tailwindcss` and `go build`, and make a self-signed cert with `openssl`. Write a `web.conf`
  with `LISTEN=127.0.0.1:11944`, `TLS_CERT`, `TLS_KEY`, `HOME_DIR=<scratch home with sample
  roms>`, `ES_SYSTEMS_CFG=/workspace/test/fixtures/es_systems/es_systems.cfg` and an empty
  `UPDATE_URL`. Set the login with
  `printf 'admin\n' | esweb credentials --config web.conf --user admin --password-stdin`, then
  `esweb serve --config web.conf` in the background. There is no D-Bus and no `priv` helper, so
  Bluetooth and root actions show their error states.

## Architecture

```
build.sh                  host entry (Linux/macOS, **Bash 3.2 compatible**): config, Docker, binfmt
builder/Dockerfile        builder container (pins GO_VERSION, TAILWIND_VERSION + sha256)
builder/run.sh            container entry (Bash 5): runs the steps, lock, signals, tests
builder/steps/NN-*.sh     10-fetch → 20-prepare-image → 30-provision-base → 40-provision-app → 50-finalize; cert.sh
builder/lib/*.sh          shared functions (config, cache, chroot, image, tls, webconf, log, package, bundle)
builder/bundle-*.sh       bundle dependencies (Debian 12 container) and install into the chroot
builder/bundle-images.txt pinned container images of `./build.sh bundle` (debian:bookworm digest, Raspberry Pi key sha256)
builder/host/detect.sh    host OS/arch detection
provision/common/         scripts that run in the chroot: base-NN-*.sh (base layer), app-NN-*.sh (image-only device data)
provision/{rpi4,vm}/      per-target base scripts + modules.list (RetroPie modules)
package/                  the package tree: DEBIAN/ (control.in, preinst, postinst, prerm, postrm), etc/, lib/systemd/system/, usr/
package/usr/lib/emulationstation/priv   the only root helper of the web UI (sudo NOPASSWD); installed as /usr/lib/emulationstation/priv
package/usr/lib/emulationstation/provision/   generic provisioning, run by postinst (run.sh, lib.sh, NN-*.sh, migrate.sh)
package/usr/lib/emulationstation/esu.sh   checks and installs bundles (also used by step 40)
package/base-packages/<target>.list   packages of the base layer (dpkg status stanzas, sorted; for ./build.sh bundle)
package/update-signers    release signers, installed as /etc/emulationstation-system/signers/release
overlay/boot-template/    the only overlay left: emulationstation.txt.example for the boot partition
controllers/templates/    ES input templates; controllers/custom/ = owner's own exports (not checked)
webui/                    Go module "emulationstation/webui"; cmd/emulationstation-web + internal/*
test/bats/, test/fixtures/, test/lib/   bats tests + stubs/fixtures; *-static.sh / vm-smoke.sh image tests
docs/hardware-checklist.md   checks that only real hardware can show
out/, secrets/            build output and CA key (git-ignored, written on the host)
```

### Two-layer cache (important when you add provisioning)

- **Base layer** (slow, hours): the RetroPie build. Its cache key covers
  `provision/common/base-*.sh`, `provision/<kind>/base-*.sh`, `provision/<kind>/modules.list`,
  `builder/steps/30-provision-base.sh`, the image checksum, `RETROPIE_SETUP_REF`, `XPADNEO_REF` and
  the target (`builder/lib/cache.sh: cache_key`).
- **App layer** (fast): the bundle (package + dependencies) is installed, then the image-only
  `app-*.sh` scripts write the device data. Both run again on every build.
- **Rule:** a new Debian package goes into `pkg_depends` in `builder/lib/package.sh` (the package's
  `Depends`, shipped in the bundle), and a new file or setting goes into `package/` or a
  `package/.../provision/NN-*.sh` script, unless it is device data (then an image-only `app-*.sh`) or
  truly belongs in the base layer. Image-only `app-*.sh` scripts install no packages (exceptions:
  `app-05` installs `locales`, `app-10` purges the listening services). Any change to a base file
  invalidates the cache and costs hours.

### Web UI (`webui/`)

- One static binary (`CGO_ENABLED=0`). Templates and static files are embedded
  (`internal/web/render.go`, `//go:embed static templates`). Server-side HTML, Tailwind CSS and a
  small `static/app.js`. No npm and no build step for JS; only the vendored htmx and Alpine.
- `internal/web/static/app.css` is **generated and git-ignored**:
  `tailwindcss -i assets/input.css -o internal/web/static/app.css --minify`
  (see `webui/scripts/build.sh`). It must exist before `go build` or `go test`; a fresh checkout
  (CI) has none, so `./build.sh test` runs Go on a temp copy that gets it first (`run_go`).
- Packages: `auth` (Basic Auth + ban after 5 failures), `config` (web.conf), `web` (handlers, SSE,
  gzip), `jobs` (background jobs with progress), `bundle` (check of an `.esu` bundle, staging
  paths, status file), `release` (online check of the GitHub releases, download), `roms` (staging/commit of uploads), `usb` (stick
  import), `gamelist`, `names` (name cleaning), `systems` (es_systems.cfg), `scrape` (Skyscraper),
  `bios`, `controllers`, `bluetooth` (D-Bus), `es` (start/stop ES), `network` (Wi-Fi/hotspot
  settings), `priv` (calls the root helper), `sysinfo`.
- Dependencies: only `golang.org/x/crypto` and `github.com/godbus/dbus/v5`. Add new modules only
  when there is a strong reason.
- The binary is `/usr/bin/emulationstation-web` (was `/usr/local/bin`; the Go code keeps a fallback to
  the old helper path for old images).
- Config: `/etc/emulationstation-web/web.conf` (KEY=VALUE, mode 0600, owned by `emulationstation`).
  A new key needs a Go default in `internal/config`, must be written back by the save code, and
  must be documented in the README.
- The service runs as `emulationstation` with `ProtectSystem=full`, which gives it its own mount
  namespace. USB mounts at `/run/emulationstation-usb` are visible only to the service.

### Root helper (`priv`)

- It is the only way the web UI does root work: `sudo /usr/lib/emulationstation/priv <cmd>`.
  The commands are `reboot`, `poweroff`, `apt-update`, `apt-upgrade`, `journal`, `usb-list`,
  `usb-mount`, `usb-umount`, `wifi-show`, `wifi-set`, and others (see the `case` in the file).
- Treat every argument as hostile. Check it with strict regexes, check it again inside the helper
  (never trust the caller), and use no `eval`. Never follow symlinks in paths the web user can
  change.
- Root scripts in `/usr/lib/emulationstation/` that the web UI never runs: `update-install` and
  `wifi-apply`. They are not in sudoers and run only from systemd. `priv update-install` (no
  argument, any argument is exit 2) copies the staged bundle to a root-only folder, checks it again
  with `esu.sh` and starts `update-install` with `systemd-run` as the transient unit
  `emulationstation-update`. `priv wifi-set` starts `wifi-apply` the same way. Over SSH root can
  run `update-install --file <bundle.esu>` (it starts the same unit and waits).
- Exit codes: 0 ok, 1 action failed (for `update-install`: busy or could not start), 2 bad input or
  not allowed (for `update-install`: bad bundle), 3 could not read state (e.g. the device list).
- **Root code and folders of the web user (spec 4.3 rule 5).** On a live device root never writes,
  removes, chmods or chowns inside a folder the web user owns (`/etc/emulationstation-web`,
  `/home/emulationstation`, `/opt/retropie/configs/all`, `/run/emulationstation`,
  `/var/lib/emulationstation-web`). Such work runs as the web user (`runuser -u emulationstation`,
  in the package scripts `pv_as_user`, `pv_user_write`, `pv_user_read`, `pv_user_chmod`). Root
  `chown` to the web user happens only in the image chroot. Live or chroot is decided fail-closed
  (`pv_live`). Data from such a folder that root trusts must be proven root-made (see `migrate.sh`).
- A new command needs bats tests in `test/bats/priv.bats` with stubs. Do not change sudoers (the
  helper is already allowed). `visudo -cf` runs in the tests.

## Conventions

- **Bash:** `set -euo pipefail`. The code must be clean under `shellcheck -x`, with
  `.shellcheckrc` enabling `external-sources` and `source-path=SCRIPTDIR`. Add
  `# shellcheck source=...` above every `.`/`source`. Put a usage comment above each function, like
  `# name <args> : what it does`. Log with `log_info`/`log_warn`/`log_error`/`die <msg> <code>` from
  `builder/lib/log.sh`.
- **`build.sh` and `builder/host/*` run on macOS Bash 3.2.** Do not use associative arrays,
  `mapfile`, `${var,,}` or `declare -n` there. Inside the container (`builder/`, `provision/`)
  Bash 5 is fine.
- **Provisioning scripts** must be idempotent, use `PROVISION_ROOT`/`BUILD_ENV`/… overrides so
  bats can test them without a chroot, and never ask for input (stdin is `/dev/null`).
- **Package scripts** (`package/DEBIAN/*`, `package/usr/lib/emulationstation/provision/*`) run as
  root on live devices and in the image chroot. `postinst` never writes device data, never calls
  `apt-get`, is idempotent and fails on any error. Test overrides are honoured only when not run
  as root: `CHOWN`, `RUNUSER`, `PV_TEST_*`, `PV_DETECT_VIRT`, `PV_SYSTEMD_DIR` (the provisioning
  scripts), `PROVISION_RUN` and `PROVISION_MIGRATE` (`postinst`) and `PKG_TEST_*`
  (`preinst`/`postrm`); `postinst` also removes them from the environment of the scripts it
  starts. Two are read even as root: `PROVISION_ROOT` (`postinst` always starts the scripts with
  `PROVISION_ROOT=`, empty) and `PV_CHROOT` (for a run by hand in a chroot; `postinst` removes
  it). So a value from outside never counts when dpkg runs the scripts. Old paths (`/usr/local/...`) may only appear in the files
  allowed by `scripts/check-old-paths.sh`. A conffile that a later version drops or renames needs
  `dpkg-maintscript-helper rm_conffile`/`mv_conffile` (see the comment in `postinst`).
- **Go:** gofmt, `go vet`, table tests. Tests use temp folders and injected functions or
  interfaces instead of real system calls, e.g. `statfs`, the priv runner, `listROMs`, `openZip`.
  Write files with a temp file + rename. Never follow symlinks from user data (uploads, USB stick).
- **UI texts:** simple English, short. Errors tell the user what to do, and never show raw helper
  or Go error text.
- **Rulings.** When a design question comes up during work, decide it, write it down as
  `Ruling: <what> — <why> — <cost if wrong>` (in the spec or the plan), and keep going.

## Tests

- Every change needs tests. Bash goes in `test/bats/*.bats` with stubs in a temp `PATH` and
  fixtures in `test/fixtures/`, for example the lsblk JSON in `test/fixtures/lsblk/`. Go tests go
  next to the code.
- A change to what the image contains also needs a check in `test/lib/static-app.sh` /
  `test/rpi4-static.sh` / `test/vm-static.sh`, and something only hardware can show needs an entry
  in `docs/hardware-checklist.md`.
- "Done" means `./build.sh test` is green, or at least bats has 0 `not ok`, `go vet` and
  `go test -race` pass, `gofmt -l` is empty, and the license check is clean. Say clearly what was
  **not** run, such as a real image build or hardware.

## Gotchas

- A RetroPie module that fails to build or install is skipped and listed in
  `out/build-report.txt`. Do not "fix" this by hiding the failure.
- `50-finalize.sh` copies the in-image report lines
  (`/var/lib/emulationstation-system/build-report.txt`) into `out/build-report.txt`. A new report
  line in the image must use that path to reach the owner.
- Device state lives in `/var/lib/emulationstation-system/` (`firstboot.conf`, `build-report.txt`,
  `update/current.esu`); `/usr` holds only package files.
- The firewall is `/etc/emulationstation-system/nftables.conf` (a conffile). A drop-in for
  `nftables.service` loads it; `/etc/nftables.conf` belongs to the `nftables` package.
- Update bundle (spec `2026-12-17-update-bundle-design.md`): `build.conf` keys `UPDATE_URL` (only
  `https://github.com/<owner>/<repo>` or empty), `UPDATE_SIGNERS` (device signers, installed as
  `/etc/emulationstation-system/signers/device`), `UPDATE_SIGNING_KEY` (host only), `BUNDLE_SUFFIX`
  (version `X.Y.Z+<suffix>`). The version comes from the highest `webui-vX.Y.Z` tag. After a full
  build, copy `out/base-packages-<target>.list` to `package/base-packages/` (the owner commits it).
- Old images (before the package) are moved on the first install: `preinst` keeps the old `/etc`
  files as `*.pre-package` (`postrm abort-install` puts them back), and `migrate.sh` moves units,
  device files and the old signers file and removes the old `/usr/local` files and the deploy key.
- The builder container writes as root into the bind mounts. `owner_fix` in `builder/run.sh`
  gives the files back to the host user, so new output directories must be passed to it.
- Only one build at a time, because of the flock on the cache volume `emulationstation-cache`.
- The git self-update of the web UI is gone (no `webui-install`, no `internal/update`, no deploy
  key). Old `build.conf` keys `WEBUI_UPDATE_SIGNERS` (read as `UPDATE_SIGNERS`, with a warning),
  `WEBUI_UPDATE_URL`, `WEBUI_UPDATE_SSH_KEY` and `WEBUI_UPDATE_KNOWN_HOSTS` (ignored, with a
  warning) are not used. The `web.conf` keys `UPDATE_SSH_KEY_FILE`, `UPDATE_KNOWN_HOSTS_FILE` and
  `UPDATE_SIGNERS_FILE` are ignored when read and dropped when saved; only `UPDATE_URL` is left.
  The URL rules exist twice and must stay equal: `config_check_update_url` in
  `builder/lib/config.sh` and `webui/internal/release/url.go` (same test rows). Key files live in
  `update-keys/` (git-ignored). `migrate.sh` keeps `webui-install` in `OLD_LIB_FILES` on purpose
  (cleanup of old images).
- Updates are signed bundles: web UI upload, USB stick (`*.esu` in the root folder) or the online
  check (every 4 h; GitHub releases API, assets `emustation-<target>-<version>.esu`, HTTPS only,
  redirects only to GitHub hosts, max 300 MB) stage `incoming.esu`; `priv update-install` and the
  root script `update-install` install it, run the health check (120 s) and roll back to
  `current.esu` (no signature check on the rollback, it is the device's own bundle). Status file
  `/run/emulationstation/update.status` (`running|ok|rolled-back|failed <version>`) is written by
  root **as the web user** (`runuser`, temp file + `mv -T`). Rulings of plan 15 to keep: the
  `systemd-run` call has no namespace options (`RootDirectory=`, `PrivateMounts=` …), because the
  provisioning scripts find the image chroot with `systemd-detect-virt --chroot`; `priv` makes
  `/var/lib/emulationstation-system/update/` (0700) when it is missing; only newer versions are
  accepted, the rollback is the only downgrade; the UI shows "Restart the device to finish the
  update." after every ok. No plain `.deb` upload and no unsigned bundles, on purpose.
- Workflows (`.github/workflows/`): `test.yml` runs `./build.sh test` on branch pushes and pull requests (not on tags);
  `release.yml` runs on tags `webui-vX.Y.Z` (test, bundle matrix, then one `release` job in the
  environment `release` that signs with the secret `UPDATE_SIGNING_KEY` and makes the GitHub
  release). Every `uses:` is pinned to a 40-character commit SHA, `permissions: contents: read` at
  the top and `write` only in `release`. The checks are `scripts/check-workflows.sh` (pins,
  permissions) and `scripts/check-release-tag.sh` (tag format, tag = built commit, exactly three
  bundles); `scripts/check-old-paths.sh` finds old `/usr/local` paths. `./build.sh bundle` refuses
  version `0.0.0` on a tag build, and the CI checkout needs `fetch-depth: 0`.
- A new web UI version must start with an old `web.conf` and must check that a `priv` command
  exists before it uses it. An update runs new code on old images.
- The boot partition file `emulationstation.txt` (see `overlay/boot-template/`) is read by
  `firstboot` at **every** boot, then renamed to `emulationstation.txt.applied` with passwords
  masked. A new key there needs parsing, validation, masking (if secret) and tests
  (`test/bats/firstboot.bats`).
- The games list mirrors EmulationStation: a `.m3u`/descriptor hides its files only if the system
  accepts the descriptor's extension. Keep the web UI and ES consistent.
- USB import never deletes anything on the stick and never runs without a click in the web UI.
