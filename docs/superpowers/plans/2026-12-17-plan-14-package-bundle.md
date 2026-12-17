# Package and update bundle (build side) – Implementation Plan

License: AGPL-3.0-or-later, see LICENSE

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every image is built by installing one Debian package `emulationstation-system` from an
update bundle (`.esu`), and the build writes that bundle to `out/`, so the same bundle can later
update a device.

**Architecture:** The overlay becomes a package tree `package/` (paths under `/usr`, not
`/usr/local`). A shared Bash library `esu.sh` (in the package) checks and installs bundles; step 40
uses it to install the bundle into the chroot, plan 15 uses it on the device. The generic parts of
the `app-*.sh` scripts move into the package and run from `postinst`; device data stays in
image-only scripts. Dependencies come from the target OS with apt and a fake dpkg status made
from a committed base package list.

**Tech Stack:** Bash 5 (builder, package scripts), Bash 3.2 (`build.sh`), dpkg-deb, apt, tar,
ssh-keygen (SSH signatures), Go 1.26 (helper path only), bats, shellcheck, lintian.

**Spec:** `docs/superpowers/specs/2026-12-17-update-bundle-design.md`

**Follow-up:** plan 15 (`2026-12-17-plan-15-update-install-webui-ci.md`) adds the install on the
device, the web UI, the online download and the GitHub workflow.

## Global Constraints

- Simple English; AGPL header on own source files (`scripts/check-license-headers.sh` decides;
  it must learn `package/` like it knew `overlay/`); shellcheck -x clean; usage comment above
  every Bash function; `set -euo pipefail`.
- **Git read only.** No task commits. Each task ends with "owner commits".
- `build.sh` stays Bash 3.2 compatible.
- Ports: only 11911, 11944, ping, plus the DHCP/DNS hotspot exception. No new listener.
- Base layer: no change to `provision/common/base-*.sh`, `provision/<kind>/base-*.sh`,
  `modules.list`, `builder/steps/30-provision-base.sh` (cache key must stay).
- Paths (exact):
  - package files: `/usr/lib/emulationstation/` (was `/usr/local/lib/emulationstation/`),
    web binary `/usr/bin/emulationstation-web` (was `/usr/local/bin/`), our units
    `/lib/systemd/system/` (drop-ins for other units stay in `/etc/systemd/system/*.d/`).
  - device state: `/var/lib/emulationstation-system/` (`firstboot.conf`, `build-report.txt`,
    `update/current.esu`, `update/previous.esu`), root:root 0755, `update/` 0700.
  - firewall: `/etc/emulationstation-system/nftables.conf`; drop-in
    `/etc/systemd/system/nftables.service.d/emulationstation.conf` resets and sets `ExecStart=` and
    `ExecReload=` to `nft -f` that file.
  - signers: `/etc/emulationstation-system/signers/release` (package conffile, from
    `package/update-signers` → installed path) and `/etc/emulationstation-system/signers/device`
    (device data, from build.conf `UPDATE_SIGNERS`), root:root, folder 0755, files 0644.
- Package: name `emulationstation-system`; architectures `rpi4`→`arm64`, `vm-arm64`→`arm64`,
  `vm-amd64`→`amd64`; control field `X-Emustation-Target: <target>`; built with
  `dpkg-deb --build --root-owner-group -Zxz`.
- Version: `X.Y.Z` from the highest `webui-vX.Y.Z` tag, `0.0.0` without a tag; with build.conf
  `BUNDLE_SUFFIX` (regex `^[a-z0-9]+(\.[0-9]+)?$`) → `X.Y.Z+<suffix>`.
- Bundle: file `emustation-<target>-<version>.esu`, uncompressed tar; members exactly `manifest`,
  optional `manifest.sig`, `debs/<name>.deb`; deb names `^[a-z0-9][a-z0-9.+~_-]*\.deb$`; ≤ 200
  files; ≤ 300 MB. Manifest lines: `FORMAT=1`, `TARGET=`, `VERSION=`, `CREATED=` (ISO 8601 UTC),
  `FILE=<sha256> debs/<name>.deb` per deb. Signature namespace `emustation-update`.
