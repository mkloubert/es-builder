# EmuStation Builder – Web UI UX pass – Design

License: AGPL-3.0-or-later, see LICENSE

As of: 2026-12-17 · Status: draft for approval

This spec changes `2026-10-31-webui-redesign-design.md` ("Noir Grid") and the web UI parts of
the main spec `2026-10-27-emulationstation-image-design.md`. Where they disagree, this spec wins.
It also touches the job, update and network pages of `2026-12-17-update-bundle-design.md` and
`2026-12-17-wifi-hotspot-design.md`, but it does not change their behaviour on the device side
(no `priv` command, no root script, no config key, no port changes).

Source: the Impeccable critique of 2026-12-17, saved as
`.impeccable/critique/2026-12-17T22-23-33Z__webui-internal-web-templates.md` (score 25/40,
40 findings F1–F40). The finding ids are used below.

## 1. Intent

The web UI works, but it fails people at the moments that scare them most (update, restart,
shut down, Wi-Fi change), it hides errors, and its micro type (9–10 px) is hard to read on a
phone. The owner wants all 40 findings fixed, the critical moments first, and the look refined,
not replaced.

## 2. Goals, non-goals, anti-goals

Goals:

1. Every action gives clear, visible feedback; errors stay until the user closes them and sit next
   to the field that caused them (F1, F2, F14).
2. Restart, shut down, update and Wi-Fi change have a calm, explicit end state (F4, F7, F9, F10).
3. Nothing important is decided for the user by a default (F5, F6, F20, F35).
4. Text is readable: no functional text below 11 px, body text at least 13 px, mono only for
   labels, values and logs (F15, F39, F40).
5. The UI works with one thumb on a 360 px phone: 44 px touch targets, no lost uploads, actions in
   reach (F16, F23, section 8).
6. Keyboard and screen reader users never lose focus or miss an error (F3, F8, F19).
7. The dashboard answers "Can I play now, and if not, what is missing?" (F38, F22).
8. Games show their scraped cover art (F21) and can be handled in bulk (F29).

Non-goals:

- A new visual world. Tokens, colors, fonts, the dark-only look, Bebas Neue titles and the red
  accent stay (spec "Noir Grid" 3.1, 3.5).
- System logos. We have none with a compatible license, and EpicNoir files must not be copied.
- Network roll-back (test the new Wi-Fi settings and go back by itself). It needs root code and a
  new spec. Noted as a follow-up.
- New `priv` commands, new `web.conf` keys, new ports, changes to the boot file or the package
  scripts.
- A light mode, i18n.

Anti-goals (a failure even if it works):

- An error message disappears before the user could read it.
- A destructive action runs because Enter was pressed in a dialog that opened with focus on the
  destructive button.
- A file from user data (gamelist, media folder) is served by following a symlink or from outside
  the allowed folders.
- A raw Go, helper or shell error text is shown in the UI.
- A new web UI fails on an old image (old `web.conf`, old `priv`).

## 3. Decisions

| Topic | Decision | Reason |
|---|---|---|
| Direction | Refine the Noir Grid look, do not redesign | owner, 2026-12-17: keep the TV/web UI match with EpicNoir; fix hierarchy and size |
| Numbering | Remove the decorative numbers: nav numbers, crumb number, panel number chips, game row index, system card numbers. Keep numbers only where order is real (steps of the upload review). | F25: numbers suggest an order that does not exist; owner approved the plan on 2026-12-17 |
| Navigation | 9 entries in 4 labelled groups; About only in the footer and at the bottom of the phone menu | F18; routes do not change |
| Type | Buttons and panel titles in Inter, not mono | F15, F39 |
| Feedback | One toast system with a kind (`ok`, `error`, `info`); errors also inline at the field | F1, F2 |
| Jobs | Cancel for scrape and USB import, not for apt | stopping apt half way can break the package system |
| Cover art | Served by a new read-only route with strict path checks | F21; the scraper already saves the images |

