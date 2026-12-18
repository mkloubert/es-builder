# EmuStation Builder – Offline update bundle (.deb) – Design

License: AGPL-3.0-or-later, see LICENSE

As of: 2026-12-17 · Status: approved

This spec changes the main spec `2026-10-27-emulationstation-image-design.md` and replaces the
web UI self-update of `2026-11-02-webui-self-update-design.md`. Where they disagree, this spec
wins.

## 1. Intent

The owner wants to keep devices up to date **without a new image and without internet**. An
update must bring everything that is our own: the web UI, the root helper `priv`, the scripts,
our configuration files, and new Debian packages that a new feature needs (example: the hotspot
needed `dnsmasq-base`). The update comes as one signed file. The owner uploads it in the web UI
or picks it from a USB stick.

Today only the web UI binary can be updated (git self-update), and Debian packages through
"Upgrade packages". `priv`, the scripts, the overlay and new packages need a new image.

## 2. Goals, non-goals, anti-goals

Goals:

1. One signed **update bundle** per target brings all our own files and settings to the state of
   a new image of the same version, offline.
2. Three ways onto the device: upload on the System page, a file on a USB stick, and (with
   internet) a download from the GitHub releases of the update source (default
   `https://github.com/mkloubert/es-builder`).
3. The image itself is built by installing the same package (one source for image and update).
4. A failed update rolls back to the last good version by itself.
5. The git self-update of the web UI is removed. The bundle is the only update path for our code.

Non-goals:

- RetroPie, emulators, the EpicNoir theme and the base layer. They stay image-only.
- Kernel, firmware and Debian packages in general. They stay with "Upgrade packages" (apt).
- Device data: passwords, `web.conf` values, TLS key and certificate, SSH host keys, Wi-Fi
  profiles, host name, controller settings, ROMs, BIOS files. An update never replaces them.
- An apt repository. Releases on GitHub are enough.
- Bundles with other packages than `emulationstation-system` and its dependencies.
- Automatic updates. Every install needs a click (or a command over SSH).

Anti-goals (a failure even if it works):

- An unsigned bundle, or a bundle with a bad signature, gets installed.
- A web UI login can make root run anything other than a checked, signed bundle.
- An update overwrites a password, a key, a certificate or a Wi-Fi profile of the device.
- A failed update leaves the device without web UI and without SSH.
- An older version can be installed on purpose (downgrade to a version with a known bug).

## 3. Approaches

| | Approach | Trade-off |
|---|---|---|
| **A (chosen)** | The image build installs the same package. Step 40 builds the `.deb` and the bundle, installs the bundle into the chroot, then adds only device data. | Image and update are the same code; every image build tests the update path. Big, one-time rework of step 40, the `app-*.sh` scripts and the tests. |
| B | Package built in addition; the image build stays as it is | Little rework, but two ways to the same result that will drift apart; bugs show only on a real update. |
| C | Own installer (signed tar + root script), no dpkg | Rebuilds what dpkg already does (dependencies, conffiles, file ownership, versions). |

Owner decisions (chat, 2026-12-17): `.deb`; upload and USB stick; the bundle replaces the git
self-update; one signed bundle with all dependencies; automatic rollback; approach A; online
download from the GitHub releases of `https://github.com/mkloubert/es-builder` as a third way; a
GitHub Actions workflow builds **and signs** the bundles; the owner can sign own bundles (own
builds of `emulationstation-system` only) with an own key.

Facts from the research (2026-12-17):

- `dpkg-sig` was removed from Debian in 2021. `debsig-verify` still exists but needs GnuPG and a
  policy file per key. We already verify git tags with SSH signatures (`allowed_signers`), and
  `ssh-keygen -Y sign/verify -n <namespace>` works for any file.
- `/etc/nftables.conf` belongs to the Debian package `nftables`, so our package cannot own it.
  All other overlay files are ours or live in `.d` folders.
- dpkg handles files under `/etc` as conffiles. A package must not change its own conffiles in
  maintainer scripts (Debian Policy, appendix "Configuration file handling").
- `apt install ./file.deb` fetches missing dependencies from the internet. Offline, every
  dependency must be in the bundle or already installed.
