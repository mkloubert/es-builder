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

package bios

import (
	"crypto/md5"
	"encoding/hex"
	"io"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

// withReqs sets Requirements for one test.
func withReqs(t *testing.T, reqs []Requirement) {
	t.Helper()
	orig := Requirements
	Requirements = reqs
	t.Cleanup(func() { Requirements = orig })
}

// countingChecker counts the files it hashes.
func countingChecker(n *int) *Checker {
	c := NewChecker()
	c.hash = func(r io.Reader) (string, error) {
		*n++
		h := md5.New()
		if _, err := io.Copy(h, r); err != nil {
			return "", err
		}
		return hex.EncodeToString(h.Sum(nil)), nil
	}
	return c
}

func TestCheckerCachesByNameSizeTime(t *testing.T) {
	dir := t.TempDir()
	content := []byte("fake bios")
	sum := md5.Sum(content)
	withReqs(t, []Requirement{{System: "a", File: "ok.bin", MD5: hex.EncodeToString(sum[:])}})
	p := filepath.Join(dir, "ok.bin")
	if err := os.WriteFile(p, content, 0o644); err != nil {
		t.Fatal(err)
	}
	n := 0
	c := countingChecker(&n)
	for i := 0; i < 3; i++ {
		if st := c.Check(dir); st[0].State != "ok" {
			t.Fatalf("state %s", st[0].State)
		}
	}
	if n != 1 {
		t.Fatalf("hashed %d times, want 1", n)
	}
	// same size, new time: hashed again
	if err := os.WriteFile(p, []byte("fake BIOS"), 0o644); err != nil {
		t.Fatal(err)
	}
	later := time.Now().Add(time.Hour)
	if err := os.Chtimes(p, later, later); err != nil {
		t.Fatal(err)
	}
	if st := c.Check(dir); st[0].State != "mismatch" {
		t.Fatalf("state %s", st[0].State)
	}
	if n != 2 {
		t.Fatalf("hashed %d times, want 2", n)
	}
}

func TestCheckerNeverFollowsSymlinks(t *testing.T) {
	dir := t.TempDir()
	outside := t.TempDir()
	content := []byte("fake bios")
	sum := md5.Sum(content)
	withReqs(t, []Requirement{
		{System: "a", File: "link.bin", MD5: hex.EncodeToString(sum[:])},
		{System: "dreamcast", File: "dc/dc_boot.bin", MD5: hex.EncodeToString(sum[:])},
		{System: "b", File: "fifo.bin"},
	})
	if err := os.WriteFile(filepath.Join(outside, "real.bin"), content, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(outside, "dc_boot.bin"), content, 0o644); err != nil {
		t.Fatal(err)
	}
	// a symlink named like a BIOS file, and a symlinked dc/ folder
	if err := os.Symlink(filepath.Join(outside, "real.bin"), filepath.Join(dir, "link.bin")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(dir, "dc")); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Mkfifo(filepath.Join(dir, "fifo.bin"), 0o644); err != nil {
		t.Fatal(err)
	}
	n := 0
	c := countingChecker(&n)
	done := make(chan []Status, 1)
	go func() { done <- c.Check(dir) }()
	var st []Status
	select {
	case st = <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("Check hangs on a FIFO")
	}
	for _, s := range st {
		if s.State != "missing" {
			t.Errorf("%s: state %s, want missing", s.File, s.State)
		}
	}
	if n != 0 {
		t.Errorf("a symlink target was read (%d hashes)", n)
	}
}

func TestMissingForCountsRequiredOnly(t *testing.T) {
	dir := t.TempDir()
	withReqs(t, []Requirement{
		{System: "psx", File: "need.bin"},
		{System: "psx", File: "opt.bin", Optional: true},
		{System: "gba", File: "gba.bin", Optional: true},
		{System: "nes", File: "here.bin"},
	})
	if err := os.WriteFile(filepath.Join(dir, "here.bin"), []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	c := NewChecker()
	for sys, want := range map[string]int{"psx": 1, "gba": 0, "nes": 0, "snes": 0} {
		if got := c.MissingFor(dir, sys); got != want {
			t.Errorf("%s: %d, want %d", sys, got, want)
		}
	}
}
