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
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"syscall"
	"time"

	"emulationstation/webui/internal/config"
	"emulationstation/webui/internal/gamelist"
	"emulationstation/webui/internal/roms"
	"emulationstation/webui/internal/systems"
)

// maxMediaSize is the largest cover image the media route serves.
const maxMediaSize = 5 << 20

var errNoMedia = errors.New("no media")

// mediaImageTypes are the sniffed types the media route serves (no SVG: it
// can hold script).
var mediaImageTypes = map[string]bool{"image/png": true, "image/jpeg": true, "image/gif": true, "image/webp": true}

// mediaFile is a checked image path: path is below base, and base is one of
// the two allowed folders of the system.
type mediaFile struct{ base, path string }

// mediaPath resolves the gamelist value of an image field (spec 7.2). A
// relative value is resolved against the system ROM folder. The cleaned
// path must be below ~/.emulationstation/downloaded_media/<system>/ or below
// the system ROM folder. The base folders themselves are set up by the image
// (~/.emulationstation may be a symlink made by root); everything below them
// is checked by openMedia.
func mediaPath(p config.Paths, system, value string) (mediaFile, error) {
	if value == "" || !systemNameOK(system) {
		return mediaFile{}, errNoMedia
	}
	romDir := filepath.Join(p.Roms, system)
	abs := value
	switch {
	case strings.HasPrefix(abs, "~/"): // ES expands ~ to the home folder
		abs = filepath.Join(p.Home, abs[2:])
	case !filepath.IsAbs(abs):
		abs = filepath.Join(romDir, abs)
	}
	abs = filepath.Clean(abs)
	for _, base := range mediaBases(p, system) {
		if strings.HasPrefix(abs, base+string(filepath.Separator)) {
			return mediaFile{base: base, path: abs}, nil
		}
	}
	return mediaFile{}, errNoMedia
}

// mediaBases returns the allowed folders: the media folder of the scraper
// and the ROM folder, each also with its symlinks resolved (Skyscraper may
// write the resolved form).
func mediaBases(p config.Paths, system string) []string {
	var out []string
	for _, b := range []string{
		filepath.Join(p.ESConfigDir, "downloaded_media", system),
		filepath.Join(p.Roms, system),
	} {
		out = append(out, filepath.Clean(b))
		if r, err := filepath.EvalSymlinks(b); err == nil && r != b {
			out = append(out, r)
		}
	}
	return out
}

// systemNameOK reports a plain folder name.
func systemNameOK(s string) bool {
	return s != "" && s != "." && s != ".." && !strings.ContainsAny(s, `/\`)
}

// openMedia opens a checked image: no folder part below the base and not the
// file itself may be a symlink, the file must be a regular file of at most
// max bytes, and its sniffed type must be an allowed image type. It returns
// the open file (at offset 0) and the type.
func openMedia(m mediaFile, max int64) (*os.File, os.FileInfo, string, error) {
	rel, err := filepath.Rel(m.base, m.path)
	if err != nil || rel == "." || strings.HasPrefix(rel, "..") {
		return nil, nil, "", errNoMedia
	}
	cur := m.base
	parts := strings.Split(rel, string(filepath.Separator))
	for _, part := range parts[:len(parts)-1] {
		cur = filepath.Join(cur, part)
		fi, err := os.Lstat(cur)
		if err != nil || !fi.IsDir() { // a symlink is not a folder for Lstat
			return nil, nil, "", errNoMedia
		}
	}
	li, err := os.Lstat(m.path)
	if err != nil || !li.Mode().IsRegular() {
		return nil, nil, "", errNoMedia
	}
	f, err := os.OpenFile(m.path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, nil, "", errNoMedia
	}
	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() || !os.SameFile(li, fi) || fi.Size() > max {
		f.Close()
		return nil, nil, "", errNoMedia
	}
	head := make([]byte, 512)
	n, _ := io.ReadFull(f, head)
	ct := http.DetectContentType(head[:n])
	if !mediaImageTypes[ct] {
		f.Close()
		return nil, nil, "", errNoMedia
	}
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		f.Close()
		return nil, nil, "", errNoMedia
	}
	return f, fi, ct, nil
}

// mediaField returns the image of a game in the gamelist: thumbnail, else image.
func mediaField(gl *gamelist.List, rel string) string {
	for _, name := range []string{"thumbnail", "image"} {
		if v, _ := gl.Field("./"+rel, name); v != "" {
			return v
		}
	}
	return ""
}

// mediaURL <system> <rel> : the URL of a game's cover image; every path part is escaped.
func mediaURL(system, rel string) string {
	parts := strings.Split(rel, "/")
	for i, p := range parts {
		parts[i] = url.PathEscape(p)
	}
	return "/media/" + url.PathEscape(system) + "/" + strings.Join(parts, "/")
}

// mediaLists keeps the parsed gamelists for the media route: a games page
// asks for many covers, and each would parse the whole file again.
type mediaLists struct {
	mu sync.Mutex
	m  map[string]mediaList // by gamelist path; at most one per system
}

type mediaList struct {
	size  int64
	mtime time.Time
	list  *gamelist.List
}

// get returns the parsed gamelist at path; it is read again when its size
// or mtime changed. The returned list is only read, never changed.
func (c *mediaLists) get(path string) (*gamelist.List, error) {
	fi, err := os.Stat(path)
	if err != nil {
		return nil, err
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if v, ok := c.m[path]; ok && v.size == fi.Size() && v.mtime.Equal(fi.ModTime()) {
		return v.list, nil
	}
	gl, err := gamelist.Read(path)
	if err != nil {
		return nil, err
	}
	if c.m == nil {
		c.m = map[string]mediaList{}
	}
	c.m[path] = mediaList{size: fi.Size(), mtime: fi.ModTime(), list: gl}
	return gl, nil
}

// handleMedia serves the scraped cover image of a game (GET /media/{system}/{rel...}).
// rel only picks the gamelist entry, so a safe name is enough (no folder
// walk); the image path itself is checked by mediaPath and openMedia.
// Anything wrong is a 404.
func (s *Server) handleMedia(w http.ResponseWriter, r *http.Request) {
	cfg := s.d.Config()
	sys, ok := systems.ByName(s.systemList(), r.PathValue("system"))
	if !ok {
		http.NotFound(w, r)
		return
	}
	rel := r.PathValue("rel")
	if !roms.SafeRel(rel) || slices.ContainsFunc(strings.Split(rel, "/"), func(p string) bool { return !listable(p) }) {
		http.NotFound(w, r)
		return
	}
	gl, err := s.media.get(gamelist.PathFor(cfg.Paths, sys.Name))
	if err != nil {
		http.NotFound(w, r)
		return
	}
	m, err := mediaPath(cfg.Paths, sys.Name, mediaField(gl, rel))
	if err != nil {
		http.NotFound(w, r)
		return
	}
	f, fi, ct, err := openMedia(m, maxMediaSize)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer f.Close()
	h := w.Header()
	h.Set("Content-Type", ct)
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Cache-Control", "private, no-cache") // revalidate: a new scrape changes the cover
	h.Set("Content-Security-Policy", "default-src 'none'")
	http.ServeContent(w, r, "", fi.ModTime(), f)
}
