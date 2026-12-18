# Web UI UX pass Implementation Plan

License: AGPL-3.0-or-later, see LICENSE

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fix all 40 findings of the Impeccable critique of 2026-12-17: clear feedback, safe
critical moments, readable type, a phone-first layout, a "Ready to play" dashboard, cover art and
bulk actions — without a new visual world and without device-side changes.

**Architecture:** Server-rendered Go templates with htmx and Alpine stay. Feedback becomes a
typed toast object plus inline field errors in `app.js`. A few small Go additions: per-job
cancel in `internal/jobs`, a media route with strict path checks, a cached readiness view,
per-file overwrite in `internal/roms`, absent-means-keep in `internal/network`. The rest is
templates, `input.css` and `app.js`.

**Tech Stack:** Go 1.26 (`html/template`, `net/http`), htmx 2.0.11, Alpine.js 3.17.5, Tailwind
CSS v4.3.3, Lucide (already vendored as sprite), bats (only for the license and path checks).

**Spec:** `docs/superpowers/specs/2026-12-17-webui-ux-pass-design.md`

**Rounds:** the tasks are done in three rounds. The owner commits after each round and can stop
between rounds.

| Round | Tasks | Focus |
|---|---|---|
| 1 | 1–6 | critical moments (F1–F10, F20, F34, F36) |
| 2 | 7–10 | type, navigation, tabs, words (F14–F19, F24–F27, F30–F35, F39, F40) |
| 3 | 11–16 | jobs, games, BIOS, dashboard, cover art, phone, docs (F11–F13, F21–F23, F28, F29, F37, F38) |

## Global Constraints

- Hard rules of `CLAUDE.md` apply. Git is read only for the agent: the "Commit" steps are done by
  the owner; the agent stops and lists the files instead.
- No change to `priv`, sudoers, `web.conf` keys, ports, units, `package/` or the boot file.
- No new Go module, no new vendor file. Icons only from the existing Lucide set
  (`webui/assets/icons.txt` + `webui/scripts/icons.sh`); a new icon name means re-running the
  sprite script with `lucide-static` 1.66.0 and updating the sha256 in `THIRD-PARTY-NOTICES`.
- No resource from the internet; a CSS `data:` URL is allowed (chevron).
- Existing routes, form field names and htmx ids stay unless the spec changes them. New routes:
  `POST /jobs/{id}/cancel`, `GET /media/{system}/{rel...}`.
- UI texts: simple English, exactly as written in the spec where the spec gives them. Never raw
  Go or helper error text.
- Never follow symlinks in user data (media route, `Lstat` + `O_NOFOLLOW`, reuse
  `roms.SafeRel`, `roms.CheckDirs`, the pattern of `usb.OpenBundle`).
- Tests: table tests, temp folders, injected functions. Existing tests that assert a removed
  behaviour are changed in the same task and named in the task's file list.
- Work container (CLAUDE.md "Claude's work container"): Go, Tailwind and Chromium are local;
  `./build.sh test` (Docker) cannot run there. "Done" per task: `tailwindcss` build, `go vet
  ./...`, `go test -race -count=1 ./...`, `gofmt -l webui` empty,
  `scripts/check-license-headers.sh` clean, plus the browser check of the task. Say what was not
  run (`./build.sh test`, bats if not installed, real hardware).
- Browser check: the dev server of CLAUDE.md with sample data (games in 2+ systems, one with a
  missing BIOS, one scraped game with a PNG in `downloaded_media`), screenshots at 360, 390 and
  1280 px of the pages the task touched, and `impeccable detect --cdp` at 390 × 844 and
  1280 × 800.

## Review Focus

1. A toast without `kind` (old string form) and a toast with an unknown `kind` must still show as
   `info`. → Task 1.
2. An error toast must not vanish on its own, and the `role="alert"` region must exist only once
   in the layout. → Task 1.
3. Hiding the inactive network section must never send an empty name for it; a missing field
   must keep the saved value. → Task 5 (table test on `SetInput`).
4. The media route must refuse every path outside the two allowed folders, every symlink (file
   or folder part) and every non-image. → Task 15.
5. Canceling a job must not leave a half-moved ROM: the USB import cancels only between files;
   `apt` is never cancelable. → Task 11.
6. A danger dialog must open with focus on Cancel. → Task 3.
7. Every page must still link to About and the source (AGPL) after the nav change. → Task 8.

---

### Task 1: Typed toasts and inline field errors (F1, F2)

