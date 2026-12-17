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

package priv

import (
	"context"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

type fakeRunner struct {
	calls [][]string
	out   string
	err   error // returned by Run
}

func (f *fakeRunner) Run(ctx context.Context, stdout io.Writer, name string, args ...string) error {
	f.calls = append(f.calls, append([]string{name}, args...))
	if stdout != nil {
		io.WriteString(stdout, f.out)
	}
	return f.err
}

func TestPrivCommandLines(t *testing.T) {
	f := &fakeRunner{}
	p := Priv{R: f, Helper: DefaultHelper}
	ctx := context.Background()
	p.Unban(ctx, "1.2.3.4")
	p.Reboot(ctx)
	p.Poweroff(ctx)
	p.AptUpdate(ctx, io.Discard)
	p.AptUpgrade(ctx, io.Discard)
	p.Journal(ctx, "ssh")
	h := DefaultHelper
	want := [][]string{
		{"sudo", "-n", h, "f2b-unban", "1.2.3.4"},
		{"sudo", "-n", h, "reboot"},
		{"sudo", "-n", h, "poweroff"},
		{"sudo", "-n", h, "apt-update"},
		{"sudo", "-n", h, "apt-upgrade"},
		{"sudo", "-n", h, "journal", "ssh"},
	}
	if !reflect.DeepEqual(f.calls, want) {
		t.Fatalf("got %v", f.calls)
	}
}

func TestUnbanRejectsGarbage(t *testing.T) {
	f := &fakeRunner{}
	if err := (Priv{R: f, Helper: DefaultHelper}).Unban(context.Background(), "1.2.3.4; rm -rf /"); err == nil {
		t.Fatal("want error")
	}
	if len(f.calls) != 0 {
		t.Fatal("runner called")
	}
}

func TestJournalRejectsUnknownUnit(t *testing.T) {
	f := &fakeRunner{}
	if _, err := (Priv{R: f, Helper: DefaultHelper}).Journal(context.Background(), "cron"); err == nil {
		t.Fatal("want error")
	}
	if len(f.calls) != 0 {
		t.Fatal("runner called")
	}
}

func TestJournalReturnsOutput(t *testing.T) {
	f := &fakeRunner{out: "line\n"}
	s, err := (Priv{R: f, Helper: DefaultHelper}).Journal(context.Background(), "fail2ban")
	if err != nil || s != "line\n" {
		t.Fatal(s, err)
	}
}

func TestBansParsing(t *testing.T) {
	f := &fakeRunner{out: "sshd 1.2.3.4\n\nbroken\nx notanip\nemulationstation-web 5.6.7.8\n"}
	got, err := (Priv{R: f, Helper: DefaultHelper}).Bans(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	want := []Ban{{"sshd", "1.2.3.4"}, {"emulationstation-web", "5.6.7.8"}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v", got)
	}
	f.out = ""
	got, err = (Priv{R: f, Helper: DefaultHelper}).Bans(context.Background())
	if err != nil || got == nil || len(got) != 0 {
		t.Fatal(got, err)
	}
}

func TestExecRunnerStderrInError(t *testing.T) {
	var sb strings.Builder
	err := ExecRunner{}.Run(context.Background(), &sb, "sh", "-c", "echo out; echo boom >&2; exit 3")
	if err == nil || !strings.Contains(err.Error(), "boom") || sb.String() != "out\n" {
		t.Fatal(err, sb.String())
	}
}

func TestReadESLog(t *testing.T) {
	home := t.TempDir()
	if s, err := ReadESLog(home); s != "" || err != nil {
		t.Fatal(s, err)
	}
	d := filepath.Join(home, ".emulationstation")
	os.MkdirAll(d, 0o755)
	var sb strings.Builder
	for i := 1; i <= 600; i++ {
		sb.WriteString("l" + strings.Repeat("x", 1) + "\n")
	}
	os.WriteFile(filepath.Join(d, "es_log.txt"), []byte(sb.String()), 0o644)
	s, err := ReadESLog(home)
	if err != nil || strings.Count(s, "\n") != 500 {
		t.Fatal(strings.Count(s, "\n"), err)
	}
}

func TestCPUSet(t *testing.T) {
	f := &fakeRunner{}
	p := Priv{R: f, Helper: DefaultHelper}
	for _, bad := range []string{"1100", "", "MAX", "800;id", "1200000"} {
		if err := p.CPUSet(context.Background(), bad); err == nil {
			t.Errorf("CPUSet(%q): want error", bad)
		}
	}
	if len(f.calls) != 0 {
		t.Fatalf("runner called for bad values: %v", f.calls)
	}
	if err := p.CPUSet(context.Background(), "800"); err != nil {
		t.Fatal(err)
	}
	if got, want := strings.Join(f.calls[0], " "), "sudo -n "+DefaultHelper+" cpu-set 800"; got != want {
		t.Fatalf("call = %q, want %q", got, want)
	}
}

func TestUpdateInstall(t *testing.T) {
	f := &fakeRunner{}
	p := Priv{R: f, Helper: DefaultHelper}
	if err := p.UpdateInstall(context.Background()); err != nil {
		t.Fatal(err)
	}
	if len(f.calls) != 1 {
		t.Fatalf("calls = %v", f.calls)
	}
	if got, want := strings.Join(f.calls[0], " "), "sudo -n "+DefaultHelper+" update-install"; got != want {
		t.Errorf("call = %q, want %q", got, want)
	}
	// exit code 2 (an old helper does not know the command) is a usage error
	f = &fakeRunner{err: codeErr(2)}
	p = Priv{R: f, Helper: LegacyHelper}
	if err := p.UpdateInstall(context.Background()); !IsUsage(err) {
		t.Errorf("exit 2 must be a usage error: %v", err)
	}
}

func TestCPUThrottled(t *testing.T) {
	cases := []struct {
		out, want string
		ok        bool
	}{
		{"0x50005\n", "0x50005", true},
		{"0x0", "0x0", true},
		{"junk\n", "", false},
		{"0x123456789\n", "", false},
		{"throttled=0x0\n", "", false},
		{"0x0\n0x1\n", "", false},
	}
	for _, tc := range cases {
		f := &fakeRunner{out: tc.out}
		got, err := (Priv{R: f, Helper: DefaultHelper}).CPUThrottled(context.Background())
		if (err == nil) != tc.ok || got != tc.want {
			t.Errorf("out %q: got %q, err %v", tc.out, got, err)
		}
		if line := strings.Join(f.calls[0], " "); line != "sudo -n "+DefaultHelper+" cpu-throttled" {
			t.Errorf("call = %q", line)
		}
	}
}
