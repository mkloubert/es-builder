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

package usb

import (
	"errors"
	"os"
	"path/filepath"
	"syscall"
	"testing"
)

func TestListBundles(t *testing.T) {
	d := t.TempDir()
	for _, n := range []string{"b.esu", "a.esu", "c.txt", "d.ESU", "e.esu.txt"} {
		if err := os.WriteFile(filepath.Join(d, n), []byte("xx"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	os.Mkdir(filepath.Join(d, "dir.esu"), 0o755)
	os.Symlink(filepath.Join(d, "a.esu"), filepath.Join(d, "link.esu"))
	if err := os.MkdirAll(filepath.Join(d, "sub"), 0o755); err != nil {
		t.Fatal(err)
	}
	os.WriteFile(filepath.Join(d, "sub", "deep.esu"), []byte("x"), 0o644)
	got, err := ListBundles(d)
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 2 || got[0] != (Bundle{"a.esu", 2}) || got[1] != (Bundle{"b.esu", 2}) {
		t.Fatalf("got %v", got)
	}
	if _, err := ListBundles(filepath.Join(d, "none")); err == nil {
		t.Error("missing mount must fail")
	}
}

func TestOpenBundle(t *testing.T) {
	d := t.TempDir()
	os.WriteFile(filepath.Join(d, "ok.esu"), []byte("hello"), 0o644)
	os.WriteFile(filepath.Join(d, "other.txt"), []byte("hello"), 0o644)
	os.Symlink(filepath.Join(d, "ok.esu"), filepath.Join(d, "link.esu"))
	os.Symlink("/etc/passwd", filepath.Join(d, "pw.esu"))
	syscall.Mkfifo(filepath.Join(d, "fifo.esu"), 0o644)
	os.Mkdir(filepath.Join(d, "dir.esu"), 0o755)
	tests := []struct {
		name string
		max  int64
		ok   bool
	}{
		{"ok.esu", 5, true},
		{"ok.esu", 4, false},    // too big
		{"link.esu", 99, false}, // symlink
		{"pw.esu", 99, false},
		{"fifo.esu", 99, false}, // does not block
		{"dir.esu", 99, false},
		{"other.txt", 99, false},
		{"../ok.esu", 99, false},
		{"sub/ok.esu", 99, false},
		{"missing.esu", 99, false},
	}
	for _, tc := range tests {
		f, size, err := OpenBundle(d, tc.name, tc.max)
		if (err == nil) != tc.ok {
			t.Errorf("%q: err = %v", tc.name, err)
		}
		if err == nil {
			if size != 5 {
				t.Errorf("%q: size = %d", tc.name, size)
			}
			f.Close()
		}
		if tc.name == "link.esu" && !errors.Is(err, ErrBundle) {
			t.Errorf("symlink: err = %v", err)
		}
	}
	if _, _, err := OpenBundle(d, "ok.esu", 4); !errors.Is(err, ErrTooBig) {
		t.Errorf("too big: err = %v", err)
	}
	if _, _, err := OpenBundle(d, ".esu", 99); err == nil { // good name, no such file
		t.Error("missing file must fail")
	}
	// the stick is unchanged
	if b, _ := os.ReadFile(filepath.Join(d, "ok.esu")); string(b) != "hello" {
		t.Error("stick changed")
	}
}
