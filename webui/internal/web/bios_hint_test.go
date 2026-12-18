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
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The games page of a system with a missing required BIOS file says so and
// links to the BIOS page (spec 6.6).
func TestGamesPageBiosBanner(t *testing.T) {
	e := newEnv(t)
	e.cfg.Paths.BIOS = t.TempDir()
	e.write(t, "psx/Game.cue", "x")
	e.write(t, "snes/Game.sfc", "x")
	const msg = "This system needs BIOS files that are missing."
	b := e.do("GET", "/games/psx", nil).Body.String()
	if !strings.Contains(b, msg) || !strings.Contains(b, `href="/bios"`) || !strings.Contains(b, "Open BIOS") {
		t.Error("psx without scph5501.bin: no BIOS banner with a link")
	}
	if b := e.do("GET", "/games/snes", nil).Body.String(); strings.Contains(b, msg) {
		t.Error("snes needs no BIOS, but shows the banner")
	}
	// a file with another checksum is there: no banner (the BIOS page shows the mismatch)
	if err := os.WriteFile(filepath.Join(e.cfg.Paths.BIOS, "scph5501.bin"), []byte("other"), 0o644); err != nil {
		t.Fatal(err)
	}
	if b := e.do("GET", "/games/psx", nil).Body.String(); strings.Contains(b, msg) {
		t.Error("psx with a BIOS file still shows the banner")
	}
}