Ruling: the Noir Grid decision "numbered sections" (owner's option A of 2026-10-31) is replaced
by this spec — the numbers carry no meaning and cost space and attention — cost if wrong: the
numbers can come back in CSS and templates in one task.

Ruling: no new Go module and no new vendor file; the chevron of `.select` is a Lucide
`chevron-down` path in a CSS `data:` URL (Lucide is already listed, ISC) — cost if wrong: one
more inline SVG in the CSS.

Ruling: CLAUDE.md says "There is no JS framework and no npm"; the UI vendors htmx and Alpine
since the start (Noir Grid spec 1). The text in CLAUDE.md is changed to "no JS build step and no
npm; only the vendored htmx and Alpine" — cost if wrong: none, it describes the state.

Ruling: no system logos — no source with an allowed license, and EpicNoir art must not be copied —
cost if wrong: the system cards stay text only.

## 4. Feedback: toasts, field errors, offline state

### 4.1 Toast kinds (F1, F2)

- The `HX-Trigger` value of `toast` becomes an object: `{"toast":{"msg":"…","kind":"ok|error|info","field":"<name>"}}`.
  `field` is optional. `toastWith` keeps escaping non-ASCII as today.
- `s.fail` sends `kind: error`, `s.ok` sends `kind: ok`, `s.action` sends `ok` or `error` by
  result, the direct calls send `info` ("Scan started (30 seconds).", "Web UI reloaded.") or
  `ok`/`error` by meaning. A new helper `s.failField(w, r, code, field, msg)` sends `field`.
- The client still accepts the old plain-string form (`{"toast":"…"}`) as `info`, so a custom
  template or an old response never breaks.
- Look: `ok` = check icon (`check`) and `ok` left bar; `error` = alert icon
  (`circle-alert`) and `accent` left bar; `info` = info icon and `line-strong` left bar.
- Timing: `ok` and `info` close after 6 s. `error` stays until the user closes it. At most 4
  toasts are shown; the oldest `ok`/`info` toast goes first.
- Screen readers: two live regions. `ok`/`info` go to `aria-live="polite"`, `error` to a
  `role="alert"` region.
- Phone: bottom center, full width minus 16 px (as today). Desktop: bottom right.

### 4.2 Field errors (F2)

- When a toast has `field`, `app.js` finds the form of the element that sent the request, then
  the control with that `name`. It sets `aria-invalid="true"`, shows the message in a
  `<p class="field-error">` right under the control (id `<control id>-err`, linked by
  `aria-describedby`) and moves focus to the control. The toast is still shown.
- The field error is removed when the control changes or the form is sent again.
- Used by: Settings (password form: `user`, `password`, `password2`; ScreenScraper: `user`,
  `pass`), Network (`client_ssid`, `client_password`, `hotspot_ssid`, `hotspot_password`; the
  `network.FormError` gets a `Field`), game rename (`name`), upload review (`system|…`, `name|…`).
- HTML constraints that match the server rules: password `minlength="4"`; hotspot password
  `minlength="8" maxlength="63"`; Wi-Fi password `maxlength="64"`; SSID `maxlength="32"`.

### 4.3 Offline state instead of error floods (F4)

- A request that comes from a polling element (`hx-trigger` contains `every`) never shows a
  toast on `htmx:sendError` or `htmx:responseError`.
- Instead the page shows one banner at the top of the content (`.banner-info`,
  `role="status"`): "The device is not reachable. This page reconnects by itself." It goes away
  on the next successful request.
- Any other failed request shows the error toast "The device is not reachable. Check the
  connection and try again." (replaces "Server not reachable.").
- `htmx:responseError` without a server toast shows "That did not work. Try again." (replaces
  "Action failed (error 500)."; no status code in the UI).
- Polling also pauses while `document.hidden` is true, and runs once when the page becomes visible
  again.

### 4.4 Focus during polling (F3)

- Every button and form in the `status` partial gets a stable `id` (`st-stop-game`,
  `st-restart-es`, `st-stop-es`, `st-start-es`). htmx keeps the focus on an element with the same
  id after an `outerHTML` swap. A test checks that the ids exist and are unique.

## 5. Critical moments

### 5.1 Confirm dialog (F8)

- An element with `hx-confirm` can set `data-confirm-label="<verb>"`. The confirm button shows
  that text; without it, "Confirm".
- Labels used: "Shut down", "Restart", "Install update", "Delete for good" (Apply with deletes),
  "Discard", "Switch network", "Forget network", "Remove" (Bluetooth), "Reset" (controller).
- When the dialog is a danger dialog (`.btn-danger` or `data-danger`), focus starts on
  **Cancel**. Otherwise on the confirm button.
- The title stays "Are you sure?".

### 5.2 Restart and shut down (F9)

- The Power panel forms target the panel itself (`hx-target="#power-panel"`, `outerHTML`).
  On success the handler returns an end-state panel instead of a toast:
  - Restart: "The device is restarting. This page reloads when it is back." with an indeterminate
    bar; the page calls `waitRestart()` (exists in `app.js`).
  - Shut down: "The device is shutting down. Wait 30 seconds before you unplug the power. To start
    it again, plug the power back in." No polling.
- Plain (non-htmx) requests keep the redirect to `/system`.
- "Already running." (409) stays an error toast.
- The end state takes the id of the element it replaces (`power-panel`, or `update-section` for
  "Restart now" of 5.3; read from the `HX-Target` header), so the page never has two elements with
  the same id.
- Ruling: the action still runs after the answer, so a failed restart or shut down cannot change
  the end state; the helper only fails on a broken image and the log has the error — cost if
  wrong: the page says "shutting down" for a device that keeps running.

### 5.3 Update end state (F10, F4)

- The `ok` banner of the update section gets a "Restart now" button (`.btn-primary`,
  `data-confirm-label="Restart"`), which posts to the existing reboot route and shows the end
  state of 5.2.
- While the update runs, failed polls show the offline banner of 4.3, not toasts. The text of the
  running banner gets a second line: "The web UI restarts during the update. This page reconnects
  by itself."

### 5.4 Network form (F7, F34, F36)

- The two mode radios use `.radio`. Labels: "Join a Wi-Fi network" and "Start a hotspot on this
  device". The page subtitle: "Join a Wi-Fi network or start a hotspot on this device."
- Only the panel of the chosen mode is shown (Alpine `x-show` on the radio value). Its fields
  are sent; the fields of the other mode are `disabled` and not sent.
- Server: a missing field (not in the form) means "keep the saved value". An empty field that is
  sent keeps today's rules (empty password = keep; empty name of the chosen mode = error).
  Ruling: absent = keep, so hiding a section can never delete a network — cost if wrong: one more
  branch in `SetInput`, covered by table tests.
- Each section gets a "Forget this network" button (`.btn-danger`, `data-confirm-label="Forget
  network"`) that is shown only when a network is saved and its mode is not the active one. It
  posts `forget=client|hotspot`; the server sends an empty name for that one network.
- The help line "Leave a network name empty to remove that network." is removed.
- The confirm text names the result (Alpine updates `hx-confirm`):
  - hotspot: "Switch to the hotspot “<name>”? The connection drops. Join “<name>”, then open
    https://10.42.0.1:11944. If something is wrong, you can only fix it with a cable or with
    emulationstation.txt on the SD card."
  - client: "Join the Wi-Fi “<name>”? The connection drops. Find the new address of this device in
    your router. If something is wrong, you can only fix it with a cable or with
    emulationstation.txt on the SD card."
- In the "Saved" panel the hotspot address is a link (`<a href="https://10.42.0.1:11944">`).
- Inputs: SSID with `autocapitalize="off" autocorrect="off" spellcheck="false"`; passwords
  `autocomplete="new-password"`.

### 5.5 Upload review (F5, F6, F20)

- `.select` gets a visible chevron (Ruling in 3).
- A file with more than one candidate system gets a first option `<option value="" disabled
  selected>Choose a system</option>` and `required`. With one candidate it stays preselected.
- Above the Apply button: "N files still need a system." (live, Alpine counts the empty selects).
  Apply is disabled while N > 0. The server check ("Choose a system for every file.") stays.
- A conflict row gets its own checkbox "Replace the existing file" (`overwrite|<id>|<name>`).
  The global checkbox is renamed "Replace all existing files". The conflict text becomes: "A file
  with this name is already there. Replace it, or skip this file."
- `roms.Stager.Commit` gets the set of files that may overwrite (per main file; companions follow
  their main file).

## 6. Clarity, structure and type

### 6.1 Type scale (F15, F39, F40)

| Element | Font | Size / weight | Case |
|---|---|---|---|
| Page title | Bebas Neue | 40 px phone, 56 px desktop (as today) | upper |
| Panel title (`.panel-head h2`) | Inter | 14 px / 600, `fg` | sentence |
| Panel info (right side of the head) | Geist Mono | 11 px, `dim` | upper |
| Button (`.btn`) | Inter | 13 px / 500, no letter spacing | sentence |
| Small button (`.btn-sm`) | Inter | 12.5 px / 500 | sentence |
| Tabs | Inter | 13 px / 500 | sentence |
| Field label (`.label-mono`) | Geist Mono | 11 px / 500, tracking 0.08em | upper |
| Badge | Geist Mono | 11 px / 600 | upper |
| Breadcrumb, legal line | Geist Mono | 11 px | upper |
| Body text, rows | Inter | 13–14 px (never below 13 px) | sentence |
| File names, values, log | Geist Mono | 12–13 px | as is |

- No functional text below 11 px anywhere (CSS test, section 10).
- Bebas Neue is preloaded like Inter and Geist Mono (F33).
- Button labels in templates are written in sentence case already; the CSS no longer forces
  upper case.

### 6.2 Navigation and numbers (F18, F25, F26)

- Nav groups (labels in `.label-mono`, `dim`):
  - **Play**: Dashboard, Games
  - **Add**: Upload, USB, BIOS
  - **Device**: Controllers, Network, System
  - **Setup**: Settings
- About & licenses: in the legal line at the bottom of the sidebar, at the bottom of the phone
  menu and in the legal line of every page (as today). Not in the main list.
- No numbers in the nav, crumbs (`GAMES / SUPER NINTENDO`), panel heads, game rows or system cards.
  `panelHead` keeps its signature for custom templates but ignores the number; a number chip is
  rendered only when the option `step:` is given (upload review).
- Panel info labels that only repeat the title are removed (for example "info:XML",
  "info:Wi-Fi", "info:Web UI", "info:Scraping", the hostname twice on the dashboard). Info labels
  that carry state stay or are added ("3 missing" on BIOS).

### 6.3 Consistency (F17, F27, F32)

- One primary button per form: every "Save", "Upload", "Import" is `.btn-primary`.
- All radios and checkboxes use `.radio` / `.check`.
- The pending changes banner is `banner-warn` when it holds only renames and `banner-danger`
  when it holds at least one delete.
- `.row` has no hover. `.row-action` (rows with buttons or links: games, USB sticks, controllers,
  Bluetooth devices, update files) gets the hover.

### 6.4 System tabs (F19)

- Order: Updates, Power, Logs, CPU (when supported), Blocked logins, Web UI. The first tab is
  the default.
- The active tab is written to the URL hash (`history.replaceState`), read on load and on
  `hashchange` (`#updates`, `#power`, `#logs`, `#cpu`, `#bans`, `#webui`; old links keep working).
- ARIA tabs pattern: tab ids, `aria-controls`, roving `tabindex`, Left/Right/Home/End move and
  activate.

### 6.5 Words (F24, F30, F31, F34, F14)

| Today | New |
|---|---|
| "Restart ES", "Start ES", "Stop ES" | "Restart EmulationStation", "Start EmulationStation", "Stop EmulationStation" (on a phone the row wraps) |
| "Load" (dashboard) | "CPU load" with the value as `x.xx (1 min)` |
| "GUID" (controllers) | moved into a `<details>` "Technical details" |
| tab "Bans", panel "Bans" | "Blocked logins"; text "Addresses that are blocked after 5 wrong logins." |
| "info:apt", "info:Journal" | removed |
| update "Signed by", "Packages" | "Signed by" stays; "Packages" → "Included packages" |
| "… look at journalctl -u emulationstation-update." | unchanged (it is the instruction for SSH users) |
| "See the README" | links to `SOURCE_URL` (when set) with the text "See the README" |
| TLS banner "Please renew it" | "… Build a new certificate with ./build.sh cert. See the README." |
| job failure banner with raw `Err` | "The job failed. The log below shows what happened." The raw error is the last log line. |
| custom UI raw template error | "Custom templates have an error. The built-in web UI is in use. Details are in the web UI log (System → Logs)." |
| "Open own hotspot", "open the own hotspot" | see 5.4 |

- Bluetooth: the note "This device accepts pairing requests without a PIN while it scans." is
  shown next to the Scan button, not inside the collapsed help.
- Ruling: the "Blocked logins" panel is always shown with its explanation; the button is "Allow
  again" (it matches the confirm "Allow <ip> again?") and the empty state "No address is
  blocked." — why: "Unban" and "banned" are the words the table removes — cost if wrong: one
  button text.

### 6.6 BIOS (F22, F35)

- The target select is removed. The text stays: "dc_boot.bin and dc_flash.bin go to the dc/
  folder automatically. Existing files are replaced." The server still accepts `target=dc`
  (old clients, custom templates).
- A `mismatch` row shows: "This is a different version of the file. Some games may not start. Try
  another file."
- The games page of a system shows `banner-warn` "This system needs BIOS files that are missing."
  with a link "Open BIOS" when a non-optional requirement of that system is `missing`.
- The BIOS panel head shows "N missing" as info when N > 0.
- `bios.Check` opens files with `O_NOFOLLOW` and treats a symlink or a non-regular file as
  `missing` (today `bios.state` uses `os.Open` and follows symlinks; CLAUDE.md: never follow
  symlinks in user data).

## 7. Jobs, games and the dashboard

### 7.1 Jobs (F11, F12, F13, F37)

- `jobs.Queue` gets per-job cancel: each entry keeps a `context.CancelFunc`; `Cancel(id) error`
  cancels a queued or running job; the job ends `aborted`. `Job.Cancelable bool` is set at
  submit (`scrape`, `usb-import`: true; `apt`: false).
- Route `POST /jobs/{id}/cancel` (auth as all routes). The job page shows "Stop" (`.btn-danger`,
  `data-confirm-label="Stop"`, confirm "Stop this job? Work that is done stays done.") while the
  job runs and is cancelable.
- `Job.Steps bool` (false for `apt`): when false the page shows "Running …", the elapsed time and an
  indeterminate bar instead of a percent number.
- Next link after a job by kind: `scrape` → `/games/<system>` for one system, `/games` for more
  ("Back to games"; set with `SetLink`), `usb-import` → review link as today, `apt` → `/system#updates` ("Back to System").
  The fixed "Go to games" link is removed.
- The `#restart` link and its client code are removed (no Go code sets it since plan 15).
- Running jobs: every page gets `Page.RunningJobs` (count and the id of the newest running job).
  The sidebar and the phone top bar show "1 job running" / "N jobs running" as a link to it.
- USB page: "See the job page for its progress" becomes a link to that job.

Ruling: a stop of the USB import may end a copy in the middle of a file — the import copies only
into the staging folder and removes every staged upload and unmounts the stick on any error
(`usb.Importer.Run`), so no ROM folder is touched; BIOS files saved before the stop stay ("Work that
is done stays done") — cost if wrong: a check of `ctx.Err()` only between files in `roms.tree`.

Ruling: the next link of a finished job ("Back to games", "Review files") has no icon (final
critique) — the arrow-up-right icon reads as an external link — cost if wrong: none.

Ruling: the Stop button uses the Lucide icon `x` (already in the sprite), and a stopped job shows
the status "Stopped" with the log line "Stopped by the user."; a stop is never shown as an error —
why: no new icon in the vendored sprite — cost if wrong: one icon name and the sprite script.

### 7.2 Games list (F21, F28, F29, F32)

- Queuing a delete has no confirm (it can be undone with Discard). Apply with deletes keeps its
  confirm.
- Bulk: each row gets a checkbox (`.check`, label = game name for screen readers). When at least
  one is ticked, a bar shows "N selected" with "Delete selected" (queues deletes) and, when
  scraping is set up, "Scrape selected" (one scrape job for these files). "Select all shown" ticks
  all rows of the current list. The delete route accepts more than one `rel` (at most 500); the
  scrape route already does.
- Keyboard: "/" focuses the search field when focus is not in a text field.
- Cover art (F21): when the gamelist entry has `thumbnail` or else `image`, the row shows a
  48 × 64 px image (`loading="lazy"`, `alt=""`, fixed size so rows do not jump). Rows without media
  show no placeholder.
- Media route `GET /media/{system}/{rel...}` (the ROM's `rel`):
  - `rel` must pass the same checks as the game actions (`SafeRel`, `CheckDirs`, file exists,
    listed by `listROMs`).
  - The image path comes from the gamelist field. A relative path is resolved against the system
    ROM folder. The cleaned absolute path must be inside `~/.emulationstation/downloaded_media/<system>/`
    or inside the system ROM folder; every folder part is checked with `Lstat` (no symlink); the
    file is opened with `O_NOFOLLOW`, must be a regular file of at most 5 MiB, and its sniffed type
    must be PNG, JPEG, GIF or WebP; else 404.
  - Headers: the sniffed `Content-Type`, `X-Content-Type-Options: nosniff`,
    `Cache-Control: private, no-cache`, `Content-Security-Policy: default-src 'none'`.

Ruling: the two base folders themselves (`~/.emulationstation` with `downloaded_media/<system>`, and
the system ROM folder) are trusted even when they are symlinks, and a gamelist path in their
resolved form is accepted too; every part below a base is checked with `Lstat` — why: in RetroPie
`~/.emulationstation` is a symlink made by root, and Skyscraper may write the resolved path; a
user can only place files below the bases — cost if wrong: covers of scraped games do not show.

Ruling: `Cache-Control: private, no-cache` instead of `max-age=3600` (review of round 3) — after
a new scrape the browser would show the old cover for an hour; revalidation is cheap, because
`ServeContent` answers 304 by Last-Modified — cost if wrong: one small request per cover and page.

Ruling: `rel` of the media route only picks the gamelist entry, so it is checked with `SafeRel`
and the listable rule only, not against the ROM folder listing; the parsed gamelist is kept by
size and mtime (review of round 3) — a page shows up to 500 covers, and a folder walk plus a
gamelist parse per cover stalls a Pi; the image path is checked in full by `mediaPath` and
`openMedia` — cost if wrong: a cover of a gamelist entry whose ROM is gone can be fetched by URL.
A value `~/…` is read like ES does (home folder).

Ruling: SVG is not served (only PNG, JPEG, GIF, WebP by sniffed type) — an SVG can hold script —
cost if wrong: an SVG cover shows no image.

### 7.3 Dashboard "Ready to play" (F38)

- A new panel above Status and Device: title "Ready to play" or "Not ready yet".
- Lines, each with a link to the page that fixes it:
  - games: "N games on M systems" (or "No games yet" → Upload);
  - BIOS: "N BIOS files for your games are missing" for systems that have games (only non-optional
    ones) → BIOS. Ruling: "for your games" (final critique) — the BIOS page counts all systems,
    so a bare "1 BIOS file is missing" next to "10 missing" there looked wrong — cost if wrong:
    a longer line;
  - controllers: "N controllers are not set up" → Controllers (connected devices only);
  - pending changes: "N changes are not applied yet" → the games page;
  - update: the existing update note → System.
- "Ready to play" = at least one game, no missing required BIOS for systems with games.
- The panel is rendered on page load only (not polled). Its data is cached for 60 s and dropped at
  once by a BIOS upload, an upload commit, "Apply changes" and a controller reset or import, so a
  change made in the web UI shows at once (review of round 3); the BIOS
  check is cached by folder listing (name, size, mtime) because it hashes files.

## 8. Phone layout

- Touch targets: `@media (pointer: coarse)` gives `.btn`, `.btn-sm`, `.btn-icon`, `.check`,
  `.radio`, tabs and nav links at least 44 × 44 px (F16).
  Ruling: `.check` and `.radio` grow to 22 px, not 44 px; every one sits in a `<label>` with its
  text, and that label is the 44 px target — why: a 44 px box breaks every form row — cost if
  wrong: a CSS rule.
- Page actions (for example "Scrape all") are shown under the page subtitle on phones, not in the
  top bar.
- The pending changes banner sticks to the bottom of the screen on phones while it has items, with
  Apply and Discard in thumb reach (safe area padding).
- Upload page (F23):
  - The drop zone text is "Choose files or drop them here" on a fine pointer and "Pick ROMs or ZIP
    archives from this device." on a coarse pointer.
  Ruling: not "Choose files" on a coarse pointer (final critique) — the button below says the same,
  so the text was shown twice — cost if wrong: one changed line.
  - A line "3 of 12 files uploaded" while a batch runs.
  - While an upload runs, leaving the page asks first (`beforeunload`).
- The bulk bar of 7.2 sticks to the bottom on phones, like the changes banner (one bar at a time;
  the selection bar wins while something is selected).
- All pages must work at 360 px width without sideways scrolling (except the tab bar and the log,
  which scroll on purpose).

## 9. Compatibility

- No change to `priv`, `web.conf`, ports, sudoers, units or the package. A new web UI on an old
  image behaves the same as today where it depends on the device.
- The toast client accepts the old plain-string `HX-Trigger` form (4.1).
- `panelHead` keeps its signature; the number argument is ignored (6.2).
- Routes stay; new routes: `POST /jobs/{id}/cancel`, `GET /media/{system}/{rel...}`.
- The README section "Custom web UI" says that custom templates should drop the number chips and
  that `toast` is now an object.

## 10. Tests

Go (`internal/web`, `internal/jobs`, `internal/network`, `internal/roms`):

- Toasts: `s.fail`, `s.ok`, `s.action`, `failField` set the right `kind` and `field` (table test
  over a handler of each file); the plain-string form still parses in a JS-free test of the JSON.
- `toastOf` helper reads the new object; existing asserts on message text keep working.
- Field errors: Settings, Network, rename and upload review send `field` with the right name.
- Network: `SetInput` with absent fields keeps saved values; `forget=client|hotspot`; hidden-mode
  fields not sent (markup has `disabled` binding); confirm texts.
- Upload review: empty option + `required` when more than one candidate; per-file overwrite;
  Commit with an overwrite set (only that file may replace).
- Power: htmx reboot/poweroff return the end-state panel; 409 stays a toast.
- Update: ok banner has the Restart button.
- Jobs: `Cancel` of queued and running jobs, non-cancelable kinds refuse (`ErrNotCancelable`),
  `Steps=false` for apt, next links by kind, `RunningJobs` on pages.
- Games: bulk delete/scrape with many `rel` values (limit 500, each checked); no confirm on queue;
  banner kind by deletes.
- Media route: table test with a temp home — ok PNG; relative path; path outside both folders;
  `..`; symlink file; symlink folder part; too big; not an image; missing field → 404; headers.
- Dashboard: readiness lines and "Ready to play" rules; cache.
- BIOS: no select in the page; `target=dc` still works; mismatch text; games page banner.
- Markup: status ids unique; System tabs ARIA attributes; nav has 4 groups and no numbers; no
  `chip-num` without `step:`; About link in every page.
- CSS (`design_test.go`): parse `input.css`; no `font-size` below 11 px in the components layer;
  `.btn`, `.tabs`, `.panel-head h2` use the sans font; coarse-pointer rule sets 44 px; contrast
  test unchanged.
- Raw errors: job page never prints `Err`; app.js has no "error " + status text.

Browser checks (by Claude in its container, see CLAUDE.md "Claude's work container"): screenshots
of all pages at 360, 390 and 1280 px; Impeccable `detect` at 390 × 844 and 1280 × 800 reports no
`undersized-ui-text` and no `tiny-text`; a new `/impeccable critique` after the last task.

`docs/hardware-checklist.md` (phone):

- thumb reach of the sticky banners; 44 px targets feel right;
- file picker on iOS and Android, switching apps during an upload;
- the Wi-Fi switch to the hotspot and back with the new confirm and "Saved" link;
- restart and shut down end states on a Raspberry Pi 4;
- cover art loads on a slow Wi-Fi.

`test/lib/static-app.sh`: no change (only the web binary changes).

## 11. Round 4 (after the final critique)

Source: the second critique after round 3 (score 29/40, Assessment A only). It found 30 of
F1–F40 fixed, 9 partly fixed and 1 open, plus some new problems of round 3. This section fixes
the rest. Same rules as above: no `priv` command, no root script, no config key, no port change.
The ids R1–R10 are used in the plan.

### 11.1 Live jobs link (R1, F11)

- The jobs link of the sidebar and of the phone bar sits in a wrapper that is always rendered:
  `<div id="jobs-side">` and `<span id="jobs-bar" class="ml-auto">`. While jobs run, the wrapper
  polls `GET /partials/jobs?place=side|bar` every 5 s (`every 5s [!document.hidden]`,
  `hx-swap="outerHTML"`). The answer is the same wrapper with the current link. When no job runs,
  the wrapper is empty and has no `hx-get`, so polling stops by itself.
- A bad `place` value answers 400. The burger button never has `ml-auto` (the wrapper has it).
- Ruling: no list page of jobs; the link still goes to the newest running job — why: one job at a
  time is the normal case, and the queue runs jobs one after the other — cost if wrong: a second
  running job is reached from the first job's page only after the first ends.
- Ruling: the link does not appear by itself when a job starts on another device — why: every job
  starts with a click that opens its job page; polling an empty link on every page costs a
  request every 5 s for nothing — cost if wrong: the link shows on the next page load.

### 11.2 Games: undo one change (R2, F28)

- A row with a pending change (delete or rename) gets a button "Undo" (`btn btn-sm`, icon
  `rotate-ccw`). It posts `POST /changes/undo` with `system` and `rel`.
- The server drops the pending change of exactly that ROM. Answers: ok toast "Change undone."
  with the event `changes-updated` (the banner and the list update like after a delete); 400
  "Invalid file name." for a bad `rel` (same checks as the other game actions, but the file may
  be gone); 404 "There is no change for this game." when nothing is pending.
- `Changes` gets `Undo(system, rel string) bool`.

### 11.3 Upload review: one way to replace (R3, F20, F25)

- The "Options" panel shows "Replace all N existing files" only when N > 1 files have a conflict
  (with one conflict the box in its row is enough).
  It is a client-side switch (Alpine, no `name`): it ticks or unticks every per-file box "Replace
  the existing file". The server only reads the per-file boxes from the new page.
- The server still accepts `overwrite=1` (custom templates of older versions).
- The review groups lose their number chips (`step:`): all groups are parts of one form, not
  steps in a fixed order (F25). This replaces the "number chip on the review steps" rule of 6.2.

### 11.4 Upload: cancel (R4, F23)

- Each row that is waiting or uploading has a button with the `x` icon (`btn btn-icon btn-sm`,
  `aria-label="Cancel <file name>"`). Waiting: the row is marked cancelled and skipped. Uploading:
  `xhr.abort()`.
- While a batch runs, a button "Cancel all" cancels every waiting and uploading row.
- A cancelled row shows "Cancelled" (`text-dim`), is not an error, and gives no review id. When
  the batch ends with ids and no error, the page goes to the review as before; when nothing was
  uploaded, it stays.
- The leave guard (`beforeunload`) stays as it is.
- Ruling: the cancel button hides once the file is sent ("Processing …") — why: the server has
  the file then and is unpacking it; an abort would only hide the result, and the staged upload
  would be left until it expires — cost if wrong: a large ZIP cannot be stopped while it unpacks.

### 11.5 Controls and dialogs (R5, R6, R7, F8, F27)

- `.radio` is round (`border-radius: 50%`, the dot too). `.check` stays square.
- All radio choices use the same label style: a bordered row (`border border-line-strong px-3
  py-2`), as the CPU speed choice. The network mode radios get it too.
- The "A game is running" dialog (`force_dialog`) follows the confirm dialog: focus on "Cancel",
  Tab stays in the dialog (`trapFocus`), Escape closes it.
- Phones (below 768 px): when the bulk bar or the changes banner is fixed at the bottom
  (`body.selecting` or `body:has(#changes-banner > section)`), the toast stack moves to the top,
  under the top bar, so a toast never covers "Apply", "Discard" or "Delete selected".
- Ruling: toasts move to the top instead of above the bar — why: the bar height changes (it
  wraps, and the banner can grow to 60 % of the screen), and after a delete the toast comes
  before the banner, so a measured offset would be wrong; the top is free on every page — cost
  if wrong: a toast covers the top of the list for 6 s.
- Bars: the RAM and storage bars are green below 80 %, yellow from 80 %, red from 95 % (class by
  value: `is-ok`, `is-warn`, none). Ruling: thresholds 80/95 — why: a full SD card stops
  scraping and updates; the red default made a normal state look like an alarm — cost if wrong:
  two numbers.

### 11.6 Texts and hints (R8, R9, R10, F24, F26)

- TLS banner: the full text (with `./build.sh cert` and the README link) is shown on the
  Dashboard and the System page only. On every other page one short line: "The TLS certificate
  expires in N days." with a link "Details" to `/`. An expired certificate shows the full text on
  every page. Ruling: the banner cannot be closed — why: no client state and no new cookie; the
  short line costs one row — cost if wrong: one line on each page for up to 30 days.
- Controllers:
  - a row "not configured" gets the line "Hold any button on this controller at the
    EmulationStation start screen to set it up.";
  - the empty state: "No controller found. Plug one in with USB, or pair a Bluetooth controller
    below.";
  - the page title is "Controllers" (it was "Controller").
- BIOS page: each group heading shows the system's full name from `es_systems.cfg` (the key when
  unknown). Groups of systems that have games come first and their heading says "· you have
  games for it". So the dashboard line "N BIOS files for your games are missing" can be found.
- Ruling: the BIOS page lists the ROM folder of each BIOS system on every load, with the same
  `listROMs` as the games page — why: at most 11 systems, and only those in `es_systems.cfg`; a
  second "has any game" walker would be new code for a page that is opened rarely — cost if
  wrong: a slow BIOS page on a very large library, fixed with an early-stop check.
- Dashboard "Device": "Free storage" becomes "Storage" with the value "X free of Y"; "Throttle"
  becomes "CPU speed".
- F26: the BIOS upload panel says "Max 64 MiB per file" once (the head info), the line below
  drops "Up to 64 MiB per file.". The Status panel head has no info text, except "Now playing"
  while a game runs.
- Logs tab: the source "fail2ban" is labelled "Blocked logins (fail2ban)".
- Ruling: the raw error stays the last line of a failed job's log (6.5) — why: the log is the
  technical record, and the owner needs it to find the cause without SSH; the page itself shows only the fixed text —
  cost if wrong: an English Go error inside the log box.

### 11.7 Tests (round 4)

- Jobs partial: `place=side|bar` with and without running jobs (polling attributes only while
  jobs run); a bad place is 400; layout has both wrappers and the burger has no `ml-auto`.
- Undo: delete then undo leaves no change; rename then undo; 404 without a change; bad rel 400;
  the row markup has "Undo" only for changed rows.
- Review: no "Replace all" with fewer than two conflicts; with conflicts the switch has no `name`; old
  `overwrite=1` still replaces; no `chip-num` in the review page.
- Upload: app.js has `abort()`, "Cancel all", the state "cancelled" and the label "Cancelled";
  cancelled rows are not errors.
- CSS: `.radio` round; the network radios use the bordered label; toast offset rule for
  `body.selecting`; bar class by value.
- Force dialog: Cancel has the focus effect, the dialog has `trapFocus`.
- Texts: short TLS line on other pages, full on `/` and `/system`; controllers hints and title;
  BIOS full names, games-first order; storage and CPU speed labels; one "64 MiB"; Status head
  without info when no game runs; log source label.
- Browser: all pages at 360/390/1280 px; the flows undo, upload cancel, live jobs link; Impeccable
  `detect`; a last critique with the new score.

## 12. Round 5 (after the critique of round 4)

Source: the critique after round 4 (score 30/40). This section fixes its open points. Same rules
as above: no `priv` command, no root script, no config key, no port change. The ids R11–R17 are
used in the plan.

### 12.1 Review page: live counts (R11)

- The count line ("N files ready, N files need a decision, N files skipped") follows the form.
  Alpine counts again on every `change`. The server renders the same line first, so the page is
  right without JavaScript too.
- A main file **needs a decision** while one of these is open: it has more than one system and
  none is chosen; it has a conflict and neither "Replace the existing file" nor "Skip" is
  ticked; no system accepts it and "Skip" is not ticked; it is a script (`.sh`, its note ends
  with "This file is a script. …", also after another note) and "Skip" is not ticked — scripts are never ready (README). A ticked "Skip" moves it to
  **skipped**. All other main files are **ready**. Discarded files (no main file) stay in
  skipped.
- Ruling: a file with only a note (for example "folder snes does not accept .nes"), except a
  script, counts as ready — why: the note is information, there is nothing to choose, and the
  count line should reach "0 need a decision" when the user is done; scripts keep the README rule
  (never ready), because they run as programs and Apply is their decision — cost if wrong: one
  rule in two places. The file still sits in the "Need a decision" group, so the note is seen.
- The conflict hint follows the box: not ticked → "A file with this name is already there.
  Replace it, or skip this file." (`text-warn`); ticked → "The existing file will be replaced."
  (`text-muted`).
- "Replace all N existing files" (see 11.3) sends a `change` event for each box it
  ticks, so the hints and the count line follow.

### 12.2 One file picker (R12)

- The file fields of BIOS ("Files"), Controllers ("Import") and System → Updates ("Update file
  (.esu)") use one partial `file_pick`: a hidden native input (`sr-only`, still `required`, still
  in the form, `aria-hidden` so screen readers see one control), a button "Choose file" /
  "Choose files" (`btn`, icon `file-up`, its name is the field label plus its text) and a line
  with the chosen names (`aria-live`; "No file chosen" in `text-dim` before).
- A form that is sent while no file is chosen shows the browser's own required message, as now.
- Ruling: no drop target on these three pages — why: they take one or a few files, and phones
  cannot drop; the Upload page keeps its drop zone — cost if wrong: a desktop user picks instead
  of dropping.

### 12.3 Phone tabs and BIOS filter (R13, R17)

- Below 768 px the System tabs wrap to more rows (`flex-wrap`), so every tab is seen. The
  selected tab keeps its red line. From 768 px they stay one row.
- Ruling: wrap, not a scroll fade or a select — why: five short labels fit in two rows at
  360 px, all stay one tap away, and the tab ARIA pattern stays as it is — cost if wrong: the
  tab bar is two rows high on phones.
- BIOS "Files" panel: a switch "Show missing only" (`check`, client-side). When on, it hides
  rows that are OK or optional-and-missing, and groups with no row left. The panel head keeps
  "N missing". It is shown only when something is missing, and it starts on.
- Ruling: the switch starts on when files are missing — why: the page is opened to find the
  missing files; the full list is one tap away — cost if wrong: a user looks for an OK file and
  must untick.

### 12.4 Texts (R14, R15, R16)

- TLS banner, full text: "The TLS certificate expires in N days. The person who builds the
  images can make a new one with ./build.sh cert." plus "See the README". The short line of 11.6
  stays.
- Dashboard "Device":
  - "RAM" and "Storage" show "X used of Y", so the text matches the bar (the bar shows the
    used part). This replaces "X free of Y" of 11.6.
  - A value that cannot be read shows "Not available" (`text-dim`), not "–" (hostname, CPU
    temperature, RAM, storage, IP addresses).
- "EmulationStation is off": the next step is "Autostart is off. On the device screen, type
  emulationstation and press Enter. All other pages work now."

### 12.5 Tests (round 5)

- Review: `reviewSummary` rule table (choice open, chosen, conflict open, replaced, skipped, no
  system, note only); the server line uses the rule; rows carry the data the Alpine count needs
  (`data-review-row`); the conflict hint has both texts; app or template code dispatches
  `change` in "Replace all".
- File picker: the three pages use `file_pick`; the native input is `sr-only` and `required`,
  with the same `name` and `accept` as before; no visible native file input is left.
- CSS: `.tabs` wraps in the phone media query; BIOS switch markup only with missing files, with
  `checked`.
- Texts: TLS full text; "used of" for RAM and storage; "Not available" for the unread values;
  the new off text.
- Browser: all pages at 360/390/1280 px; the review count line while ticking; the pickers on
  touch; the tabs at 360 px; Impeccable `detect`; a last critique.

## 13. Round 6 (after the critique of round 5)

Source: the critiques after rounds 4 and 5 (30 and 29 of 40). Both name the same weak spots:
phone efficiency on the games list, help that points only to the README, and small error
prevention gaps. Same rules as above: no `priv` command, no root script, no config key, no port
change. The ids R18–R24 are used in the plan.

### 13.1 Compact game rows on phones (R18)

- Below 768 px a game row is one line: check box, cover (if any), name, then the actions.
  "Start" shows only its icon (`play`), its text stays for screen readers (`sr-only`), the
  button is 44 × 44 px. The "…" button is unchanged. From 768 px "Start" shows its text again.
- The name block may shrink (`basis-20` on phones, with or without a cover; `basis-56` from
  768 px). On phones the row gap is 8 px and the cover 40 × 53 px, so a row with a cover or with
  three buttons fits at 360 px. This replaces the cover rule of 7.2 (`basis-40` only with a cover). The name and the
  path truncate with an ellipsis and keep their `title`.
- A renamed row also has "Undo": on phones it shows only its icon (`rotate-ccw`) with the
  text for screen readers. A row that will be deleted keeps the "Undo" text (it has no other
  action).
- Every icon-only button keeps an accessible name with the game: "Start <name>",
  "Undo change of <name>".
- Goal: about 67 px per row (75 px with a cover) instead of about 125 px at 390 px width.

### 13.2 Help on the device (R19, R20)

- One short "why" line where the critiques found none:
  - BIOS subtitle: "Some systems need files from the original console to start games. The list
    shows which files your games need."
  - Controllers → Import: "Use a file from Export on another device. It sets the buttons of one
    controller."
  - Network → Hotspot panel: "The device makes its own Wi-Fi network. Use it when there is no
    other Wi-Fi, for example on the road."
- Dead ends get a next step:
  - "This image cannot install updates yet." → "This image cannot install updates yet. Move it
    to the update system once over SSH, or flash a new image. See the README." (the README link
    stays).
  - System → Debian packages: "The output is shown live in the job view." → "A job page opens
    and shows the progress."

### 13.3 Error prevention on forms (R21, R22, R23, R24)

- Review page count line: three badges instead of plain text: "N ready" (`badge-ok`),
  "N need a decision" (`badge-warn` while N > 0, plain `badge` at 0), "N skipped" (`badge`).
  The text for screen readers stays one sentence (`aria-live`), as in 12.1.
- A review row with "Skip" ticked dims its system and name fields (`opacity-50`) and disables
  them (a disabled field is not sent; the server already ignores the fields of a skipped file).
- The submit buttons of the three file pickers (BIOS "Upload", Controllers "Import", Update
  "Upload and check") stay disabled until a file is chosen.
- A disabled primary button shows as an outline (transparent, muted text), not as a filled
  block, so it does not look ready to click.
- Ruling: disable, not hide — why: the button shows what comes next; a disabled button with a
  file picker next to it is a common pattern — cost if wrong: one more attribute per form.
- Ruling: skipped fields are disabled — why: then they look and act inactive and the keyboard
  skips them; the server ignores them anyway — cost if wrong: a user who unticks Skip finds the
  fields as they were (they are enabled again, their values are kept).

### 13.4 Tests (round 6)

- Games: the Start button has the `sr-only` label class for phones, the full `aria-label`; the
  name block uses `basis-20` on phones; Undo of a renamed row is compact, of a deleted row not.
- Texts: the three new hints, the two new next steps; no "job view".
- Review: the badge markup and the badge class rule (server line and JS); skipped row fields
  are bound to `skip` (`:disabled`).
- File pickers: the picker sends the event `picked` on change; the form keeps `picked` and its
  submit button is bound to it (`:disabled="!picked"`).
- Browser: game row height at 360 and 390 px ≤ 72 px without a cover, ≤ 80 px with one; all pages at 360/390/1280 px; Impeccable
  `detect`; a last critique.
