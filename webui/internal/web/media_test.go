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
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"

	"emulationstation/webui/internal/config"
	"emulationstation/webui/internal/systems"
)

var pngData = append([]byte("\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR"), bytes.Repeat([]byte{0}, 64)...)

// mediaEnv makes a snes game "Game One.sfc" whose gamelist entry has the given
// image fields, and returns the env and the media folder of snes.
func mediaEnv(t *testing.T, fields string) (*env, string) {
	t.Helper()
	e := newEnv(t)
	e.write(t, "snes/Game One.sfc", "x")
	media := filepath.Join(e.cfg.Paths.ESConfigDir, "downloaded_media", "snes")
	if err := os.MkdirAll(media, 0o755); err != nil {
		t.Fatal(err)
	}
	gl := `<?xml version="1.0"?><gameList><game><path>./Game One.sfc</path><name>Game One</name>` + fields + `</game></gameList>`
	e.write(t, "snes/gamelist.xml", gl)
	return e, media
}

func writeFile(t *testing.T, p string, b []byte) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, b, 0o644); err != nil {
		t.Fatal(err)
	}
}

const mediaURLOne = "/media/snes/Game%20One.sfc"

func TestMediaServesPNG(t *testing.T) {
	e, media := mediaEnv(t, "")
	p := filepath.Join(media, "covers", "Game One.png")
	writeFile(t, p, pngData)
	e.write(t, "snes/gamelist.xml", `<gameList><game><path>./Game One.sfc</path><image>`+p+`</image></game></gameList>`)
	w := e.get(mediaURLOne)
	if w.Code != http.StatusOK || !bytes.Equal(w.Body.Bytes(), pngData) {
		t.Fatalf("code %d, %d bytes", w.Code, w.Body.Len())
	}
	h := w.Header()
	for k, v := range map[string]string{
		"Content-Type":            "image/png",
		"X-Content-Type-Options":  "nosniff",
		"Cache-Control":           "private, no-cache",
		"Content-Security-Policy": "default-src 'none'",
	} {
		if h.Get(k) != v {
			t.Errorf("%s = %q, want %q", k, h.Get(k), v)
		}
	}
}

func TestMediaRelativePathInRomFolder(t *testing.T) {
	e, _ := mediaEnv(t, `<image>./media/Game One.png</image>`)
	writeFile(t, filepath.Join(e.roms, "snes", "media", "Game One.png"), pngData)
	if w := e.get(mediaURLOne); w.Code != http.StatusOK {
		t.Fatalf("code %d", w.Code)
	}
}

func TestMediaThumbnailWins(t *testing.T) {
	e, media := mediaEnv(t, "")
	thumb := filepath.Join(media, "t.png")
	writeFile(t, thumb, pngData)
	e.write(t, "snes/gamelist.xml", `<gameList><game><path>./Game One.sfc</path><image>/nope.png</image><thumbnail>`+thumb+`</thumbnail></game></gameList>`)
	if w := e.get(mediaURLOne); w.Code != http.StatusOK {
		t.Fatalf("code %d", w.Code)
	}
}

func TestMediaRefusals(t *testing.T) {
	outside := t.TempDir()
	writeFile(t, filepath.Join(outside, "x.png"), pngData)
	cases := []struct {
		name  string
		setup func(t *testing.T, e *env, media string) string // returns the image field
	}{
		{"no field", func(t *testing.T, e *env, media string) string { return "" }},
		{"outside both folders", func(t *testing.T, e *env, media string) string {
			return filepath.Join(outside, "x.png")
		}},
		{"dot dot out of the rom folder", func(t *testing.T, e *env, media string) string {
			return "./../../../" + filepath.Base(outside) + "/x.png"
		}},
		{"other system's media", func(t *testing.T, e *env, media string) string {
			p := filepath.Join(filepath.Dir(media), "psx", "x.png")
			writeFile(t, p, pngData)
			return p
		}},
		{"symlink file", func(t *testing.T, e *env, media string) string {
			p := filepath.Join(media, "link.png")
			if err := os.Symlink(filepath.Join(outside, "x.png"), p); err != nil {
				t.Fatal(err)
			}
			return p
		}},
		{"symlink folder part", func(t *testing.T, e *env, media string) string {
			if err := os.Symlink(outside, filepath.Join(media, "covers")); err != nil {
				t.Fatal(err)
			}
			return filepath.Join(media, "covers", "x.png")
		}},
		{"too big", func(t *testing.T, e *env, media string) string {
			p := filepath.Join(media, "big.png")
			writeFile(t, p, append(append([]byte{}, pngData...), make([]byte, 5<<20)...))
			return p
		}},
		{"not an image", func(t *testing.T, e *env, media string) string {
			p := filepath.Join(media, "x.png")
			writeFile(t, p, []byte("<html><script>alert(1)</script>"))
			return p
		}},
		{"svg", func(t *testing.T, e *env, media string) string {
			p := filepath.Join(media, "x.svg")
			writeFile(t, p, []byte(`<svg xmlns="http://www.w3.org/2000/svg"></svg>`))
			return p
		}},
		{"folder", func(t *testing.T, e *env, media string) string { return media }},
		{"fifo", func(t *testing.T, e *env, media string) string {
			p := filepath.Join(media, "f.png")
			if err := syscall.Mkfifo(p, 0o644); err != nil {
				t.Fatal(err)
			}
			return p
		}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			e, media := mediaEnv(t, "")
			field := c.setup(t, e, media)
			gl := `<gameList><game><path>./Game One.sfc</path>`
			if field != "" {
				gl += `<image>` + field + `</image>`
			}
			e.write(t, "snes/gamelist.xml", gl+`</game></gameList>`)
			if w := e.get(mediaURLOne); w.Code != http.StatusNotFound {
				t.Errorf("code %d, want 404", w.Code)
			}
		})
	}
}