**Files:**
- Modify: `webui/internal/web/render.go` (`toast`, `toastWith` → kind; new `toastKind`)
- Modify: `webui/internal/web/handlers_games.go` (`s.fail` → error, `s.ok` → ok, new `s.failField`)
- Modify: `webui/internal/web/handlers_dashboard.go` (`s.action`), `handlers_system.go:101,103,247`,
  `handlers_bluetooth.go:175` (direct calls with explicit kind)
- Modify: `webui/internal/web/handlers_settings.go`, `handlers_network.go`, `handlers_upload.go`
  (use `failField` where a field is known), `webui/internal/network/network.go` (`FormError.Field`)
- Modify: `webui/internal/web/templates/layout.html` (toast state, two live regions, icons)
- Modify: `webui/internal/web/static/app.js` (`toast(msg)` → `toast({msg, kind})`, field errors)
- Modify: `webui/assets/input.css` (`.toast-ok`, `.toast-error`, `.toast-info`, `.field-error`)
- Icons: `check`, `circle-alert`, `info` (all in the sprite already; no sprite rebuild)
- Modify tests: `network_test.go` (`toastOf` reads the object), add `toast_test.go`

**Interfaces:**
- `type toastMsg struct { Msg string `json:"msg"`; Kind string `json:"kind"`; Field string `json:"field,omitempty"` }`
- `func toastWith(w http.ResponseWriter, t toastMsg, events ...string)`; `toast(w, msg)` = info.
- `func (s *Server) failField(w http.ResponseWriter, r *http.Request, code int, field, msg string)`
- `network.FormError{Field, Msg string}`.
- Client: window event `toast` with `detail.value` = string or `{msg, kind, field}`.

- [ ] **Step 1: Write the failing tests** in `toast_test.go`: table over `fail`, `ok`,
  `failField`, `action` (error and ok), and the direct calls → decoded `HX-Trigger` has the
  right `kind`/`field`; non-ASCII still escaped. Update `toastOf` to decode the object. Settings
  mismatch → `field=password2`; network empty SSID → `field=client_ssid`; rename empty →
  `field=name`; review without system → `field=system|<id>|<name>`.
- [ ] **Step 2: Run** `cd webui && go test ./internal/web/ ./internal/network/ -run 'Toast|Settings|Network|Rename|Review'` — expected FAIL.
- [ ] **Step 3: Implement** the Go side, then `layout.html` + `app.js` per spec 4.1/4.2 (errors
  sticky, max 4 toasts, `role="alert"` region for errors, `aria-describedby`, focus to field,
  clear on `input`/`submit`). Add the HTML constraints of spec 4.2.
- [ ] **Step 4: Run** tailwind build, `go vet`, `go test -race ./...`; browser check: trigger a
  settings mismatch and a rename success on 390 px and 1280 px, screenshot both toasts.
- [ ] **Step 5: Commit** (owner): `feat(webui): typed toasts and inline field errors`.

### Task 2: Offline state, polling pause and stable focus (F3, F4)

**Files:**
- Modify: `webui/internal/web/static/app.js` (`htmx:sendError`, `htmx:responseError`, polling
  detection, `visibilitychange`, offline banner state)
- Modify: `webui/internal/web/templates/layout.html` (offline banner slot), `partials/status.html`
  (stable ids, `hx-trigger` gets `[!document.hidden]`), `partials/update.html` (same)
- Test: `webui/internal/web/redesign_pages_test.go` (update the `every 5s` assert), new asserts in
  `layout_test.go`

**Interfaces:** `app.js` function `isPolling(elt)` (true when `hx-trigger` contains `every`);
body flag `data-offline`.

- [ ] **Step 1: Write the failing tests:** status partial has ids `st-stop-game`, `st-restart-es`,
  `st-stop-es`, `st-start-es` where the buttons render, each id once; layout has the offline banner
  with the spec text; `app.js` no longer contains "Server not reachable." or
  `"Action failed (error "`, and contains the two new texts of spec 4.3.
- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement** spec 4.3/4.4.
- [ ] **Step 4: Run** checks; browser: open the dashboard, stop the dev server for 10 s, check that
  only the banner shows (no toasts), start it again, banner goes away. Tab to "Start
  EmulationStation" and wait 6 s: focus stays.
- [ ] **Step 5: Commit** (owner): `fix(webui): calm offline state and keep focus while polling`.

### Task 3: Confirm dialog labels and safe focus (F8)