- Base list: `package/base-packages/<target>.list`, dpkg status stanzas (Package, Version,
  Architecture, Multi-Arch, Provides, Depends, Pre-Depends, Breaks, Conflicts), sorted (spec 4.4;
  changed after the whole-plan review from `name version arch` lines).
- New build.conf keys: `UPDATE_SIGNERS` (old name `WEBUI_UPDATE_SIGNERS` accepted with a
  warning), `UPDATE_SIGNING_KEY`, `BUNDLE_SUFFIX`, `UPDATE_URL` (default
  `https://github.com/mkloubert/es-builder`; only `https://github.com/<owner>/<repo>` or empty).
  Removed with a warning if set: `WEBUI_UPDATE_URL`, `WEBUI_UPDATE_SSH_KEY`,
  `WEBUI_UPDATE_KNOWN_HOSTS`.
- Image-only `app-*.sh` scripts install no packages (dependencies come with the bundle), with two
  exceptions: `app-05-identity.sh` installs `locales`, `app-10-security.sh` purges the listening
  services of `provision/common/purged-packages.list`.
- `postinst` never writes device data (passwords, keys, certs, Wi-Fi profiles, `web.conf` values,
  `signers/device`), never calls `apt-get`, is idempotent, works in a chroot (no running systemd).
- Our conffiles are installed with `--force-confdef --force-confnew --force-confmiss`.
- UI and log texts: short, simple English.

## Review Focus

1. **A device file is overwritten by the package** (an existing `web.conf`, TLS key,
   `signers/device`, Wi-Fi profile, `firstboot.conf`). Expected: never. Test: Task 4 runs
   `postinst` on a fake root with marker values and checks every marker is unchanged.
2. **Old image paths stay in use** (a reference to `/usr/local/...` left in a unit, sudoers,
   profile.d, test or Go). Expected: none except the Go fallback and the migration code. Test:
   Task 1 adds a check script `scripts/check-old-paths.sh` run by `./build.sh test`.
3. **Hostile bundle file names** (`../x.deb`, `debs/../../etc/x`, a symlink member, a hard link,
   a device file, a second `manifest`). Expected: refused before anything is written outside the
   target folder. Test: Task 5 `esu.bats` with crafted tars.
4. **A dependency already newer on the device** (security update after "Upgrade packages").
   Expected: skipped, not downgraded. Test: Task 5 `esu_install_order` with a stub `dpkg-query`.
5. **Bundle with a foreign package or a `Provides`/alternative dependency.** Expected: foreign
   package refused; `a | b` and virtual names accepted. Test: Task 5 content rule rows.

---

### Task 1: Package tree and path move (`/usr/local` → `/usr`)

**Files:**
- Move: `overlay/` → `package/` (all of it except `overlay/boot-template/`, which stays in
  `overlay/`); `package/usr/local/lib/emulationstation/*` → `package/usr/lib/emulationstation/`;
  `package/etc/systemd/system/emulationstation-*.service` → `package/lib/systemd/system/`.
- Modify: every file listed by `grep -rlE "usr/local/(lib/emulationstation|bin/emulationstation-web)"`
  outside `docs/` (34 files today: units, sudoers, profile.d, priv, firstboot, wifi-apply, the
  `app-*.sh`, `40-provision-app.sh`, `50-finalize.sh`, static checks, bats tests, `vm-smoke.sh`,
  Go `config.go`, `priv.go`, `priv_test.go`); `scripts/check-license-headers.sh` (treat
  `package/` like `overlay/`).
- Create: `scripts/check-old-paths.sh` (prints every file outside `docs/`, `CLAUDE*.md` and the
  allow-list that still names `/usr/local/lib/emulationstation` or `/usr/local/bin/emulationstation-web`;
  exit 1 if any); hook it into `run_tests` in `builder/run.sh`.
- Test: the existing bats files; `test/bats/license.bats` style test for the new script.

**Interfaces:**
- Produces: the paths of Global Constraints. Go: `priv.DefaultHelper = "/usr/lib/emulationstation/priv"`,
  `priv.LegacyHelper = "/usr/local/lib/emulationstation/priv"`, `func priv.HelperPath(stat func(string) (os.FileInfo, error)) string`
  (new path if it exists, else legacy); `config.go` uses it.
- Allow-list of `check-old-paths.sh`: `webui/internal/priv/priv.go` (LegacyHelper),
  `package/usr/lib/emulationstation/provision/migrate.sh` (Task 7) and test files of those two.

