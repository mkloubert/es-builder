# EmuStation Builder

License: AGPL-3.0-or-later, see LICENSE

EmuStation Builder makes a ready-to-use retro gaming system. It builds a disk image with
Debian 12 ("bookworm"), EmulationStation (RetroPie) with the EpicNoir theme, many emulators, and a
web page to manage the system.

- `rpi4`: image for the Raspberry Pi 4 (2 GB). It boots straight into EmulationStation.
- `vm-amd64` and `vm-arm64`: UEFI images for QEMU, UTM or VirtualBox. They are for testing the web
  UI, SSH and the firewall. Playing games in the VM is not a goal. The VM has only a few systems:
  NES, SNES, Game Boy, C64 (`vice`), Dreamcast (`flycast`) and PlayStation (`lr-pcsx-rearmed`).

What you get:

- EmulationStation with the EpicNoir theme, and emulators for many systems (NES to Dreamcast, arcade, home computers, DOS).
- A web UI at `https://<device>:11944` to upload ROMs, rename and scrape games, set up controllers,
  pair Bluetooth pads, restart or stop EmulationStation, change the Wi-Fi or open a hotspot (Pi
  only, page "Network"), and update the system.
- Shell tools for SSH sessions: `mc` (Midnight Commander) and `net-tools` (`ifconfig`, `netstat`).
  The sbin folders are at the end of `PATH`, so `ifconfig` works without the full path.
- SSH on port `11911`. A firewall that opens only 11911 and 11944 (and DHCP/DNS on `wlan0` for the
  hotspot network). fail2ban bans an address for one hour after 5 failed logins.

Source code: <https://github.com/mkloubert/es-builder>

## Requirements

- A Linux or macOS computer (amd64 or arm64).
  - macOS: Docker Desktop, OrbStack or Colima.
  - Linux: Docker.
- Free disk space for Docker: about 40 GB for `rpi4`, 20 GB for one VM image, 80 GB for `all`.
- A foreign CPU architecture needs binfmt/QEMU user emulation. `build.sh` sets it up for you
  (it starts the `tonistiigi/binfmt` container). Docker must be allowed to run privileged containers.
- Internet access during the build.

**Build time.** On the Pi, most emulators come as prebuilt RetroPie binaries, so the first Pi
image is much faster than a build from source. The VM images still build their few emulators from
source. On an amd64 computer the arm64 code runs under emulation, which is slower. The result of
this step is stored in a Docker volume (the base layer cache). Later builds reuse it and are much
faster. The cache changes only if the base scripts or the version pins change, or
if you use `--rebuild-base`.

## Set up `build.conf`

```
cp build.conf.example build.conf
```

Edit `build.conf`. The file is plain `KEY=VALUE`. Values are not executed.

- `USER_PASSWORD` is **required**. It is the password of the Linux user `emulationstation`
  (SSH, console, `sudo`).
- `USER_SSH_PUBKEY` (optional): your public SSH key, so you can log in without a password.
- `HOSTNAME`: the device name. Default `emulationstation`.
- `ES_AUTOSTART`: `yes` or `no`. Default **`no`**. With `yes`, the device boots straight into
  EmulationStation. With `no`, the screen (tty1) logs in user `emulationstation` by itself and
  shows a shell with a hint. To start EmulationStation there, type `emulationstation` (on tty1
  this starts it in its session, so the web UI can control it) or
  `exec /usr/lib/emulationstation/es-session`. While it does not run, the web UI shows
  "EmulationStation is off". It cannot start it, but all other pages work. If EmulationStation
  was started in another way (for example over SSH), the web UI shows "EmulationStation runs
  outside its session" and does not apply changes until you quit it. Games started from the
  EmulationStation menu are shown on the dashboard too, and "Stop game" ends them. Any other
  value stops the build.
  **Note:** older images always booted into EmulationStation. If you want that, set
  `ES_AUTOSTART=yes` before you build.
- `WEB_USER` and `WEB_PASSWORD`: login for the web UI. The defaults are `zocken` / `zocken`.
  Change them (here or later, see "Change the default access").
- `TLS_EXTRA_SANS` (optional): more names or IP addresses for the HTTPS certificate, separated by
  commas. Example: `emulationstation.fritz.box,192.168.178.50`. The certificate is valid for
  `HOSTNAME`, `HOSTNAME.local` and these entries. If you open the web UI under another name, the
  browser shows a warning.
  Note: `HOSTNAME.local` does **not** work on your network. The image has no mDNS (Avahi is
  removed on purpose). Open the web UI with the IP address of the device, or with the name your
  router gives it (for example `emulationstation.fritz.box`). Put that name or a fixed IP address
  in `TLS_EXTRA_SANS`, so the certificate fits.
- `SOURCE_URL`: the link to the source code in the footer of the web UI (AGPL-3.0, section 13).
  The default is this repository. If you publish a changed version, enter the URL of your fork.
  Empty means no link.