**Files:**
- Modify: `webui/internal/web/static/app.js` (read `data-confirm-label`), `templates/layout.html`
  (button text, focus target by `dialog.danger`)
- Modify templates that confirm: `system.html`, `partials/update.html`, `partials/games_shared.html`,
  `partials/bluetooth.html`, `controllers.html`, `network.html`, `upload_review.html`
- Test: `layout_test.go`

- [ ] **Step 1: Write the failing tests:** every element with `hx-confirm` that is a danger
  element has `data-confirm-label`; layout focuses the cancel button when `dialog.danger`
  (markup: `x-effect` on Cancel with `dialog.danger`, on Confirm with `!dialog.danger`).
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** spec 5.1 with the labels listed there.
- [ ] **Step 4: Run** checks; browser: open "Shut down", check focus on Cancel (screenshot with
  focus ring), Escape closes.
- [ ] **Step 5: Commit** (owner): `fix(webui): confirm dialog names the action and focuses Cancel on danger`.

### Task 4: Power and update end states (F9, F10, F37)

**Files:**
- Modify: `webui/internal/web/handlers_system.go` (`power` returns the end-state partial for htmx)
- Create: `webui/internal/web/templates/partials/power.html` (`power_panel`, `power_done`)
- Modify: `webui/internal/web/templates/system.html` (Power panel uses the partial, id
  `power-panel`), `partials/update.html` (Restart now in the ok banner, running text line 2)
- Modify: `webui/internal/web/static/app.js` (call `waitRestart()` when `power_done` with
  `data-restart` is swapped in; remove the `#restart` branch of `jobView`), `templates/job.html`
  (remove `#restart` parts)
- Modify tests: `healthz_test.go` (`TestJobPageRestartLink` → assert `#restart` is gone),
  system tests for power

- [ ] **Step 1: Write the failing tests:** htmx POST reboot → 200 body contains "The device is
  restarting. This page reloads when it is back." and `data-restart`; poweroff → the shut-down
  text of spec 5.2; second call → 409 error toast; plain POST → 303 `/system`; update ok view has a
  form to the reboot route with `data-confirm-label="Restart"`; `job.html`/`app.js` contain no
  `#restart`.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** spec 5.2/5.3 (inject a no-op power action in
  tests as today).
- [ ] **Step 4: Run** checks; browser: restart on the dev server (power action stubbed), screenshot
  of the end state at 390 px.
- [ ] **Step 5: Commit** (owner): `feat(webui): end states for restart, shut down and update`.

### Task 5: Network form (F7, F34, F36)

**Files:**
- Modify: `webui/internal/network/network.go` (`SetInput` absent = keep; `Forget`), tests
  `network_test.go` in that package
- Modify: `webui/internal/web/handlers_network.go` (presence of fields via `r.PostForm[key]`,
  `forget`), `templates/network.html`
- Modify tests: `webui/internal/web/network_test.go`

**Interfaces:** `network.Input` gets `ClientSet, HotspotSet bool` (true when the fields were
sent) and `Forget string` (`""`, `client`, `hotspot`).

- [ ] **Step 1: Write the failing tests:** table on `SetInput`: client mode with hotspot fields
  absent keeps the saved hotspot (no empty `HOTSPOT_SSID_HEX=` line, the saved hex is sent);
  `forget=hotspot` sends an empty hotspot name; `forget` of the active mode → `FormError`; page
  markup: radios `.radio`, new labels and subtitle, sections with `x-show`, inactive inputs
  `:disabled`, "Forget this network" only when saved and not active, no "Leave a network name
  empty" text, `:hx-confirm` with both spec texts, Saved panel link `href="https://10.42.0.1:11944"`.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** spec 5.4. The `wifi-set` stdin format does
  not change.
- [ ] **Step 4: Run** checks; browser: the network page needs `wifi-show`; add a stub `priv` for the
  dev server only (scratchpad, never in the repo) or check the markup tests and screenshot the
  error state. Note in the hand-off which one was done.
- [ ] **Step 5: Commit** (owner): `fix(webui): network form shows one mode and never deletes by accident`.

### Task 6: Upload review and select chevron (F5, F6, F20)

**Files:**
- Modify: `webui/assets/input.css` (`.select` chevron as `data:` URL)
- Modify: `webui/internal/roms/commit.go` (`Commit(..., replace map[string]bool)` or an options
  struct; companions follow their main file), tests in `commit_test.go`
