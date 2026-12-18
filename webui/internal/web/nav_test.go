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
	"io/fs"
	"net/url"
	"regexp"
	"strings"
	"testing"
)

// navOf returns the sidebar nav of a page.
func navOf(t *testing.T, body string) string {
	t.Helper()
	m := regexp.MustCompile(`(?s)<aside id="sidebar".*?</nav>`).FindString(body)
	if m == "" {
		t.Fatal("no sidebar nav")
	}
	return m
}

// Spec 6.2: four labelled groups, nine links, no numbers; About only in the
// legal line.
func TestNavGroupsWithoutNumbers(t *testing.T) {
	e := newEnv(t)
	body := e.get("/").Body.String()
	nav := navOf(t, body)
	var groups []string
	for _, m := range regexp.MustCompile(`<p class="nav-group label-mono">([^<]+)</p>`).FindAllStringSubmatch(nav, -1) {
		groups = append(groups, m[1])
	}
	if strings.Join(groups, ",") != "Play,Add,Device,Setup" {
		t.Errorf("groups = %v", groups)
	}
	if n := strings.Count(nav, `class="nav-link"`); n != 9 {
		t.Errorf("%d nav links, want 9", n)
	}
	if strings.Contains(nav, `href="/about"`) || strings.Contains(body, "nav-num") {
		t.Error("About must not be in the main list, and the nav has no numbers")
	}
	if strings.Count(body, `class="nav-group label-mono"`) != 8 {
		t.Error("the phone menu must show the same groups")
	}
}

// Review focus 7: every page still links to About and the source.
func TestAboutInLegalLineOfEveryPage(t *testing.T) {
	e := newEnv(t)
	e.cfg.SourceURL = "https://github.com/mkloubert/es-builder"
	e.h = NewHandler(e.d)
	legal := regexp.MustCompile(`(?s)<footer id="legal".*?</footer>`)
	for _, p := range allLayoutPages(t, e) {
		f := legal.FindString(e.get(p).Body.String())
		if !strings.Contains(f, `href="/about"`) || !strings.Contains(f, `href="https://github.com/mkloubert/es-builder"`) {
			t.Errorf("GET %s: legal line without About or source: %q", p, f)
		}
	}
}

// Spec 6.2: no numbers in crumbs, panel heads, game rows or system cards; a
// number chip only on the steps of the upload review.
func TestNoDecorativeNumbers(t *testing.T) {
	e := newEnv(t)
	twoDigits := regexp.MustCompile(`>\s*\d\d\s*<`)
	for _, p := range allLayoutPages(t, e) {
		b := e.get(p).Body.String()
		if c := crumbOf(t, b); twoDigits.MatchString(c) {
			t.Errorf("GET %s: number in the crumb:\n%s", p, c)
		}
		if strings.HasPrefix(p, "/upload/") {
			if !strings.Contains(b, `<span class="chip-num">1</span>`) {
				t.Errorf("GET %s: review steps lost their chip", p)
			}
			continue
		}
		if strings.Contains(b, "chip-num") {
			t.Errorf("GET %s: has a number chip", p)
		}
	}
	for _, src := range []string{"templates/games.html", "templates/games_system.html"} {
		b, err := assets.ReadFile(src)
		if err != nil {
			t.Fatal(err)
		}
		if strings.Contains(string(b), `printf "%02d"`) || strings.Contains(string(b), `printf "%03d"`) {
			t.Errorf("%s still numbers its items", src)
		}
	}
}

// Spec 6.3: the changes banner is a warning for renames and red with a delete.
func TestChangesBannerKind(t *testing.T) {
	e := newEnv(t)
	e.write(t, "snes/Mario.sfc", "rom")
	e.write(t, "snes/Zelda.sfc", "rom")
	e.write(t, "snes/gamelist.xml", glMario)
	banner := regexp.MustCompile(`<section class="banner [^"]*"`)
	e.do("POST", "/games/snes/rename", url.Values{"rel": {"Mario.sfc"}, "name": {"Super Mario"}})
	if b := banner.FindString(e.get("/games/snes").Body.String()); !strings.Contains(b, "banner-warn") {
		t.Errorf("renames only: %q", b)
	}
	e.do("POST", "/games/snes/delete", url.Values{"rel": {"Zelda.sfc"}})
	if b := banner.FindString(e.get("/games/snes").Body.String()); !strings.Contains(b, "banner-danger") {
		t.Errorf("with a delete: %q", b)
	}
}

// Spec 6.3: one primary button per form, every radio styled.
func TestOnePrimaryPerFormAndStyledRadios(t *testing.T) {
	forms := regexp.MustCompile(`(?s)<form\b.*?</form>`)
	radio := regexp.MustCompile(`<input[^>]*type="radio"[^>]*>`)
	err := walkTemplates(func(name, src string) {
		for _, f := range forms.FindAllString(src, -1) {
			if n := strings.Count(f, "btn-primary"); n > 1 && !strings.Contains(f, "dialog.danger") {
				t.Errorf("%s: form with %d primary buttons", name, n)
			}
		}
		for _, r := range radio.FindAllString(src, -1) {
			if !strings.Contains(r, `class="radio"`) {
				t.Errorf("%s: radio without .radio: %s", name, r)
			}
		}
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []struct{ file, btn string }{
		{"templates/controllers.html", `btn btn-primary">{{icon "upload"}}Import`},
		{"templates/settings.html", `btn btn-primary">Save`},
		{"templates/partials/update.html", `btn btn-primary">{{icon "upload"}}Upload and check`},
		{"templates/partials/system_shared.html", `btn btn-primary">Save`},
	} {
		b, _ := assets.ReadFile(want.file)
		if !strings.Contains(string(b), want.btn) {
			t.Errorf("%s: %q is not primary", want.file, want.btn)
		}
	}
}

// Spec 8: on phones the page actions are under the subtitle, not in the top bar.
func TestPhonePageActions(t *testing.T) {
	e := newEnv(t)
	b := e.get("/usb").Body.String()
	top := regexp.MustCompile(`<div class="topbar-actions hidden md:flex">(.*?)</div>`).FindStringSubmatch(b)
	under := regexp.MustCompile(`(?s)<div class="page-actions md:hidden">(.*?)</div>`).FindStringSubmatch(b)
	if top == nil || under == nil || !strings.Contains(top[1], "Refresh") || !strings.Contains(under[1], "Refresh") {
		t.Fatalf("actions must be in the top bar (desktop) and under the subtitle (phone): %v %v", top, under)
	}
	if under := regexp.MustCompile(`<div class="page-actions md:hidden"></div>`).FindString(e.get("/settings").Body.String()); under == "" {
		t.Error("a page without actions must leave the phone actions empty")
	}
}

// walkTemplates calls fn with the name and source of every embedded template.
func walkTemplates(fn func(name, src string)) error {
	return fs.WalkDir(assets, "templates", func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		b, err := fs.ReadFile(assets, p)
		if err != nil {
			return err
		}
		fn(p, string(b))
		return nil
	})
}
