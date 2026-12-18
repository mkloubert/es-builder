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
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"emulationstation/webui/internal/sysinfo"
	"emulationstation/webui/internal/systems"
)

// Spec 11.6: the full TLS text on the dashboard and System page, one short line elsewhere,
// and the full text everywhere once the certificate has expired.
func TestCertBannerShortOnOtherPages(t *testing.T) {
	for _, c := range []struct {
		valid time.Duration
		path  string
		full  bool
	}{
		{10 * 24 * time.Hour, "/", true},
		{10 * 24 * time.Hour, "/system", true},
		{10 * 24 * time.Hour, "/games", false},
		{10 * 24 * time.Hour, "/bios", false},
		{-48 * time.Hour, "/games", true},
	} {
		d, _ := newDeps(t)
		d.Sysinfo = sysinfo.Collector{Root: "../sysinfo/testdata/root", CertPath: writeCert(t, c.valid)}
		b := serve(NewHandler(d), authed(httptest.NewRequest("GET", c.path, nil))).Body.String()
		hasFull := strings.Contains(b, "The person who builds the images can make a new one with ./build.sh cert.")
		hasShort := strings.Contains(b, `<a href="/" class="underline underline-offset-4">Details</a>`)
		if hasFull != c.full || hasShort == c.full {
			t.Errorf("%s (valid %v): full=%v short=%v", c.path, c.valid, hasFull, hasShort)
		}
		if !strings.Contains(b, "The TLS certificate") {
			t.Errorf("%s: no TLS banner", c.path)
		}
	}
}

func TestControllersTexts(t *testing.T) {
	e := newEnv(t)
	b := e.get("/controllers").Body.String()
	if !strings.Contains(b, "<title>Controllers · ") {
		t.Error("title is not Controllers")
	}
	if !strings.Contains(b, "No controller found. Plug one in with USB, or pair a Bluetooth controller below.") {
		t.Error("empty state has no next step")
	}
	e.controllerSetup(t)
	b = e.get("/controllers").Body.String()
	hint := "Hold any button on this controller at the EmulationStation start screen to set it up."
	if strings.Count(b, hint) != 1 {
		t.Errorf("want the setup hint once (one unconfigured pad), got %d", strings.Count(b, hint))
	}
}

// Systems with games come first on the BIOS page and say so (spec 11.6).
func TestBiosGroupsGamesFirst(t *testing.T) {
	e := newEnv(t)
	e.cfg.Paths.BIOS = t.TempDir()
	list := e.d.Systems()
	list = append(list, systems.System{Name: "gba", FullName: "Game Boy Advance", Extensions: []string{".gba"}})
	e.d.Systems = func() []systems.System { return list }
	e.h = NewHandler(e.d)
	e.write(t, "gba/Game.gba", "x")
	b := e.get("/bios").Body.String()
	gba := strings.Index(b, ">Game Boy Advance <span")
	psx := strings.Index(b, ">Sony PlayStation</h3>")
	if gba < 0 || psx < 0 || gba > psx {
		t.Fatalf("order: gba=%d psx=%d", gba, psx)
	}
	if strings.Count(b, "you have games for it") != 1 {
		t.Error("the games note is not on exactly one group")
	}
	if n := strings.Count(b, "64 MiB"); n != 1 {
		t.Errorf("64 MiB is said %d times, want 1", n)
	}
}

func TestDeviceLabels(t *testing.T) {
	src, err := assets.ReadFile("templates/partials/status.html")
	if err != nil {
		t.Fatal(err)
	}
	s := string(src)
	for _, want := range []string{`>Storage</dt>`, `{{bytes (sub .Info.DiskTotal .Info.DiskFree)}} used of {{bytes .Info.DiskTotal}}`, `{{bytes (sub .Info.MemTotal .Info.MemAvail)}} used of {{bytes .Info.MemTotal}}`, `>CPU speed</dt>`} {
		if !strings.Contains(s, want) {
			t.Errorf("status misses %q", want)
		}
	}
	// spec 12.4: values that cannot be read say so
	if n := strings.Count(s, `{{else}}<span class="text-dim">Not available</span>{{end}}`); n != 5 {
		t.Errorf("%d values say Not available, want 5 (hostname, temperature, RAM, storage, IPs)", n)
	}
	for _, old := range []string{">Free storage<", ">Throttle<", `"info:EmulationStation"`, "{{else}}–{{end}}", " free of "} {
		if strings.Contains(s, old) {
			t.Errorf("status still has %q", old)
		}
	}
}

func TestLogSourceLabel(t *testing.T) {
	e := newEnv(t)
	if b := e.get("/system").Body.String(); !strings.Contains(b, "Blocked logins (fail2ban)") {
		t.Error("fail2ban log source has no plain label")
	}
}

// Spec 13.2: a short "why" and a next step instead of only the README.
func TestHelpOnTheDevice(t *testing.T) {
	e := newEnv(t)
	for path, want := range map[string]string{
		"/bios":        "Some systems need files from the original console to start games. The list shows which files your games need.",
		"/controllers": "Use a file from Export on another device. It sets the buttons of one controller.",
		"/system":      "A job page opens and shows the progress.",
	} {
		b := e.get(path).Body.String()
		if !strings.Contains(b, want) {
			t.Errorf("%s misses %q", path, want)
		}
		if strings.Contains(b, "job view") {
			t.Errorf("%s still says job view", path)
		}
	}
	src, err := assets.ReadFile("templates/network.html")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(src), "The device makes its own Wi-Fi network. Use it when there is no other Wi-Fi, for example on the road.") {
		t.Error("hotspot panel has no why")
	}
	u, err := assets.ReadFile("templates/partials/update.html")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(u), "This image cannot install updates yet. Move it to the update system once over SSH, or flash a new image.") {
		t.Error("old image text has no next step")
	}
}
