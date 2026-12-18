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

// Package bios checks for required BIOS files and stores uploaded ones.
package bios

import (
	"crypto/md5"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	"emulationstation/webui/internal/roms"
)

// MaxSize is the largest accepted BIOS upload.
const MaxSize = 64 << 20

// ErrTooLarge is returned by Save for oversized input.
var ErrTooLarge = errors.New("BIOS file is too large")

// Requirement describes one BIOS file. MD5 "" only checks presence.
type Requirement struct {
	System, File, MD5 string
	Optional          bool
}

// Requirements lists the known BIOS files, relative to the BIOS directory.
var Requirements = []Requirement{
	{"psx", "scph5501.bin", "490f666e1afb15b7362b406ed1cea246", false},
	{"psx", "scph1001.bin", "924e392ed05558ffdb115408c263dccf", true},
	{"psx", "scph7001.bin", "1e68c231d0896b7eadcad1d7d8e76129", true},
	{"dreamcast", "dc/dc_boot.bin", "e10c53c2f8b90bab96ead2d368858623", false},
	{"dreamcast", "dc/dc_flash.bin", "0a93f7940c455905bea6e392dfde92a4", true},
	{"segacd", "bios_CD_U.bin", "2efd74e3232ff260e371b99f84024f7f", false},
	{"segacd", "bios_CD_E.bin", "e66fa1dc5820d254611fdcdba0662372", true},
	{"segacd", "bios_CD_J.bin", "278a9397d192149e84e820ac621a8edd", true},
	{"pcengine", "syscard3.pce", "38179df8f4ac870017db21ebcbf53114", false},
	{"gba", "gba_bios.bin", "a860e8c0b6d573d191e4ec7db1b1e4f6", true},
	{"atarilynx", "lynxboot.img", "fcd403db69f54290b51035d82f835e7b", false},
	{"atari5200", "5200.rom", "281f20ea4320404ec820fb7ec0693b38", false},
	{"atari7800", "7800 BIOS (U).rom", "0763f1ffb006ddbe32e52d497ee848ae", true},
	{"amiga", "kick34005.A500", "82a21c1890cae844b3df741f2762d48d", false},
	{"amiga", "kick40068.A1200", "646773759326fbac3b2311fd8c8793ee", true},
	{"intellivision", "exec.bin", "62e761035cb657903761800f4437b8af", false},
	{"intellivision", "grom.bin", "0cd5946c6473e42e8e4c2137785e427f", false},
	{"neogeo", "neogeo.zip", "", false},
}

// Status is a Requirement with its state: "ok", "missing" or "mismatch".
type Status struct {
	Requirement
	State string
}

// Check inspects dir and returns one Status per Requirement, in order. It
// hashes every file; a Checker keeps the sums between calls.
func Check(dir string) []Status { return NewChecker().Check(dir) }

// Checker checks the BIOS files and keeps the MD5 sum of each file as long as
// its size and modification time stay the same (hashing is slow on a Pi).
type Checker struct {
	mu    sync.Mutex
	cache map[string]sumEntry // key: path of the file
	hash  func(io.Reader) (string, error)
}

type sumEntry struct {
	size  int64
	mtime time.Time
	sum   string
}

// NewChecker returns a Checker with an empty cache.
func NewChecker() *Checker { return &Checker{cache: map[string]sumEntry{}, hash: md5Hex} }

func md5Hex(r io.Reader) (string, error) {
	h := md5.New()
	if _, err := io.Copy(h, r); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// Check inspects dir and returns one Status per Requirement, in order.
func (c *Checker) Check(dir string) []Status {
	out := make([]Status, 0, len(Requirements))
	for _, r := range Requirements {
		out = append(out, Status{r, c.state(dir, r)})
	}
	return out
}

// MissingFor returns how many required (not optional) files of the system
// are missing in dir. A file with another checksum is there, so it does not
// count; this check never hashes.
func (c *Checker) MissingFor(dir, system string) int {
	n := 0
	for _, r := range Requirements {
		if r.System != system || r.Optional {
			continue
		}
		f, _, ok := openRegular(dir, r.File)
		if !ok {
			n++
			continue
		}
		f.Close()
	}
	return n
}

func (c *Checker) state(dir string, r Requirement) string {
	f, fi, ok := openRegular(dir, r.File)
	if !ok {
		return "missing"
	}
	defer f.Close()
	if r.MD5 == "" {
		return "ok"
	}
	key := f.Name()
	c.mu.Lock()
	e, hit := c.cache[key]
	c.mu.Unlock()
	if !hit || e.size != fi.Size() || !e.mtime.Equal(fi.ModTime()) {
		sum, err := c.hash(f)
		if err != nil {
			return "missing"
		}
		e = sumEntry{size: fi.Size(), mtime: fi.ModTime(), sum: sum}
		c.mu.Lock()
		c.cache[key] = e
		c.mu.Unlock()
	}
	if strings.EqualFold(e.sum, r.MD5) {
		return "ok"
	}
	return "mismatch"
}

// openRegular opens the slash path rel below dir for reading. It never
// follows a symlink (no folder part may be one, and the file is opened with
// O_NOFOLLOW) and accepts only a regular file; O_NONBLOCK keeps a FIFO from
// hanging the open. ok is false for anything else.
func openRegular(dir, rel string) (f *os.File, fi os.FileInfo, ok bool) {
	if roms.CheckDirs(dir, rel) != nil {
		return nil, nil, false
	}
	p := filepath.Join(dir, filepath.FromSlash(rel))
	fd, err := syscall.Open(p, syscall.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK|syscall.O_CLOEXEC, 0)
	if err != nil {
		return nil, nil, false
	}
	f = os.NewFile(uintptr(fd), p)
	fi, err = f.Stat()
	if err != nil || !fi.Mode().IsRegular() {
		f.Close()
		return nil, nil, false
	}
	return f, fi, true
}

// Save stores r as filename ("name" or "dc/name") below dir.
func Save(dir, filename string, r io.Reader) error {
	sub := ""
	name := filename
	if strings.HasPrefix(filename, "dc/") {
		sub = "dc"
		name = filename[3:]
	}
	if strings.ContainsAny(name, "/\\") {
		return roms.ErrUnsafePath
	}
	base, err := roms.SafeName(name)
	if err != nil {
		return err
	}
	target := dir
	if sub != "" {
		target = filepath.Join(dir, sub)
		if err := os.MkdirAll(target, 0o755); err != nil {
			return err
		}
	} else if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(target, ".upload-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	n, err := io.Copy(tmp, io.LimitReader(r, MaxSize+1))
	if err == nil && n > MaxSize {
		err = ErrTooLarge
	}
	if err == nil {
		err = tmp.Chmod(0o644)
	}
	if cerr := tmp.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		return fmt.Errorf("save bios: %w", err)
	}
	return os.Rename(tmp.Name(), filepath.Join(target, base))
}
