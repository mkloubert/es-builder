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
	"errors"
	"fmt"
	"io"
	"os/exec"
	"reflect"
	"strings"
	"testing"
)

type fakeStdin struct {
	fakeRunner
	stdin string
	err   error
}

func (f *fakeStdin) RunStdin(ctx context.Context, stdin io.Reader, stdout io.Writer, name string, args ...string) error {
	f.calls = append(f.calls, append([]string{name}, args...))
	b, _ := io.ReadAll(stdin)
	f.stdin = string(b)
	if stdout != nil {
		io.WriteString(stdout, f.out)
	}
	return f.err
}

type codeErr int

func (c codeErr) Error() string { return fmt.Sprintf("exit %d", int(c)) }
func (c codeErr) ExitCode() int { return int(c) }

func TestWifiSetStdin(t *testing.T) {
	f := &fakeStdin{}
	p := Priv{R: f, Helper: DefaultHelper}
	if err := p.WifiSet(context.Background(), []byte("MODE=client\n")); err != nil {
		t.Fatal(err)
	}
	want := [][]string{{"sudo", "-n", DefaultHelper, "wifi-set"}}
	if !reflect.DeepEqual(f.calls, want) || f.stdin != "MODE=client\n" {
		t.Fatalf("calls %v stdin %q", f.calls, f.stdin)
	}
}

func TestWifiSetNoStdin(t *testing.T) {
	p := Priv{R: &fakeRunner{}, Helper: DefaultHelper}
	if err := p.WifiSet(context.Background(), nil); !errors.Is(err, ErrNoStdin) {
		t.Fatalf("got %v", err)
	}
}

func TestWifiShow(t *testing.T) {
	f := &fakeRunner{out: "WIFI_DEVICE=yes\n"}
	b, err := (Priv{R: f, Helper: DefaultHelper}).WifiShow(context.Background())
	if err != nil || string(b) != "WIFI_DEVICE=yes\n" {
		t.Fatalf("%q %v", b, err)
	}
	if !reflect.DeepEqual(f.calls, [][]string{{"sudo", "-n", DefaultHelper, "wifi-show"}}) {
		t.Fatalf("%v", f.calls)
	}
}

func TestIsUsage(t *testing.T) {
	if !IsUsage(codeErr(2)) || !IsUsage(fmt.Errorf("w: %w", codeErr(2))) {
		t.Error("exit 2 must be usage")
	}
	if IsUsage(codeErr(1)) || IsUsage(nil) || IsUsage(errors.New("x")) {
		t.Error("others must not be usage")
	}
}

func TestExecRunnerRunStdin(t *testing.T) {
	var out strings.Builder
	err := ExecRunner{}.RunStdin(context.Background(), strings.NewReader("hi"), &out, "cat")
	if err != nil || out.String() != "hi" {
		t.Fatalf("%q %v", out.String(), err)
	}
	err = ExecRunner{}.RunStdin(context.Background(), strings.NewReader(""), nil, "sh", "-c", "echo boom >&2; exit 2")
	var ee *exec.ExitError
	if !errors.As(err, &ee) || !IsUsage(err) || !strings.Contains(err.Error(), "boom") {
		t.Fatalf("got %v", err)
	}
}