- The web service has its own mount namespace (`ProtectSystem=full`), so a USB stick mounted by
  the service is not visible to a root unit started with `systemd-run`.

## 4. Design

### 4.1 Package `emulationstation-system`

One binary package per target:

| Target | Package architecture | OS |
|---|---|---|
| `rpi4` | `arm64` | Raspberry Pi OS 12 |
| `vm-arm64` | `arm64` | Debian 12 |
| `vm-amd64` | `amd64` | Debian 12 |

Contents:

- `/usr/bin/emulationstation-web` (was `/usr/local/bin`).
- `/usr/lib/emulationstation/`: `priv`, `firstboot`, `nmwifi.sh`, `wifi-apply`, `es-session`,
  the new root script `update-install` (section 4.6) and `provision/`: the generic parts of the
  `app-*.sh` scripts (section 4.3). Was `/usr/local/lib/emulationstation`.
- Our overlay files under `/etc` (see 4.2), and the systemd units in `/lib/systemd/system/`
  (units are not conffiles there; drop-ins for other units stay under `/etc/systemd/system/`).
- `/usr/share/doc/emulationstation-system/copyright` (AGPL notice) and the third-party notices,
  and `changelog.gz` (one Debian changelog entry with the package version; the version has no
  `-`, so the package is "native"; `gzip -9n`, date from `SOURCE_DATE_EPOCH` or now).
- `/usr/share/lintian/overrides/emulationstation-system`: only tags we accept on purpose, each
  with its reason: `aliased-location` for `lib/` (Debian 12 packages keep units in
  `/lib/systemd/system`), `misplaced-systemd-tmpfiles` (our tmpfiles file is a conffile in `/etc`
  because older images have it there), `statically-linked-binary` (the Go web binary).
  Ruling: keep the units in `/lib/systemd/system` and override trixie lintian's `aliased-location`
  — the target is Debian 12, where debhelper still installs units there, and no package version
  with other paths exists — cost if wrong: a move to Debian 13 must move the units to `/usr/lib`
  with the DEP17 rules (no file in an aliased folder may move between packages or versions
  without care).
- `DEBIAN/control`: `Package`, `Version`, `Architecture`, `Maintainer`, `Description`, `Depends`
  (every package our scripts need, for example `network-manager`, `nftables`, `fail2ban`, `sudo`,
  `jq`, `dnsmasq-base` on rpi4, `mc`, `net-tools`), and a field `X-Emustation-Target: <target>`.
- `DEBIAN/preinst`, `postinst`, `prerm`, `postrm`.

Version: `X.Y.Z` from the highest `webui-vX.Y.Z` tag (as `app_web_version` does today). A build
without a tag has `0.0.0`. An own build (4.14) adds a suffix from `build.conf` key
`BUNDLE_SUFFIX` (for example `own.1`, pattern `^[a-z0-9]+(\.[0-9]+)?$`): version
`X.Y.Z+own.1`. Debian version order makes `1.3.0 < 1.3.0+own.1 < 1.3.1`, so an own build of a
release can be installed over it, and the next official release replaces it. A workflow rerun on
the same tag gives the same version and is refused by devices that have it; fix by a new tag.
Ruling: suffix with `+` — follows Debian version order, no own compare code — cost if wrong: none.
Ruling: keep the `webui-v` tag name — the owner already tags this way — cost if wrong: the name
says "webui" while the package holds the whole system.

Ruling: move our files from `/usr/local` to `/usr` — `/usr/local` belongs to the admin, not to
packages (Debian Policy 9.1.2) — cost if wrong: one more migration step (4.5).

Built with `dpkg-deb --build --root-owner-group` in the builder container; no debhelper.
`lintian` runs in `./build.sh test` on the built package (warnings are listed, errors fail).

### 4.2 Configuration files

- Our files under `/etc` (`sudoers.d/emulationstation`, `ssh/sshd_config.d/10-emulationstation.conf`,
  `fail2ban/…`, `NetworkManager/conf.d/emulationstation.conf`, `profile.d/…`,
  `systemd/resolved.conf.d/…`, `tmpfiles.d/…`, the unit drop-ins) are conffiles of the package.