- [ ] **Step 1:** write `check-old-paths.sh` and its bats test (a temp tree with one offending file
  → exit 1 and the path printed; allow-listed file → exit 0). Run: fails on the current repo (RED).
- [ ] **Step 2:** move the files (`mv`, not git), update every reference, step 40 copies `package/`
  and then `overlay/` with `app_copy_overlay` (interim, Task 6 replaces it), Go fallback with a
  table test (`HelperPath` with stub stat: new exists / only legacy / none → new).
- [ ] **Step 3: Run** `scripts/check-old-paths.sh` (no output), `bats test/bats` (only the 11
  host-only `not ok` of the baseline), `cd webui && gofmt -l . && go vet ./... && go test ./...`,
  `scripts/check-license-headers.sh`, `shellcheck -x` on changed shell files.
- [ ] **Step 4:** owner commits.

### Task 2: Firewall file, state folder, signers

**Files:**
- Move: `package/etc/nftables.conf` → `package/etc/emulationstation-system/nftables.conf`.
- Create: `package/etc/systemd/system/nftables.service.d/emulationstation.conf`,
  `package/update-signers` (comment lines only for now; the release key is added in plan 15),
  installed as `package/etc/emulationstation-system/signers/release`.
- Modify: `app-35-usb.sh`, `app-40-firstboot.sh`, `firstboot`, `50-finalize.sh`
  (`finalize_image_report`), static checks: `firstboot.conf` and `build-report.txt` move to
  `/var/lib/emulationstation-system/`; `app-30-webui.sh`: the signers file goes to
  `/etc/emulationstation-system/signers/device` (from `UPDATE_SIGNERS`, else `WEBUI_UPDATE_SIGNERS`
  with a warning); `builder/lib/config.sh` (new keys of Global Constraints, warnings for removed
  ones, `UPDATE_URL` check reusing `config_check_update_url` with the GitHub-only rule);
  `build.conf.example`.
- Test: `network.bats`/`static-app.bats` (nft lines now in the new file; drop-in present and resets
  both `ExecStart=` and `ExecReload=`), `firstboot.bats`, `finalize.bats`, `config.bats`,
  `app.bats`.

**Interfaces:**
- Produces: `config_check_update_url` accepts only `https://github.com/<owner>/<repo>` (owner and
  repo `^[A-Za-z0-9_.-]+$`, no `.git`, no trailing path) or empty; the Go side (plan 15) copies
  the same rows.

- [ ] **Step 1: Write failing tests:** the drop-in content (exact lines `ExecStart=`,
  `ExecStart=/usr/sbin/nft -f /etc/emulationstation-system/nftables.conf`, `ExecReload=`,
  `ExecReload=/usr/sbin/nft -f /etc/emulationstation-system/nftables.conf`); `firstboot.conf` path;
  report path in finalize; `UPDATE_URL` rows (`https://github.com/a/b` ok; `http://…`, `https://gitlab.com/a/b`,
  `https://github.com/a`, `https://github.com/a/b/c`, `https://github.com/a/b.git` refused; empty ok);
  removed keys warn; `WEBUI_UPDATE_SIGNERS` warns and still works; signers file lands in
  `signers/device` 0644 root.
- [ ] **Step 2:** implement. **Step 3: Run** the bats files above, full bats, shellcheck. **Step 4:**
  owner commits.

### Task 3: Package build (`builder/lib/package.sh`)

**Files:**
- Create: `builder/lib/package.sh`, `package/DEBIAN/control.in`, `package/DEBIAN/preinst`,
  `postinst`, `prerm`, `postrm` (first versions: `postinst` runs `/usr/lib/emulationstation/provision/run.sh`
  from Task 4; the others only `set -e` + `#DEBHELPER#`-free no-ops with usage comments),
  `package/usr/share/doc/emulationstation-system/copyright` (AGPL notice + third-party notices
  copied at build time from `webui/internal/legal/THIRD-PARTY-NOTICES`), `test/bats/package.bats`.
- Modify: `builder/Dockerfile` (add `lintian` to the apt list).

