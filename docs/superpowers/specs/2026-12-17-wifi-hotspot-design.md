# EmuStation Builder – Wi-Fi hotspot and network page (Raspberry Pi) – Design

License: AGPL-3.0-or-later, see LICENSE

As of: 2026-12-17 · Status: approved by the owner (chat, 2026-12-17)

This spec changes the Wi-Fi parts of the main spec `2026-10-27-emulationstation-image-design.md`
and of `2026-10-31-rpi-wifi-on-design.md`. Where they disagree, this spec wins. It also makes one
exception to the port rule (CLAUDE.md, hard rule 4), approved by the owner (chat, 2026-12-17).

## 1. Intent

The device must work without internet. It does not need a Wi-Fi network to join. The owner
wants to connect a phone or a laptop **directly** to the Raspberry Pi and manage it with the web
UI (HTTPS 11944) and SSH (11911). So the Pi can open its own Wi-Fi network (a hotspot). Wi-Fi
and hotspot settings can also be changed in the web UI.

Today the image can only join a Wi-Fi network as a client (`WIFI_SSID`, `WIFI_PASSWORD`,
`WIFI_COUNTRY`), and the web UI has no network settings.

## 2. Goals, non-goals, anti-goals

Goals:

1. A mode switch `client` or `hotspot`. The Pi does exactly what the switch says. It never
   switches on its own.
2. The mode and both networks (client and hotspot) can be set in `build.conf`, in
   `emulationstation.txt` on the boot partition, and on a new web UI page "Network".
3. In hotspot mode, a phone gets an address by DHCP and reaches the web UI at
   `https://10.42.0.1:11944` and SSH at `10.42.0.1:11911`.
4. No Wi-Fi password is stored as plain text in the image (hard rule 6). This also fixes the
   client password, which is stored as plain text today.

Non-goals:

- Internet sharing over the hotspot (NAT from Ethernet to the hotspot). Maybe later, with its
  own spec.
- Automatic fallback from client to hotspot, and client + hotspot at the same time.
- Hotspot on the VM images (they have no Wi-Fi).
- Changing the Wi-Fi country in the web UI (it stays in `build.conf` / `emulationstation.txt`).
- A rollback timer after a change in the web UI (the owner chose a warning instead).

Anti-goals (a failure even if it works):

- A hotspot without a password, or with a password that is the same on every image.
- Any port that is reachable from outside other than 11911, 11944, ping, and the DHCP/DNS
  exception of section 4.4.
- A password in a log line, in the web UI, in a process argument list, or as plain text on
  the disk.

## 3. Approaches

| | Approach | Trade-off |
|---|---|---|
| **A (chosen)** | NetworkManager only: a second connection profile with `mode=ap` and `ipv4.method=shared`. NetworkManager starts its own `dnsmasq` for DHCP and DNS. | Little code, no new service; the way Raspberry Pi OS itself does it. Opens DHCP and DNS, but only on `wlan0`. |
| B | NetworkManager with `ipv4.method=manual` and our own dnsmasq service, DHCP only | Port 53 stays closed, but one more service to maintain; without DNS some phones say "no internet" and quietly switch to mobile data, so the web UI disappears. |
| C | hostapd + dnsmasq, without NetworkManager for the hotspot | Clashes with NetworkManager, which already manages `wlan0`; more packages; Trixie guides advise against it. |

The owner chose A (chat, 2026-12-17).

Facts from the research (2026-12-17):

- `ipv4.method=shared` gives the interface `10.42.x.1/24` (or the address in `ipv4.addresses`),
  starts a DHCP server and a DNS forwarder (dnsmasq), and sets up NAT with the firewall backend
  of NetworkManager. Source: networkmanager.dev, `settings-ipv4` and `NetworkManager.conf`.
- `network-manager` only *recommends* `dnsmasq-base`. We install with `--no-install-recommends`,
  so the image does not have it yet.
- The accept rules of NetworkManager live in their own nftables table. An accept there does not
  stop a drop in our `inet filter` table, so we must open DHCP/DNS ourselves.