- Our firewall moves to `/etc/emulationstation-system/nftables.conf` (a conffile). A drop-in
  `nftables.service.d/emulationstation.conf` makes `nftables.service` load it instead of
  `/etc/nftables.conf` (it resets and sets both `ExecStart=` and `ExecReload=`). The existing drop-in `keep-f2b.conf` stays. `/etc/nftables.conf` is left
  to the `nftables` package.
- Bundle installs use `--force-confdef --force-confnew --force-confmiss` (a conffile that was
  deleted by hand comes back).
  Ruling: our conffiles always take the new version — they are part of the security setup, and
  hand edits are not supported — cost if wrong: a hand edit is replaced (dpkg keeps it as
  `.dpkg-old`).
- Ruling: our firewall file lives in `/etc/emulationstation-system/`, not in
  `/etc/emulationstation/` — RetroPie owns that folder (`es_systems.cfg`) — cost if wrong: none.

So the firewall file is `/etc/emulationstation-system/nftables.conf`.

### 4.3 What the package configures, and what stays image-only

`postinst configure` runs the generic provisioning with `PROVISION_ROOT=` (empty, the live
system). The scripts are the same files the image build uses; they move from `provision/common/`
into the package (`/usr/lib/emulationstation/provision/`).

| Today | In the package (`postinst`) | Image-only (step 40) |
|---|---|---|
| app-05 identity | – | all (password, SSH key, host name, locale, time zone, keyboard) |
| app-10 security | owner/mode, `visudo -cf`, enable ssh/nftables/fail2ban, **mask** listening services | **purge** listening services (apt) |
| app-12 tools | via `Depends` | – |
| app-15 network | `nmwifi.sh` (file), NM drop-in | radio on (image build only), Wi-Fi profiles, hotspot profile, country |
| app-20 es | `es-session`, `autostart.sh` content | RetroPie `autostart` module, EpicNoir theme |
| app-25 c64music | – | all (RetroPie configs) |
| app-30 webui | owner/mode of the web files | `web.conf` (only when missing), TLS files |
| app-35 usb | – | module check and report |
| app-40 firstboot | script, unit, `firstboot.conf` (target kind and boot dir per target) | the `.example` file on the boot partition |
| app-50 controllers | – | all |
| rpi4 app-10 cpu | enable `emulationstation-cpu.service` | – |
| vm app-20 flycast | – | all |

Rules for `postinst`:

1. It never writes a device value: no password, no key, no Wi-Fi profile, no `web.conf` value. It
   may add a missing key with its default to `web.conf` (temp file + rename, keep mode and owner).
2. It never calls `apt-get` (offline; dependencies come from the bundle).
3. It is idempotent and returns non-zero on any failure (dpkg then marks the package as
   half-configured, and the rollback of 4.7 starts).
4. It can run in the image chroot (no running systemd): service restarts are skipped when
   `systemctl is-system-running` is not available, like `systemctl enable` works offline today.

5. On a live device, root never writes, chmods or chowns inside a folder the web user owns
   (`/etc/emulationstation-web`, `/home/emulationstation`, `/opt/retropie/configs/all`,
   `/run/emulationstation`, `/var/lib/emulationstation-web`): such work runs as the web user
   (`runuser -u emulationstation`). Root `chown` to the web user happens only in the image chroot.
   Ruling: no root file work in user-owned folders on a live device — symlink and hard-link races
   there lead to root — cost if wrong: none.

Ruling: RetroPie configs stay image-only — they hold the owner's emulator settings, and a reinstall
could overwrite them — cost if wrong: fixes in those scripts need a new image.

### 4.4 Update bundle `.esu`

One file: `emustation-<target>-<version>.esu`, an uncompressed tar with:

- `manifest`: `KEY=VALUE` lines: `FORMAT=1`, `TARGET=<rpi4|vm-arm64|vm-amd64>`,
  `VERSION=<version>`, `CREATED=<ISO date>`, then one line per file: `FILE=<sha256> <name>`.
- `manifest.sig`: SSH signature of `manifest`, namespace `emustation-update`.
- `debs/emulationstation-system_<version>_<arch>.deb`, and `debs/*.deb` for dependencies.

Dependencies in the bundle: every package in the dependency closure of `emulationstation-system`
that is **not** in the base layer of that target.

