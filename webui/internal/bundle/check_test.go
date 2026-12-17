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
	"context"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"emulationstation/webui/internal/priv"
)

// keyPair makes an ed25519 key in dir and returns the private key path and the signer line.
func keyPair(t *testing.T, dir, name, opts string) (key, line string) {
	t.Helper()
	haveSSHKeygen(t)
	key = filepath.Join(dir, name)
	if out, err := exec.Command("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", name, "-f", key).CombinedOutput(); err != nil {
		t.Fatalf("ssh-keygen: %v %s", err, out)
	}
	pub, err := os.ReadFile(key + ".pub")
	if err != nil {
		t.Fatal(err)
	}
	f := strings.Fields(string(pub))
	return key, name + " " + opts + f[0] + " " + f[1]
}

// signedBundle writes a bundle whose manifest is signed with key (namespace ns).
func signedBundle(t *testing.T, dir, key, ns, target, version string) string {
	t.Helper()
	ms := goodMembers(target, version)
	mf := filepath.Join(dir, "manifest")
	if err := os.WriteFile(mf, []byte(ms[0].data), 0o600); err != nil {
		t.Fatal(err)
	}
	os.Remove(mf + ".sig")
	if out, err := exec.Command("ssh-keygen", "-q", "-Y", "sign", "-f", key, "-n", ns, mf).CombinedOutput(); err != nil {
		t.Fatalf("sign: %v %s", err, out)
	}
	sig, err := os.ReadFile(mf + ".sig")
	if err != nil {
		t.Fatal(err)
	}
	p := filepath.Join(dir, "b-"+filepath.Base(key)+"-"+ns+".esu")
	writeTar(t, p, append([]member{ms[0], {name: "manifest.sig", data: string(sig)}}, ms[1:]...))
	return p
}