func TestMediaUnknownGame(t *testing.T) {
	e, media := mediaEnv(t, "")
	p := filepath.Join(media, "x.png")
	writeFile(t, p, pngData)
	for _, u := range []string{"/media/snes/Other.sfc", "/media/nope/Game%20One.sfc", "/media/snes/..%2F..%2Fx.png", "/media/snes/gamelist.xml"} {
		if w := e.get(u); w.Code == http.StatusOK {
			t.Errorf("%s: served", u)
		}
	}
}

func TestMediaPathTable(t *testing.T) {
	e := newEnv(t)
	p := e.cfg.Paths
	p.Home = t.TempDir()
	p.ESConfigDir = filepath.Join(p.Home, ".emulationstation") // as on the device, for the ~/ rows
	media := filepath.Join(p.ESConfigDir, "downloaded_media", "snes")
	rom := filepath.Join(p.Roms, "snes")
	cases := []struct {
		value, want string
	}{
		{media + "/a.png", media + "/a.png"},
		{media + "/sub/../a.png", media + "/a.png"},
		{"./img/a.png", rom + "/img/a.png"},
		{"img/a.png", rom + "/img/a.png"},
		{"~/.emulationstation/downloaded_media/snes/a.png", media + "/a.png"},
		{"~/x.png", ""},
		{"./../x.png", ""},
		{media + "/../psx/a.png", ""},
		{"/etc/passwd", ""},
		{media, ""},
		{"", ""},
	}
	for _, c := range cases {
		got, err := mediaPath(p, "snes", c.value)
		if c.want == "" {
			if err == nil {
				t.Errorf("%q: got %q, want an error", c.value, got)
			}
			continue
		}
		if err != nil || got.path != c.want {
			t.Errorf("%q: got %+v %v, want %q", c.value, got, err, c.want)
		}
	}
}

// Rows with media show a fixed-size lazy image; rows without show none.
func TestGamesListShowsCover(t *testing.T) {
	e, media := mediaEnv(t, "")
	p := filepath.Join(media, "x.png")
	writeFile(t, p, pngData)
	e.write(t, "snes/Plain Game.sfc", "x")
	e.write(t, "snes/gamelist.xml", `<gameList><game><path>./Game One.sfc</path><image>`+p+`</image></game></gameList>`)
	b := e.get("/games/snes").Body.String()
	if !strings.Contains(b, `<img src="/media/snes/Game%20One.sfc" loading="lazy" width="48" height="64" alt=""`) {
		t.Error("no cover image for the scraped game")
	}
	// spec 13.1: every row is one line on phones, with or without a cover
	if strings.Count(b, `class="min-w-0 flex-1 basis-20 md:basis-56"`) != 2 {
		t.Error("not every row has the narrow name block on phones")
	}
	if strings.Count(b, `<img src="/media/`) != 1 {
		t.Error("a game without media has an image")
	}
}

// A cover request does not walk the ROM folder (a page shows many covers),
// and a changed gamelist is read again.
func TestMediaNoFolderWalkAndGamelistReload(t *testing.T) {
	e, media := mediaEnv(t, "")
	writeFile(t, filepath.Join(media, "a.png"), pngData)
	e.write(t, "snes/gamelist.xml", `<gameList><game><path>./Game One.sfc</path><image>`+filepath.Join(media, "nope.png")+`</image></game></gameList>`)
	calls := 0
	old := listROMs
	listROMs = func(cfg *config.Config, sys systems.System) ([]string, error) {
		calls++
		return old(cfg, sys)
	}
	t.Cleanup(func() { listROMs = old })
	if w := e.get(mediaURLOne); w.Code != http.StatusNotFound {
		t.Fatalf("code %d", w.Code)
	}
	gl := `<gameList><game><path>./Game One.sfc</path><image>` + filepath.Join(media, "a.png") + `</image></game></gameList>`
	e.write(t, "snes/gamelist.xml", gl+"\n") // other size: seen as changed
	if w := e.get(mediaURLOne); w.Code != http.StatusOK {
		t.Errorf("changed gamelist not read again: code %d", w.Code)
	}
	if calls != 0 {
		t.Errorf("listROMs called %d times", calls)
	}
}