- Modify: `webui/internal/web/handlers_upload.go` (`overwrite|…` per file, global "all"),
  `templates/upload_review.html`
- Modify tests: upload review tests in `webui/internal/web/`

- [ ] **Step 1: Write the failing tests:** `roms` — two conflicting files, only one in the
  replace set → `ConflictError` names the other; replace-all still works. `web` — more than one
  candidate → empty disabled selected option + `required`; one candidate → preselected; conflict
  row has `overwrite|<id>|<name>` checkbox and the new text; the global label is "Replace all
  existing files"; the counter text "files still need a system" exists; server still answers
  "Choose a system for every file." with `field`.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** spec 5.5.
- [ ] **Step 4: Run** checks; browser: upload two files with a conflict and one ambiguous system,
  screenshots at 390 and 1280 px.
- [ ] **Step 5: Commit** (owner): `fix(webui): upload review asks for every decision`.

**End of round 1.** Owner commits; the agent runs the full checks and a short critique of the
changed pages.

### Task 7: Type scale, touch targets, hover, preload (F15, F16, F32, F33, F39, F40)

**Files:**
- Modify: `webui/assets/input.css` (spec 6.1 table, `.row`/`.row-action`, coarse-pointer rule)
- Modify: `webui/internal/web/templates/layout.html` (preload Bebas Neue)
- Modify templates that use `.row` with actions → add `.row-action`
- Modify: templates with body text below 13 px (BIOS rows: `text-[11px]` → 13 px or mono 12 px for
  file names)
- Test: `webui/internal/web/design_test.go`

- [ ] **Step 1: Write the failing tests** in `design_test.go`: parse the components layer of
  `input.css`; every `font-size` ≥ 11px; `.btn`, `.tabs`, `.panel-head h2` use `--font-sans`;
  a `@media (pointer: coarse)` block sets `min-height: 44px` for `.btn-sm` and `.btn-icon`;
  `.row:hover` does not exist, `.row-action:hover` does; templates have no `text-[9px]`,
  `text-[10px]`, `text-[11px]` on body text (allow-list for crumbs/legal handled by classes);
  layout preloads `BebasNeue-Regular.woff2`.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement.** Keep the token colors; the contrast test must
  still pass.
- [ ] **Step 4: Run** checks; browser: all pages at 360/390/1280; `detect` must report no
  `undersized-ui-text` and no `tiny-text`; Geist Mono should no longer be the primary font.
- [ ] **Step 5: Commit** (owner): `style(webui): readable type scale and 44 px touch targets`.

### Task 8: Navigation groups, no decorative numbers, phone page actions (F18, F25, F26, F27, F17)

**Files:**
- Modify: `webui/internal/web/render.go` (`navItems` with `Group`; remove `N` use in crumbs;
  `panelHead` ignores the number, new option `step:`)
- Modify: `templates/layout.html` (grouped nav in sidebar and phone menu, crumbs without
  number, `actions` block also rendered under the subtitle on phones), `partials/panel_head.html`
- Modify: all templates with `panelHead` calls (drop useless `info:`), `games.html` (no card
  numbers), `games_system.html` (no row index), `upload_review.html` (`step:`),
  `partials/games_shared.html` (banner kind by deletes), forms with primary buttons and radios
- Modify tests: `layout_test.go` (`crumbOf`), `footer_test.go` if the legal line changes,
  `redesign_pages_test.go`

- [ ] **Step 1: Write the failing tests:** nav renders 4 group labels (Play, Add, Device, Setup)
  and 9 links, no `nav-num`; About link in the legal line of every page (`allLayoutPages`); crumbs
  have no `01`-style item; no `chip-num` in any page except upload review; changes banner is
  `banner-warn` with only renames, `banner-danger` with a delete; every form has at most one
  `.btn-primary`; network and CPU radios use `.radio`.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** spec 6.2/6.3 and the page-action rule of
  spec 8.
- [ ] **Step 4: Run** checks; browser: all pages at 390/1280, phone menu open.
- [ ] **Step 5: Commit** (owner): `feat(webui): grouped navigation without decorative numbers`.

### Task 9: System tabs (F19)

**Files:** Modify `templates/system.html`, `static/app.js` (`tabs()` Alpine component); test in
`webui/internal/web/` (system page markup).