- Base list: `package/base-packages/<target>.list` in the repository: dpkg status stanzas (blank
  line between packages) with the fields `Package`, `Version`, `Architecture`, `Multi-Arch`,
  `Provides`, `Depends`, `Pre-Depends`, `Breaks`, `Conflicts` (empty fields left out), sorted by
  package name.
  Ruling: full status stanzas instead of `name version arch` — apt needs `Multi-Arch` and
  `Provides` of installed packages to see `:any` and virtual dependencies as met, and `Depends`/
  `Breaks` to avoid picking a library version that breaks a base package — cost if wrong: a
  bigger committed file. Step 40 writes `out/base-packages-<target>.list` from the copied base image
  **before** the package is installed (no change to step 30, so the base cache key stays); the
  owner commits it. A full build warns when it differs from the committed list.
- Closure: `./build.sh bundle` runs apt in a container of the target OS (Debian 12; for `rpi4`
  Debian 12 arm64 plus the Raspberry Pi OS apt source and key) with
  `-o Dir::State::status=<fake status made from the base list>`, so apt sees exactly the base
  layer as installed, and `apt-get install --download-only emulationstation-system` (from a local
  file source) downloads only the missing packages. The same code runs in step 40 and in CI.
Ruling: committed base list with versions and a fake dpkg status — CI cannot build the base layer
(hours), and the list must be exact — cost if wrong: the owner must commit the list after a base
change.
Ruling: closure minus base layer — a device always has at least the base layer of its target;
the full closure would add over 100 MB of packages every device already has — cost if wrong: a
device whose base layer is older than the bundle's may miss a package; the install then fails
and rolls back with the message "This update needs a newer image."

Signing: `manifest.sig` is an SSH signature (`ssh-keygen -Y sign -n emustation-update`).
Two signers are normal: the release key of the GitHub workflow (4.13) and the owner's own key
(4.14). The device accepts a bundle signed by any key in its signers file.
`./build.sh sign <file.esu>` signs a bundle on the host with the key from `UPDATE_SIGNING_KEY`
(build.conf: path to a private key, or empty to use the SSH agent). The build makes unsigned
bundles; only signed ones can be installed.

Content rule: the bundle holds exactly one `emulationstation-system` package, and it fits the
manifest: its `Version` is `VERSION`, its `X-Emustation-Target` is `TARGET`, and its
`Architecture` is the one of `TARGET` (`arm64` for `rpi4` and `vm-arm64`, `amd64` for `vm-amd64`).
Every other `.deb` must be needed by it: its package name, or a name in its `Provides`, matches an
entry (any alternative of `a | b`) in the `Depends`/`Pre-Depends` closure, walked from
`emulationstation-system` through the debs in the bundle. The device checks this with
`dpkg-deb -f`. Any other file → the bundle is refused.

Limits: a bundle is at most 300 MB; at most 200 files; names match `^[a-z0-9][a-z0-9.+~_-]*\.deb$`.

### 4.5 Keys and settings

- Signers: root reads only the fixed, root-owned folder `/etc/emulationstation-system/signers/`
  (root:root 0755, files root 0644), never a path from `web.conf` and never a folder the web user
  can write (`/etc/emulationstation-web` belongs to `emulationstation`). Two files:
  - `release`: the public release key(s) of the workflow. A package conffile, from
    `package/update-signers` in the repository. A bundle can add or revoke a release key.
  - `device`: device data, never in the package: the owner's own public key(s) from `build.conf`
    key `UPDATE_SIGNERS` (a file in the repository; the old name `WEBUI_UPDATE_SIGNERS` still
    works with a warning). An update never changes it.
  Ruling: release keys come with the package, own keys are device data — revocation works through
  a bundle, and no bundle can remove the owner's key — cost if wrong: none.
- Update source: `build.conf` key `UPDATE_URL`, default `https://github.com/mkloubert/es-builder`
  (as `SOURCE_URL`), becomes the `web.conf` key `UPDATE_URL`. Only
  `https://github.com/<owner>/<repo>` is allowed; empty turns the online check off. The `web.conf`
  key `UPDATE_SIGNERS_FILE` is ignored. No key in both signer files: bundle install is off; the
  System page says "Updates are off. This image has no update key."
