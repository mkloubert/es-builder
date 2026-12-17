# Wi-Fi hotspot and network page – Implementation Plan

License: AGPL-3.0-or-later, see LICENSE

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Raspberry Pi can open its own WPA2 hotspot (`10.42.0.1`) instead of joining a
Wi-Fi network, chosen by a fixed switch `WIFI_MODE=client|hotspot`, set in `build.conf`,
`emulationstation.txt` or the new web UI page "Network".

**Architecture:** Two NetworkManager keyfiles (`emulationstation-wifi`, `emulationstation-hotspot`);
the mode is only their `autoconnect` values. Shared Bash helpers in `nmwifi.sh` are used by the
build, `firstboot` and a new root script `wifi-apply`. The web UI computes the WPA key in Go and
sends hex lines on stdin to `priv wifi-set`, which hands them to `wifi-apply` through
`systemd-run --pipe` (outside the `ProtectSystem=full` namespace).

**Tech Stack:** Bash 5, NetworkManager keyfiles, dnsmasq-base, nftables, python3 (`hashlib`),
Go 1.25 + `golang.org/x/crypto/pbkdf2`, html/template + htmx, bats.

**Spec:** `docs/superpowers/specs/2026-12-17-wifi-hotspot-design.md`

## Global Constraints

- Simple English everywhere; AGPL header on every own source file (copy from a file of the same
  type); `scripts/check-license-headers.sh` must be clean.
- **Git read only.** No task commits. Each task ends with "owner commits".
- Ports: only 11911, 11944, ping, plus exactly the two nftables lines of spec 4.4. `forward`
  stays `policy drop`. Sudoers does not change.
- No new Go module (`golang.org/x/crypto` is already a dependency). `gofmt -l` empty.
- Paths (exact): client `/etc/NetworkManager/system-connections/emulationstation-wifi.nmconnection`,
  hotspot `/etc/NetworkManager/system-connections/emulationstation-hotspot.nmconnection`, NM
  drop-in `/etc/NetworkManager/conf.d/emulationstation.conf`, root script
  `/usr/local/lib/emulationstation/wifi-apply` (root:root 0755).
- Hotspot values (exact): `interface-name=wlan0`, `mode=ap`, `band=bg`, `channel=6`,
  `key-mgmt=wpa-psk`, `proto=rsn`, `pairwise=ccmp`, `group=ccmp`, `pmf=1`,
  `ipv4 method=shared`, `address1=10.42.0.1/24`, `ipv6 method=disabled`.
- A `psk=` value written by our code is always 64 lowercase hex digits. A pass phrase never
  appears in a file, a log line, a process argument, or web UI output.
- Key = PBKDF2-HMAC-SHA1(pass phrase, SSID bytes, 4096, 32) as hex. Test vectors:
  (`password`, `IEEE`) → `f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e`;
  (` pa ss\# ` — leading and trailing space, one backslash, UTF-8 SSID `Spiel-Zone äö`) →
  `823f5252c6346c9ab5be36ba1eea46cd1348a6bae1b941bb85bbe595cf9f528d`.
- Pass phrase rules: client 8–63 printable ASCII or 64 hex (unchanged); hotspot 8–63 printable
  ASCII only. SSID 1–32 bytes.
- SSID bytes NUL, LF, CR are refused everywhere (priv, wifi-apply, Go). Non-UTF-8 SSIDs are
  written as a byte list; the web form refuses non-UTF-8 input (spec 4.9 rulings).
- `WIFI_MODE` and `HOTSPOT_*` are used only on `rpi4`.
- Never both `autoconnect=false`: removing the hotspot profile turns client autoconnect on; a
  mode whose profile is missing is refused (spec 4.2 ruling).
- UI texts: short, simple English, never raw `priv` or Go error text.

## Review Focus