- [ ] **Step 1: Write the failing tests:** tab order Updates, Power, Logs, CPU, Blocked logins,
  Web UI; each tab has `id`, `aria-controls`, roving `tabindex`; panels have `aria-labelledby`;
  no panel is visible by default markup except the first; hash names of spec 6.4.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** spec 6.4 (`history.replaceState`,
  `hashchange`, arrow keys, Home/End).
- [ ] **Step 4: Run** checks; browser: `/system`, `/system#logs`, keyboard Left/Right.
- [ ] **Step 5: Commit** (owner): `fix(webui): accessible system tabs that remember the tab`.

### Task 10: Words, help links, no raw errors, BIOS form (F14, F24, F30, F31, F34, F35)

**Files:**
- Modify: `partials/status.html`, `controllers.html`, `system.html`, `partials/system_shared.html`,
  `partials/update.html`, `layout.html` (TLS banner), `partials/bluetooth.html`, `bios.html`,
  `templates/partials/custom_ui.html`, `job.html`, `handlers_system.go` (custom UI message),
  `handlers_update.go` (README link when `SOURCE_URL` is set)
- Modify tests that assert the old words (list them in the hand-off)

- [ ] **Step 1: Write the failing tests:** every "Today → New" row of spec 6.5 (old text absent,
  new text present); job page never renders `.Err` text (job with `Err="open /x: permission
  denied"` → that string not in the HTML, the log has it); custom UI error page has no template
  error text; BIOS page has no `name="target"` select but POST with `target=dc` still saves to
  `dc/`; Bluetooth PIN note outside `<details>`.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement.** The job runner logs the raw error as the last
  log line (`jobs.execute`).
- [ ] **Step 4: Run** checks; browser: dashboard, controllers, system, BIOS at 390 px.
- [ ] **Step 5: Commit** (owner): `fix(webui): plain words and no raw error text`.

**End of round 2.**

### Task 11: Job cancel, progress without steps, next links, running jobs (F11, F12, F13)

**Files:**
- Modify: `webui/internal/jobs/jobs.go` (per-entry `cancel`, `Cancel(id)`, `Cancelable`,
  `Steps`, `ErrNotCancelable`, `ErrNotFound`, `Running() []Job`), `jobs_test.go`
- Modify: `webui/internal/web/handlers_upload.go` (job routes + `handleJobCancel`),
  `handlers_system.go` (apt: `Steps=false`, not cancelable, link `/system#updates`),
  `handlers_games.go` (`submitScrape` sets link), `handlers_usb.go` (cancel between files),
  `render.go` (`Page.RunningJobs`), `templates/job.html`, `layout.html`, `usb.html`
- Test: `jobs_test.go`, web job tests

**Interfaces:**
- `func (q *Queue) Submit(kind, title string, fn Func, opts ...Option) Job` with
  `jobs.Cancelable()`, `jobs.NoSteps()` options (existing calls keep compiling).
- `func (q *Queue) Cancel(id string) error`.
- `type runningJobs struct { Count int; NewestID string }` on `Page`.

- [ ] **Step 1: Write the failing tests:** cancel queued → aborted, never runs; cancel running →
  ctx done, aborted, `Err` empty; cancel of apt → `ErrNotCancelable`, route answers 409 with an
  error toast; unknown id → 404; `NoSteps` job page shows "Running …" and no percent; next link by
  kind; layout shows "1 job running" link while a job runs; USB page links the job.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** spec 7.1. USB import checks `ctx.Err()`
  between files only.
- [ ] **Step 4: Run** checks; browser: start a long fake job (test hook in the dev copy only) and
  stop it.
- [ ] **Step 5: Commit** (owner): `feat(webui): stop jobs, clear progress and the right next step`.

### Task 12: Games list — bulk, shortcut, no double confirm (F28, F29)

**Files:** Modify `handlers_games.go` (`handleDelete` with many `rel`, limit 500),
`templates/games_system.html`, `partials/games_shared.html`, `static/app.js` (selection bar,
"/" key), `input.css` (sticky bars on phones); tests in `games_test.go`.

- [ ] **Step 1: Write the failing tests:** delete with 3 `rel` queues 3 deletes in one toast
  ("3 games queued for deletion."); 501 `rel` → 400 error toast; one bad `rel` → nothing queued;
  the per-row Delete has no `hx-confirm`; rows have a labelled checkbox; the bulk bar markup has
  "Delete selected", and "Scrape selected" only when scraping is set up.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** spec 7.2 (without cover art) and the sticky
  rules of spec 8.