**Interfaces:**
- Produces (Bash, `package.sh`):
  - `pkg_version <root>` : prints the version (Global Constraints rule; reuse `app_web_version`
    logic, move it here; step 40 calls this one).
  - `pkg_arch <target>` : `arm64` | `amd64`.
  - `pkg_depends <target>` : the `Depends` line. Common: `network-manager, nftables, fail2ban,
    sudo, jq, openssh-server, python3, mc, net-tools, iw, rfkill`; rpi4 adds `dnsmasq-base`.
    (Builder checks every command our scripts call and adds missing packages; the list is
    written in `package.sh` once.)
  - `pkg_tree <target> <web-binary> <dst>` : copies `package/` (without `DEBIAN/*.in`,
    `base-packages/`, `update-signers`), installs `update-signers` as
    `etc/emulationstation-system/signers/release`, the binary as `usr/bin/emulationstation-web`
    (0755), writes `DEBIAN/control` from `control.in`, `DEBIAN/conffiles` (every regular file under
    `etc/`), sets modes: scripts in `usr/lib/emulationstation/` 0755 except `*.sh` libs 0644,
    `etc/sudoers.d/*` 0440, everything else 0644/0755.
  - `pkg_build <tree> <out.deb>` : `dpkg-deb --build --root-owner-group -Zxz`.
- `run_tests` in `builder/run.sh` runs `lintian --no-tag-display-limit` on a test package; error
  tags fail, warnings are printed.

- [ ] **Step 1: Write failing tests** (`package.bats`): version rows (no tag → `0.0.0`; tags
  `webui-v0.1.2`,`webui-v0.10.0` → `0.10.0`; suffix `own.1` → `0.10.0+own.1`; bad suffix `Own` →
  error); arch rows; tree has `usr/bin/emulationstation-web` 0755, `etc/sudoers.d/emulationstation`
  0440, `DEBIAN/conffiles` lists exactly the files under `etc/`, no `usr/local`, no `base-packages`;
  control has all 6 fields and the target field; `dpkg-deb -I`/`-c` on the built deb show
  owner `root/root` and the same file list.
- [ ] **Step 2:** implement. **Step 3: Run** `bats test/bats/package.bats`, full bats, shellcheck.
  **Step 4:** owner commits.

### Task 4: Split the provisioning (generic → package, device data → image)

**Files:**
- Create: `package/usr/lib/emulationstation/provision/run.sh` (runs `NN-*.sh` in this folder in
  order; `PROVISION_ROOT` empty = live system), the generic scripts
  `package/usr/lib/emulationstation/provision/{10-security,15-network,20-es,30-webui,40-firstboot,45-cpu}.sh`.
- Modify: `provision/common/app-*.sh` and `provision/rpi4/app-10-cpu.sh` keep only the image-only
  parts of spec 4.3 (table); scripts that become empty are deleted.
- Test: `test/bats/provision-pkg.bats` (new), the existing bats files of the changed scripts.

**Interfaces:**
- Consumes: Task 1 paths, Task 2 state folder.
- Produces: `run.sh` env: `PROVISION_ROOT` (prefix), `EMUSTATION_TARGET` (from the control field,
  `postinst` reads it with `dpkg-query -W -f='${X-Emustation-Target}'` or from an argument in the
  chroot), `PKG_PREV_VERSION` (the `postinst configure` argument, empty on first install).
- Split rules (exact, from spec 4.3): package = owner/mode, `visudo -cf`, enable ssh/nftables/fail2ban/
  units, remove listening services, `nmwifi.sh`/NM drop-in, radio on only when `PKG_PREV_VERSION`
  is empty, `es-session` + `autostart.sh` content, web file owner/mode and missing `web.conf`
  keys with defaults, `firstboot.conf` (target kind, boot dir), enable `emulationstation-cpu.service`
  on rpi4. Image-only = everything else in the table.

- [ ] **Step 1: Write failing tests:** `run.sh` on a fake root with marker device data
  (`web.conf` with `WEB_PASSWORD_HASH=marker`, `tls/server.key` = marker, `signers/device` = marker,
  `system-connections/*.nmconnection` = marker, `firstboot.conf` with an extra line) → all markers
  unchanged afterwards (Review Focus 1); a missing `web.conf` key is added with its default; run
  twice → same tree (idempotent); no `apt-get` call (stub fails the test if called); radio-on only on
  first install.
