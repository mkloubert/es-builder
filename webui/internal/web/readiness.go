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
	"errors"
	"os"
	"strconv"
	"sync"
	"time"

	"emulationstation/webui/internal/controllers"
)

// readyTTL is how long the dashboard keeps the slow part of the readiness
// data (games, BIOS, controllers).
const readyTTL = 60 * time.Second

// readiness answers "Can I play now, and if not, what is missing?" on the
// dashboard (spec 7.3).
type readiness struct {
	Ready        bool   // at least one game, and no missing required BIOS file for a system with games
	Games        int    // games of all systems
	Systems      int    // systems with at least one game
	MissingBIOS  int    // required BIOS files missing for systems that have games
	Unconfigured int    // connected controllers without a button mapping
	Pending      int    // pending changes of the games list
	UpdateNote   string // newer version known online ("" = none)
}

// readyCache keeps the slow part of the readiness data.
type readyCache struct {
	mu sync.Mutex
	at time.Time
	ok bool
	v  readiness
}

// readiness returns the readiness data. Games, BIOS and controllers are
// cached for readyTTL; pending changes and the update note are read each time.
func (s *Server) readiness() readiness {
	now := s.now()
	s.ready.mu.Lock()
	if !s.ready.ok || now.Sub(s.ready.at) >= readyTTL || now.Before(s.ready.at) {
		s.ready.v, s.ready.at, s.ready.ok = s.readySlow(), now, true
	}
	v := s.ready.v
	s.ready.mu.Unlock()
	v.Pending = len(s.changes.List())
	v.UpdateNote = s.updateNote()
	return v
}

// readyStale drops the cached readiness data, so the dashboard shows a
// change made in the web UI at once. The TTL covers changes made elsewhere.
func (s *Server) readyStale() {
	s.ready.mu.Lock()
	s.ready.ok = false
	s.ready.mu.Unlock()
}

// readySlow counts games, missing BIOS files and unconfigured controllers.
func (s *Server) readySlow() readiness {
	var v readiness
	cfg := s.d.Config()
	for _, sys := range s.systemList() {
		files, err := listROMs(cfg, sys)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			s.logf("list %s: %v", sys.Name, err)
		}
		if len(files) == 0 {
			continue
		}
		v.Games += len(files)
		v.Systems++
		v.MissingBIOS += s.bios.MissingFor(cfg.Paths.BIOS, sys.Name)
	}
	v.Ready = v.Games > 0 && v.MissingBIOS == 0
	// Only connected controllers count. When es_input.cfg cannot be read the
	// controllers page shows the error; the dashboard then counts none.
	if devs, err := controllers.Enumerate(s.sysRoot()); err == nil && len(devs) > 0 {
		if in, err := controllers.ReadInputCfg(cfg.Paths.ESInputCfg); err == nil {
			controllers.MarkConfigured(devs, in)
			for _, d := range devs {
				if !d.Configured {
					v.Unconfigured++
				}
			}
		}
	}
	return v
}

// plural returns "1 <one>" or "<n> <many>".
func plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}

// GamesLine returns "N games on M systems".
func (r readiness) GamesLine() string {
	return plural(r.Games, "game", "games") + " on " + plural(r.Systems, "system", "systems")
}

// BIOSLine returns "N BIOS files for your games are missing" (the BIOS page
// counts all systems, this line only systems with games).
func (r readiness) BIOSLine() string {
	return plural(r.MissingBIOS, "BIOS file for your games is", "BIOS files for your games are") + " missing"
}

// ControllersLine returns "N controllers are not set up".
func (r readiness) ControllersLine() string {
	return plural(r.Unconfigured, "controller is", "controllers are") + " not set up"
}

// PendingLine returns "N changes are not applied yet".
func (r readiness) PendingLine() string {
	return plural(r.Pending, "change is", "changes are") + " not applied yet"
}

// readyLine is the data of the "ready-line" partial.
type readyLine struct{ Href, Icon, Kind, Text, Page string }

// newReadyLine <href> <icon> <kind> <text> <page> : builds a ready-line.
// kind is "ok", "warn" or "info".
func newReadyLine(href, icon, kind, text, page string) readyLine {
	return readyLine{Href: href, Icon: icon, Kind: kind, Text: text, Page: page}
}
