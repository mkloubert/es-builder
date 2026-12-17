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
package bundle

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"emulationstation/webui/internal/priv"
)

// member is one tar member of a test bundle.
type member struct {
	name string
	data string
	typ  byte // 0 = regular
	pax  map[string]string
}

// writeTar writes an uncompressed (ustar/pax) tar file with the members.
func writeTar(t *testing.T, path string, ms []member) {
	t.Helper()
	var buf bytes.Buffer
	tw := tar.NewWriter(&buf)
	for _, m := range ms {
		typ := m.typ
		if typ == 0 {
			typ = tar.TypeReg
		}
		h := &tar.Header{Name: m.name, Typeflag: typ, Mode: 0o600, Size: int64(len(m.data)), Format: tar.FormatPAX, PAXRecords: m.pax}
		if typ == tar.TypeSymlink || typ == tar.TypeLink {
			h.Linkname = "manifest"
			h.Size = 0
		}
		if typ == tar.TypeDir {
			h.Size = 0
		}
		if err := tw.WriteHeader(h); err != nil {
			t.Fatal(err)
		}
		if h.Size > 0 {
			if _, err := io.WriteString(tw, m.data); err != nil {
				t.Fatal(err)
			}
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, buf.Bytes(), 0o600); err != nil {
		t.Fatal(err)
	}
}

func sum(s string) string { h := sha256.Sum256([]byte(s)); return hex.EncodeToString(h[:]) }

const sysDeb = "emulationstation-system_1.4.0_arm64.deb"

// goodManifest builds a manifest for target/version with the given debs (name -> content).
func goodManifest(target, version string, debs map[string]string) string {
	s := "FORMAT=1\nTARGET=" + target + "\nVERSION=" + version + "\nCREATED=2026-12-17T10:00:00Z\n"
	for n, c := range debs {
		s += "FILE=" + sum(c) + " debs/" + n + "\n"
	}
	return s
}

// goodMembers returns the members of a good bundle without a signature.
func goodMembers(target, version string) []member {
	debs := map[string]string{sysDeb: "SYS", "foo_1.0_all.deb": "FOO"}
	return []member{
		{name: "manifest", data: goodManifest(target, version, debs)},
		{name: "debs/" + sysDeb, data: "SYS"},
		{name: "debs/foo_1.0_all.deb", data: "FOO"},
	}
}

func problemMsg(err error) string {
	var p *Problem
	if errors.As(err, &p) {
		return p.Msg
	}
	return ""
}

func TestReadGood(t *testing.T) {
	p := filepath.Join(t.TempDir(), "a.esu")
	writeTar(t, p, goodMembers("rpi4", "1.4.0"))
	m, err := Read(p, MaxBytes)
	if err != nil {
		t.Fatal(err)
	}
	if m.Format != 1 || m.Target != "rpi4" || m.Version != "1.4.0" || len(m.Files) != 2 || m.Created.Year() != 2026 {
		t.Errorf("manifest = %+v", m)
	}
	if m.Files[0].SHA256 == "" || !strings.HasSuffix(m.Files[0].Name, ".deb") {
		t.Errorf("files = %+v", m.Files)
	}
}

func TestReadBadTars(t *testing.T) {
	good := goodMembers("rpi4", "1.4.0")
	with := func(extra ...member) []member { return append(append([]member{}, good...), extra...) }
	tooMany := append([]member{}, good...)
	for i := 0; i < MaxFiles; i++ {
		tooMany = append(tooMany, member{name: fmt.Sprintf("debs/x%d.deb", i), data: "x"})
	}
	longName := "debs/" + strings.Repeat("a", 197) + ".deb" // 201 characters after debs/
	tests := []struct {
		name string
		ms   []member
	}{
		{"symlink", with(member{name: "debs/l.deb", typ: tar.TypeSymlink})},
		{"hard link", with(member{name: "debs/l.deb", typ: tar.TypeLink})},
		{"folder", with(member{name: "debs/d/", typ: tar.TypeDir})},
		{"fifo", with(member{name: "debs/f.deb", typ: tar.TypeFifo})},
		{"char device", with(member{name: "debs/f.deb", typ: tar.TypeChar})},
		{"unknown name", with(member{name: "evil", data: "x"})},
		{"path with ..", with(member{name: "debs/../evil.deb", data: "x"})},
		{"absolute path", with(member{name: "/debs/x.deb", data: "x"})},
		{"deeper folder", with(member{name: "debs/a/b.deb", data: "x"})},
		{"upper case deb", with(member{name: "debs/Foo.deb", data: "x"})},
		{"name with newline", with(member{name: "debs/a\nb.deb", data: "x"})},
		{"name with backslash", with(member{name: "debs/a\\b.deb", data: "x"})},
		{"deb name 201 long", with(member{name: longName, data: "x"})},
		{"duplicate member", with(member{name: "debs/foo_1.0_all.deb", data: "FOO"})},
		{"duplicate manifest", with(member{name: "manifest", data: "x"})},
		{"no manifest", good[1:]},
		{"too many members", tooMany},
		{"odd PAX record", with(member{name: "debs/s.deb", data: "x", pax: map[string]string{"GNU.sparse.size": "99999999999"}})},
		{"PAX long name that breaks the rule", with(member{name: "debs/" + strings.Repeat("b", 300) + ".deb", data: "x"})},
		{"deb not in manifest", with(member{name: "debs/extra_1_all.deb", data: "x"})},
		{"empty manifest", []member{{name: "manifest", data: ""}}},
	}
	dir := t.TempDir()
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			p := filepath.Join(dir, "b.esu")
			writeTar(t, p, tc.ms)
			_, err := Read(p, MaxBytes)
			if problemMsg(err) != MsgInvalid {
				t.Errorf("err = %v, want the invalid-bundle problem", err)
			}
		})
	}
}