- [ ] **Step 2:** implement the split; keep each image-only script's existing tests green (update
  paths); move tests of moved code into `provision-pkg.bats`.
- [ ] **Step 3: Run** the changed bats files, full bats, shellcheck. **Step 4:** owner commits.

### Task 5: Bundle library `esu.sh` (check and install)

**Files:**
- Create: `package/usr/lib/emulationstation/esu.sh` (sourced only; 0644), `test/bats/esu.bats`,
  `test/fixtures/esu/` (tiny test debs built in the test with `dpkg-deb`).

**Interfaces:**
- Produces (all return 0 ok, 2 bad bundle, 1 other failure; messages on stderr, simple English):
  - `esu_list <file>` : checks the tar member list (`tar -tvf`): only regular files, names
    exactly `manifest`, `manifest.sig`, `debs/<deb-name>`; each name once; ≤ 200; file ≤ 300 MB.
  - `esu_extract <file> <empty-dir>` : `esu_list` then `tar -xf --no-same-owner --no-same-permissions`.
  - `esu_manifest_get <dir> <KEY>` : value of a single-value key.
  - `esu_check_manifest <dir>` : `FORMAT=1`, keys known, each `FILE=` line names an existing deb,
    every deb has a `FILE=` line, sha256 matches.
  - `esu_verify_sig <dir> <signers-file>...` : joins the signer files into a temp file,
    `ssh-keygen -Y find-principals -s manifest.sig -f <joined>` then `-Y verify -I <principal>
    -n emustation-update -s manifest.sig < manifest`; prints the principal.
  - `esu_check_target <dir> <target>` and `esu_check_newer <dir> <installed-version>` (uses
    `dpkg --compare-versions VERSION gt installed`; empty installed = ok).
  - `esu_check_content <dir>` : spec 4.4 content rule (one `emulationstation-system` whose
    Version, X-Emustation-Target and Architecture fit the manifest; every other deb reachable
    through `Depends`/`Pre-Depends` incl. alternatives and `Provides`).
  - `esu_install_order <dir>` : prints deb paths to install: deps whose installed version
    (`dpkg-query -W -f='${Version}'`) is ≥ the deb's version are skipped; `emulationstation-system`
    always; `Pre-Depends` targets before their users; otherwise sorted by name.
  - `esu_dpkg_install <deb>...` : `DEBIAN_FRONTEND=noninteractive dpkg -i --force-confdef
    --force-confnew --force-confmiss "$@"`.
- Consumed by: Task 6 (step 40, in the chroot), plan 15 (`priv`, `update-install`).

- [ ] **Step 1: Write failing tests** for each function, including Review Focus 3 (crafted tars:
  `../x.deb`, `debs/../../etc/x`, symlink member, hard link, char device, duplicate `manifest`,
  201 files, unknown member `README`), 4 (stub `dpkg-query` returns a newer version → skipped;
  older → kept) and 5 (foreign package `cowsay` → 2; dep satisfied through `Provides` and through
  `a | b` → ok); signature with a test key made by `ssh-keygen -t ed25519` in the test (good,
  wrong namespace, unknown key, tampered manifest → 2).
- [ ] **Step 2:** implement. **Step 3: Run** `bats test/bats/esu.bats`, shellcheck. **Step 4:**
  owner commits.

### Task 6: Bundle build and step 40 rework

**Files:**
- Create: `builder/lib/bundle.sh`, `builder/bundle-deps.sh` (runs inside the target OS: chroot in
  step 40, container in `./build.sh bundle`), `package/base-packages/{rpi4,vm-arm64,vm-amd64}.list`
  (empty placeholder with a comment line; the owner fills them from the first build),
  `test/bats/bundle.bats`.
- Modify: `builder/steps/40-provision-app.sh` (new flow), `build.sh` and `builder/run.sh`
  (commands `bundle <target>` and `sign <file.esu>`), `builder/run.sh` `owner_fix` (new outputs),
  `test/lib/static-app.sh`, `test/rpi4-static.sh`, `test/vm-static.sh`.