- Removed: `build.conf` keys `WEBUI_UPDATE_URL`, `WEBUI_UPDATE_SSH_KEY`,
  `WEBUI_UPDATE_KNOWN_HOSTS` (the build warns if they are set); `web.conf` keys
  `UPDATE_SSH_KEY_FILE`, `UPDATE_KNOWN_HOSTS_FILE` (ignored, removed when `web.conf` is saved);
  the SSH deploy key `/home/emulationstation/.ssh/webui-update` (the package removes it, hard rule
  6 loses this exception); the Go package `internal/update` and `priv webui-install`, and the
  root script `webui-install`.

### 4.6 Install flow

1. **Get the file.**
   - Upload: System page, section "Update", field "Update file (.esu)". The web service stores
     it in `/var/lib/emulationstation-web/update/incoming.esu` (temp file + rename, size limit of
     4.4).
   - Online: see 4.12.
   - USB: the existing USB page lists `*.esu` files in the root folder of the stick next to the
     ROM import. "Use this update file" copies it to the same staging path (never follows
     symlinks, never deletes anything on the stick), then unmounts.
2. **Check (web service, no root).** Read the manifest; check `FORMAT`, `TARGET` = this device,
   `VERSION` newer than the installed package (`dpkg-query`, compared like
   `dpkg --compare-versions`), file list and limits; check the signature:
   `ssh-keygen -Y find-principals` on the joined signer files gives the principal, then
   `ssh-keygen -Y verify -f <signers> -I <principal> -n emustation-update`. The web service reads
   the root-owned signer files (they are world-readable). Show: version, target, signer, list of
   packages, size. Button "Install update". A failed check shows a short reason and deletes the
   staged file.
3. **Install (root).** The click calls `sudo priv update-install`. `priv`:
   - copies the staged file to `/var/lib/emulationstation-system/update/new.esu` (root only,
     `O_NOFOLLOW`, size limit), and from now on uses only this copy;
   - checks everything of step 2 again on the copy (never trust the caller), unpacks into a
     fresh root-only folder, checks each `sha256`;
   - starts `systemd-run --unit=emulationstation-update --collect --no-block
     /usr/lib/emulationstation/update-install` and returns. A busy unit → exit 1.
4. **`update-install`** (root, only from systemd, like `webui-install` today):
   - Skip every dependency deb whose package is already installed in the same or a newer version
     (`dpkg --compare-versions`), so a security update from "Upgrade packages" is never
     downgraded. `emulationstation-system` is always installed.
   - Order the rest: a deb named in another deb's `Pre-Depends` comes first. Then one
     `dpkg -i --force-confdef --force-confnew --force-confmiss <debs in that order>` with
     `DEBIAN_FRONTEND=noninteractive` (dpkg configures in dependency order; `apt-get install` is
     not used, so nothing is fetched).
   - Health check (4.7). On success: keep the bundle as
     `/var/lib/emulationstation-system/update/current.esu` (the previous one becomes
     `previous.esu`, older ones are deleted), write the status `ok <version>`.
   - On failure: rollback (4.7).
   - Status file `/run/emulationstation/update.status`: `running <version>`, `ok <version>`,
     `rolled-back <version>`, `failed <version>`. The folder belongs to the web user, so root
     writes the file **as the web user** (`runuser -u emulationstation`, temp file + `mv -T`), as
     `webui-install` does today (no symlink attack). The web UI shows it and reloads after the
     restart.

SSH (also the first install on an old image): `sudo /usr/lib/emulationstation/update-install
--file <bundle.esu>` does steps 3 and 4 on the command line, with the same checks. On an old image
the script is not there yet; the README says: copy the bundle, unpack it, and run `sudo dpkg -i -G
--force-confdef --force-confnew --force-confmiss debs/*.deb` once. `-G` (`--refuse-downgrade`)
skips a package that is already newer on the device. This command installs the debs in name order
and ignores the Pre-Depends order of step 4. That is fine for our bundles: the Pre-Depends targets of
our dependencies (`dpkg`, `libc6`, `init-system-helpers`, `debconf` and the like) are in the base
layer, so they are installed and configured on every device before the command runs. If dpkg still
says "pre-dependency problem", install the named package's deb first with `sudo dpkg -i`, then run
the command again.

