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
	"bytes"
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"emulationstation/webui/internal/priv"
)

// Namespace is the ssh-keygen signature namespace of update bundles.
const Namespace = "emustation-update"

// VerifySignature <ctx> <r> <tarPath> <signerFiles> : checks manifest.sig of the bundle against
// the key lines of the signer files (missing files are skipped). Each key line is tried alone,
// because find-principals prints only the first matching line, and that line may not allow our
// namespace. The first key that verifies wins and its principal is returned. The runner must
// also implement priv.StdinRunner (priv.ExecRunner does). The error is a *Problem when the
// bundle or the keys are the reason.
func VerifySignature(ctx context.Context, r priv.Runner, tarPath string, signerFiles []string) (string, error) {
	c, err := scan(tarPath, MaxBytes)
	if err != nil {
		return "", err
	}
	return verify(ctx, r, c, signerFiles)
}

func verify(ctx context.Context, r priv.Runner, c *content, signerFiles []string) (string, error) {
	lines := keyLines(signerFiles)
	if len(lines) == 0 {
		return "", problem(MsgKeysOff)
	}
	if c.sig == nil || len(c.sig) == 0 {
		return "", problem(MsgNotSigned)
	}
	sr, ok := r.(priv.StdinRunner)
	if !ok {
		return "", priv.ErrNoStdin
	}
	dir, err := os.MkdirTemp("", "esu-sig-")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(dir)
	sigPath, keyPath := filepath.Join(dir, "manifest.sig"), filepath.Join(dir, "signer")
	if err := os.WriteFile(sigPath, c.sig, 0o600); err != nil {
		return "", err
	}
	for _, line := range lines {
		if err := os.WriteFile(keyPath, []byte(line+"\n"), 0o600); err != nil {
			return "", err
		}
		var out bytes.Buffer
		err := r.Run(ctx, &out, "ssh-keygen", "-Y", "find-principals", "-s", sigPath, "-f", keyPath)
		if errors.Is(err, exec.ErrNotFound) || ctx.Err() != nil {
			return "", errors.Join(err, ctx.Err())
		}
		principal, _, _ := strings.Cut(strings.TrimSpace(out.String()), "\n")
		if err != nil || principal == "" {
			continue
		}
		err = sr.RunStdin(ctx, bytes.NewReader(c.manifest), nil, "ssh-keygen", "-Y", "verify",
			"-f", keyPath, "-I", principal, "-n", Namespace, "-s", sigPath)
		if err == nil {
			return principal, nil
		}
		if ctx.Err() != nil {
			return "", ctx.Err()
		}
	}
	return "", problem(MsgNotSigned)
}

// keyLines returns the key lines (no blank lines, no comments) of the signer files.
func keyLines(files []string) []string {
	var out []string
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			continue
		}
		for _, l := range strings.Split(string(b), "\n") {
			l = strings.TrimSpace(strings.TrimRight(l, "\r"))
			if l == "" || strings.HasPrefix(l, "#") {
				continue
			}
			out = append(out, l)
		}
	}
	return out
}

// CheckResult is the answer of a successful Check.
type CheckResult struct {
	Manifest
	Signer   string   // principal of the key that signed the bundle
	Packages []string // package names of the debs in the bundle
	Size     int64    // size of the bundle file in bytes
}

// Check <ctx> <r> <path> <target> <installed> <signerFiles> : the pre-check of the web service.
// It reads the bundle, checks that it has one emulationstation-system deb, checks the
// signature, the target of this device and that the version is newer than <installed> (empty
// installed = no check). The error is a *Problem with a text for the user, or another error
// when something broke (for example no ssh-keygen). Root checks everything again.
func Check(ctx context.Context, r priv.Runner, path, target, installed string, signerFiles []string) (CheckResult, error) {
	c, err := scan(path, MaxBytes)
	if err != nil {
		return CheckResult{}, err
	}
	m, err := parseManifest(c.manifest, c.debs)
	if err != nil {
		return CheckResult{}, err
	}
	sys := 0
	res := CheckResult{Manifest: m, Size: c.size}
	for _, d := range c.debs {
		if sysDebRe.MatchString(d) {
			sys++
		}
		res.Packages = append(res.Packages, debPackage(d))
	}
	if sys != 1 {
		return CheckResult{}, problem(MsgInvalid)
	}
	if res.Signer, err = verify(ctx, r, c, signerFiles); err != nil {
		return CheckResult{}, err
	}
	if target == "" || m.Target != target {
		return CheckResult{}, problem(MsgOtherDevice)
	}
	if installed != "" && CompareVersions(m.Version, installed) <= 0 {
		return CheckResult{}, problem(MsgNotNewer)
	}
	return res, nil
}

// HasSigners <signerFiles> : reports whether the signer files hold at least one key line. When
// it is false, the image has no update key and updates are off.
func HasSigners(files []string) bool { return len(keyLines(files)) > 0 }