**Interfaces:**
- Consumes: Task 3 (`pkg_*`), Task 5 (`esu_*`).
- Produces:
  - `bundle_base_list <root> <out>` : `dpkg-query -W -f='${Package} ${Version} ${Architecture}\n'`
    in `<root>`, sorted.
  - `bundle_fake_status <list> <out>` : a dpkg status file with `Status: install ok installed` per
    line.
  - `bundle-deps.sh <deb> <base-list> <outdir>` : local file repo for `<deb>`, apt with
    `-o Dir::State::status=<fake>` and `--download-only` into `<outdir>`; only `.deb` files out.
  - `bundle_make <target> <version> <debdir> <out.esu>` : manifest + tar (members in Global order:
    `manifest`, then `debs/*` sorted); no signature.
  - `bundle_sign <esu> <key-or-empty>` : extracts `manifest`, `ssh-keygen -Y sign -n emustation-update
    [-f key]` (agent when empty), appends `manifest.sig` with `tar -rf`; refuses a bundle that
    already has one.
  - Step 40 order: copy base → `bundle_base_list` → `out/base-packages-<target>.list` (warn if it
    differs from the committed list) → web binary → `pkg_tree`/`pkg_build` → `bundle-deps.sh` in
    the chroot (with the committed list if present, else the fresh one) → `bundle_make` to
    `out/emustation-<target>-<version>.esu` → copy into chroot, `esu_extract`, `esu_check_*`
    except signature/newer, `esu_install_order` + `esu_dpkg_install` in the chroot → bundle to
    `/var/lib/emulationstation-system/update/current.esu` → image-only `app-*.sh` → overlay
    (`boot-template/`).
  - `./build.sh bundle <target>`: builder container builds binary + deb; a target-OS container
    (`debian:bookworm` pinned by digest in `builder/bundle-images.txt`; rpi4 adds the Raspberry Pi
    OS source and key) runs `bundle-deps.sh` with the committed list (missing list → exit 2 with a
    clear message); builder container runs `bundle_make`. If `UPDATE_SIGNING_KEY` is set, it also
    signs.
  - `./build.sh sign <file.esu>`: `bundle_sign` with `UPDATE_SIGNING_KEY`.

- [ ] **Step 1: Write failing tests:** base list format and sorting; fake status parses with
  `dpkg-query --admindir`; `bundle_make` output passes `esu_list`/`esu_check_manifest`;
  `bundle_sign` then `esu_verify_sig` ok, second sign refused; `bundle-deps.sh` with stub `apt-get`
  gets the fake status and `--download-only`; `build.sh bundle` without a committed list → exit 2;
  step 40 function order with stubs (base list before install, image-only scripts after); static
  checks: `dpkg -s emulationstation-system` installed (status file of the root), `current.esu`
  exists, no `/usr/local/lib/emulationstation`.
- [ ] **Step 2:** implement. **Step 3: Run** `bats test/bats/bundle.bats` and all changed bats,
  full bats, shellcheck, `check-old-paths.sh`. **Step 4:** owner commits.

Rulings made while doing Task 6:

- Ruling: postinst removes PV_CHROOT, so in step 40 the package sees the image build only through
  `systemd-detect-virt --chroot` (true there: /proc is the builder container's, and /proc/1/root is
  not the chroot root). As a second line, the image-only `app-30-webui.sh` gives
  /etc/emulationstation-web, tls/, server.key and server.crt to the web user (0750/0750/0600/0644)
  after the install; `app-20-es.sh` already chowns autostart.sh — so a wrong detection cannot leave
  root-owned TLS files that the service cannot read — cost if wrong: none for the image; the live
  path would only log warnings.
- Ruling: overlay/ (boot-template/) is copied before the image-only scripts, not after them —
  `app-40-firstboot.sh` reads /boot-template — cost if wrong: none, the overlay has no other files.
- Ruling: the TLS files are installed before the package (app_install_tls), so provision/30-webui.sh
  finds them — cost if wrong: modes only, app-30 sets them again.
- Ruling: a committed base list with comment lines only counts as missing: step 40 then uses its
  new list, `./build.sh bundle` exits 2 — an empty fake status would download the whole closure —
  cost if wrong: none.
