// EmuStation Builder
// Copyright (C) 2026  Marcel Joachim Kloubert
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program.  If not, see <http://www.gnu.org/licenses/>.

package web

import (
	"bytes"
	"html/template"
	"io/fs"
	"math"
	"os"
	"regexp"
	"strconv"
	"strings"
	"testing"
)

func TestPct(t *testing.T) {
	tests := []struct {
		used, total uint64
		want        int
	}{
		{0, 0, 0}, {1, 0, 0}, {50, 200, 25}, {300, 200, 100}, {200, 200, 100},
	}
	for _, tc := range tests {
		if got := pct(tc.used, tc.total); got != tc.want {
			t.Errorf("pct(%d,%d) = %d, want %d", tc.used, tc.total, got, tc.want)
		}
	}
}

func runIcon(t *testing.T, src string) (string, error) {
	t.Helper()
	tpl, err := template.New("x").Funcs(funcs).Parse(src)
	if err != nil {
		t.Fatal(err)
	}
	var buf bytes.Buffer
	err = tpl.Execute(&buf, nil)
	return buf.String(), err
}

func TestIconUnknownFails(t *testing.T) {
	if _, err := runIcon(t, `{{icon "no-such-icon"}}`); err == nil {
		t.Fatal("unknown icon must fail")
	}
	out, err := runIcon(t, `{{icon "play"}}`)
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{`href="/static/icons.svg#play"`, `aria-hidden="true"`, `class="icon"`} {
		if !strings.Contains(out, want) {
			t.Errorf("output %q lacks %q", out, want)
		}
	}
}