func writeSigners(t *testing.T, dir string, lines ...string) string {
	t.Helper()
	p := filepath.Join(dir, "signers")
	if err := os.WriteFile(p, []byte(strings.Join(lines, "\n")+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestVerifySignatureRealSSHKeygen(t *testing.T) {
	dir := t.TempDir()
	key, line := keyPair(t, dir, "release", `namespaces="emustation-update" `)
	otherKey, otherLine := keyPair(t, dir, "other", "")
	// a git-only key line that matches find-principals first, but must not stop the search
	_, gitLine := keyPair(t, dir, "gitonly", `namespaces="git" `)
	good := signedBundle(t, dir, key, Namespace, "rpi4", "1.4.0")
	wrongNS := signedBundle(t, dir, key, "git", "rpi4", "1.4.0")
	r := priv.ExecRunner{}
	ctx := context.Background()

	t.Run("good", func(t *testing.T) {
		s := writeSigners(t, dir, line)
		if p, err := VerifySignature(ctx, r, good, []string{s}); err != nil || p != "release" {
			t.Errorf("got %q %v", p, err)
		}
	})
	t.Run("second file and comment lines", func(t *testing.T) {
		a := writeSigners(t, filepath.Join(t.TempDir()), "# nothing here", "", gitLine)
		b := writeSigners(t, filepath.Join(t.TempDir()), "# device key", line)
		if p, err := VerifySignature(ctx, r, good, []string{a, filepath.Join(dir, "missing"), b}); err != nil || p != "release" {
			t.Errorf("got %q %v", p, err)
		}
	})
	t.Run("earlier line cannot sign for this namespace", func(t *testing.T) {
		// same key twice: first with namespaces=git, then ours; the first match must not win
		_, ours := keyPair(t, dir, "twice", "")
		bundle := signedBundle(t, dir, filepath.Join(dir, "twice"), Namespace, "rpi4", "1.4.0")
		gitCopy := strings.Replace(ours, "twice ", `twice namespaces="git" `, 1)
		s := writeSigners(t, dir, gitCopy, ours)
		if p, err := VerifySignature(ctx, r, bundle, []string{s}); err != nil || p != "twice" {
			t.Errorf("got %q %v", p, err)
		}
	})
	t.Run("unknown key", func(t *testing.T) {
		s := writeSigners(t, dir, otherLine)
		if _, err := VerifySignature(ctx, r, good, []string{s}); problemMsg(err) != MsgNotSigned {
			t.Errorf("err = %v", err)
		}
	})
	t.Run("signed for another namespace", func(t *testing.T) {
		s := writeSigners(t, dir, line)
		if _, err := VerifySignature(ctx, r, wrongNS, []string{s}); problemMsg(err) != MsgNotSigned {
			t.Errorf("err = %v", err)
		}
	})
	t.Run("manifest changed after signing", func(t *testing.T) {
		ms := goodMembers("rpi4", "1.4.0")
		sig, _ := os.ReadFile(filepath.Join(dir, "manifest.sig"))
		ms[0].data = strings.Replace(ms[0].data, "1.4.0", "1.9.9", 1)
		p := filepath.Join(dir, "tampered.esu")
		writeTar(t, p, append([]member{ms[0], {name: "manifest.sig", data: string(sig)}}, ms[1:]...))
		s := writeSigners(t, dir, line, otherLine)
		if _, err := VerifySignature(ctx, r, p, []string{s}); problemMsg(err) != MsgNotSigned {
			t.Errorf("err = %v", err)
		}
	})
	t.Run("no manifest.sig", func(t *testing.T) {
		p := filepath.Join(dir, "unsigned.esu")
		writeTar(t, p, goodMembers("rpi4", "1.4.0"))
		s := writeSigners(t, dir, line)
		if _, err := VerifySignature(ctx, r, p, []string{s}); problemMsg(err) != MsgNotSigned {
			t.Errorf("err = %v", err)
		}
	})
	t.Run("garbage signature", func(t *testing.T) {
		ms := goodMembers("rpi4", "1.4.0")
		p := filepath.Join(dir, "garbage.esu")
		writeTar(t, p, append([]member{ms[0], {name: "manifest.sig", data: "junk"}}, ms[1:]...))
		s := writeSigners(t, dir, line)
		if _, err := VerifySignature(ctx, r, p, []string{s}); problemMsg(err) != MsgNotSigned {
			t.Errorf("err = %v", err)
		}
	})
	t.Run("no key lines at all", func(t *testing.T) {
		for _, files := range [][]string{nil, {filepath.Join(dir, "missing")}, {writeSigners(t, t.TempDir(), "# only a comment", "")}} {
			if _, err := VerifySignature(ctx, r, good, files); problemMsg(err) != MsgKeysOff {
				t.Errorf("files %v: err = %v", files, err)
			}
		}
	})
	t.Run("Check end to end", func(t *testing.T) {
		s := writeSigners(t, dir, line)
		res, err := Check(ctx, r, good, "rpi4", "1.3.0", []string{s})
		if err != nil {
			t.Fatal(err)
		}
		if res.Signer != "release" || res.Version != "1.4.0" || res.Size <= 0 || len(res.Packages) != 2 ||
			res.Packages[0] != "emulationstation-system" && res.Packages[1] != "emulationstation-system" {
			t.Errorf("result = %+v", res)
		}
	})
	_ = otherKey
}

// sigRunner fakes ssh-keygen: find-principals prints principal for key lines that contain
// "ok-key"; verify succeeds only for key lines that contain "good-key".
type sigRunner struct {
	calls []string
	stdin []string
}

func (s *sigRunner) Run(_ context.Context, w io.Writer, name string, args ...string) error {
	s.calls = append(s.calls, name+" "+strings.Join(args[:2], " "))
	key := args[len(args)-1]
	b, _ := os.ReadFile(key)
	if strings.Contains(string(b), "ok-key") || strings.Contains(string(b), "good-key") {
		io.WriteString(w, "alice\n")
		return nil
	}
	return errors.New("exit status 255")
}

func (s *sigRunner) RunStdin(_ context.Context, in io.Reader, _ io.Writer, name string, args ...string) error {
	b, _ := io.ReadAll(in)
	s.stdin = append(s.stdin, string(b))
	s.calls = append(s.calls, name+" "+strings.Join(args, " "))
	key, _ := os.ReadFile(args[3])
	if strings.Contains(string(key), "good-key") {
		return nil
	}
	return errors.New("exit status 255")
}

func TestVerifySignatureFakeRunner(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "b.esu")
	ms := goodMembers("rpi4", "1.4.0")
	writeTar(t, p, append([]member{ms[0], {name: "manifest.sig", data: "SIG"}}, ms[1:]...))
	s := writeSigners(t, dir, "bob ssh-ed25519 ok-key", "carol ssh-ed25519 good-key", "dave ssh-ed25519 unknown")
	r := &sigRunner{}
	got, err := VerifySignature(context.Background(), r, p, []string{s})
	if err != nil || got != "alice" {
		t.Fatalf("got %q %v", got, err)
	}
	if len(r.stdin) != 2 || r.stdin[1] != ms[0].data {
		t.Errorf("verify must get the manifest on stdin, once per matching line: %q", r.stdin)
	}
	last := r.calls[len(r.calls)-1]
	for _, want := range []string{"-Y verify", "-I alice", "-n emustation-update"} {
		if !strings.Contains(last, want) {
			t.Errorf("verify call %q lacks %q", last, want)
		}
	}
	// a runner without stdin support cannot verify
	if _, err := VerifySignature(context.Background(), &fakeRunner{}, p, []string{s}); !errors.Is(err, priv.ErrNoStdin) {
		t.Errorf("err = %v", err)
	}
	// ssh-keygen is missing: not a "not signed" problem
	_, err = VerifySignature(context.Background(), missingRunner{}, p, []string{s})
	if err == nil || problemMsg(err) != "" || !errors.Is(err, exec.ErrNotFound) {
		t.Errorf("err = %v", err)
	}
}

type missingRunner struct{}

func (missingRunner) Run(context.Context, io.Writer, string, ...string) error {
	return &exec.Error{Name: "ssh-keygen", Err: exec.ErrNotFound}
}

func (missingRunner) RunStdin(context.Context, io.Reader, io.Writer, string, ...string) error {
	return &exec.Error{Name: "ssh-keygen", Err: exec.ErrNotFound}
}

// okRunner accepts every key and signature (the signature is not the subject of the test).
type okRunner struct{}

func (okRunner) Run(_ context.Context, w io.Writer, _ string, _ ...string) error {
	io.WriteString(w, "alice\n")
	return nil
}

func (okRunner) RunStdin(context.Context, io.Reader, io.Writer, string, ...string) error { return nil }

func TestCheckProblems(t *testing.T) {
	dir := t.TempDir()
	signers := writeSigners(t, dir, "alice ssh-ed25519 AAAA")
	mk := func(name string, ms []member) string {
		p := filepath.Join(dir, name)
		writeTar(t, p, ms)
		return p
	}
	withSig := func(ms []member) []member {
		return append([]member{ms[0], {name: "manifest.sig", data: "SIG"}}, ms[1:]...)
	}
	good := mk("good.esu", withSig(goodMembers("rpi4", "1.4.0")))
	noSys := goodMembers("rpi4", "1.4.0")
	noSys[0].data = goodManifest("rpi4", "1.4.0", map[string]string{"foo_1.0_all.deb": "FOO"})
	noSys = append(noSys[:1], noSys[2])
	twoSys := goodMembers("rpi4", "1.4.0")
	twoSys[0].data = goodManifest("rpi4", "1.4.0", map[string]string{sysDeb: "SYS", "foo_1.0_all.deb": "FOO", "emulationstation-system_1.3.0_arm64.deb": "OLD"})
	twoSys = append(twoSys, member{name: "debs/emulationstation-system_1.3.0_arm64.deb", data: "OLD"})
	tests := []struct {
		name      string
		path      string
		target    string
		installed string
		signers   []string
		runner    priv.Runner
		want      string
	}{
		{"ok", good, "rpi4", "1.3.0", []string{signers}, okRunner{}, ""},
		{"ok, first install check off", good, "rpi4", "", []string{signers}, okRunner{}, ""},
		{"ok, installed has an epoch-free own suffix", good, "rpi4", "1.3.0+own.1", []string{signers}, okRunner{}, ""},
		{"wrong target", good, "vm-amd64", "1.3.0", []string{signers}, okRunner{}, MsgOtherDevice},
		{"device target unknown", good, "", "1.3.0", []string{signers}, okRunner{}, MsgOtherDevice},
		{"same version", good, "rpi4", "1.4.0", []string{signers}, okRunner{}, MsgNotNewer},
		{"older version", good, "rpi4", "1.4.1", []string{signers}, okRunner{}, MsgNotNewer},
		{"own build is newer than the release", good, "rpi4", "1.4.0+own.1", []string{signers}, okRunner{}, MsgNotNewer},
		{"bad signature", good, "rpi4", "1.3.0", []string{signers}, &sigRunner{}, MsgNotSigned},
		{"no keys", good, "rpi4", "1.3.0", nil, okRunner{}, MsgKeysOff},
		{"unsigned", mk("unsigned.esu", goodMembers("rpi4", "1.4.0")), "rpi4", "1.3.0", []string{signers}, okRunner{}, MsgNotSigned},
		{"no system deb", mk("nosys.esu", withSig(noSys)), "rpi4", "1.3.0", []string{signers}, okRunner{}, MsgInvalid},
		{"two system debs", mk("twosys.esu", withSig(twoSys)), "rpi4", "1.3.0", []string{signers}, okRunner{}, MsgInvalid},
		{"not a bundle", filepath.Join(dir, "missing"), "rpi4", "1.3.0", []string{signers}, okRunner{}, MsgInvalid},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			res, err := Check(context.Background(), tc.runner, tc.path, tc.target, tc.installed, tc.signers)
			if tc.want == "" {
				if err != nil || res.Signer != "alice" || res.Target != "rpi4" {
					t.Fatalf("got %+v %v", res, err)
				}
				return
			}
			if problemMsg(err) != tc.want {
				t.Errorf("err = %v, want %q", err, tc.want)
			}
		})
	}
}

func TestCheckTooBig(t *testing.T) {
	// the limit is a constant; check the message through Read with a smaller limit
	p := filepath.Join(t.TempDir(), "b.esu")
	writeTar(t, p, goodMembers("rpi4", "1.4.0"))
	if _, err := Read(p, 100); problemMsg(err) != MsgTooBig || !strings.Contains(MsgTooBig, "too big") {
		t.Errorf("err = %v", err)
	}
	if MaxBytes != 300*1024*1024 || MaxFiles != 200 {
		t.Error("limits differ from esu.sh")
	}
}
