# Web UI UX pass, round 4 Implementation Plan

License: AGPL-3.0-or-later, see LICENSE

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fix what the second critique (29/40) left: a live jobs link, undo per game, one way to
replace files on the review page, cancel for uploads, round radios and a calm force dialog,
toasts that do not cover the phone bars, and clearer texts (TLS banner, controllers, BIOS,
dashboard).

**Architecture:** Same as plan 16: Go templates, htmx, Alpine. New Go code: one partial route
(`/partials/jobs`), one action route (`/changes/undo`) with `Changes.Undo`, a conflict count and
system full names in two views. The rest is templates, `input.css` and `app.js`.

**Tech Stack:** Go 1.26, htmx 2.0.11, Alpine.js 3.17.5, Tailwind CSS v4.3.3, the Lucide sprite
(no new icon: `rotate-ccw`, `x` exist).

**Spec:** `docs/superpowers/specs/2026-12-17-webui-ux-pass-design.md`, section 11.

**Round:** one round (Tasks 17–21). The owner commits at the end.

Each task: tests first (they must fail), then the code, then the targeted tests. At the end of
the round: Tailwind, gofmt, `go vet`, `go test -race`, license and old-path checks, bats, an
independent review, browser checks and a last critique.

### Task 17: Live jobs link (R1, spec 11.1)

**Files:** Modify `templates/layout.html`, `render.go` (or a new `handlers_jobs_partial` part in
`handlers_upload.go`), `input.css` if needed. Test: `jobs_web_test.go`.

- [ ] **Step 1: Write the failing tests:** `GET /partials/jobs?place=side` and `place=bar` with a
  running job: wrapper id, link to the newest job, `hx-get` and `every 5s`; without jobs: the
  empty wrapper without `hx-get`; `place=x` → 400; every page has `id="jobs-side"` and
  `id="jobs-bar"`; the burger button has no `ml-auto`.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** (one `define "jobs-wrap"` used by the layout
  and the partial).
- [ ] **Step 4: Run** the targeted tests.

### Task 18: Undo per game and the review page (R2, R3, spec 11.2, 11.3)

**Files:** Modify `changes.go` (`Undo`), `handlers_games.go` (route, handler, row data),
`templates/games_system.html`, `handlers_upload.go` (conflict count), `templates/upload_review.html`.
Tests: `games_bulk_test.go` or a new `undo_test.go`, `upload_review` tests.

- [ ] **Step 1: Write the failing tests:** `Changes.Undo` table (delete, rename, none, other
  system); `POST /changes/undo` ok toast + `changes-updated`, 404, 400; row "Undo" only on changed
  rows; review page: no "Replace all" without conflicts, "Replace all 2 existing files" with two,
  no `name="overwrite"` on it, `overwrite=1` still works; no `chip-num` on the review page.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement.**
- [ ] **Step 4: Run** the targeted tests (games, changes, upload review).

### Task 19: Upload cancel (R4, spec 11.4)

**Files:** Modify `static/app.js` (`uploader`), `templates/upload.html`. Test:
`upload_phone_test.go`.

- [ ] **Step 1: Write the failing tests:** markup has the per-row cancel button with
  `aria-label`, and "Cancel all" shown only while busy; app.js keeps the xhr on the row, calls
  `abort()`, has the state "cancelled" and the label "Cancelled", and `hasError` ignores
  cancelled rows.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement.**
- [ ] **Step 4: Run** the targeted tests.

### Task 20: Controls and dialogs (R5, R6, R7, spec 11.5)

**Files:** Modify `assets/input.css`, `templates/network.html`,
`templates/partials/games_shared.html` (force dialog), `templates/partials/status.html` (bar
classes), `render.go` (a `barClass` template function). Tests: `design_test.go`,
`network_test.go`, `confirm_test.go`, `pages_test.go`.

- [ ] **Step 1: Write the failing tests:** `.radio` and `.radio:checked::after` have
  `border-radius: 50%`; network radios use the bordered label; force dialog: Cancel has the
  focus effect, the danger button not, the dialog has `trapFocus`; the toast offset rule for
  `body.selecting`; `barClass` table (79 → `is-ok`, 80 → `is-warn`, 95 → ""); status markup uses it.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement.**
- [ ] **Step 4: Run** the targeted tests.

### Task 21: Texts and hints, docs, final check (R8, R9, R10, spec 11.6)

**Files:** Modify `templates/layout.html` (TLS banner), `render.go` (page flag for the full
banner), `templates/controllers.html`, `handlers_controllers.go` (title), `handlers_bios.go`
and `templates/bios.html` (full names, games first), `templates/partials/status.html`
(Storage, CPU speed, head info), `handlers_system.go` (log source label), `README.md`,
`docs/hardware-checklist.md`. Tests: `layout_test.go`, `pages_test.go`, `bios_hint_test.go`.

- [ ] **Step 1: Write the failing tests:** spec 11.7 "Texts".
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** and update the docs.
- [ ] **Step 4: Run** all checks; browser: all pages at 360/390/1280, the flows of this round,
  `detect`, a new critique with the score next to 29/40.
- [ ] **Step 5: Commit** (owner): `feat(webui): UX round 4 – live jobs link, undo, upload cancel, round radios, clearer texts`.