- The BCM43455 firmware (Pi 4 and Pi 5) crashes with client + hotspot at the same time on
  Trixie (raspberrypi/linux issue #7092, open). Our rpi4 image is on bookworm, but the mode
  switch avoids this case anyway.
- WPA3 (SAE) is not reliable on brcmfmac. The hotspot uses WPA2 only.

## 4. Design

### 4.1 Settings (the same keys everywhere)

| Key | Values | Default | Meaning |
|---|---|---|---|
| `WIFI_MODE` | `client` or `hotspot` | `client` | which profile starts on its own |
| `WIFI_SSID`, `WIFI_PASSWORD` | as today | empty | the client network (unchanged rules) |
| `HOTSPOT_SSID` | 1 to 32 bytes | the host name | the name of the hotspot |
| `HOTSPOT_PASSWORD` | 8 to 63 printable ASCII characters | empty | the hotspot password; required for hotspot mode |
| `WIFI_COUNTRY` | as today | `DE` | also sets the channels of the hotspot |

Rules:

1. Without any Wi-Fi setting, Wi-Fi stays as today: the radio is on, no network is joined, no
   hotspot is opened. There is no default hotspot password (owner, chat, 2026-12-17).
2. `WIFI_MODE=hotspot` without `HOTSPOT_PASSWORD` (and without a saved hotspot profile) is an
   error: the build stops, `firstboot` skips the key with a message, the web UI shows a form
   error.
3. `HOTSPOT_PASSWORD` must not be 64 hex digits. Ruling: only a pass phrase is allowed for the
   hotspot — the SSID can change in the web UI, and a raw key would then no longer match a new
   SSID — cost if wrong: owners who want a raw key must use a pass phrase.
4. `WIFI_MODE` and the `HOTSPOT_*` keys are used only on `rpi4`. On `vm`, the build logs
   "ignored" for each set key, like `WIFI_COUNTRY` today.
5. `emulationstation.txt`: `HOTSPOT_SSID=` with an empty value removes the hotspot profile (like
   `WIFI_SSID=` today). `HOTSPOT_PASSWORD` is masked in `emulationstation.txt.applied`, like
   `WIFI_PASSWORD`.

### 4.2 NetworkManager profiles

Two keyfiles in `/etc/NetworkManager/system-connections/`, root, mode 0600:

- `emulationstation-wifi.nmconnection` (exists today): client. Changes: `psk=` holds the 64-hex
  key (section 4.3); `autoconnect` is `true` only in client mode.
- `emulationstation-hotspot.nmconnection` (new):

  ```ini
  [connection]
  id=emulationstation-hotspot
  type=wifi
  interface-name=wlan0
  autoconnect=true            # false in client mode

  [wifi]
  mode=ap
  ssid=<HOTSPOT_SSID>
  band=bg
  channel=6

  [wifi-security]
  key-mgmt=wpa-psk
  proto=rsn
  pairwise=ccmp
  group=ccmp
  pmf=1                       # disable; see the ruling below
  psk=<64 hex digits>

  [ipv4]
  method=shared
  address1=10.42.0.1/24

  [ipv6]
  method=disabled
  ```

The mode is stored only in the two `autoconnect` values. There is no extra state file. Reading
the mode: hotspot if the hotspot profile has `autoconnect=true`, else client.

Ruling: removing a profile never leaves both `autoconnect=false`. Removing the hotspot profile
(`HOTSPOT_SSID=` in `emulationstation.txt`) switches to client mode, so the client profile gets
`autoconnect=true`. In the web UI, picking a mode whose network is not set is a form error, and
an empty client SSID is refused while client mode is chosen — a device with no active profile
can only be fixed with a cable or the SD card — cost if wrong: none.

Ruling: hotspot on 2.4 GHz, channel 6 — every phone supports it, and 5 GHz needs a correct
country and may hit DFS channels — cost if wrong: slower transfers for big ROM uploads; a later
`HOTSPOT_BAND` key can add 5 GHz.

Ruling: PMF off (`pmf=1`) for the hotspot — several Trixie/bookworm guides report that the
brcmfmac hotspot does not start with PMF on — cost if wrong: slightly weaker protection against
deauth attacks; the hardware checklist tests whether `pmf=2` (optional) works, and then we
change it.

Ruling: fixed address `10.42.0.1/24` — the owner must know where the web UI is; NetworkManager
would pick another `10.42.x.1` if that network is in use — cost if wrong: a clash if the Pi's
Ethernet is in a `10.42.0.0/24` network (rare).

Ruling: no IPv6 on the hotspot — the web UI and SSH are reached at `10.42.0.1` — cost if wrong:
none for the stated use.

Ruling: the hotspot binds to `wlan0` (the on-board Wi-Fi) — a USB Wi-Fi stick would be
`wlan1` and would not match the firewall rule — cost if wrong: no hotspot on a stick.

### 4.3 Passwords: store only the derived key

For WPA2-PSK, NetworkManager accepts the 64-hex key instead of the pass phrase. The key is
`PBKDF2-HMAC-SHA1(pass phrase, SSID, 4096 rounds, 32 bytes)`. We store only that key, for client
and hotspot.

- Build and `firstboot`: `python3` with `hashlib.pbkdf2_hmac` (python3 is in the base layer of
  every target). The pass phrase and the SSID go in on **stdin**, never as an argument.
  A 64-hex client password (allowed today) is stored as it is.
  Ruling: python3, not `wpa_passphrase` or `openssl kdf` — `wpasupplicant` is only a Recommends
  of `network-manager` and may be missing on the VM, and `openssl kdf` takes the pass phrase as
  an argument (visible in `ps`) — cost if wrong: none known; python3 is a RetroPie dependency.
- Web UI: Go computes the key (`golang.org/x/crypto/pbkdf2`, an existing dependency) and sends
  only the key to the root helper. The plain password never reaches `priv`.
- New helper in `nmwifi.sh`: `nmwifi_psk_hex <ssid>` (pass phrase on stdin, prints the key).
- Because the key depends on the SSID, changing an SSID in the web UI requires the password
  again (the form says so).
- Old images keep their plain client password: their Network page cannot save and their old
  `firstboot` writes plain text. Only a device built from a new image stores the key only.
  Ruling: no migration step — a rewrite needs the SSID bytes and the pass phrase, which
  we have, but a migration at boot is new code that runs on every old device — cost if wrong: a
  plain password stays on old devices until the owner builds a new image.

### 4.4 Firewall (exception to hard rule 4)

New lines in `overlay/etc/nftables.conf`, chain `input`, before the TCP rule:

```nft
iifname "wlan0" udp sport 68 udp dport 67 accept
iifname "wlan0" ip saddr 10.42.0.0/24 meta l4proto { tcp, udp } th dport 53 accept
```

- DHCP requests come from `0.0.0.0`, so the DHCP rule can only check the interface and ports.
- In client mode, nothing listens on 67 or 53, so these rules accept nothing useful.
- The `forward` chain stays `policy drop`. Even if NetworkManager adds NAT rules for shared mode,
  nothing is forwarded (no internet sharing, section 2).
- NetworkManager's own firewall rules: `firewall-backend=none` in
  `/etc/NetworkManager/conf.d/emulationstation.conf`. Ruling: we manage the firewall ourselves —
  NM's NAT is not wanted, and fewer moving parts make the rules easy to check — cost if wrong:
  if NM refuses shared mode without a backend, we set `nftables` instead and rely on the
  `forward` drop (the hardware checklist checks this).

CLAUDE.md hard rule 4 gets one sentence: "Exception: DHCP (UDP 67) and DNS (53, only for 10.42.0.0/24) on `wlan0` for
the hotspot (spec 2026-12-17-wifi-hotspot-design.md)." Ruling: the owner changes CLAUDE.md — the
memory says CLAUDE.md is read-only for Claude — cost if wrong: none; Claude writes the new text
to `/workspace/CLAUDE-new.md`.

### 4.5 Packages

`dnsmasq-base` is installed in `provision/common/app-15-network.sh` (rpi4 only, `apt-get update`
first, `--no-install-recommends`), so the base layer cache stays valid. The `dnsmasq` daemon
package is **not** installed; NetworkManager starts the binary itself. dnsmasq is GPL-2/GPL-3
and is only an aggregate in the image, not embedded in our code.

### 4.6 TLS certificate

On `rpi4`, the web UI certificate always gets `IP:10.42.0.1` in subjectAltName
(`builder/lib/tls.sh: _tls_san_list`, a new optional argument for fixed IPs, passed only by
step 40 for `rpi4`). Then a browser that trusts our CA shows no warning on the hotspot.
`firstboot` (`tls_check`) checks only the host name and does not change.

### 4.7 Build (`provision/common/app-15-network.sh`)

1. Check the keys (section 4.1). Bad values stop the build, as today for `WIFI_*`.
2. Write the client profile (if `WIFI_SSID`) and the hotspot profile (if `HOTSPOT_PASSWORD`)
   with the derived key, and set `autoconnect` by `WIFI_MODE`.
3. Install `dnsmasq-base`, write the NetworkManager drop-in (section 4.4).
4. Log the SSIDs and the mode, never a password.

### 4.8 First boot (`firstboot` + `emulationstation.txt`)

- New allowed keys: `WIFI_MODE`, `HOTSPOT_SSID`, `HOTSPOT_PASSWORD`. `HOTSPOT_PASSWORD` is
  masked in `.applied`.
- Order: client keys, then hotspot keys, then `WIFI_MODE`. A bad key is skipped with a message;
  the other keys still apply.
- `HOTSPOT_SSID` alone (no password) with an existing hotspot profile: the SSID cannot change
  without the password (section 4.3), so it is skipped with "HOTSPOT_PASSWORD is needed to change
  the SSID".
- `overlay/boot-template/emulationstation.txt.example`: a commented block for the three keys.

### 4.9 Root helper (`priv`)

Two new commands. Input is checked in Go and again in `priv`.

- `priv wifi-show`: prints `KEY=VALUE` lines, in this order: `WIFI_DEVICE` (`yes`/`no`),
  `MODE`, `CLIENT_SSID_HEX`, `HOTSPOT_SSID_HEX`, `HOTSPOT_ADDRESS`. SSIDs are sent as lowercase
  hex, so no byte can break the line format. Never a key or password. Exit 3 if a keyfile exists
  but cannot be read.
- `priv wifi-set`: reads `KEY=VALUE` lines from **stdin** (not arguments, so no secret shows up
  in `ps`): `MODE`, `CLIENT_SSID_HEX`, `CLIENT_PSK`, `HOTSPOT_SSID_HEX`, `HOTSPOT_PSK`. A PSK is
  64 hex digits or empty (empty = keep the current key; only allowed if the SSID did not change).
  An empty SSID removes that profile. Limits: exactly 5 lines, each key once, each line at most
  200 bytes; anything else → exit 2. SSIDs are written with the existing escaping
  (`nmwifi_ssid_value`).
  Ruling: SSIDs with the bytes NUL, LF or CR are refused (in `priv`, `wifi-apply` and Go) — LF
  and CR could add lines to a keyfile — cost if wrong: such networks cannot be used (they are
  very rare).
  Ruling: an SSID that is not valid UTF-8 is written as a byte list (`ssid=1;2;3;`), like
  NetworkManager itself does — GLib cannot read non-UTF-8 text values, so NM would ignore the
  profile — cost if wrong: none.
- The web service runs with `ProtectSystem=full`, so `/etc` is read-only in its mount
  namespace, and `priv` (started by sudo from the service) cannot write the keyfiles directly.
  `priv wifi-set` checks the input, then writes the files through
  `systemd-run --wait --pipe --collect --quiet`, which runs outside the namespace, the same way
  `apt-update` does today. The checked lines go to that unit on stdin. Ruling: `systemd-run`
  instead of `ReadWritePaths=` in the unit — the sandbox stays as strict as it is — cost if wrong:
  a few lines more in `priv`.
- The unit runs the root script `/usr/local/lib/emulationstation/wifi-apply write`. It checks
  the input again (never trust the caller), writes the files under a lock (`flock`), stops a
  pending activation, and starts
  `systemd-run --on-active=3 --unit=emulationstation-wifi-activate -- wifi-apply activate`
  (`nmcli connection reload` and bringing the chosen profile up). The delay lets the HTTP answer
  reach the browser before the connection drops.
  Ruling: a lock and "stop the pending activation first" — two saves at the same time or within
  3 s must neither leave both profiles off nor report a false error — cost if wrong: none.
- Go: `priv.Runner` gets a way to pass stdin (a new method or an extra argument); the existing
  calls stay the same.
- Tests in `test/bats/priv.bats` with stubs for `nmcli`, `systemd-run`.

### 4.10 Web UI page "Network"

- New page `/network`, a nav entry "Network". If `priv wifi-show` is missing (old image) or says
  `WIFI_DEVICE=no` (VM), the page shows "This device has no Wi-Fi." and no form.
- The page shows the current mode and the current address the browser used.
- Form: mode (two radio buttons "Join a Wi-Fi network" / "Open own hotspot"), client SSID +
  password, hotspot SSID + password. Password fields are always empty; an empty field means
  "keep the password". Changing an SSID needs its password.
- Before saving, a dialog (the existing `dialog` in `layout.html`) says, in simple English:
  "The connection will drop. In hotspot mode, join the network <SSID> and open
  https://10.42.0.1:11944. In client mode, find the new address in your router. If the settings
  are wrong, you can only fix them with a cable or with emulationstation.txt on the SD card."
- After saving: a page that says what to do next (same text). No rollback (owner, chat,
  2026-12-17).
- Errors use the usual short texts; never raw `priv` or Go error text.
- Go: package `internal/network` (parse `wifi-show`, check input, derive keys, build the
  `wifi-set` input) with table tests; handlers in `internal/web`. No new module.
- The README documents the page, the new keys and the hotspot address.

## 5. Tests and checks

- `test/bats/network.bats`: build cases — client only, hotspot only, both with each mode,
  hotspot without password (fails), 64-hex hotspot password (fails), vm ignores the keys, no
  plain password in any written file, `dnsmasq-base` install is called, drop-in written.
- `test/bats/nmwifi.bats` (or in `network.bats`): `nmwifi_psk_hex` against the IEEE 802.11i
  test vector (pass phrase `password`, SSID `IEEE` →
  `f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e`).
- `test/bats/firstboot.bats`: the new keys, masking, skip rules of 4.8.
- `test/bats/priv.bats`: `wifi-show`, `wifi-set` (good input, bad hex, SSID change without key,
  too many lines, unknown key, newline in SSID, the `systemd-run` call).
- `test/bats/tls.bats`: `IP:10.42.0.1` for rpi4.
- Go: table tests for `internal/network` and handler tests with a fake `priv` runner; the
  PBKDF2 test vector above.
- `test/rpi4-static.sh`: `dnsmasq-base` installed, the NM drop-in, the two nftables lines, no
  `psk=` value that is not 64 hex digits.
- `docs/hardware-checklist.md`: hotspot visible; a phone gets `10.42.0.x`; web UI and SSH work
  on `10.42.0.1`; no internet is forwarded; client ↔ hotspot switch in the web UI; `pmf=2`
  test; NetworkManager starts shared mode with `firewall-backend=none`.

## 6. Left to the builder

- The exact file and function layout inside `nmwifi.sh`, `firstboot` and `priv`.
- The page layout, within the existing web UI style.
- Log wording, as long as it is simple English and has no secrets.
