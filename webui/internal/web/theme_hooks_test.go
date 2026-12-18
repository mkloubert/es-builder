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
	"io"
	"strings"
	"testing"
)

// Theme hooks (spec 2026-12-18-webui-theme-hooks-design.md 4).

func themeEnv(t *testing.T, files map[string]string) (*env, *Server) {
	t.Helper()
	e := newEnv(t)
	if files != nil {
		dir := t.TempDir()
		e.cfg.UIDir = dir
		writeCustom(t, dir, files)
	}
	e.d.LogW = io.Discard
	s, h := newServer(e.d)
	e.h = h
	return e, s
}

func TestThemeHooksDefault(t *testing.T) {
	e, _ := themeEnv(t, nil)
	body := e.get("/").Body.String()
	if n := strings.Count(body, `name="color-scheme" content="dark"`); n != 1 {
		t.Errorf("color-scheme count = %d", n)
	}
	if n := strings.Count(body, `name="theme-color" content="#0a0a0b"`); n != 1 {
		t.Errorf("theme-color count = %d", n)
	}
	css, tc := strings.Index(body, `href="/static/app.css"`), strings.Index(body, `name="theme-color"`)
	if css < 0 || tc < css {
		t.Errorf("theme-color (%d) must come after app.css (%d)", tc, css)
	}
	if n := strings.Count(body, `aria-label="EmuStation Builder, Dashboard"`); n != 3 {
		t.Errorf("logo count = %d", n)
	}
	if about := e.get("/about").Body.String(); strings.Contains(about, "data-theme-about") {
		t.Errorf("about has a theme section")
	}
}

func TestThemeHooksCustom(t *testing.T) {
	e, s := themeEnv(t, map[string]string{
		"templates/partials/theme_head.html":  `{{define "theme-head"}}<meta name="theme-color" content="#1d4ed8"><link rel="stylesheet" href="/static/t.css?v=1">{{end}}`,
		"templates/partials/theme_logo.html":  `{{define "theme-logo"}}<a href="/" class="logo">LOGOX</a>{{end}}`,
		"templates/partials/theme_about.html": `{{define "theme-about"}}<section data-theme-about>NOTEX {{.Title}}</section>{{end}}`,
	})
	if st := s.ui.Load(); st.Err != "" {
		t.Fatalf("ui error: %s", st.Err)
	}
	body := e.get("/").Body.String()
	for _, want := range []string{"#1d4ed8", "/static/t.css?v=1"} {
		if !strings.Contains(body, want) {
			t.Errorf("page lacks %q", want)
		}
	}
	if strings.Contains(body, "#0a0a0b") {
		t.Errorf("built-in theme-color still there")
	}
	if n := strings.Count(body, "LOGOX"); n != 3 {
		t.Errorf("custom logo count = %d", n)
	}
	about := e.get("/about").Body.String()
	for _, want := range []string{"NOTEX About &amp; licenses", "GNU AFFERO GENERAL PUBLIC LICENSE"} {
		if !strings.Contains(about, want) {
			t.Errorf("about lacks %q", want)
		}
	}
}

func TestThemeLogoKeepsOldCustomLayout(t *testing.T) {
	b, err := assets.ReadFile("templates/layout.html")
	if err != nil {
		t.Fatal(err)
	}
	old := strings.ReplaceAll(string(b), `{{template "theme-logo" .}}`, `{{template "layout-logo"}}`)
	i := strings.Index(old, `{{define "layout-logo"}}`)
	if i < 0 {
		t.Fatal("layout-logo define missing")
	}
	j := i + strings.Index(old[i:], "{{end}}")
	old = old[:i] + `{{define "layout-logo"}}OLDLOGO` + old[j:]
	e, _ := themeEnv(t, map[string]string{
		"templates/layout.html":              old,
		"templates/partials/theme_logo.html": `{{define "theme-logo"}}NEWLOGO{{end}}`,
	})
	body := e.get("/").Body.String()
	if n := strings.Count(body, "OLDLOGO"); n != 3 || strings.Contains(body, "NEWLOGO") {
		t.Errorf("OLDLOGO=%d NEWLOGO=%v", n, strings.Contains(body, "NEWLOGO"))
	}
}

func TestThemeHeadOnlyLink(t *testing.T) {
	e, s := themeEnv(t, map[string]string{
		"templates/partials/theme_head.html": `{{define "theme-head"}}<link rel="stylesheet" href="/static/t.css">{{end}}`,
	})
	w := e.get("/")
	if w.Code != 200 || strings.Contains(w.Body.String(), "theme-color") || !strings.Contains(w.Body.String(), "/static/t.css") {
		t.Errorf("code=%d", w.Code)
	}
	if st := s.ui.Load(); st.Err != "" {
		t.Errorf("ui error: %s", st.Err)
	}
}

func TestBrokenThemeHooksFallBack(t *testing.T) {
	t.Run("head parse error", func(t *testing.T) {
		e, s := themeEnv(t, map[string]string{"templates/partials/theme_head.html": `{{define "theme-head"}}{{if}}`})
		if st := s.ui.Load(); st.Err == "" {
			t.Errorf("no ui error")
		}
		if body := e.get("/").Body.String(); !strings.Contains(body, "#0a0a0b") {
			t.Errorf("built-in head missing")
		}
	})
	t.Run("about run-time error", func(t *testing.T) {
		e := newEnv(t)
		dir := t.TempDir()
		e.cfg.UIDir = dir
		writeCustom(t, dir, map[string]string{"templates/partials/theme_about.html": `{{define "theme-about"}}{{.Nope.X}}{{end}}`})
		var log strings.Builder
		e.d.LogW = &log
		e.h = NewHandler(e.d)
		w := e.get("/about")
		if w.Code != 200 || !strings.Contains(w.Body.String(), "GNU AFFERO GENERAL PUBLIC LICENSE") {
			t.Errorf("code=%d", w.Code)
		}
		if !strings.Contains(log.String(), "using built-in templates") {
			t.Errorf("log = %q", log.String())
		}
	})
}
