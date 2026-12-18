# Web UI UX pass, round 5 Implementation Plan

License: AGPL-3.0-or-later, see LICENSE

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fix the open points of the critique after round 4 (30/40): a review count line that
follows the form, one styled file picker, System tabs that fit on phones, a "missing only" view
on the BIOS page, and plain texts on the dashboard and in the TLS banner.

**Architecture:** Same as plans 16 and 17. Go: one count rule for the review line, the BIOS
view knows if anything is missing (it does already). The rest is templates, `input.css` and a
few Alpine expressions. No new route.

**Tech Stack:** Go 1.26, htmx 2.0.11, Alpine.js 3.17.5, Tailwind CSS v4.3.3, the Lucide sprite
(no new icon: `file-up` exists).

**Spec:** `docs/superpowers/specs/2026-12-17-webui-ux-pass-design.md`, section 12.

**Round:** one round (Tasks 22–25). The owner commits at the end.

Each task: tests first (they must fail), then the code, then the targeted tests. At the end of
the round: Tailwind, gofmt, `go vet`, `go test -race`, license and old-path checks, bats, an
independent review, browser checks and a last critique.

### Task 22: Review page live counts (R11, spec 12.1)

**Files:** Modify `handlers_upload.go` (count rule), `templates/upload_review.html` (row data,
form count, conflict hint, "Replace all" events). Tests: `upload_review_test.go`.

- [ ] **Step 1: Write the failing tests:** rule table of spec 12.1 for the server line; a
  note-only file counts as ready; rows carry `data-review-row` and the data for the count; the
  form has `x-text` for the line; the conflict hint has both texts bound to the box; "Replace
  all" dispatches `change`.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement.**
- [ ] **Step 4: Run** the targeted tests.

### Task 23: One file picker (R12, spec 12.2)

**Files:** Create `templates/partials/file_pick.html`, modify `templates/bios.html`,
`templates/controllers.html`, `templates/partials/update.html`, `render.go` (a `filePick`
template function). Tests: a new `filepick_test.go`.

- [ ] **Step 1: Write the failing tests:** the three pages render the picker (button, name
  line, `sr-only` + `required` input with the old `name`, `accept` and `multiple`); no other
  visible `type="file"` is left outside the Upload page.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement.**
- [ ] **Step 4: Run** the targeted tests (BIOS, controllers and update upload tests too).

### Task 24: Phone tabs and BIOS filter (R13, R17, spec 12.3)

**Files:** Modify `assets/input.css`, `templates/bios.html`. Tests: `design_test.go` or
`controls_test.go`, `bios_hint_test.go` or `texts_test.go`.

- [ ] **Step 1: Write the failing tests:** `.tabs` wraps in the `max-width: 767px` block; BIOS
  page with missing files has the checked switch and row data; without missing files no switch.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement.**
- [ ] **Step 4: Run** the targeted tests.

### Task 25: Texts, docs, final check (R14, R15, R16, spec 12.4)

**Files:** Modify `templates/layout.html`, `templates/partials/status.html`, tests in
`texts_test.go`, `words_test.go`; `docs/hardware-checklist.md`.

- [ ] **Step 1: Write the failing tests:** spec 12.5 "Texts".
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** and update the docs.
- [ ] **Step 4: Run** all checks; browser: all pages at 360/390/1280, the flows of this round,
  `detect`, a new critique with the score next to 30/40.
- [ ] **Step 5: Commit** (owner): `feat(webui): UX round 5 – live review counts, one file picker, phone tabs, BIOS filter, plain texts`.