- [ ] **Step 4: Run** checks; browser: select 3 games, delete, apply; 390 px bar position.
- [ ] **Step 5: Commit** (owner): `feat(webui): bulk delete and scrape in the games list`.

### Task 13: BIOS hints on the games page (F22)

**Files:** Modify `webui/internal/bios/bios.go` (cached `Check` by folder listing:
`type Checker struct{...}`; `MissingFor(system string) int`), `handlers_bios.go`,
`handlers_games.go`, `templates/games_system.html`, `bios.html`; tests in both packages.

- [ ] **Step 1: Write the failing tests:** cache returns the same result without re-hashing when
  name/size/mtime are unchanged (inject a hash counter); a changed mtime re-hashes; games page of a
  system with a missing required file shows the banner and a link to `/bios`; optional missing →
  no banner; mismatch row text; BIOS head info "N missing"; a symlink named like a BIOS file
  counts as `missing` and its target is never read.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** spec 6.6.
- [ ] **Step 4: Run** checks; browser: games page of the system with the missing BIOS.
- [ ] **Step 5: Commit** (owner): `feat(webui): show missing BIOS files where they matter`.

### Task 14: Dashboard "Ready to play" (F38)

**Files:** Create `webui/internal/web/readiness.go` (+ `readiness_test.go`), Modify
`handlers_dashboard.go`, `templates/dashboard.html`, create `partials/ready.html`.

**Interfaces:** `type readiness struct { Ready bool; Games, Systems, MissingBIOS, Unconfigured,
Pending int; UpdateNote string }`; `func (s *Server) readiness() readiness` with a 60 s cache
(injected clock).

- [ ] **Step 1: Write the failing tests:** rules of spec 7.3 as a table (no games; games + missing
  BIOS for that system; missing BIOS for a system without games → still ready; unconfigured
  controllers shown but do not block); cache hit within 60 s, miss after; each line links to its
  page; dashboard polling markup unchanged.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement.**
- [ ] **Step 4: Run** checks; browser: dashboard at 390/1280 in "ready" and "not ready" states.
- [ ] **Step 5: Commit** (owner): `feat(webui): dashboard says if the box is ready to play`.

### Task 15: Cover art (F21)

**Files:** Create `webui/internal/web/handlers_media.go` (+ `media_test.go`); Modify
`handlers_games.go` (`romRow.Media bool`, read `thumbnail`/`image` via `gamelist.Field`),
`server.go` (route), `templates/games_system.html`.

**Interfaces:** `func (s *Server) handleMedia(w http.ResponseWriter, r *http.Request)`;
`func mediaPath(p config.Paths, system, rel, field string) (string, error)` (pure, table-tested);
`func openMedia(path string, max int64) (*os.File, string, error)` (Lstat parts, `O_NOFOLLOW`,
`os.SameFile`, size, sniff).

- [ ] **Step 1: Write the failing tests** (temp home): every row of spec 10 "Media route"; plus
  the games list renders `<img ... src="/media/<sys>/<rel>" loading="lazy" width="48"
  height="64" alt="">` only for rows with media; `rel` with spaces and unicode is escaped.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** spec 7.2 "Media route".
- [ ] **Step 4: Run** checks; browser: games page with one scraped game at 390/1280.
- [ ] **Step 5: Commit** (owner): `feat(webui): show scraped cover art in the games list`.

### Task 16: Upload on phones, docs and final check (F23; docs)

**Files:**
- Modify: `templates/upload.html`, `static/app.js` (`beforeunload` while busy, "N of M files
  uploaded"), `input.css` (pointer-based drop zone text)
- Modify: `README.md` ("Custom web UI": number chips, toast object; "Updates": restart button;
  "Network": forget button), `webui-custom/README.md` (same note), `CLAUDE.md` (Ruling of spec 3
  on "no JS framework"), `docs/hardware-checklist.md` (spec 10 phone list)
- Test: upload page markup test

- [ ] **Step 1: Write the failing tests:** upload page has both drop zone texts with the pointer
  classes and the counter element; `app.js` registers `beforeunload` only while busy (markup/JS
  string test as in `healthz_test.go`).
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** spec 8 upload part and the docs.
- [ ] **Step 4: Run** all checks; browser: all pages at 360/390/1280, `detect` at 390 × 844 and
  1280 × 800 on all pages; run `/impeccable critique` on the templates and report the new score
  next to 25/40.
- [ ] **Step 5: Commit** (owner): `feat(webui): phone-friendly upload; docs for the UX pass`.

**End of round 3.**
