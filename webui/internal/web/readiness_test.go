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
	"strings"
	"testing"
	"time"
)

// readyServer returns a server of e with a clock the test moves.
func readyServer(e *env, now *time.Time) *Server {
	s, _ := newServer(e.d)
	s.now = func() time.Time { return *now }
	return s
}

func TestReadinessRules(t *testing.T) {
	cases := []struct {
		name  string
		files []string
		want  readiness
	}{
		{"no games", nil, readiness{Ready: false}},
		{"games, no BIOS needed", []string{"snes/a.sfc", "snes/b.sfc"}, readiness{Ready: true, Games: 2, Systems: 1}},
		{"game of a system without its BIOS", []string{"psx/a.cue", "snes/b.sfc"}, readiness{Ready: false, Games: 2, Systems: 2, MissingBIOS: 1}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			e := newEnv(t)
			e.cfg.Paths.BIOS = t.TempDir() // empty: the psx BIOS is missing
			for _, f := range c.files {
				e.write(t, f, "x")
			}
			now := time.Unix(1000, 0)
			got := readyServer(e, &now).readiness()
			if got != c.want {
				t.Errorf("got %+v, want %+v", got, c.want)
			}
		})
	}
}

// Unconfigured controllers are shown but do not block "Ready to play";
// pending changes count at once (they are not cached).
func TestReadinessControllersAndPending(t *testing.T) {
	e := newEnv(t)
	e.controllerSetup(t) // one configured, one unconfigured pad
	e.cfg.Paths.BIOS = t.TempDir()
	e.write(t, "snes/a.sfc", "x")
	now := time.Unix(1000, 0)
	s := readyServer(e, &now)
	got := s.readiness()
	if !got.Ready || got.Unconfigured != 1 {
		t.Fatalf("got %+v", got)
	}
	s.changes.Add(Change{Kind: "delete", System: "snes", Rel: "a.sfc"})
	if got := s.readiness(); got.Pending != 1 {
		t.Errorf("pending %d", got.Pending)
	}
}

func TestReadinessCache(t *testing.T) {
	e := newEnv(t)
	e.cfg.Paths.BIOS = t.TempDir()
	now := time.Unix(1000, 0)
	s := readyServer(e, &now)
	if got := s.readiness(); got.Games != 0 {
		t.Fatalf("games %d", got.Games)
	}
	e.write(t, "snes/a.sfc", "x")
	now = now.Add(59 * time.Second)
	if got := s.readiness(); got.Games != 0 {
		t.Errorf("within 60 s: games %d, want the cached 0", got.Games)
	}
	now = now.Add(2 * time.Second)
	if got := s.readiness(); got.Games != 1 || !got.Ready {
		t.Errorf("after 60 s: %+v", got)
	}
}

func TestDashboardReadyPanel(t *testing.T) {
	e := newEnv(t)
	e.cfg.Paths.BIOS = t.TempDir()
	b := e.get("/").Body.String()
	for _, want := range []string{"Not ready yet", "No games yet", `href="/upload"`} {
		if !strings.Contains(b, want) {
			t.Errorf("empty box: dashboard misses %q", want)
		}
	}
	e = newEnv(t)
	e.cfg.Paths.BIOS = t.TempDir()
	e.controllerSetup(t)
	e.write(t, "psx/a.cue", "x")
	e.write(t, "snes/b.sfc", "x")
	b = e.get("/").Body.String()
	for _, want := range []string{
		"Not ready yet", "2 games on 2 systems", `href="/games"`,
		"1 BIOS file for your games is missing", `href="/bios"`,
		"1 controller is not set up", `href="/controllers"`,
	} {
		if !strings.Contains(b, want) {
			t.Errorf("dashboard misses %q", want)
		}
	}
	// the panel is not polled: the status partial does not have it
	if p := e.get("/partials/status").Body.String(); strings.Contains(p, `id="ready"`) {
		t.Error("the polled status partial has the ready panel")
	}
	if !strings.Contains(b, `hx-get="/partials/status"`) {
		t.Error("dashboard lost its status polling")
	}
}

func TestDashboardReadyState(t *testing.T) {
	e := newEnv(t)
	e.cfg.Paths.BIOS = t.TempDir()
	e.write(t, "snes/a.sfc", "x")
	b := e.get("/").Body.String()
	if !strings.Contains(b, "Ready to play") || !strings.Contains(b, "1 game on 1 system") {
		t.Error("a box with one game and no BIOS need is not ready to play")
	}
}

// A change in the web UI (here: a BIOS upload) is shown at once, without
// waiting for the cache to run out.
func TestReadinessStaleAfterBIOSUpload(t *testing.T) {
	e := newEnv(t)
	e.cfg.Paths.BIOS = t.TempDir()
	e.write(t, "psx/a.cue", "x")
	if b := e.get("/").Body.String(); !strings.Contains(b, "1 BIOS file for your games is missing") {
		t.Fatal("setup: BIOS not missing")
	}
	if w := e.multipart("/bios", nil, "scph5501.bin", "not the real bios"); w.Code != 200 {
		t.Fatalf("upload: %d", w.Code)
	}
	b := e.get("/").Body.String()
	if strings.Contains(b, "for your games is missing") || strings.Contains(b, "for your games are missing") {
		t.Error("the dashboard still shows the cached BIOS count after an upload")
	}
}