- Ruling: bundle-deps.sh uses `apt-get install --download-only <path>.deb` (apt 2.x installs local
  debs) and no local repository (dpkg-scanpackages is not in the images); apt runs with its own
  lists, cache, extended_states and status in a temp folder, `Debug::NoLocking`,
  `APT::Sandbox::User=root` (the out folder is a bind mount), and no recommends (the device's
  content rule accepts only the Depends closure). File names lose the epoch (`1%3a2.0` → `2.0`, the
  Debian pool form) to fit the bundle name rule — cost if wrong: a name clash is impossible (one
  version per package).
- Ruling: the in-chroot install is a small script `builder/bundle-install.sh` (esu.sh copied to
  /root/provision/lib) — it must run inside the chroot so dpkg-query and dpkg -i see the image —
  cost if wrong: none; plan 15's update-install can reuse the same order of checks.
- Ruling: `UPDATE_SIGNING_KEY` empty → `./build.sh sign` takes the first key of `ssh-add -L`,
  writes it to a temp .pub file and runs `ssh-keygen -Y sign -U -f <pub>` (the agent signs);
  `./build.sh bundle` signs only when the key is set — the example said "empty = not signed" for
  builds — cost if wrong: an owner with several agent keys must set the key path.
- Ruling: bundle_sign appends with `tar -rf` to a copy and renames it over the bundle (a failure
  leaves the old file); GNU tar on Linux, bsdtar with COPYFILE_DISABLE=1 on macOS, both ustar with
  owner root — cost if wrong: a macOS tar that adds other entries makes the device refuse the bundle
  (esu_list); bundle_sign checks that manifest.sig is the last member.
- Ruling: `./build.sh bundle` runs three containers: the builder (bundle-deb: web binary, deb, and
  the Raspberry Pi key downloaded with the sha256 from builder/bundle-images.txt), the target OS
  (`debian:bookworm` pinned by digest, only builder/ and package/base-packages/ mounted read-only),
  the builder again (bundle-make). The bundle builder runs are not privileged, use no cache volume
  and hide update-keys/ with an empty tmpfs — cost if wrong: none.
- Ruling: the debian:bookworm digest was looked up on 2026-12-17 and written into
  builder/bundle-images.txt; a placeholder or a tag without digest makes `./build.sh bundle` exit 2
  — cost if wrong: a stale digest only means older base packages in the container's view; apt
  still fetches current package lists.