func TestReadFileLevel(t *testing.T) {
	dir := t.TempDir()
	good := filepath.Join(dir, "g.esu")
	writeTar(t, good, goodMembers("rpi4", "1.4.0"))
	raw, _ := os.ReadFile(good)
	t.Run("gzip", func(t *testing.T) {
		var b bytes.Buffer
		zw := gzip.NewWriter(&b)
		zw.Write(raw)
		zw.Close()
		p := filepath.Join(dir, "z.esu")
		os.WriteFile(p, b.Bytes(), 0o600)
		if _, err := Read(p, MaxBytes); problemMsg(err) != MsgInvalid {
			t.Errorf("err = %v", err)
		}
	})
	t.Run("not a tar", func(t *testing.T) {
		p := filepath.Join(dir, "n.esu")
		os.WriteFile(p, []byte(strings.Repeat("hello", 200)), 0o600)
		if _, err := Read(p, MaxBytes); problemMsg(err) != MsgInvalid {
			t.Errorf("err = %v", err)
		}
	})
	t.Run("missing", func(t *testing.T) {
		if _, err := Read(filepath.Join(dir, "none"), MaxBytes); problemMsg(err) != MsgInvalid {
			t.Errorf("err = %v", err)
		}
	})
	t.Run("too big", func(t *testing.T) {
		if _, err := Read(good, int64(len(raw))-1); problemMsg(err) != MsgTooBig {
			t.Errorf("err = %v", err)
		}
		if _, err := Read(good, int64(len(raw))); err != nil {
			t.Errorf("exact size must pass: %v", err)
		}
	})
	t.Run("member bigger than the file", func(t *testing.T) {
		p := filepath.Join(dir, "t.esu")
		os.WriteFile(p, raw[:len(raw)/2], 0o600) // cut: the data of a member is missing
		if _, err := Read(p, MaxBytes); problemMsg(err) != MsgInvalid {
			t.Errorf("err = %v", err)
		}
	})
	t.Run("a folder instead of a file", func(t *testing.T) {
		if _, err := Read(dir, MaxBytes); problemMsg(err) != MsgInvalid {
			t.Errorf("err = %v", err)
		}
	})
	t.Run("a symlink to a good bundle", func(t *testing.T) {
		link := filepath.Join(dir, "link.esu")
		if err := os.Symlink(good, link); err != nil {
			t.Fatal(err)
		}
		if _, err := Read(link, MaxBytes); problemMsg(err) != MsgInvalid {
			t.Errorf("err = %v", err)
		}
	})
	t.Run("a FIFO does not block", func(t *testing.T) {
		fifo := filepath.Join(dir, "fifo.esu")
		if err := syscall.Mkfifo(fifo, 0o600); err != nil {
			t.Fatal(err)
		}
		done := make(chan error, 1)
		go func() { _, err := Read(fifo, MaxBytes); done <- err }()
		select {
		case err := <-done:
			if problemMsg(err) != MsgInvalid {
				t.Errorf("err = %v", err)
			}
		case <-time.After(5 * time.Second):
			t.Fatal("Read blocks on a FIFO")
		}
	})
}

