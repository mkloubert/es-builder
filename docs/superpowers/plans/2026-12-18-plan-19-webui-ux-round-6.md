# Web UI UX pass, round 6 Implementation Plan

License: AGPL-3.0-or-later, see LICENSE

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fix the weak spots that the critiques after rounds 4 and 5 both name: compact game rows
on phones, help on the device instead of only the README, and small error prevention gaps on
forms.

**Architecture:** Same as plans 16–18. Templates, `input.css`, Alpine expressions and the
`reviewLine` function in `app.js`. No new route and no new Go type except a field for the
compact Undo.

**Tech Stack:** Go 1.26, htmx 2.0.11, Alpine.js 3.17.5, Tailwind CSS v4.3.3, the Lucide sprite
(no new icon).

**Spec:** `docs/superpowers/specs/2026-12-17-webui-ux-pass-design.md`, section 13.

**Round:** one round (Tasks 26–28). The owner commits at the end.

Each task: tests first (they must fail), then the code, then the targeted tests. At the end of
the round: Tailwind, gofmt, `go vet`, `go test -race`, license and old-path checks, bats, an
independent review, browser checks and a last critique.

### Task 26: Compact game rows on phones (R18, spec 13.1)

**Files:** Modify `templates/games_system.html`, `render.go` (`undoForm` gets `Compact` and
`Display`). Tests: `undo_test.go`, `games_bulk_test.go` or a new `games_phone_test.go`.

- [ ] **Step 1: Write the failing tests:** Start button markup (`max-md:sr-only` label,
  `aria-label="Start <name>"`, phone size classes); name block `basis-24`; compact Undo on a
  renamed row, text Undo on a deleted row.
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement.**
- [ ] **Step 4: Run** the targeted tests; browser: row height at 390 px.

### Task 27: Help on the device (R19, R20, spec 13.2)

**Files:** Modify `templates/bios.html`, `templates/controllers.html`, `templates/network.html`,
`templates/partials/update.html`, `templates/system.html`. Tests: `texts_test.go`,
`update_bundle_test.go`.

- [ ] **Step 1: Write the failing tests:** the five texts of spec 13.2; no "job view".
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement.**
- [ ] **Step 4: Run** the targeted tests.

### Task 28: Error prevention on forms, docs, final check (R21–R24, spec 13.3)

**Files:** Modify `templates/upload_review.html`, `static/app.js` (`reviewLine` returns the
counts), `handlers_upload.go` (counts for the badges), `templates/partials/file_pick.html` and
the three forms, `docs/hardware-checklist.md`. Tests: `review_count_test.go`, `filepick_test.go`.

- [ ] **Step 1: Write the failing tests:** spec 13.4 "Review" and "File pickers".
- [ ] **Step 2: Run** — FAIL. **Step 3: Implement** and update the docs.
- [ ] **Step 4: Run** all checks; browser: all pages at 360/390/1280, the flows of this round,
  `detect`, a new critique with the score next to 29–30/40.
- [ ] **Step 5: Commit** (owner): `feat(webui): UX round 6 – compact game rows on phones, help on the device, safer forms`.