- Ruling: package/base-packages/*.list are data and need no license header
  (scripts/check-license-headers.sh skips them) — the owner copies them from out/ — cost if wrong:
  none.
- Ruling: `provision/common/app-12-tools.sh` is removed (mc and net-tools are Depends); app-15 and
  app-30 install nothing any more.
- Ruling (apt exception 1): `app-05-identity.sh` keeps `apt-get install locales` — the locale is
  device data from build.conf, not a package dependency — cost if wrong: one image-only install.
- Ruling (apt exception 2): `app-10-security.sh` keeps `apt-get purge` of the listening services
  (list in `provision/common/purged-packages.list`) — the package never calls apt-get — cost if
  wrong: none.
- Ruling: step 40 removes the packages of `provision/common/purged-packages.list` from
  out/base-packages-<target>.list (one shared list with app-10) — a finished image does not have
  them — cost if wrong: a dependency on one of them would not be bundled; none of them is one.
- Ruling: `config_check_signing_key` refuses a key whose physical path (symlinks followed,
  `cd -P`) is inside the repository: "Keep UPDATE_SIGNING_KEY outside this repository (for example
  ~/.ssh/emustation-release)." — image builds and `./build.sh test` mount the whole repository
  into a privileged container — cost if wrong: the owner moves the key once.
- Ruling: `bundle` and `sign` refuse `--rebuild-base`/`--base-only` (exit 2) — they build no
  image — cost if wrong: none.

### Task 7: Migration of old images, docs, final check

**Files:**
- Create: `package/usr/lib/emulationstation/provision/migrate.sh` (called by `postinst` when
  `PKG_PREV_VERSION` is empty and `/usr/local/lib/emulationstation` exists), `test/bats/migrate.bats`.
- Modify: `package/DEBIAN/preinst` (first install: move our old unowned `/etc` files of the old
  overlay paths to `<file>.pre-package`), `postinst` (call `migrate.sh`; `dpkg-maintscript-helper`
  calls list, empty for now with a comment how to add `rm_conffile`/`mv_conffile`), README,
  `docs/hardware-checklist.md`, `CLAUDE-new.md` (paths, `package/`, base list, new commands, hard
  rule 6 without the deploy key, cache section unchanged), spec status line.

**Interfaces:**
- `migrate.sh` (exact effects): remove `/etc/systemd/system/emulationstation-{web,firstboot,cpu}.service`
  and their `*.wants/` links, `systemctl daemon-reload` (skipped in a chroot), enable the units
  again; move `/usr/local/lib/emulationstation/firstboot.conf` and `build-report.txt` to
  `/var/lib/emulationstation-system/`; remove the rest of `/usr/local/lib/emulationstation/`,
  `/usr/local/bin/emulationstation-web`, `/home/emulationstation/.ssh/webui-update` and
  `webui-update-known_hosts`, `/var/lib/emulationstation-web/update/work.*`; move
  `/etc/emulationstation-web/update-signers` to `/etc/emulationstation-system/signers/device` if
  that file does not exist. Never touches other device data.

- [ ] **Step 1: Write failing tests:** a fake root shaped like an old image (old paths, old units,
  enabled links, deploy key, signers file, marker device data) → after `preinst install` +
  `migrate.sh`: new state as listed, markers unchanged, running twice is a no-op.
- [ ] **Step 2:** implement; docs.
- [ ] **Step 3: Run** full bats (only the baseline host-only `not ok`), `go test -race ./...`,
  gofmt/vet, license check, `check-old-paths.sh`, shellcheck on all changed shell files.
- [ ] **Step 4:** report what was **not** run: `./build.sh test` in the container, a real image
  build, `./build.sh bundle` with Docker, hardware. Owner commits.

---

## Execution record (2026-12-17)

All 7 tasks done, each with a task review (several security fix rounds on Tasks 4 and 5), a
whole-plan review and one fix wave. Nothing is committed (the owner commits). Last host run:
bats 779 tests, only the 11 known host-only `not ok`; Go vet/race, gofmt, license check,
`check-old-paths.sh`, shellcheck clean. A real apt run (`BUNDLE_REAL_APT=1`) proved the new base
list format. Not run: `./build.sh test` (lintian) in the container, an image build,
`./build.sh bundle` with Docker, migration with real dpkg on an old image, hardware.

Rulings made during execution (besides those already in the spec and in Task 6):

- No branch, no commits, tar-snapshot review diffs — git is read only — cost: none.
- The firstboot `boot-dir.conf` drop-in stays in `/etc/systemd/system/…service.d` (device data).
- `./build.sh sign` runs on the host; `UPDATE_SIGNING_KEY` is a host path outside the repository
  (relative paths count from the repo root), empty = SSH agent (`ssh-add -L`, `-U`).
- The web binary keeps the plain `X.Y.Z`; only package and bundle get `+suffix`.
- Spec 4.3 rule 5: on a live device, root does no file work in web-user folders (runuser); root
  `chown` only in the image chroot; `pv_live` fails closed (`PV_CHROOT=1` or a detected chroot).
- The package masks listening services; the image purges them. Wi-Fi radio-on only at image build.
- `esu.sh`: tar is read from stdin (no auto-decompression), member sizes must fit in the file,
  each signer line is tried alone, deb names over 200 characters are refused.
- The base list drops the packages that `app-10` purges; it holds full dpkg status stanzas.
- Old signers file is copied (not moved) by root with `O_NOFOLLOW` + fstat checks.
- Units stay in `/lib/systemd/system` with the lintian override `aliased-location` (bookworm).

Open minor points (left on purpose): `check-old-paths.sh` hides grep read errors; `nft_dropin_ok`
does not check `[Service]`; chown without `-h` in the chroot; `~user` not expanded (fails closed);
grep-based version test; NM/resolved drop-ins need a reboot; `timeout` without `-k`; install
order has no plain-name fallback yet (plan 15 note); textual path join in `config_physical_path`;
rpi4 closure of step 40 vs CI not compared yet; foreign apt architectures in the rpi4 base list
not handled; empty version in the finalize report if `pkg_version` fails.

Owner to-dos: run `./build.sh test` once (lintian); build one image per target and commit
`out/base-packages-<target>.list` as `package/base-packages/<target>.list`; set the Maintainer
e-mail in `package/DEBIAN/control.in` (placeholder `noreply@users.noreply.github.com`).