func TestReadManifestRules(t *testing.T) {
	const head = "FORMAT=1\nTARGET=rpi4\nVERSION=1.4.0\nCREATED=2026-12-17T10:00:00Z\n"
	sysLine := "FILE=" + sum("SYS") + " debs/" + sysDeb + "\n"
	tests := []struct {
		name, manifest, want string
	}{
		{"ok without trailing newline", strings.TrimSuffix(head+sysLine, "\n"), ""},
		{"ok vm-amd64", strings.Replace(head, "rpi4", "vm-amd64", 1) + sysLine, ""},
		{"version with plus", strings.Replace(head, "1.4.0", "1.4.0+own.1", 1) + sysLine, ""},
		{"version with tilde", strings.Replace(head, "1.4.0", "1.4.0~rc1", 1) + sysLine, ""},
		{"format 2 needs a newer image", strings.Replace(head, "FORMAT=1", "FORMAT=2", 1) + sysLine, MsgNewerImage},
		{"format 0", strings.Replace(head, "FORMAT=1", "FORMAT=0", 1) + sysLine, MsgInvalid},
		{"format text", strings.Replace(head, "FORMAT=1", "FORMAT=x", 1) + sysLine, MsgInvalid},
		{"format 02", strings.Replace(head, "FORMAT=1", "FORMAT=02", 1) + sysLine, MsgInvalid},
		{"format with space", strings.Replace(head, "FORMAT=1", "FORMAT=1 ", 1) + sysLine, MsgInvalid},
		{"bad target", strings.Replace(head, "rpi4", "rpi5", 1) + sysLine, MsgInvalid},
		{"bad version (letter first)", strings.Replace(head, "1.4.0", "v1.4.0", 1) + sysLine, MsgInvalid},
		{"bad version (dash)", strings.Replace(head, "1.4.0", "1.4-0", 1) + sysLine, MsgInvalid},
		{"version too long", strings.Replace(head, "1.4.0", "1"+strings.Repeat("0", 64), 1) + sysLine, MsgInvalid},
		{"bad created", strings.Replace(head, "10:00:00Z", "10:00:00", 1) + sysLine, MsgInvalid},
		{"key twice", head + "TARGET=rpi4\n" + sysLine, MsgInvalid},
		{"key missing", "FORMAT=1\nTARGET=rpi4\nVERSION=1.4.0\n" + sysLine, MsgInvalid},
		{"unknown line", head + "EXTRA=1\n" + sysLine, MsgInvalid},
		{"empty line", head + "\n" + sysLine, MsgInvalid},
		{"comment line", head + "# hi\n" + sysLine, MsgInvalid},
		{"control character", head + "FILE=" + sum("SYS") + " debs/" + sysDeb + "\t\n", MsgInvalid},
		{"non ascii", head + sysLine + "FILE=é\n", MsgInvalid},
		{"short sum", head + "FILE=abc debs/" + sysDeb + "\n", MsgInvalid},
		{"upper case sum", head + "FILE=" + strings.ToUpper(sum("SYS")) + " debs/" + sysDeb + "\n", MsgInvalid},
		{"file outside debs", head + "FILE=" + sum("SYS") + " " + sysDeb + "\n", MsgInvalid},
		{"file in a deeper folder", head + "FILE=" + sum("SYS") + " debs/a/" + sysDeb + "\n", MsgInvalid},
		{"file named twice", head + sysLine + sysLine, MsgInvalid},
		{"file missing in the tar", head + sysLine + "FILE=" + sum("X") + " debs/other_1_all.deb\n", MsgInvalid},
	}
	dir := t.TempDir()
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			p := filepath.Join(dir, "m.esu")
			writeTar(t, p, []member{{name: "manifest", data: tc.manifest}, {name: "debs/" + sysDeb, data: "SYS"}})
			_, err := Read(p, MaxBytes)
			if tc.want == "" {
				if err != nil {
					t.Errorf("err = %v", err)
				}
				return
			}
			if problemMsg(err) != tc.want {
				t.Errorf("err = %v, want %q", err, tc.want)
			}
		})
	}
}