### 4.7 Health check and rollback

After `dpkg -i`, within 120 seconds:

- `dpkg-query -W -f='${Status}' emulationstation-system` is `install ok installed`;
- `visudo -cf /etc/sudoers.d/emulationstation`, `sshd -t`, `nft -c -f
  /etc/emulationstation-system/nftables.conf` succeed;
- `systemctl is-active` is `active` for `ssh` (or `ssh.socket`), `nftables`, `fail2ban`,
  `emulationstation-web`;
- `https://127.0.0.1:11944/healthz` answers 200.

On any failure: if `current.esu` exists, unpack it and install it the same way as in 4.6 step 4
(dpkg allows the downgrade of `emulationstation-system` by default), then the same health check; status
`rolled-back <new version>`. The System page says "The update failed. The old version runs
again." If there is no `current.esu` (first install) or the rollback also fails: status `failed
<version>`; the System page says "The update failed. Connect with SSH and look at journalctl -u
emulationstation-update."

Ruling: rollback reinstalls the previous bundle, not a dpkg snapshot — dpkg has no transactions;
reinstalling the last good version is the reliable way — cost if wrong: a dependency installed by
the failed bundle stays (harmless; it is only a package).

Only newer versions are accepted (step 2 and 3). The rollback is the only downgrade.

### 4.8 Image build (approach A)

Step 40, per target:

1. Build the web binary (as today), then the package tree and the `.deb` (4.1).
2. Make the dependency list and download the files (4.4); write the unsigned bundle to
   `out/emustation-<target>-<version>.esu` (owner_fix as for other output).
3. Install the bundle into the chroot with the same code as `update-install` (without the health
   check and the systemd parts), then copy it to `current.esu` in the image.
4. Run the image-only `app-*.sh` scripts (4.3) for device data.

The overlay folder keeps only image-only files (`boot-template/`). Everything else moves into the
package tree (`package/` in the repository, mirrored paths). The base layer and its cache key do
not change.

Ruling: the image contains its own bundle as `current.esu` — so the first update after flashing
can roll back — cost if wrong: about the bundle size on the SD card.

### 4.9 Web UI

- System page, section "Update": the installed version; the form for upload; after the check the
  details and "Install update"; progress and result from the status file. The old "Update now"
  (git) and its 4-hour check are removed.
- USB page: `.esu` files on the stick get a button "Use this update file".
- A new web UI must still work on an old image (old images still run the git self-update and
  will install the new binary by themselves): the binary uses `/usr/lib/emulationstation/priv`
  when it exists, else the old `/usr/local/lib/emulationstation/priv` (sudoers of old images
  allows only that one). If `priv update-install` is missing (`priv.IsUsage`), the section says
  "This image cannot install updates yet. See the README."
  Ruling: helper path fallback instead of a "bridge" release — old devices keep every function
  until their first bundle — cost if wrong: one small branch in Go.
- Texts are short, simple English; no raw helper or Go error text.

### 4.10 Migration from an image without the package

The first install of the package (no previous version in dpkg) also:

- `preinst install`: moves our old unowned files from `/etc` (the overlay paths of the old
  image) to `<file>.pre-package`, so dpkg installs the new conffiles without a question; keeps
  `/etc/sudoers.d/emulationstation` working until the new file is in place (it is replaced in the
  same `dpkg -i`; `postinst` checks it with `visudo`).
- Units move from `/etc/systemd/system/` to `/lib/systemd/system/`: `postinst` removes the old
  unit files, runs `systemctl daemon-reload` and enables the units again (the old `*.wants/`
  links point to the removed paths).
- Conffiles that a later version drops are removed with `dpkg-maintscript-helper rm_conffile`
  (part of dpkg) in the maintainer scripts; a renamed drop-in uses `mv_conffile`.
- `postinst configure` (no previous version): removes `/usr/local/lib/emulationstation/*` files
  that the package now has under `/usr/lib`, `/usr/local/bin/emulationstation-web`, the deploy
  key, and the git update work folders; moves `firstboot.conf` and `build-report.txt` to
  `/var/lib/emulationstation-system/` (`/usr` is for package files only).

Ruling: device files that were under `/usr/local/lib/emulationstation` (`firstboot.conf`,
`build-report.txt`) move to `/var/lib/emulationstation-system/` — `/usr` holds only package
files — cost if wrong: two more paths to update in tests and in `50-finalize.sh`.

The migration is `/usr/lib/emulationstation/provision/migrate.sh`, run by `postinst` before the
provisioning when there is no previous version; it does nothing without the old folder.
Ruling: `sudoers.d/emulationstation` is moved like the other files; between `preinst` and the unpack
the web user has no sudo rule, and `postrm abort-install` moves every `.pre-package` file back when
the install fails before the unpack ends — dpkg runs as root, so nothing needs the rule in that
window — cost if wrong: a web UI action that needs `priv` fails during the install. Accepted risk:
a power loss between `preinst` and the end of the unpack leaves the device without our sshd, sudoers
(and other) drop-ins until the next dpkg run (`dpkg --configure -a` or a new install); sshd then
runs with the Debian defaults (port 22 is still closed by the firewall). After a `postinst` failure
the new conffiles stay and `dpkg --configure -a` finishes the job.
Ruling: the old signers file `/etc/emulationstation-web/update-signers` is copied to
`signers/device` (when that file is missing), not moved: the old git self-update still reads it
until plan 15 — cost if wrong: one stale file in a web user folder.
Ruling: the old signers file lies in a folder of the web user, but `signers/device` lets a key install
root packages. So root reads it with `O_NOFOLLOW|O_NONBLOCK` (perl, part of the essential
`perl-base`) and copies it only when the opened file belongs to root, is regular with one link,
≤ 1 MiB, and has only signer lines; a read as the web user could not prove who made the file —
cost if wrong: an owner who replaced the file by hand must copy it to `signers/device` again.
Ruling: only our known files are removed from the old folder; other files there stay, with a
warning — they may be the admin's — cost if wrong: an empty-looking old folder is left.
Ruling: listening services are not stopped by the migration — every old image purged and masked
them at build time already — cost if wrong: a service installed later by hand runs until reboot.

### 4.11 Security

- Root only installs files that are in a bundle whose manifest has a valid signature from the
  signers file and whose file hashes match the manifest. The check runs as root on a root-only
  copy (no time-of-check/time-of-use gap).
- `priv update-install` takes no argument (the staged path is fixed); the web user cannot choose
  which file root reads.
- Tar extraction: our own reader of the uncompressed tar (Bash: `tar -t` first; only regular
  files, only the names of 4.4, no `..`, no links); then `tar -x --no-same-owner
  --no-same-permissions` into the empty folder.
- `sudoers` does not change except the path (`/usr/lib/emulationstation/priv`).
- The signing key never goes into the image or the repository; only the signers file (public
  keys) does.

### 4.12 Online download (GitHub releases)

- Every 4 hours (first check 2 minutes after the start) the web service asks
  `https://api.github.com/repos/<owner>/<repo>/releases/latest` (no token, 60 requests per hour
  per IP are enough). It looks for the asset `emustation-<target>-<version>.esu`. If its version
  is newer than the installed one, every page shows a note, and the System page has the button
  "Download update".
- The download goes to the staging path of 4.6 (HTTPS only, redirects only to
  `github.com` / `*.githubusercontent.com`, size limit of 4.4, timeout 15 minutes). Then the same
  check and the same "Install update" button as for an upload. The download never installs by
  itself.
- No internet, a rate limit or a bad answer: the note says nothing; the System page shows
  "Could not check for updates." with the time of the last good check.
- Outgoing connections only; no new port is opened (hard rule 4).

### 4.13 GitHub Actions workflow

`.github/workflows/release.yml`:

- Trigger: a pushed tag `webui-vX.Y.Z`, and by hand (`workflow_dispatch`, builds without
  publishing).
- Jobs: `test`; then `bundle` as a matrix, one per target (`rpi4` and `vm-arm64` on
  `ubuntu-24.04-arm`, `vm-amd64` on `ubuntu-24.04`), each runs `./build.sh bundle <target>` (new:
  builds only the package and the bundle, no image) and uploads the unsigned `.esu` as a workflow
  artifact; then **one** job `release` (`needs: bundle`, environment `release`) downloads the
  three artifacts, signs them with `./build.sh sign`, creates the GitHub release of the tag and
  uploads the files. The key is only in this job; the owner approves once per release.
- Base package list: the bundle needs the package list of the base layer (4.4). A full image
  build writes it to `out/base-packages-<target>.list`; the owner commits it as
  `package/base-packages/<target>.list`. `./build.sh bundle` uses the committed file and fails if
  it is missing. A full build warns when its new list differs from the committed one.
- Release key: the private key is the secret `UPDATE_SIGNING_KEY` in a GitHub environment
  `release` with the owner as required reviewer (every signing run waits for the owner's click).
  The public key is in `package/update-signers`.
- Third-party actions are pinned to a full commit SHA. `permissions:` is `contents: write` only
  for the release step, `read` otherwise.
- The workflow also runs `./build.sh test` on pull requests and pushes (a separate job
  `test`); a release job runs only when `test` passed for the tag.
- `test.yml` runs on pull requests and on pushes to **branches** only (`branches: ['**']`), not
  on tag pushes.

Ruling: tag pushes do not start `test.yml` — `release.yml` already runs `./build.sh test` for the
tag as the gate of the release, so the same commit was tested twice for one tag — cost if wrong:
a tag push without `release.yml` (a tag that is not `webui-v*`) is not tested; such tags are not
used. The gate test in `release.yml` stays: a workflow cannot wait for another workflow of the
same commit, and a tag can point to a commit that was never pushed to a branch.

Ruling: the workflow signs with a key in GitHub secrets (owner decision) — fully automatic
releases — cost if wrong: whoever takes over the GitHub account or a workflow run can sign root
updates for all devices; the `release` environment with a required reviewer and pinned actions
lower this risk. To revoke a key: remove its line from `package/update-signers` and ship a bundle
signed with the other key.

### 4.14 Own bundles

The owner (or a fork) builds an own version of `emulationstation-system` from changed sources
with `./build.sh bundle <target>` and signs it with `./build.sh sign` and the own key. The device
accepts it when the own public key is in its signers file. The same rules apply: only our
package and its dependencies, only newer versions, the same checks and rollback.
Ruling: no upload of plain `.deb` files and no switch for unsigned bundles — a web login must
never become root — cost if wrong: other packages need SSH (`sudo apt install ./x.deb`).

## 5. Tests and checks

- bats: package build (tree, control fields, file modes, conffiles list); bundle build (manifest,
  dependency list with a stub `apt-get`, limits); `priv update-install` (good bundle, bad
  signature, wrong target, older version, extra file, link in tar, `..` name, too big, busy unit);
  `update-install` (dpkg call and flags, health check pass and fail, rollback, no `current.esu`,
  status lines); `preinst`/`postinst` migration on a fake root of an old image; `postinst` never
  writes device values (fake root with marker values).
- Go: bundle check (manifest parse, version compare, limits), upload handler, USB `.esu` listing
  and copy, status display, old-image text; removal of `internal/update` keeps all other tests
  green.
- Static image checks: `dpkg -s emulationstation-system` installed, `current.esu` present,
  no files left in `/usr/local/lib/emulationstation`, sudoers path, nftables drop-in.
- `docs/hardware-checklist.md`: update by upload and by USB on a Pi; a broken bundle (test build
  with a failing `postinst`) rolls back; SSH works during and after the update; first install on
  an old image over SSH.
- `lintian` on the package in `./build.sh test`.
- Go: GitHub release check (fake HTTP server: newer, same, older, missing asset, rate limit,
  redirect to a foreign host, too big), download to staging.
- bats: content rule (foreign package refused), `./build.sh bundle` with the committed base list,
  missing base list fails, `./build.sh sign` (key file and agent, stub `ssh-keygen`).
- The workflow file: `actionlint` in `./build.sh test`; every `uses:` pinned to a SHA (a check
  script).

## 6. Left to the builder

- The split of each `app-*.sh` into package part and image-only part, following 4.3.
- File layout inside `package/` and the Go packages for the bundle check.
- Exact UI layout of the Update section, in the existing style.