- `UPDATE_URL`, `UPDATE_SIGNERS`, `UPDATE_SIGNING_KEY`, `BUNDLE_SUFFIX` (optional): updates and
  the update bundle. See [Updates](#updates). The old keys
  `WEBUI_UPDATE_URL`, `WEBUI_UPDATE_SSH_KEY` and `WEBUI_UPDATE_KNOWN_HOSTS` are removed (a warning
  is shown if they are set). `WEBUI_UPDATE_SIGNERS` is the old name of `UPDATE_SIGNERS`.
- `WIFI_SSID`, `WIFI_PASSWORD`, `WIFI_COUNTRY` (optional): Wi-Fi. Empty means LAN with DHCP.
  The image connects to this network at boot (WPA2/WPA3 personal; open networks are not supported).
  On the Raspberry Pi, Wi-Fi is on from the first boot (the build and the first boot turn the
  radio on, which Raspberry Pi OS blocks by default). Set `WIFI_COUNTRY` to the two-letter code of
  your country (for example `DE`, `US`, `GB`). Without it, Wi-Fi uses fewer, safe channels.
  If you turn Wi-Fi off later (`sudo nmcli radio wifi off`), it stays off.
- `WIFI_MODE`, `HOTSPOT_SSID`, `HOTSPOT_PASSWORD` (optional, Raspberry Pi only): the own Wi-Fi
  hotspot. See [Wi-Fi hotspot](#wi-fi-hotspot). `WIFI_MODE` is `client` (default) or `hotspot`.
  `HOTSPOT_SSID` is 1 to 32 bytes long (default: the host name). `HOTSPOT_PASSWORD` is 8 to 63
  printable ASCII characters and is required for `hotspot`. A 64-digit hex key is not allowed
  here. On the VM images these keys are ignored.
- `SCREENSCRAPER_USER` and `SCREENSCRAPER_PASSWORD` (optional): account for the scraper.
- `LOCALE`, `TIMEZONE`, `KEYMAP`: system settings. The defaults are German.
- The "Upstream pins" at the end (image URLs, checksums, versions) are tested together. Change
  them only if you know why.

`build.conf` is ignored by git. It holds passwords, so do not share it.

## Build

```
./build.sh rpi4        # Raspberry Pi 4 image
./build.sh vm-amd64    # VM image for amd64
./build.sh vm-arm64    # VM image for arm64
./build.sh all         # all three, one after the other
./build.sh cert        # new server certificate only (see "Renew the certificate")
./build.sh test        # shellcheck, bats and Go tests in the builder container
./build.sh bundle rpi4 # only the update bundle of a target (see "Update bundle")
./build.sh sign out/emustation-rpi4-1.2.3.esu   # sign a bundle on this computer
```

Options:

- `--rebuild-base`: build the base layer again, even if it is in the cache.
- `--base-only`: build only the base layer (for development and tests).
- `--config FILE`: use another configuration file than `./build.conf`.

Everything runs in a privileged Docker container. Only `out/` and `secrets/` are written on your
computer. The cache lives in the Docker volume `emulationstation-cache`. To start from zero:
`docker volume rm emulationstation-cache`.

- To stop a build, press Ctrl+C (or run `docker stop <id>`). The running step cleans up first
  (mounts, loop devices), then the build ends. Wait for it; this can take a few seconds.
- Only one image build can run at a time, because all builds share the cache. A second build
  stops with a message.
- Old base layers of the same target are removed from the cache when a new one is saved.

### Outputs

In `out/`:

| File | What |
|---|---|
| `emulationstation-rpi4-<date>.img.xz` and `.img.xz.sha256` | Raspberry Pi image |
| `emulationstation-vm-<arch>-<date>.qcow2` | VM disk for QEMU/UTM (16 GiB virtual size, sparse) |
| `emulationstation-vm-<arch>-<date>.raw` | VM disk, raw (for VirtualBox) |
| `emulationstation-ca.crt` | CA certificate for your browser and OS |
| `build-report.txt` | Emulator modules that failed to build, xpadneo state, notes |
| `emustation-<target>-<version>.esu` | Update bundle of the target (not signed) |
| `base-packages-<target>.list` | Packages of the base layer (see "Update bundle") |
| `logs/` | One log per target and step |

Read `build-report.txt` after each build. If an emulator module failed, it is listed there and its
systems are missing in EmulationStation.

`secrets/` holds the CA key. It stays on your computer and is never put into an image. Keep it:
the same CA is used for all later builds, so you import it only once.

### Update bundle

Every image build installs the system files as one Debian package, `emulationstation-system`, from
an update bundle, and writes that bundle to `out/emustation-<target>-<version>.esu`. The image
keeps a copy as `/var/lib/emulationstation-system/update/current.esu`. The bundle holds the package
and the packages it needs that the base layer does not have. Finding and downloading them needs
internet, also during an image build.

- The version is `X.Y.Z` from the highest `webui-vX.Y.Z` tag (`0.0.0` without a tag), plus
  `+<BUNDLE_SUFFIX>` when that key is set.
- `./build.sh bundle <target>` builds only the bundle, without an image. It needs the list of the
  base layer packages in `package/base-packages/<target>.list`. A full image build writes this list
  to `out/base-packages-<target>.list`: copy it to `package/base-packages/<target>.list` and commit
  it. A full build warns when its new list differs from the committed one. The dependencies are
  found in a Debian 12 container (pinned in `builder/bundle-images.txt`; `rpi4` adds the Raspberry
  Pi OS archive).
- The builds make unsigned bundles. Only signed bundles can be installed on a device.
  `./build.sh sign <file.esu>` signs a bundle on this computer with `UPDATE_SIGNING_KEY` (a private
  SSH key outside this repository, for example `~/.ssh/emustation-release`; empty = the first key of
  your SSH agent). Give an absolute path or `~/…`. A relative path is taken from the repository
  root, not from the current folder, so it only works when it leads out of the repository, like
  `../keys/emustation-release`. A relative bundle file is taken from the current folder. The key
  never goes into a container; a key inside the repository is refused, because the builds mount the
  repository into a container.
  `./build.sh bundle` also signs the new bundle when `UPDATE_SIGNING_KEY` is set. A bundle that is
  signed already is not signed again.

What the package holds (the source is the folder `package/` of this repository):

- the web UI binary `/usr/bin/emulationstation-web`, the root helpers and scripts in
  `/usr/lib/emulationstation/`, and our systemd units in `/lib/systemd/system/`,
- our config files in `/etc` (sudoers, SSH, fail2ban, NetworkManager, the unit drop-ins) and the
  firewall `/etc/emulationstation-system/nftables.conf`. An update always installs the new version of
  these files; a hand edit is kept as `<file>.dpkg-old`,
- the provisioning scripts `/usr/lib/emulationstation/provision/`, which run after each install.

The package never changes device data: passwords, keys, the TLS files, Wi-Fi profiles, the values in
`web.conf`, `signers/device` and `/var/lib/emulationstation-system/` (`firstboot.conf`,
`build-report.txt`) stay as they are. Check the installed version on the device with
`dpkg -s emulationstation-system`.


### GitHub release workflow (owner setup)

`.github/workflows/test.yml` runs `./build.sh test` on every push to a branch and on every pull
request. A tag push starts only `release.yml`, which runs the tests itself before the release.
`.github/workflows/release.yml` runs on a tag `webui-vX.Y.Z`: it tests, builds the bundle of each
target (unsigned, no secrets), then signs the bundles and makes a GitHub release with them. One
time setup:

1. Make a release key with no passphrase: `ssh-keygen -t ed25519 -N '' -f ~/.ssh/emustation-release`.
2. In the GitHub repository, make the environment `release` (Settings, Environments) and add
   yourself as a required reviewer. Under "Deployment branches and tags" choose "Selected
   branches and tags" and add one rule with the ref type **Tag** (not Branch, the default) and
   the pattern `webui-v*`. Without it the release job stops with "Tag ... is not allowed to
   deploy to release due to environment protection rules". Add the secret `UPDATE_SIGNING_KEY`
   to this environment: the content of the private key file. Then delete the private key file
   from any shared place and keep one copy safe.
3. Put the public key (`~/.ssh/emustation-release.pub`) into `package/update-signers` as one allowed signer
   line (`release ssh-ed25519 AAAA...`). Only images built after this change trust the key.
4. Commit the base package lists `package/base-packages/<target>.list` (see above). The bundle job
   stops without them.
5. Optional: a tag ruleset (Settings, Rules) so that only you can create tags `webui-v*`.
6. Push the tag: `webui-vX.Y.Z`. Open the run and approve the `release` job. A tag that has a
   release already makes the job fail. It never overwrites a release.

Only the `release` job can read the key. It writes the key to a temporary file with mode 0600
outside the checkout and removes it at the end, also when a step fails. A run started by hand
(`workflow_dispatch`, also on a tag) only builds the bundles as artifacts. The tag must be exactly
`webui-vX.Y.Z` and point at the built commit, and the release must hold exactly the three bundles of
that version (`scripts/check-release-tag.sh`).

The `ubuntu-24.04-arm` runners are free on public repositories. A private repository may need a
paid plan for them.

Releases normally come from `main`. The `release` job checks the signatures of the bundles against
`package/update-signers` before it makes the release, and it fails early when that file has no key.
A tag with a lower version than the highest `webui-v*` tag (a fix of an old line) is not marked as
the "latest" release.

#### First release checklist

- [ ] Release key without a passphrase, environment `release` (required reviewer, tags `webui-v*`)
      and the secret `UPDATE_SIGNING_KEY` (steps 1 and 2 above).
- [ ] The public key is in `package/update-signers` (step 3).
- [ ] Three full image builds (`rpi4`, `vm-amd64`, `vm-arm64`), and `package/base-packages/*.list`
      committed (step 4).
- [ ] The Maintainer e-mail in `package/DEBIAN/control.in` is set (it is a placeholder today).
- [ ] `./build.sh test` ran once (it runs lintian and actionlint in the container).
- [ ] A locally signed test bundle is installed on a Pi and on a VM by upload, by USB and by SSH,
      and one rollback is forced with a broken test bundle.
- [ ] The first tag run is watched, including the jobs on `ubuntu-24.04-arm`.

## Flash the Raspberry Pi image

Check the file first:

```
cd out && sha256sum -c emulationstation-rpi4-*.img.xz.sha256
```

(macOS: `shasum -a 256 -c ...`.)

With **Raspberry Pi Imager**: choose "Choose OS", then "Use custom", pick the `.img.xz` file, and
choose the SD card. When Imager asks about OS customisation, say no: the image is already set up.

With the command line (Linux):

```
xz -dc out/emulationstation-rpi4-<date>.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
```

**Warning:** `dd` overwrites the device without asking. Check the device name with `lsblk` (macOS:
`diskutil list`, device `/dev/rdiskN`) and make sure it is your SD card and not a system disk.

Put the card into the Pi 4, connect the network and a screen, and power on. On the first boot the
root partition grows to fill the card, SSH host keys are made, and your boot file is read (see below).
The first start takes a little longer.

## C64 joysticks (VICE)

VICE starts with two keyboard joysticks:

| C64 port | Keys | Fire |
|---|---|---|
| Port 1 | W, S, A, D | Return |
| Port 2 (most games) | arrow keys | Space |

"Swap native joystick ports" is off at every start (VICE menu: Machine settings → Joystick
settings, or Alt+J). While these keysets are on, the keys above move the joystick and do not
reach the C64 keyboard. So use the C64 RETURN key on the pad: pad button 2 (in SDL order; which
physical button this is depends on the pad). Another pad button opens the VICE menu (there you
can also quit). Game pads do not move a C64 joystick in this setup.

## C64 music (`.sid` files)

`.sid` files are C64 music, not games. Every image with the C64 emulator VICE has an extra system
"Commodore 64 Music" (`c64music`, folder `~/RetroPie/roms/c64music/`). Upload `.sid` files in
the web UI like ROMs. In EmulationStation they start in VICE's SID player `vsid`. The web UI does
not scrape this system, because ScreenScraper has no data for SID music.

## Use the VM images

- **QEMU or UTM:** use the `.qcow2` file. It has a virtual size of 16 GiB, so the root file system
  grows to 16 GiB at the first boot. Use UEFI firmware (OVMF for amd64, AAVMF for arm64). Example:

  ```
  qemu-system-x86_64 -machine q35 -accel kvm -cpu host -m 2048 -smp 2 \
    -bios /usr/share/ovmf/OVMF.fd \
    -drive file=emulationstation-vm-amd64-<date>.qcow2,format=qcow2,if=virtio \
    -netdev user,id=n0,hostfwd=tcp::11911-:11911,hostfwd=tcp::11944-:11944 \
    -device virtio-net-pci,netdev=n0 -device virtio-gpu-pci
  ```

- **VirtualBox:** use the `.raw` file. It is not enlarged, so enlarge it before the first boot,
  for example `truncate -s 16G emulationstation-vm-amd64-<date>.raw`, then
  `VBoxManage convertfromraw emulationstation-vm-amd64-<date>.raw vm.vdi --format VDI`. Enable EFI
  in the VM settings. (You can also resize the VDI with `VBoxManage modifymedium disk vm.vdi --resize 16384`.)
- If the disk is smaller than 8 GiB, the first boot logs a warning
  (`journalctl -u emulationstation-firstboot`) and the root does not grow. Make the VM disk
  bigger (16 GiB) and reboot: the root file system then grows by itself.
- The serial console is active. There is usually no Bluetooth adapter in a VM, and the web UI says so.
- USB stick in UTM: add the stick image as a new drive with the interface **USB** and do **not**
  tick "Removable" (that makes a CD drive, and the web UI cannot read it). Use FAT32 or exFAT.

## Import the CA certificate

The web UI uses HTTPS with a certificate that is signed by your own CA. Without the CA in your
system, the browser shows a warning, and login over HTTPS is not trusted. Import
`out/emulationstation-ca.crt` once. It stays valid for 10 years and works for every image you build
with the same `secrets/` folder.

- **macOS:** double-click the file, add it to the "login" or "System" keychain, open it, expand
  "Trust" and set "When using this certificate" to "Always Trust". Or:
  `sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain out/emulationstation-ca.crt`
- **Windows:** double-click the file, "Install Certificate", store location "Local Machine", place
  it in "Trusted Root Certification Authorities". Or run `certmgr.msc` and import it there.
- **Linux (Debian/Ubuntu):** `sudo cp out/emulationstation-ca.crt /usr/local/share/ca-certificates/emulationstation-ca.crt && sudo update-ca-certificates`.
  Fedora: copy to `/etc/pki/ca-trust/source/anchors/` and run `sudo update-ca-trust`.
- **Firefox** (all systems) has its own store: Settings, Privacy & Security, Certificates, "View
  Certificates", "Authorities", "Import", and tick "Trust this CA to identify websites".
  Chrome and Edge use the system store.
- **Android:** Settings, Security, Encryption & credentials, "Install a certificate", "CA certificate".
  Chrome on Android uses it. Some apps ignore user certificates.
- **iOS/iPadOS:** open the file (send it to the device), allow the profile in Settings, install it, then
  Settings, General, About, Certificate Trust Settings, and switch on full trust for "EmuStation Builder Local CA".

## First boot and `emulationstation.txt`

To set Wi-Fi, host name and passwords without a keyboard, put a file `emulationstation.txt` on the
boot partition. The Pi card shows this partition (`bootfs`) on every computer. For a VM it is the
EFI partition.

1. Find `emulationstation.txt.example` on the partition. Copy it to `emulationstation.txt`.
2. Remove the `#` in front of the lines you want and change the values. The comments in the file
   explain every key.
3. Put the card back and boot.

Keys: `HOSTNAME`, `WIFI_SSID`, `WIFI_PASSWORD`, `WIFI_COUNTRY`, `WIFI_MODE`, `HOTSPOT_SSID`,
`HOTSPOT_PASSWORD`, `TIMEZONE`, `KEYMAP`, `USER_PASSWORD`, `WEB_USER`, `WEB_PASSWORD`. Unknown keys
are ignored.

- The file is read at **every** boot, not only the first one. So you can change the Wi-Fi later.
- The hotspot keys work only on the Raspberry Pi. Keys are applied in this order: client keys,
  hotspot keys, then `WIFI_MODE`. `HOTSPOT_SSID=` with an empty value removes the hotspot (the Pi
  then joins the Wi-Fi network). To change `HOTSPOT_SSID`, set `HOTSPOT_PASSWORD` too.
- On the Raspberry Pi, set `WIFI_COUNTRY` together with the Wi-Fi lines. If it is missing, the
  country from `build.conf` is used.
- After it was used, the file is renamed to `emulationstation.txt.applied`. In that copy all
  passwords are `***`. Lines that could not be used are listed at the end with the reason.
- Until the boot, passwords are readable in the file by anyone who holds the card.
- If you change `HOSTNAME`, the certificate stays the same. The new name is valid only if it was in
  `HOSTNAME` or `TLS_EXTRA_SANS` when you built the image. Otherwise the browser shows a
  certificate warning (the boot log says so). Add the name to `TLS_EXTRA_SANS` and build again, or
  renew the certificate.

## Wi-Fi hotspot

The Raspberry Pi can open its own Wi-Fi network, so you can use a phone or a laptop without a
router or internet. The Pi does only what `WIFI_MODE` says: **either** it joins a Wi-Fi network
(`client`) **or** it opens the hotspot (`hotspot`), never both. It never switches on its own.
There is no default hotspot password, so without `HOTSPOT_PASSWORD` no hotspot is opened.

- The hotspot uses WPA2 on 2.4 GHz, channel 6.
- Join it with the SSID and password you set. The phone gets an address by DHCP.
- Web UI: `https://10.42.0.1:11944`. SSH: `ssh -p 11911 emulationstation@10.42.0.1`.
- There is **no internet** over the hotspot. Nothing is forwarded.
- Set it in `build.conf`, in `emulationstation.txt`, or on the web UI page "Network".
- The certificate has the IP `10.42.0.1` only if you made it in an image build (`./build.sh rpi4`).
  A certificate from `./build.sh cert` does not get it, so the browser can show a warning.

Page "Network" (only on a Pi): choose "Join a Wi-Fi network" or "Open own hotspot", and set both
network names and passwords. A password field is always empty; empty means "keep the saved
password". If you change a network name, enter its password again. "Forget this network" removes
a saved network (it asks first).
**Warning:** after you save, the connection drops. Wrong settings can only be fixed with a cable
or with `emulationstation.txt` on the SD card. There is no automatic undo.

Wi-Fi passwords are stored only as the derived WPA key (64 hex digits), never as plain text.
Only a device built from a new image stores the key only. On an old image the plain client
password stays, because its Network page cannot save and its old `firstboot` writes plain text.
On a device without Wi-Fi (VM) or on an old image the page only shows a short note.

## Ports and security

- Only two TCP ports are open from outside: **11911** (SSH) and **11944** (web UI, HTTPS only).
  Ping (ICMP and ICMPv6) is allowed. Everything else is dropped.
  One exception, for the hotspot: DHCP (UDP 67) on `wlan0`, and DNS (port 53) on `wlan0` only for
  the hotspot network 10.42.0.0/24. In client mode nothing listens there.
- Root login over SSH is off. `sudo` asks for the password. Only `reboot`, `poweroff` and the
  helper of the web UI run without it.
- **5 failed logins** (SSH or web UI) from one address ban that address for **1 hour** on that port (SSH failures block SSH, web failures block the web UI).
  You can allow an address again in the web UI (System → Blocked logins).
- Basic Auth is only accepted over HTTPS.
- All devices made from one image share the same web server key. Do not expose the device to the
  internet. For a shared image, build your own.

Connect with SSH: `ssh -p 11911 emulationstation@<device>`.

## Change the default access

- **Web UI login:** open the Settings page in the web UI and set a new user and password. On the
  device you can also run `emulationstation-web passwd --config /etc/emulationstation-web/web.conf`
  (it asks for the user and the password twice; run it as the user `emulationstation`). Or set
  `WEB_USER` and `WEB_PASSWORD` in `emulationstation.txt`.
- **Linux password (SSH, console):** log in over SSH and run `passwd`. Or set `USER_PASSWORD` in
  `emulationstation.txt`.

## Renew the certificate

The server certificate is valid for 825 days. To make a new one without a new image:

```
./build.sh cert
```

It uses the existing CA, so you do not import anything again. The command prints the `scp` and
`ssh` commands that copy `server.crt` and `server.key` to the device and restart the web service.
Replace `<device>` in them with the IP address or name of the device.

## Controllers

- `controllers/templates/` holds ready mappings for Xbox 360, Xbox One and Xbox Series pads, and
  DualShock 4 and DualSense pads (USB and Bluetooth). 8BitDo pads in X-Input mode use the Xbox 360
  mapping. They work in EmulationStation and RetroArch without the setup wizard. See the README in
  that folder for details.
- `controllers/custom/` is for your own mappings. Export a mapping on the Controllers page of the
  web UI, put the file here and build again. A custom file wins over a template with the same GUID.
- An unknown controller gets the EmulationStation wizard "Configure Input" at start.
- Bluetooth pads: pair them on the Controllers page of the web UI (scan, then pair). The Pi 4
  has Bluetooth on board. Sony pads use the kernel driver. Xbox pads over Bluetooth use the
  `xpadneo` driver, which is built for the Pi kernel (DKMS).
- **xpadneo caveat:** if the build of `xpadneo` fails, the build report says so. Xbox pads then work
  over USB only. Over Bluetooth, ES uses the USB mapping by name: the buttons are wrong, and the
  wizard does not appear. The "reset" button in the web UI does not help in this case. Connect a USB
  keyboard and use the ES menu "Configure Input" for the pad, or fix `xpadneo` and build again.

## CPU speed and heat (Pi 4)

The Pi 4 slows down by itself when it gets too hot (from about 80 °C). The dashboard shows if
this happens now, and also if the power supply is too weak (read with `vcgencmd get_throttled`
through the root helper).

To keep the Pi cooler, open the System page, tab "CPU", and choose a top CPU speed: Max, 1200,
1000, 800 or 600 MHz. It works at once, and it stays after a reboot (saved in
`/var/lib/emulationstation-cpu/max-mhz`, applied at boot by `emulationstation-cpu.service`).
Lower speeds make heavy games slower. A heat sink or a fan helps more than a lower speed.
The web UI never changes `config.txt` and never sets a speed above the board's own top speed.
The VM images do not show the tab.

## Updates

The device installs an update bundle (`.esu`, see [Update bundle](#update-bundle)). The bundle
holds the package `emulationstation-system` with the web UI and all system files. There are three
ways to get the file, and one way to install it. Only a **signed** bundle is installed, and only a
newer version. The update never installs by itself: you always click "Install update".

Get the file (System page, section "Update"):

1. **Upload:** choose the file in "Update file (.esu)" and click "Upload and check".
2. **USB stick:** copy the file to the main folder of the stick. On the USB page click "Find update
   files" for the stick, then "Use this update file". Nothing on the stick is changed or deleted.
3. **Online:** the web UI asks the GitHub releases of `UPDATE_URL` 2 minutes after the start and
   then every 4 hours. If a newer version for this device is there, every page shows a note and
   the System page has "Download update". The download goes to the same place as an upload (HTTPS
   only, at most 300 MB). It needs an internet connection and sends no login or token. If the check
   does not work, the page says "Could not check for updates." and you can still use 1 or 2.

Then the page shows version, device, signer, packages and size. Click "Install update".

What is checked (the web UI first, then the root helper again on its own copy):

- the format and the manifest, the device type (`rpi4`, `vm-amd64`, `vm-arm64`) and the size,
- the version is newer than the installed one (an older or equal version is refused),
- the bundle format. "This update needs a newer image." means the bundle has a newer format than
  this image understands. Install a newer image first,
- the SSH signature, against the signers files `/etc/emulationstation-system/signers/release` (the
  release key of this project) and `signers/device` (your own key, from `UPDATE_SIGNERS`),
- the content: only the package `emulationstation-system` and the packages it needs, and each file
  against its checksum. A bundle with other packages is refused.

If no signer is on the image, the page says "Updates are off. This image has no update key."

While it runs, the page shows the progress (it reloads by itself). The web UI restarts during the
update, so the page may be away for a moment. After the install the device checks itself (sudo
rules, SSH, firewall, the services and the web UI) within 2 minutes. If that fails, the
**previous bundle is installed again** by itself. The status texts are:

- "Version X is installed." Then: "Restart the device to finish the update." (shown after every
  successful update, because some network settings work only after a restart), with the button
  "Restart now",
- "The update failed. The old version runs again." (rolled back),
- "The update failed. Connect with SSH and look at journalctl -u emulationstation-update." (no
  older bundle, or the rollback failed too). SSH and the firewall are never stopped by an update.

The two last bundles stay on the device as `current.esu` and `previous.esu` in
`/var/lib/emulationstation-system/update/`.

### Install over SSH

Over SSH (port 11911), as root with `sudo`:

```bash
scp -P 11911 emustation-rpi4-1.2.3.esu emulationstation@<device>:/tmp/
ssh -p 11911 emulationstation@<device> sudo /usr/lib/emulationstation/update-install --file /tmp/emustation-rpi4-1.2.3.esu
```

It does the same checks and the same install as the web UI. The install runs as the system unit
`emulationstation-update`, not in your session, so it goes on (and rolls back if needed) when the
connection drops. The command waits for the result and prints it; the exit code is 0 only when the
update is installed. The log is in `journalctl -u emulationstation-update`.

### First install on an image from before the package

An image that has no `update-install` yet cannot use the way above. Move it to the package by
hand, once (as root, with `sudo`).

First check the bundle. Download it only from the release page of this repository. Then check the
signature on your computer. Put the signer line from `package/update-signers` (for example
`release ssh-ed25519 AAAA...`) into a file `signers`, unpack the bundle, and run:

```bash
mkdir chk && tar -xf emustation-rpi4-1.2.3.esu -C chk
ssh-keygen -Y verify -f signers -I release -n emustation-update -s chk/manifest.sig < chk/manifest
sha256sum chk/debs/*.deb   # compare with the FILE= lines in chk/manifest
```

It must print "Good "emustation-update" signature for release". Then install:

```bash
scp -P 11911 out/emustation-rpi4-1.2.3.esu emulationstation@<device>:/tmp/
ssh -p 11911 emulationstation@<device>
mkdir /tmp/esu && tar -xf /tmp/emustation-rpi4-1.2.3.esu -C /tmp/esu
sudo dpkg -i -G --force-confdef --force-confnew --force-confmiss /tmp/esu/debs/*.deb
sudo reboot
```

`-G` (`--refuse-downgrade`) skips a package that is already newer on the device (for example after
"Upgrade packages"), so nothing is downgraded; dpkg says "will not downgrade …, skipping" and goes on.
This command does not order the packages by their Pre-Depends. That is fine for our bundles,
because the packages they pre-depend on (such as `dpkg`, `libc6`, `debconf`) are already on every
image. If dpkg still says "pre-dependency problem", install the named package's `.deb` first with
`sudo dpkg -i`, then run the command again.
Use the bundle of the device's target. The first install moves the old system: our old files in
`/etc` are kept as `<file>.pre-package`, the old units and the old files under `/usr/local` are
removed, `firstboot.conf` and `build-report.txt` move to `/var/lib/emulationstation-system/`, the
old SSH deploy key of the self-update and its work folders are removed, and the old signers file
is copied to `/etc/emulationstation-system/signers/device` (only when root made it and it has only
signer lines). Your other data stays. If the install stops before the files are unpacked, the old
files in `/etc` come back. If it stops later (in the setup step), the new files stay: fix the cause
(see the dpkg output) and run `sudo dpkg --configure -a`.

After this, all later updates use the web UI or `update-install`.

### Signing, own keys and own bundles

- **Release bundles** are built and signed by the GitHub workflow (see
  [GitHub release workflow](#github-release-workflow-owner-setup)). Images trust the release key
  from `package/update-signers`.
- **Your own key:** make a key (`ssh-keygen -t ed25519 -f ~/.ssh/my-update-key`). Put the public
  key into a file of this repository in `update-keys/` (one signer line, the `allowed_signers`
  format: `<name> ssh-ed25519 AAAA...`) and set `UPDATE_SIGNERS` to it. The next image trusts it
  (`signers/device`). Set `UPDATE_SIGNING_KEY` to the private key (outside this repository).
- **Own bundles:** change the sources, then `./build.sh bundle <target>`. Set `BUNDLE_SUFFIX` (for
  example `own.1`) so that the version is `X.Y.Z+own.1`: a suffix makes it newer than `X.Y.Z`. Then
  sign it: `./build.sh sign out/emustation-<target>-<version>.esu`. Install it like any bundle.
  There is no way to install an unsigned bundle or a plain `.deb` file from the web UI on purpose:
  a web login must never become root. For other packages use SSH (`sudo apt install ./x.deb`).
- **Online source:** `UPDATE_URL` (default this repository) is the GitHub repository whose releases
  the device asks. Empty turns the online check off. Only `https://github.com/<owner>/<repo>`
  is allowed. On the device the key is `UPDATE_URL` in `/etc/emulationstation-web/web.conf`.

The version of the running web UI is shown on the System page. On the device you can also run
`emulationstation-web version`.

## Custom web UI

You can change the look and the texts of the web UI with your own files. Every file you do not
give comes from the web service itself.

- Put the files into `webui-custom/` in the repository, with the same paths as in
  `webui/internal/web/`: `templates/…` (only `.html`) and `static/…`. Example:
  `webui-custom/templates/dashboard.html` replaces the dashboard, and `webui-custom/static/logo.png`
  is served as `/static/logo.png`. Only `templates/` and `static/` are allowed, and symlinks stop
  the build. See `webui-custom/README.md`.
- The build copies the folder to `/home/emulationstation/webui-custom/` on the device. You can
  change the files there over SSH. A new image replaces this folder with the files from the
  repository.
- Templates are loaded when the service starts. After a change, open the System page, tab
  "Web UI", and click "Reload web UI". Static files are read on every request, but browsers keep
  them for one day: reload the page without the cache.
- If your templates have an error, the web UI uses the built-in templates. The System page says
  so, and the error is in the web UI log (System → Logs).
- Tailwind classes in your templates get CSS only when the files are in `webui-custom/` at build
  time. On the device, use the classes that already exist or your own CSS file.
- Your templates get the same data as the built-in ones. A later update can change this data, so
  check your templates after an update.
- Custom templates from before the redesign ("Noir Grid") must be adapted to the new markup and
  CSS classes. `navItem.Icon` now holds a Lucide icon name, so a copied custom layout must use
  `{{icon .Icon}}`. The `icon` function knows only the icons of the built-in sprite
  (`webui/assets/icons.txt`). Add more with `webui/scripts/icons.sh`. The layout blocks
  `subtitle` and `actions` are optional. The layout renders `actions` twice (top bar on a
  computer, under the subtitle on a phone), so use no `id` in it. `panelHead` ignores its
  first argument (the old panel number); the option `step:<n>` shows a number chip. Remove the
  number chips from copied templates: numbers are only for steps the user works through.
- The `toast` event of `HX-Trigger` is now an object `{"msg", "kind", "field"}` (`kind` is `ok`,
  `error` or `info`; an error toast stays until it is closed). The old form, a plain string, still
  shows as `info`.
- The dashboard data (`.Data`) has a new field `Ready` for the "Ready to play" panel (template
  `ready`). A custom dashboard without it still works.
- `UI_DIR` in `/etc/emulationstation-web/web.conf` (default
  `/home/emulationstation/webui-custom`) is the folder. An empty value turns custom files off.

### Themes

A theme changes the look without a copy of `layout.html`. It uses three hook files. Each one
holds one `define` and gets the page data (`.Title`, `.SourceURL`, …):

| File | Template | Where it is shown | Built-in content |
|---|---|---|---|
| `templates/partials/theme_head.html` | `theme-head` | last element of `<head>`, after `app.css` | the `color-scheme` and `theme-color` meta lines |
| `templates/partials/theme_logo.html` | `theme-logo` | sidebar, phone bar and phone menu | the EMUSTATION word mark |
| `templates/partials/theme_about.html` | `theme-about` | page "About & licenses", after the third-party licenses | empty |

- Your `theme_head.html` replaces the meta lines too. Give your own `color-scheme` and
  `theme-color`, or leave them out.
- Your CSS comes after `app.css`, so it wins. Change the colors with the variables on `:root`
  (`--color-bg`, `--color-fg`, `--color-accent`, … see `webui/assets/input.css`).
- Add `?v=<n>` to your CSS link and raise it after each change. Browsers keep static files for
  one day.
- Load files only from `/static/`. Files from the internet are blocked.
- Put the notices of your fonts and images into `theme_about.html`. Ship the license files in
  `static/`.
- Do not copy `layout.html` for a theme. A copy does not get later layout changes. An old copy
  still works and keeps its own head and logo.

Example `templates/partials/theme_head.html`:

```html
{{define "theme-head"}}<meta name="color-scheme" content="light">
<meta name="theme-color" content="#1d4ed8">
<link rel="stylesheet" href="/static/mytheme/theme.css?v=1">{{end}}
```

## About & licenses

The page "About & licenses" (`/about`) is reachable from every page. It shows the copyright, the
note that there is no warranty, a link to the source code (from `SOURCE_URL`), the text of the
AGPL and the licenses of the embedded third-party parts.

## Import from a USB stick

You can copy games and BIOS files from a USB stick to the device. Nothing happens by itself. You
start the import in the web UI, on the page "USB".

Supported file systems: FAT32, exFAT and NTFS. If the build report has a line
`usb ntfs3 missing for kernel ...`, NTFS sticks do not work on that image. Use FAT32 or exFAT.

An NTFS stick that was not ejected safely on Windows (or a Windows PC with "Fast Startup") is
"dirty", and the device cannot mount it. The job then says "The USB stick could not be mounted.
... An NTFS stick that was not ejected safely on Windows cannot be mounted." To fix it, plug the
stick into the Windows PC and use "Safely Remove Hardware" (eject) before you pull it out. If
that does not help, run `chkdsk /f X:` on Windows (`X:` is the drive letter of the stick).

Stick layout:

```
emulationstation/
  README.txt          written by the device (how to use the stick)
  roms/<system>/...   for example roms/snes/Zelda.zip or roms/psx/Game/Game.cue
  bios/...            BIOS files
  import-report.txt   written by the device after each import
```

- `<system>` is a system name like in `~/RetroPie/roms/<system>` (for example `snes`, `psx`).
  Sub folders below `roms/<system>/` are allowed. They stay as they are on the device
  (`roms/psx/Game/Game.cue` becomes `~/RetroPie/roms/psx/Game/Game.cue`). Games in sub folders
  work in the web UI like other games: the page "Games" lists them, and you can rename, delete,
  start and scrape them. Deleting such a game also deletes its disc files, and the sub folder when
  it is empty then.
- Scripts (files that end in `.sh`, for example for the system `ports`) are never "ready". They
  always need a decision on the review page, with the note "This file is a script. It runs as a
  program when started."
- BIOS files go directly into `bios/`. The only sub folder that works is `bios/dc/` (Dreamcast).
  Other sub folders are skipped.
- A stick made for the RetroPie USB service (`retropie/roms/`, `retropie/BIOS/`) is read too. Its
  BIOS folder is `retropie/BIOS`. If the stick has both folders, `emulationstation/` is used and
  `retropie/` is ignored.
- Links are never followed. If `emulationstation` is a link or a file, or if only `retropie` is a
  link or a file, or if `roms` or `bios` is one, the import stops with the message "The stick has
  a link or file named X. Remove it on your PC." A `retropie` link next to a real
  `emulationstation/` folder is only ignored. A folder named `README.txt` or `import-report.txt`
  gives the message "The stick has a folder named X. Remove it on your PC."

How to use it:

1. **Prepare.** Plug in a new stick and click "Import" on the page "USB". The device sees that
   the stick has neither an `emulationstation/` nor a `retropie/` folder and creates
   `emulationstation/`, with a folder for every system and
   a `README.txt`. Then it stops.
2. **Fill the stick on your PC.** Copy ROMs into `emulationstation/roms/<system>/` and BIOS files
   into `emulationstation/bios/`.
3. **Import.** Plug the stick in again and click "Import". The device copies the files to the SD
   card. When the job is done, the job page shows a button "Review files". Click it, check the
   systems and names, then click "Apply", like after an upload.
   Each file gets a status in `import-report.txt` on the stick: `staged`, `needs review`,
   `skipped: <reason>` (for example `skipped: damaged archive` for a ZIP that cannot be read, or
   `skipped: archive is too large when unpacked` for a ZIP above `MAX_EXTRACT_MB`),
   `bios saved`, `bios overwritten` or `bios skipped: already imported`.
4. Remove the stick. Every job (also "Prepare" and a job with an error) unmounts the stick at the
   end; the job log then says "You can remove the USB stick now." You only need "Eject" when a
   stick is still mounted, for example when the job log says "Could not unmount the USB stick".
   The page "USB" shows "Eject" only then. After a restart nothing is mounted.

Re-import: you can import the same stick again after you add more files. Files that are already
on the device (same place, same size) are found before copying and skipped. This works for ZIPs
that the device unpacks too: when every file in the ZIP is already on the device (same place,
same size), the ZIP is not copied (`skipped: already imported`). Only new files are copied, and
the free space check counts only them. A ZIP that is skipped (too large when unpacked, too many
files, damaged) counts 0 in the free space check and does not stop the import. A BIOS file with the same name and size is
skipped. A BIOS file with another size is overwritten, because the stick is the newer source.

Nothing is deleted from the stick. The device writes only `emulationstation/README.txt`,
`import-report.txt` and empty folders. The stick is mounted without `exec`, `suid` and `dev`.

Limit: `USB_MAX_FILES` in `/etc/emulationstation-web/web.conf` (default `20000`) is the largest
number of files in one import. Above it, the import stops before it copies anything.

Only use games you own; an image or stick with ROMs is for you only.

## Tests

- `./build.sh test` runs shellcheck, the license header check, the workflow checks
  (`scripts/check-workflows.sh`, `actionlint`), the bats tests and the Go tests
  (`go vet`, `go test -race`) in the builder container.
- Static checks of a finished image (read only, in the builder container):
  ```
  test/rpi4-static.sh --stage app out/emulationstation-rpi4-<date>.img.xz
  test/vm-static.sh --stage app out/emulationstation-vm-amd64-<date>.qcow2
  ```
  `--stage base` checks only the base layer. The scripts print PASS or FAIL per check.
- VM smoke test: boots the VM image headless in QEMU and checks the web UI, SSH, the firewall, the
  bans and the boot file. QEMU runs on **your** computer, so install it first
  (Debian/Ubuntu: `sudo apt install qemu-system-x86 qemu-system-arm ovmf qemu-efi-aarch64`;
  macOS: `brew install qemu`). It uses KVM on Linux and HVF on macOS when the CPU architecture of the
  image is the same as yours. Otherwise it uses slow software emulation. Build with the smoke
  configuration, then run the test:
  ```
  ./build.sh vm-amd64 --config test/fixtures/build.conf.smoke
  test/vm-smoke.sh out/emulationstation-vm-amd64-<date>.qcow2
  ```
  The test uses a copy of the image and deletes it at the end. See the header of
  `test/vm-smoke.sh` for details.
- Things that only real hardware can show are in [docs/hardware-checklist.md](docs/hardware-checklist.md).
  Please go through that list with a Pi 4 after each larger change.

## What is verified, and what is not

The scripts and the unit tests are checked automatically. These parts were never run on real
hardware by the author of the code and are listed in the hardware checklist: the Pi boot, the game
start from the web UI on a real terminal, Bluetooth and controller templates on real pads, Wi-Fi
setup through NetworkManager, emulator speed and temperature (N64 and PSP depend on the game), and
the VM display. The most important open points:

- The images use Debian 12 ("bookworm"). It gets LTS security updates until 2028-06-30.
- On the Pi most modules come as RetroPie binaries. A module without a binary is built from
  source and listed in `out/build-report.txt` ("built from source, no binary"). A module that
  fails is skipped and listed there too.
- SDL 2.26 and newer writes a CRC field into controller GUIDs. The templates were made for this,
  and the name of the controller is used as a fallback.


## License

EmuStation Builder is free software under the **GNU Affero General Public License, version 3 or
later** (AGPL-3.0-or-later). See the file `LICENSE`. If you run a changed version as a network
service, you must offer the source of your version to its users. The web UI shows a link to the
source in its footer; set `SOURCE_URL` in `build.conf` for your fork.

Third-party parts keep their own licenses. The image contains RetroPie, many emulators and the
EpicNoir theme. **EpicNoir is licensed under CC BY-NC-SA 4.0 (non-commercial).** So you must not
distribute the images commercially. Build your images for your own use.

The third-party parts that are embedded in the web UI (fonts, icons, scripts) and their licenses
are listed in `webui/internal/legal/THIRD-PARTY-NOTICES` and on the web UI page "About & licenses"
(`/about`).

Source code: <https://github.com/mkloubert/es-builder>