func TestReadManifestTooBig(t *testing.T) {
	p := filepath.Join(t.TempDir(), "m.esu")
	writeTar(t, p, []member{{name: "manifest", data: strings.Repeat("A", maxManifest+1)}})
	if _, err := Read(p, MaxBytes); problemMsg(err) != MsgInvalid {
		t.Errorf("err = %v", err)
	}
}

func TestInstalled(t *testing.T) {
	tests := []struct {
		out     string
		err     error
		ver, tg string
		want    error
	}{
		{out: "1.4.0 rpi4", ver: "1.4.0", tg: "rpi4"},
		{out: "1:1.4.0+own.1 vm-amd64\n", ver: "1:1.4.0+own.1", tg: "vm-amd64"},
		{out: "1.4.0 ", ver: "1.4.0"},
		{err: errors.New("exit status 1"), want: ErrNoPackage},
		{out: "", want: ErrNoPackage},
		{out: "1.4.0 evil", want: ErrNoPackage},
		{out: "1.4.0;x rpi4", want: ErrNoPackage},
		{out: "1 2 3", want: ErrNoPackage},
	}
	for _, tc := range tests {
		f := &fakeRunner{out: tc.out, err: tc.err}
		v, tg, err := Installed(context.Background(), f)
		if v != tc.ver || tg != tc.tg || !errors.Is(err, tc.want) {
			t.Errorf("%q %v: got %q %q %v", tc.out, tc.err, v, tg, err)
		}
		if got := strings.Join(f.calls[0], " "); got != "dpkg-query -W -f=${Version} ${X-Emustation-Target} emulationstation-system" {
			t.Errorf("call = %q", got)
		}
	}
}

// fakeRunner answers every command with out and err and records the calls.
type fakeRunner struct {
	out   string
	err   error
	calls [][]string
}

func (f *fakeRunner) Run(_ context.Context, w io.Writer, name string, args ...string) error {
	f.calls = append(f.calls, append([]string{name}, args...))
	if w != nil {
		io.WriteString(w, f.out)
	}
	return f.err
}

var _ priv.Runner = (*fakeRunner)(nil)

func haveSSHKeygen(t *testing.T) {
	t.Helper()
	if _, err := exec.LookPath("ssh-keygen"); err != nil {
		t.Skip("ssh-keygen is not installed")
	}
}

// A GNU sparse member (type S) is refused. The tar writer cannot make one, so the type byte of
// a regular debs/ member is patched and the header checksum is written again.
func TestReadRefusesGNUSparse(t *testing.T) {
	p := filepath.Join(t.TempDir(), "s.esu")
	writeTar(t, p, goodMembers("rpi4", "1.4.0"))
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	// the second header starts after the manifest header and its data (512 + 512*n)
	off := 512 + ((len(goodMembers("rpi4", "1.4.0")[0].data)+511)/512)*512
	if string(b[off:off+10]) != "debs/emula" {
		t.Fatalf("header not found at %d", off)
	}
	b[off+156] = byte(tar.TypeGNUSparse)
	for i := 148; i < 156; i++ {
		b[off+i] = ' '
	}
	var sum int
	for _, c := range b[off : off+512] {
		sum += int(c)
	}
	copy(b[off+148:], fmt.Sprintf("%06o\x00 ", sum))
	if err := os.WriteFile(p, b, 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := Read(p, MaxBytes); problemMsg(err) != MsgInvalid {
		t.Errorf("err = %v", err)
	}
}