1. **Odd SSIDs** (leading/trailing spaces, only digits and `;`, `=`, `\`, umlauts, emoji) must
   survive form → hex → keyfile → `wifi-show` → form unchanged. Tests: Task 1
   (`nmwifi_ssid_read` round trip), Task 5 (`ParseShow`/`SetInput` round trip).
2. **SSID change without a new password** must be refused (the old key no longer fits), in the
   web UI, in `priv`, and in `firstboot`. Tests: Tasks 3, 4, 5.
3. **Old image** (priv without `wifi-show`, exit 2 with usage text) must show a hint on the page,
   not a 500. Test: Task 6.
4. **Saving over the hotspot itself**: the HTTP answer must be sent before the connection drops.
   `wifi-apply write` must return without bringing a profile up; activation runs 3 s later in its
   own unit. Test: Task 4 (`systemd-run` called with `--on-active=3`, no `nmcli connection up` in
   `write`).
5. **Pass phrase edge cases** (spaces at both ends, `\`, `#`, `"`, non-ASCII): Go and python3
   must give the same key (second vector above); non-ASCII is refused for the hotspot with a clear
   text. Tests: Task 1 and Task 5 both check the second vector.

---

### Task 1: Shared Wi-Fi helpers (`nmwifi.sh`)

**Files:**
- Modify: `overlay/usr/local/lib/emulationstation/nmwifi.sh`
- Test: `test/bats/network.bats`

**Interfaces:**
- Produces (all Bash functions, `<root>` = path prefix, empty for `/`):
  - `NMHOTSPOT_FILE=/etc/NetworkManager/system-connections/emulationstation-hotspot.nmconnection`
  - `nmwifi_psk_hex <ssid>` : pass phrase on stdin (one line, no trailing newline kept); prints 64
    lowercase hex. Runs `python3 -c` with the SSID in env `NMWIFI_SSID` (not secret) and the pass
    phrase read from stdin. Returns 1 on failure. If the pass phrase is 64 hex digits, prints it
    lowercased without hashing (client only; callers check the hotspot rule).
  - `nmwifi_hotspot_psk_ok <pass>` : 8–63 printable ASCII and **not** 64 hex.
  - `nmwifi_write <file> <ssid> <hexkey> <autoconnect true|false>` : client keyfile (changed: 4th
    argument, `psk=` is the hex key).
  - `nmwifi_hotspot_write <file> <ssid> <hexkey> <autoconnect>` : hotspot keyfile with the exact
    values of Global Constraints; temp file + rename, 0600.
  - `nmwifi_set_autoconnect <file> <true|false>` : rewrites only the `autoconnect=` line in
    `[connection]`; no-op if the file is missing.
  - `nmwifi_ssid_read <file>` : prints the SSID of a keyfile as lowercase hex (reverses
    `nmwifi_ssid_value`: byte list, or GLib escapes `\s \t \n \r \\`). Returns 1 if missing.
  - `nmwifi_mode_get <root>` : prints `hotspot` if the hotspot file has `autoconnect=true`, else
    `client`.
  - `nmwifi_hex_to_str <hex>` / `nmwifi_str_to_hex <string>` : byte-exact conversions (printf).

- [ ] **Step 1: Write failing tests** in `network.bats`: `nmwifi_psk_hex` gives both vectors of
  Global Constraints; a 64-hex input comes back lowercased; the pass phrase is not in the
  arguments of the python3 call (stub `python3` that records `$@` and then runs the real one);
  hotspot keyfile has every exact value and mode 0600; `nmwifi_set_autoconnect` flips only that
  line; `nmwifi_ssid_read` round trip for `My Net`, ` spaced `, `123;45`, `a\b`, `Spiel-Zone äö`,
  a 32-byte SSID; `nmwifi_mode_get` for: no files, hotspot `true`, hotspot `false`;
  `nmwifi_hotspot_psk_ok` refuses 7 chars, 64 chars, 64 hex, `ä`.
- [ ] **Step 2: Run** `bats test/bats/network.bats` → new tests fail.
- [ ] **Step 3: Implement** the functions above. Update the existing `nmwifi_write` callers in
  `app-15-network.sh` and `firstboot` only as far as needed to keep their old tests green (Task 2
  and 3 do the rest).
- [ ] **Step 4: Run** `bats test/bats/network.bats test/bats/firstboot.bats` and
  `shellcheck -x overlay/usr/local/lib/emulationstation/nmwifi.sh` → pass, clean.
- [ ] **Step 5:** owner commits.

### Task 2: Build (config, app-15, firewall, NM drop-in, certificate, static checks)

**Files:**
- Modify: `builder/lib/config.sh` (keys `WIFI_MODE`, `HOTSPOT_SSID`, `HOTSPOT_PASSWORD`; default
  `WIFI_MODE=client`), `build.conf.example`, `provision/common/app-15-network.sh`,
  `overlay/etc/nftables.conf`, `builder/steps/40-provision-app.sh`, `test/lib/static-app.sh`,
  `test/rpi4-static.sh`
- Create: `overlay/etc/NetworkManager/conf.d/emulationstation.conf` (`[main]`
  `firewall-backend=none`, with an AGPL comment header if the license check asks for one)
- Test: `test/bats/network.bats`, `test/bats/config.bats`, `test/bats/tls.bats` or the step-40
  test that covers `tls_issue_server`, `test/bats/static-app.bats`

**Interfaces:**
- Consumes: Task 1 functions.
- Produces: build.env keys `CFG_WIFI_MODE`, `CFG_HOTSPOT_SSID`, `CFG_HOTSPOT_PASSWORD` (secret,
  from build.env only, ruling R18).

- [ ] **Step 1: Write failing tests** (`network.bats`, running `app-15-network.sh` with
  `PROVISION_ROOT`, `BUILD_ENV`, stubbed `apt-get`/`python3` as in `tools.bats`):
  - rpi4, client only → client file `autoconnect=true`, hex `psk`, no hotspot file.
  - rpi4, hotspot only, `WIFI_MODE=hotspot` → hotspot file `autoconnect=true`, SSID = hostname
    when `HOTSPOT_SSID` is empty.
  - rpi4, both, each mode → the right `autoconnect` pair.
  - rpi4, `WIFI_MODE=hotspot` without `HOTSPOT_PASSWORD` → exit 1, message names the key.
  - `HOTSPOT_PASSWORD` of 64 hex → exit 1. `WIFI_MODE=foo` → exit 1.
  - rpi4 → `apt-get update` then `apt-get install -y --no-install-recommends dnsmasq-base`.
  - vm with the three keys → each logged as "ignored", no hotspot file, no dnsmasq-base.
  - No written file contains the pass phrase (grep for both test pass phrases).
  - `config.bats`: default `WIFI_MODE=client`; the three keys reach build.env.
  - Certificate: rpi4 → SAN contains `IP:10.42.0.1`; vm → not.
  - `static-app.bats`: the static checks fail on an image tree without the two nftables lines or
    without the drop-in.
- [ ] **Step 2: Run** `bats test/bats/network.bats test/bats/config.bats test/bats/tls.bats test/bats/static-app.bats` → fail.
- [ ] **Step 3: Implement.**
  - `app-15-network.sh`: checks of spec 4.1, writes files via Task 1, installs `dnsmasq-base`
    (rpi4 only), logs SSIDs and mode, never a password.
  - `nftables.conf`, chain `input`, before the TCP rule, exact lines of spec 4.4; update the
    header comment.
  - Step 40: on `rpi4`, append `10.42.0.1` to the extra SANs passed to `tls_issue_server`.
    Ruling: reuse the `TLS_EXTRA_SANS` path in step 40 instead of a new `_tls_san_list` argument —
    same certificate, no change in `tls.sh` — cost if wrong: none.
  - `build.conf.example`: commented block for the three keys (simple English, like `WIFI_*`).
  - `static-app.sh`: nftables lines and drop-in present; `rpi4-static.sh`: `dnsmasq` binary
    present, every `psk=` in `system-connections/emulationstation-*.nmconnection` is 64 hex.
- [ ] **Step 4: Run** the bats files of step 2 and `shellcheck -x` on changed scripts → pass.
- [ ] **Step 5:** owner commits.

### Task 3: First boot (`firstboot`, `emulationstation.txt`)

**Files:**
- Modify: `overlay/usr/local/lib/emulationstation/firstboot`,
  `overlay/boot-template/emulationstation.txt.example`
- Test: `test/bats/firstboot.bats`

**Interfaces:**
- Consumes: Task 1 functions.
- Produces: functions `apply_hotspot`, `apply_mode`, called in `process_file` after `apply_wifi`,
  before `apply_country`. `ALLOWED` gets `WIFI_MODE HOTSPOT_SSID HOTSPOT_PASSWORD`. Masking of
  `HOTSPOT_PASSWORD` comes from the existing "*PASSWORD*" rule.

- [ ] **Step 1: Write failing tests:**
  - `WIFI_SSID`+`WIFI_PASSWORD` → client file with hex key; current mode kept (hotspot stays
    `autoconnect=true` if it was).
  - `HOTSPOT_PASSWORD` alone, no profile yet → hotspot file, SSID = current host name.
  - `HOTSPOT_PASSWORD` alone, profile exists → SSID kept (from `nmwifi_ssid_read`), new key.
  - `HOTSPOT_SSID` alone with existing profile → skipped, message
    "HOTSPOT_PASSWORD is needed to change the SSID"; file unchanged.
  - `HOTSPOT_SSID=` empty → hotspot file removed and client `autoconnect=true`.
  - `WIFI_MODE=hotspot` with no hotspot profile → skipped with a message; `WIFI_MODE=client` with
    no client profile → skipped; `WIFI_MODE=foo` → skipped.
  - Mode switch → both `autoconnect` values flip.
  - `emulationstation.txt.applied` shows `HOTSPOT_PASSWORD=***`.
  - `TARGET_KIND=vm` → the three keys are skipped with "only on the Raspberry Pi".
  - The other keys in the file still apply when one Wi-Fi key is bad.
- [ ] **Step 2: Run** `bats test/bats/firstboot.bats` → new tests fail.
- [ ] **Step 3: Implement** the two functions and the `apply_wifi` change; add a commented
  block for the three keys to `emulationstation.txt.example`.
- [ ] **Step 4: Run** `bats test/bats/firstboot.bats` and `shellcheck -x` → pass, clean.
- [ ] **Step 5:** owner commits.

### Task 4: Root side (`priv wifi-show`, `priv wifi-set`, `wifi-apply`)

**Files:**
- Modify: `overlay/usr/local/lib/emulationstation/priv` (header comment, `usage`, `case`)
- Create: `overlay/usr/local/lib/emulationstation/wifi-apply`; make step 40 / `app-15` set
  root:root 0755 on it (follow how `webui-install` is installed)
- Test: `test/bats/priv.bats`, `test/bats/wifi-apply.bats` (new), `test/lib/static-app.sh`

**Interfaces:**
- Consumes: Task 1 functions (`wifi-apply` sources `nmwifi.sh`).
- Produces:
  - `priv wifi-show` (no args) → stdout lines, in this order:
    `WIFI_DEVICE=yes|no`, `MODE=client|hotspot`, `CLIENT_SSID_HEX=<hex or empty>`,
    `HOTSPOT_SSID_HEX=<hex or empty>`, `HOTSPOT_ADDRESS=10.42.0.1`. Exit 3 if a keyfile exists
    but cannot be read. `WIFI_DEVICE` = `/sys/class/net/wlan0/wireless` exists (test override
    `PRIV_TEST_SYS_NET`, only when not root, like `PRIV_TEST_MOUNT_DIR`).
  - `priv wifi-set` (no args, stdin) → lines `MODE=`, `CLIENT_SSID_HEX=`, `CLIENT_PSK=`,
    `HOTSPOT_SSID_HEX=`, `HOTSPOT_PSK=`. Rules: each key exactly once, at most 5 lines, each
    ≤ 200 bytes; SSID hex `^([0-9a-f]{2}){1,32}$` or empty; PSK `^[0-9a-f]{64}$` or empty;
    empty PSK only if the profile exists and its SSID hex is equal; empty SSID removes that
    profile and is refused for the chosen mode's network; no `wlan0` → exit 2. Any rule broken →
    exit 2, nothing written. Then
    `systemd-run --wait --pipe --collect --quiet -- /usr/local/lib/emulationstation/wifi-apply write`
    with the same lines on stdin; its exit code is passed on.
  - `wifi-apply write`: checks every rule again (never trust the caller), writes/removes the two
    keyfiles, sets `autoconnect`, then
    `systemd-run --on-active=3 --collect --unit=emulationstation-wifi-activate -- /usr/local/lib/emulationstation/wifi-apply activate`.
    It never runs `nmcli connection up` itself.
  - `wifi-apply activate`: `nmcli connection reload`; client mode → `nmcli connection down
    emulationstation-hotspot` (ignore "not active"), then `nmcli connection up
    emulationstation-wifi`; hotspot mode → `nmcli connection up emulationstation-hotspot`.
  - `wifi-apply` refuses to run unless `INVOCATION_ID` is set (only from systemd), like
    `webui-install`; test override as there.

- [ ] **Step 1: Write failing tests** with stubs for `systemd-run`, `nmcli`:
  - `priv.bats`: `wifi-show` on fixture trees (no files; client only; both, hotspot mode; byte-list
    SSID); no `psk` or key text in the output; `wifi-set` good input → `systemd-run --wait --pipe`
    called once and gets the lines on stdin; each bad case → exit 2 and no `systemd-run` call:
    uppercase hex, 63-hex PSK, 33-byte SSID, duplicate key, unknown key, 6 lines, a 201-byte line,
    `MODE=hotspot` with empty hotspot SSID, empty PSK with a changed SSID, no `wlan0`; arguments to
    `wifi-set` → exit 2; the usage text lists both commands.
  - `wifi-apply.bats`: `write` on a temp root writes both files with the right `autoconnect`
    pair, removes a profile on empty SSID (and turns client autoconnect on), keeps the old key on
    empty PSK, calls `systemd-run` with `--on-active=3` and `activate`, and calls no `nmcli`;
    the same bad cases as `priv.bats` → exit 2; `activate` calls `nmcli` in the order above for
    each mode; no `INVOCATION_ID` → exit 2.
  - `static-app.sh`: `wifi-apply` exists, root:root 0755.
- [ ] **Step 2: Run** `bats test/bats/priv.bats test/bats/wifi-apply.bats` → fail.
- [ ] **Step 3: Implement.** Shared validation lives in one function in `nmwifi.sh`
  (`nmwifi_check_set_input <root>`; reads stdin, sets globals `SET_MODE`, `SET_CLIENT_SSID_HEX`,
  `SET_CLIENT_PSK`, `SET_HOTSPOT_SSID_HEX`, `SET_HOTSPOT_PSK`; returns 2 on any broken rule), so
  `priv` and `wifi-apply` check the same rules with the same code. `priv` must not source
  `nmwifi.sh` from a path the web user can change (it is root:root 0644 in `/usr/local/lib`).
  Sudoers stays as it is (`visudo -cf` test still green).
- [ ] **Step 4: Run** the bats files of step 2, `bats test/bats/static-app.bats`, `shellcheck -x` → pass.
- [ ] **Step 5:** owner commits.

### Task 5: Go: stdin for priv, package `internal/network`

**Files:**
- Modify: `webui/internal/priv/priv.go` (+ test)
- Create: `webui/internal/network/network.go`, `webui/internal/network/network_test.go`

**Interfaces:**
- Produces in `priv`:
  - `type StdinRunner interface { RunStdin(ctx context.Context, stdin io.Reader, stdout io.Writer, name string, args ...string) error }` — `ExecRunner` implements it; `Runner` is unchanged.
  - `func (p Priv) WifiShow(ctx context.Context) ([]byte, error)`
  - `func (p Priv) WifiSet(ctx context.Context, input []byte) error` — returns `ErrNoStdin` if
    `p.R` is not a `StdinRunner`.
  - `func IsUsage(err error) bool` — true for exit code 2 (via `errors.As` on `*exec.ExitError`
    and an equivalent for fakes: `interface{ ExitCode() int }`).
- Produces in `network`:
  - `type Mode string`; `const ModeClient Mode = "client"; ModeHotspot Mode = "hotspot"`
  - `type State struct { Device bool; Mode Mode; ClientSSID, HotspotSSID, HotspotAddress string }`
  - `func ParseShow(out []byte) (State, error)` — decodes `*_SSID_HEX`; unknown keys ignored.
  - `type Change struct { Mode Mode; ClientSSID, ClientPassword, HotspotSSID, HotspotPassword string }`
  - `type FormError struct{ Msg string }` (implements `error`; `Msg` is the user text)
  - `func Validate(cur State, c Change) error` — returns `*FormError`.
  - `func PSK(ssid, pass string) string` — 64-hex pass of a client is returned lowercased.
  - `func SetInput(cur State, c Change) ([]byte, error)` — calls `Validate`, then builds the five
    lines (empty password → empty PSK).

- [ ] **Step 1: Write failing table tests:**
  - `PSK`: both vectors of Global Constraints; 64-hex client pass lowercased.
  - `ParseShow`/`SetInput` round trip for the SSIDs of Task 1.
  - `Validate` rows (input → exact `Msg`):
    - hotspot mode, empty hotspot SSID → "Enter a name for the hotspot."
    - client mode, empty client SSID → "Enter the name of the Wi-Fi network."
    - SSID over 32 bytes → "The network name can have at most 32 bytes."
    - changed SSID, empty password → "Enter the password again when you change the network name."
    - new network (not in `cur`), empty password → "Enter a password for the new network."
    - client password 7 chars → "The Wi-Fi password needs 8 to 63 characters."
    - hotspot password `ääääääää` → "The hotspot password can only use letters A–Z, digits and simple symbols."
    - hotspot password of 64 hex → "The hotspot password needs 8 to 63 characters."
    - control character in an SSID → "The network name has characters that are not allowed."
    - `cur.Device == false` → "This device has no Wi-Fi."
  - `priv`: `WifiSet` passes the input on stdin to `sudo -n <helper> wifi-set`; `IsUsage` true for
    exit 2, false for 1 and nil.
- [ ] **Step 2: Run** `(cd webui && go test ./internal/network ./internal/priv)` → fail.
- [ ] **Step 3: Implement** (`pbkdf2.Key(pass, ssid, 4096, 32, sha1.New)`).
- [ ] **Step 4: Run** `(cd webui && gofmt -l . && go vet ./... && go test -race -count=1 ./...)` → pass, gofmt empty.
- [ ] **Step 5:** owner commits.

### Task 6: Web UI page "Network"

**Files:**
- Create: `webui/internal/web/handlers_network.go`, `webui/internal/web/templates/network.html`,
  `webui/internal/web/network_test.go`
- Modify: `webui/internal/web/render.go` (nav item `{Key: "network", Label: "Network", Href: "/network", Icon: "wifi"}` after "Controllers"), `webui/internal/web/server.go` (register routes),
  `webui/internal/web/static/icons.svg` (Lucide `wifi` symbol, unchanged path data, same Lucide
  version as the other icons; check that `THIRD-PARTY-NOTICES` already covers Lucide, else add it)
- Test: `webui/internal/web/network_test.go` (use `fakeRunner` from `pages_test.go`, extend it
  with `RunStdin` that records stdin)

**Interfaces:**
- Consumes: Task 5 (`priv.Priv.WifiShow`, `WifiSet`, `IsUsage`, `network.*`).
- Produces: routes `GET /network`, `POST /network`.

- [ ] **Step 1: Write failing tests:**
  - `GET /network` with a normal `wifi-show` → shows mode, both SSIDs, `10.42.0.1`, the address
    the browser used (`r.Host` without port), password fields empty; the page never contains a
    key or password.
  - `wifi-show` exit 2 (old image) → 200, text "This image cannot change network settings. Build a
    new image to use this page." and no form. Ruling: a separate text for old images instead of
    the spec's "no Wi-Fi" text — the owner would otherwise look for a missing Wi-Fi chip — cost if
    wrong: none.
  - `WIFI_DEVICE=no` → "This device has no Wi-Fi." and no form.
  - `POST /network` with each `Validate` error row → 400 with that exact text, no `wifi-set` call.
  - good `POST` → `wifi-set` stdin equals `network.SetInput` output; answer text: "Saved. The
    connection drops in a few seconds. In hotspot mode, join <SSID> and open
    https://10.42.0.1:11944. In client mode, find the new address in your router."
  - `wifi-set` fails → 500 "The network settings could not be saved." (no raw error text).
  - The form has `hx-confirm` with: "The connection will drop. If the settings are wrong, you can
    only fix them with a cable or with emulationstation.txt on the SD card."
  - Nav shows "Network" on every page.
- [ ] **Step 2: Run** `(cd webui && go test ./internal/web -run Network)` → fail.
- [ ] **Step 3: Implement** handlers and template in the style of `settings.html` (radio buttons
  "Join a Wi-Fi network" / "Open own hotspot"; hotspot SSID prefilled with the host name when no
  hotspot exists). Rebuild `app.css` with `webui/scripts/build.sh` if new Tailwind classes are used.
- [ ] **Step 4: Run** `(cd webui && gofmt -l . && go vet ./... && go test -race -count=1 ./...)` → pass.
- [ ] **Step 5:** owner commits.

### Task 7: Docs and final check

**Files:**
- Modify: `README.md` (new keys, the Network page, hotspot address, the warning, no internet over
  the hotspot), `docs/hardware-checklist.md` (all items of spec section 5), `CLAUDE-new.md`
  (create from `CLAUDE.md`: hard rule 4 exception sentence of spec 4.4; "Debian 13 trixie" →
  "Debian 12 bookworm"; add `wifi-show`, `wifi-set` to the priv list; add `wifi-apply` next to
  `webui-install`), spec status line → "approved by the owner (chat, 2026-12-17)"

- [ ] **Step 1:** write the docs.
- [ ] **Step 2: Run** `./build.sh test` → green. If Docker is not there: `bats test/bats` (0
  `not ok`), the Go commands of Task 6, `scripts/check-license-headers.sh` (no output).
- [ ] **Step 3:** report what was **not** run: a real image build, `rpi4-static.sh` on a real
  image, and every hardware checklist item.
- [ ] **Step 4:** owner commits.

---

## Execution record (2026-12-17)

All 7 tasks done with a review per task, a whole-feature review and one fix wave. Nothing is
committed (the owner commits). Last run on the host: bats 614 tests, only the 11 known host-only
`not ok` (c64music, shared/usb static checks, vm-static --root; xmlstarlet etc. missing on the
host); `go test -race ./...`, `go vet`, `gofmt -l`, license check: clean.
Not run: `./build.sh test` in the container, a real image build, `rpi4-static.sh` on an image,
every item of `docs/hardware-checklist.md`.

Rulings made during execution:

- Ruling: no branch, no commits; work in the tree on main — hard rule 1 — cost if wrong: none.
- Ruling: test tools user-local (Go 1.26.10, Tailwind v4.3.3, bats 1.8.2, shellcheck 0.9.0), no
  Docker — `./build.sh test` could not run — cost if wrong: container-only differences missed.
- Ruling: `HOTSPOT_SSID` without `HOTSPOT_PASSWORD` stops the build — same as `WIFI_PASSWORD`
  without `WIFI_SSID` — cost if wrong: the owner must set both.
- Ruling: client mode with only a hotspot profile joins no network (like no Wi-Fi settings) —
  cost if wrong: none.
- Ruling: firstboot skips the hotspot when the host name is over 32 bytes (no truncation);
  `HOTSPOT_SSID` alone without a profile is skipped; `HOTSPOT_SSID=` plus a password: removal wins
  (the password is reported as ignored) — cost if wrong: the owner sets `HOTSPOT_SSID`.
- Ruling: non-UTF-8 SSIDs are written as a byte list (like NetworkManager); NUL/LF/CR are refused
  — cost if wrong: such networks cannot be used.
- Ruling: `wifi-apply` takes a lock and stops a pending activation before it plans a new one —
  two saves at once or within 3 s — cost if wrong: none.
- Ruling: hotspot SSID field shows the host name as placeholder; it is used only in hotspot mode
  with an empty field and no saved hotspot — cost if wrong: none.
- Ruling: CLAUDE-new.md rewords the old trixie gotcha for bookworm — cost if wrong: revert one line.
- Ruling: `WIFI_SSID=` in client mode with a hotspot profile switches to hotspot mode — keeps the
  device reachable — cost if wrong: the owner sets `WIFI_MODE` too.
- Ruling: after saving, the page shows a lasting result panel (no redirect) — cost if wrong: none.
- Parked: a non-UTF-8 SSID set by build/firstboot makes the page ask for the password on every
  save — rare, fails safe — cost if wrong: re-enter the password for such networks.
- Parked: `activate` restarts the active profile even if only the other one changed — the warning
  covers it — cost if wrong: hotspot clients reconnect once.

Open minor points (left on purpose): writers/`set_autoconnect`/`hex_to_str` rely on callers for
some checks; static-app test title and nft line position not checked; long `CONFIG_KEYS` line;
some weaker test asserts (hotspot psk in one firstboot test, empty host name in hotspot mode,
positive case of the "(set HOTSPOT_SSID)" hint); priv root-override test is only a grep; firstboot
takes no Wi-Fi lock (runs before NM and the web UI); `Sysinfo.Collect` error ignored;
`maxlength` counts characters; blank lines in the checklist list; nmap may show UDP 67 as
`open|filtered`; app.js `htmx:confirm` fallback uses target "this" (older code).