func TestEveryTemplateIconExists(t *testing.T) {
	re := regexp.MustCompile(`icon "([a-z0-9-]+)"`)
	var names []string
	err := fs.WalkDir(assets, "templates", func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		b, err := assets.ReadFile(p)
		if err != nil {
			return err
		}
		for _, m := range re.FindAllStringSubmatch(string(b), -1) {
			names = append(names, m[1])
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, n := range navItems {
		names = append(names, n.Icon)
	}
	for _, n := range names {
		if !iconNames()[n] {
			t.Errorf("icon %q is not in static/icons.svg", n)
		}
	}
}

func lum(hex string) float64 {
	v, _ := strconv.ParseUint(hex, 16, 32)
	ch := func(c uint64) float64 {
		x := float64(c) / 255
		if x <= 0.03928 {
			return x / 12.92
		}
		return math.Pow((x+0.055)/1.055, 2.4)
	}
	return 0.2126*ch(v>>16&255) + 0.7152*ch(v>>8&255) + 0.0722*ch(v&255)
}

func contrast(a, b string) float64 {
	la, lb := lum(a), lum(b)
	if la < lb {
		la, lb = lb, la
	}
	return (la + 0.05) / (lb + 0.05)
}

func TestTokenContrast(t *testing.T) {
	css, err := os.ReadFile("../../assets/input.css")
	if err != nil {
		t.Fatal(err)
	}
	tok := map[string]string{}
	for _, m := range regexp.MustCompile(`--color-([a-z-]+):\s*#([0-9a-fA-F]{6});`).FindAllStringSubmatch(string(css), -1) {
		tok[m[1]] = m[2]
	}
	pairs := [][2]string{
		{"fg", "bg"}, {"muted", "bg"}, {"dim", "bg"}, {"accent-fg", "bg"}, {"ok", "bg"}, {"warn", "bg"},
		{"bg", "fg"}, {"fg", "raised"}, {"muted", "raised"}, {"dim", "raised"},
	}
	for _, p := range pairs {
		a, b := tok[p[0]], tok[p[1]]
		if a == "" || b == "" {
			t.Errorf("token missing for %s/%s", p[0], p[1])
			continue
		}
		if c := contrast(a, b); c < 4.5 {
			t.Errorf("%s on %s: contrast %.2f < 4.5", p[0], p[1], c)
		}
	}
	// Non-text pairs (WCAG 1.4.11): borders of inputs, selects, checkboxes
	// and radios reach at least 3:1 against the colors next to them.
	for _, p := range [][2]string{
		{"line-field", "bg"}, {"line-field", "surface"}, {"line-field", "raised"},
		{"dim", "bg"}, {"dim", "surface"}, {"dim", "raised"},
	} {
		a, b := tok[p[0]], tok[p[1]]
		if a == "" || b == "" {
			t.Errorf("token missing for %s/%s", p[0], p[1])
			continue
		}
		if c := contrast(a, b); c < 3.0 {
			t.Errorf("%s on %s: contrast %.2f < 3.0", p[0], p[1], c)
		}
	}
}

// cssRule returns the declarations of the first rule whose selector list is
// exactly sel in input.css ("" when there is none).
func cssRule(t *testing.T, css, sel string) string {
	t.Helper()
	re := regexp.MustCompile(`(?m)^\s*` + regexp.QuoteMeta(sel) + `\s*\{([^}]*)\}`)
	m := re.FindStringSubmatch(css)
	if m == nil {
		return ""
	}
	return m[1]
}

// Spec 6.1: readable type. No functional text below 11 px, buttons, tabs and
// panel titles in Inter, not forced to upper case.
func TestTypeScale(t *testing.T) {
	b, err := os.ReadFile("../../assets/input.css")
	if err != nil {
		t.Fatal(err)
	}
	css := string(b)
	for _, m := range regexp.MustCompile(`font-size:\s*([0-9.]+)px`).FindAllStringSubmatch(css, -1) {
		if v, _ := strconv.ParseFloat(m[1], 64); v < 11 {
			t.Errorf("font-size %spx is below 11px", m[1])
		}
	}
	for _, sel := range []string{".btn", ".tabs", ".panel-title"} {
		r := cssRule(t, css, sel)
		if !strings.Contains(r, "var(--font-sans)") {
			t.Errorf("%s must use --font-sans: %q", sel, r)
		}
		if strings.Contains(r, "uppercase") {
			t.Errorf("%s must not force upper case", sel)
		}
	}
	if r := cssRule(t, css, ".btn"); !strings.Contains(r, "font-size: 13px") {
		t.Errorf(".btn must be 13px: %q", r)
	}
	if r := cssRule(t, css, ".panel-title"); !strings.Contains(r, "font-size: 14px") || !strings.Contains(r, "font-weight: 600") {
		t.Errorf(".panel-title must be 14px/600: %q", r)
	}
	ph, err := fs.ReadFile(assets, "templates/partials/panel_head.html")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(ph), `class="panel-title"`) {
		t.Error("panel head title must use .panel-title")
	}
}

// Spec 8: 44 px touch targets on a coarse pointer.
func TestCoarsePointerTargets(t *testing.T) {
	b, err := os.ReadFile("../../assets/input.css")
	if err != nil {
		t.Fatal(err)
	}
	css := string(b)
	i := strings.Index(css, "@media (pointer: coarse)")
	if i < 0 {
		t.Fatal("no @media (pointer: coarse) block")
	}
	block := css[i:]
	if j := strings.Index(block, "\n}\n"); j > 0 {
		block = block[:j]
	}
	for _, sel := range []string{".btn-sm", ".btn-icon", ".tabs > *", ".nav-link"} {
		if !strings.Contains(block, sel) {
			t.Errorf("coarse pointer block misses %s", sel)
		}
	}
	if !strings.Contains(block, "min-height: 44px") || !strings.Contains(block, "min-width: 44px") {
		t.Error("coarse pointer block must set min-height and min-width 44px")
	}
}

// Spec 6.3: only rows with actions react to hover.
func TestRowHoverOnlyOnActionRows(t *testing.T) {
	b, err := os.ReadFile("../../assets/input.css")
	if err != nil {
		t.Fatal(err)
	}
	css := string(b)
	if strings.Contains(css, ".row:hover") {
		t.Error(".row must not have a hover")
	}
	if !strings.Contains(css, ".row-action:hover") {
		t.Error(".row-action:hover is missing")
	}
	for _, name := range []string{"games_system.html", "controllers.html", "usb.html", "partials/bluetooth.html", "partials/update.html"} {
		src, err := fs.ReadFile(assets, "templates/"+name)
		if err != nil {
			t.Fatal(err)
		}
		if !strings.Contains(string(src), "row-action") {
			t.Errorf("%s: rows with actions need .row-action", name)
		}
	}
}

// Spec 6.1: no tiny arbitrary text sizes in templates, Bebas Neue preloaded.
func TestNoTinyTextInTemplates(t *testing.T) {
	re := regexp.MustCompile(`text-\[(9|10|11)px\]`)
	err := fs.WalkDir(assets, "templates", func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		src, err := fs.ReadFile(assets, p)
		if err != nil {
			return err
		}
		for _, m := range re.FindAllString(string(src), -1) {
			t.Errorf("%s: %s is too small; use .label-mono or 12px and more", p, m)
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	l, err := fs.ReadFile(assets, "templates/layout.html")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(l), `<link rel="preload" href="/static/fonts/BebasNeue-Regular.woff2" as="font" type="font/woff2" crossorigin>`) {
		t.Error("layout must preload Bebas Neue")
	}
}
