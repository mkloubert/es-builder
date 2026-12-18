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
	"archive/tar"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"emulationstation/webui/internal/priv"
)

const (
	dpkgLine = "dpkg-query -W -f=${Version} ${X-Emustation-Target} emulationstation-system"
	instLine = "sudo -n /h update-install"
)

// updRunner is a fake runner that runs the real ssh-keygen.
type updRunner struct{ *fakeRunner }

func (u updRunner) Run(ctx context.Context, w io.Writer, name string, args ...string) error {
	if name == "ssh-keygen" {
		return priv.ExecRunner{}.Run(ctx, w, name, args...)
	}
	return u.fakeRunner.Run(ctx, w, name, args...)
}

func (u updRunner) RunStdin(ctx context.Context, in io.Reader, w io.Writer, name string, args ...string) error {
	if name == "ssh-keygen" {
		return priv.ExecRunner{}.RunStdin(ctx, in, w, name, args...)
	}
	return u.fakeRunner.RunStdin(ctx, in, w, name, args...)
}

type exitErr int

func (e exitErr) Error() string { return fmt.Sprintf("exit status %d", int(e)) }
func (e exitErr) ExitCode() int { return int(e) }

type updEnv struct {
	*env
	fr      *fakeRunner
	srv     *Server
	key     string // private key of the release signer
	signers string
}

// newUpdEnv sets up an image with the package emulationstation-system 1.0.0 (rpi4) and one signer.
func newUpdEnv(t *testing.T) *updEnv {
	t.Helper()
	if _, err := exec.LookPath("ssh-keygen"); err != nil {
		t.Skip("no ssh-keygen")
	}
	e := newEnv(t)
	e.cfg.Paths.StateDir = t.TempDir()
	e.cfg.Paths.RunDir = t.TempDir()
	e.d.ES.RunDir = e.cfg.Paths.RunDir
	startSession(t, e.cfg.Paths.RunDir)
	fr := &fakeRunner{out: map[string]string{dpkgLine: "1.0.0 rpi4"}, errs: map[string]error{}}
	e.d.Runner = updRunner{fr}
	e.d.Priv = priv.Priv{R: updRunner{fr}, Helper: "/h"}
	dir := t.TempDir()
	key := filepath.Join(dir, "rel")
	if out, err := exec.Command("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "rel", "-f", key).CombinedOutput(); err != nil {
		t.Fatalf("%v %s", err, out)
	}
	pub, _ := os.ReadFile(key + ".pub")
	f := strings.Fields(string(pub))
	signers := filepath.Join(dir, "signers")
	if err := os.WriteFile(signers, []byte("rel namespaces=\"emustation-update\" "+f[0]+" "+f[1]+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	e.d.UpdateSigners = []string{signers}
	u := &updEnv{env: e, fr: fr, key: key, signers: signers}
	u.rebuild()
	return u
}

func (u *updEnv) rebuild() { u.srv, u.h = newServer(u.d) }

func sha(s string) string { h := sha256.Sum256([]byte(s)); return hex.EncodeToString(h[:]) }

// bundleBytes builds a bundle for target/version, signed with key ("" = unsigned).
func (u *updEnv) bundleBytes(t *testing.T, key, target, version string) []byte {
	t.Helper()
	sysDeb := "emulationstation-system_" + version + "_arm64.deb"
	mf := "FORMAT=1\nTARGET=" + target + "\nVERSION=" + version + "\nCREATED=2026-12-17T10:00:00Z\nFILE=" + sha("SYS") + " debs/" + sysDeb + "\n"
	var buf bytes.Buffer
	tw := tar.NewWriter(&buf)
	add := func(name, data string) {
		if err := tw.WriteHeader(&tar.Header{Name: name, Typeflag: tar.TypeReg, Mode: 0o600, Size: int64(len(data)), Format: tar.FormatPAX}); err != nil {
			t.Fatal(err)
		}
		io.WriteString(tw, data)
	}
	add("manifest", mf)
	if key != "" {
		dir := t.TempDir()
		mp := filepath.Join(dir, "manifest")
		os.WriteFile(mp, []byte(mf), 0o600)
		if out, err := exec.Command("ssh-keygen", "-q", "-Y", "sign", "-f", key, "-n", "emustation-update", mp).CombinedOutput(); err != nil {
			t.Fatalf("%v %s", err, out)
		}
		sig, _ := os.ReadFile(mp + ".sig")
		add("manifest.sig", string(sig))
	}
	add("debs/"+sysDeb, "SYS")
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func (u *updEnv) staged() string {
	return filepath.Join(u.cfg.Paths.StateDir, "update", "incoming.esu")
}

func (u *updEnv) setStatus(t *testing.T, line string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(u.cfg.Paths.RunDir, "update.status"), []byte(line+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
}

func (u *updEnv) installCalls() int {
	n := 0
	for _, c := range u.fr.called() {
		if c == instLine {
			n++
		}
	}
	return n
}

func (u *updEnv) uploadBundle(body io.Reader, htmx bool) *httptest.ResponseRecorder {
	pr, pw := io.Pipe()
	mw := multipart.NewWriter(pw)
	go func() {
		part, err := mw.CreateFormFile("bundle", "u.esu")
		if err == nil {
			_, err = io.Copy(part, body)
		}
		if err == nil {
			err = mw.Close()
		}
		pw.CloseWithError(err)
	}()
	req := httptest.NewRequest("POST", "/system/update/upload", pr)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	if htmx {
		req.Header.Set("HX-Request", "true")
	}
	req.SetBasicAuth("u", "pw")
	w := serve(u.h, req)
	io.Copy(io.Discard, pr)
	return w
}

func TestUpdateUploadGoodShowsCheckResultAndInstallsNothing(t *testing.T) {
	u := newUpdEnv(t)
	w := u.uploadBundle(bytes.NewReader(u.bundleBytes(t, u.key, "rpi4", "1.2.0")), true)
	body := w.Body.String()
	if w.Code != 200 {
		t.Fatalf("status = %d", w.Code)
	}
	for _, want := range []string{"1.2.0", "rpi4", "rel", "emulationstation-system", "Install update",
		"The device installs the update and restarts the web UI. This takes a few minutes."} {
		if !strings.Contains(body, want) {
			t.Errorf("missing %q in\n%s", want, body)
		}
	}
	if _, err := os.Stat(u.staged()); err != nil {
		t.Errorf("staged file: %v", err)
	}
	if u.installCalls() != 0 {
		t.Error("upload must not install")
	}
	// no temp files are left
	ents, _ := os.ReadDir(filepath.Dir(u.staged()))
	if len(ents) != 1 {
		t.Errorf("staging folder = %v", ents)
	}
	// the page shows the staged bundle too
	if b := u.get("/system").Body.String(); !strings.Contains(b, "Install update") {
		t.Error("System page lost the staged bundle")
	}
}

func TestUpdateUploadProblems(t *testing.T) {
	u := newUpdEnv(t)
	other := filepath.Join(t.TempDir(), "other")
	exec.Command("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", other).Run()
	tests := []struct {
		name string
		data []byte
		want string
	}{
		{"garbage", []byte(strings.Repeat("hello", 200)), "The update file is not a valid update bundle."},
		{"unsigned", u.bundleBytes(t, "", "rpi4", "1.2.0"), "The update file is not signed by a trusted key."},
		{"wrong key", u.bundleBytes(t, other, "rpi4", "1.2.0"), "The update file is not signed by a trusted key."},
		{"other device", u.bundleBytes(t, u.key, "vm-amd64", "1.2.0"), "This update is for another device."},
		{"not newer", u.bundleBytes(t, u.key, "rpi4", "1.0.0"), "This version is already installed or older."},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			w := u.uploadBundle(bytes.NewReader(tc.data), true)
			if !strings.Contains(w.Body.String(), tc.want) {
				t.Errorf("want %q in\n%s", tc.want, w.Body)
			}
			if strings.Contains(w.Body.String(), "Install update") {
				t.Error("install button shown")
			}
			if _, err := os.Stat(u.staged()); !errors.Is(err, os.ErrNotExist) {
				t.Errorf("staged file stays: %v", err)
			}
		})
	}
}

func TestUpdateUploadTooBigStopsAndLeavesNothing(t *testing.T) {
	u := newUpdEnv(t)
	w := u.uploadBundle(io.LimitReader(zeroReader{}, 302<<20), true)
	if !strings.Contains(w.Body.String(), "The update file is too big.") {
		t.Errorf("body = %s", w.Body)
	}
	ents, _ := os.ReadDir(filepath.Join(u.cfg.Paths.StateDir, "update"))
	if len(ents) != 0 {
		t.Errorf("left files: %v", ents)
	}
}

func TestUpdateUploadWithoutPartAndNoJS(t *testing.T) {
	u := newUpdEnv(t)
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	mw.WriteField("x", "y")
	mw.Close()
	req := httptest.NewRequest("POST", "/system/update/upload", &buf)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	req.SetBasicAuth("u", "pw")
	w := serve(u.h, req)
	if w.Code != 200 || !strings.Contains(w.Body.String(), "There is no update file.") || !strings.Contains(w.Body.String(), "<html") {
		t.Errorf("status %d body %s", w.Code, w.Body)
	}
}

func TestUpdateInstallCallsPrivOnce(t *testing.T) {
	u := newUpdEnv(t)
	u.uploadBundle(bytes.NewReader(u.bundleBytes(t, u.key, "rpi4", "1.2.0")), true)
	w := u.do("POST", "/system/update/install", nil)
	if w.Code != 200 || u.installCalls() != 1 {
		t.Fatalf("status %d calls %v", w.Code, u.fr.called())
	}
	if _, err := os.Stat(u.staged()); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("staged file stays after the install start: %v", err)
	}
	if !strings.Contains(w.Body.String(), "The update is running") || !strings.Contains(w.Body.String(), `hx-trigger="every 2s [!document.hidden]`) {
		t.Errorf("body = %s", w.Body)
	}
	if strings.Contains(w.Body.String(), "Install update") {
		t.Error("button still shown while running")
	}
}

func TestUpdateInstallWithoutFile(t *testing.T) {
	u := newUpdEnv(t)
	w := u.do("POST", "/system/update/install", nil)
	if !strings.Contains(w.Body.String(), "There is no update file.") || u.installCalls() != 0 {
		t.Errorf("body %s calls %v", w.Body, u.fr.called())
	}
}

func TestUpdateInstallPrivExitCodes(t *testing.T) {
	tests := []struct {
		err  error
		want string
		gone bool
	}{
		{exitErr(2), "The update file is not a valid update bundle.", true},
		{exitErr(1), "The update could not be started. Try again.", false}, // unit not loaded
		{exitErr(3), "The update could not be started. Try again.", false},
		{errors.New("sudo: boom /secret/path"), "The update could not be started. Try again.", false},
	}
	for _, tc := range tests {
		u := newUpdEnv(t)
		u.uploadBundle(bytes.NewReader(u.bundleBytes(t, u.key, "rpi4", "1.2.0")), true)
		u.fr.errs[instLine] = tc.err
		w := u.do("POST", "/system/update/install", nil)
		b := w.Body.String()
		if !strings.Contains(b, tc.want) || strings.Contains(b, "boom") || strings.Contains(b, "secret") {
			t.Errorf("%v: body = %s", tc.err, b)
		}
		_, err := os.Stat(u.staged())
		if gone := errors.Is(err, os.ErrNotExist); gone != tc.gone {
			t.Errorf("%v: staged gone = %v", tc.err, gone)
		}
	}
}

func TestUpdateInstallPrivExit1ChecksUnit(t *testing.T) {
	const showLine = "systemctl show -P LoadState emulationstation-update"
	tests := []struct {
		name    string
		loaded  string
		showErr error
		want    string
	}{
		{"unit loaded", "loaded\n", nil, "An update is already running."},
		{"unit not found", "not-found\n", nil, "The update could not be started. Try again."},
		{"empty answer", "", nil, "The update could not be started. Try again."},
		{"systemctl fails", "", errors.New("boom"), "The update could not be started. Try again."},
	}
	for _, tc := range tests {
		u := newUpdEnv(t)
		u.uploadBundle(bytes.NewReader(u.bundleBytes(t, u.key, "rpi4", "1.2.0")), true)
		u.fr.errs[instLine] = exitErr(1)
		u.fr.out[showLine] = tc.loaded
		if tc.showErr != nil {
			u.fr.errs[showLine] = tc.showErr
		}
		w := u.do("POST", "/system/update/install", nil)
		b := w.Body.String()
		if !strings.Contains(b, tc.want) {
			t.Errorf("%s: body = %s", tc.name, b)
		}
		if tc.loaded != "loaded\n" && strings.Contains(b, "already running") {
			t.Errorf("%s: shows running: %s", tc.name, b)
		}
	}
}

func TestUpdateInstallRecheckDeletesSwappedBundle(t *testing.T) {
	u := newUpdEnv(t)
	u.uploadBundle(bytes.NewReader(u.bundleBytes(t, u.key, "rpi4", "1.2.0")), true)
	os.WriteFile(u.staged(), []byte("swapped"), 0o600)
	w := u.do("POST", "/system/update/install", nil)
	if u.installCalls() != 0 || !strings.Contains(w.Body.String(), "not a valid update bundle") {
		t.Errorf("calls %v body %s", u.fr.called(), w.Body)
	}
}

func TestUpdateDiscard(t *testing.T) {
	u := newUpdEnv(t)
	u.uploadBundle(bytes.NewReader(u.bundleBytes(t, u.key, "rpi4", "1.2.0")), true)
	w := u.do("POST", "/system/update/discard", nil)
	if _, err := os.Stat(u.staged()); !errors.Is(err, os.ErrNotExist) || strings.Contains(w.Body.String(), "Install update") {
		t.Errorf("not discarded: %v", err)
	}
	if w := u.do("POST", "/system/update/discard", nil); w.Code != 200 { // twice is fine
		t.Errorf("status = %d", w.Code)
	}
}

func TestUpdateOldImage(t *testing.T) {
	const want = "This image cannot install updates yet. Move it to the update system once over SSH, or flash a new image. See the README."
	for name, setup := range map[string]func(u *updEnv){
		"no package": func(u *updEnv) { u.fr.errs[dpkgLine] = exitErr(1) },
		"legacy helper": func(u *updEnv) {
			u.d.Priv = priv.Priv{R: updRunner{u.fr}, Helper: priv.LegacyHelper}
		},
	} {
		t.Run(name, func(t *testing.T) {
			u := newUpdEnv(t)
			setup(u)
			u.rebuild()
			w := u.get("/system")
			b := w.Body.String()
			if w.Code != 200 || !strings.Contains(b, want) || strings.Contains(b, "Install update") || strings.Contains(b, `name="bundle"`) {
				t.Errorf("status %d body has text %v", w.Code, strings.Contains(b, want))
			}
			// every other page works
			for _, p := range []string{"/", "/usb", "/bios", "/settings"} {
				if c := u.get(p).Code; c != 200 {
					t.Errorf("%s = %d", p, c)
				}
			}
			// the POSTs refuse and call nothing
			w = u.uploadBundle(bytes.NewReader(u.bundleBytes(t, u.key, "rpi4", "1.2.0")), true)
			if !strings.Contains(w.Body.String(), want) || u.installCalls() != 0 {
				t.Errorf("upload: %s", w.Body)
			}
			if _, err := os.Stat(u.staged()); !errors.Is(err, os.ErrNotExist) {
				t.Error("staged on an old image")
			}
			u.do("POST", "/system/update/install", nil)
			if u.installCalls() != 0 {
				t.Error("install called on an old image")
			}
		})
	}
}

func TestUpdateOffWithoutSigners(t *testing.T) {
	u := newUpdEnv(t)
	u.d.UpdateSigners = []string{filepath.Join(t.TempDir(), "none")}
	u.rebuild()
	b := u.get("/system").Body.String()
	if !strings.Contains(b, "Updates are off. This image has no update key.") || strings.Contains(b, `name="bundle"`) {
		t.Error("off text missing or form shown")
	}
	w := u.uploadBundle(bytes.NewReader(u.bundleBytes(t, u.key, "rpi4", "1.2.0")), true)
	if _, err := os.Stat(u.staged()); !errors.Is(err, os.ErrNotExist) || !strings.Contains(w.Body.String(), "Updates are off.") {
		t.Error("upload accepted without keys")
	}
}

func TestUpdateStatusTexts(t *testing.T) {
	tests := []struct {
		line, want string
		poll       bool
		hint       bool
	}{
		{"running 1.2.0", "The update is running", true, false},
		{"ok 1.2.0", "Version 1.2.0 is installed.", false, true},
		{"rolled-back 1.2.0", "The update failed. The old version runs again.", false, false},
		{"failed 1.2.0", "The update failed. Connect with SSH and look at journalctl -u emulationstation-update.", false, false},
	}
	for _, tc := range tests {
		u := newUpdEnv(t)
		u.setStatus(t, tc.line)
		for _, path := range []string{"/system", "/partials/update-status"} {
			b := u.get(path).Body.String()
			if !strings.Contains(b, tc.want) {
				t.Errorf("%s %q: missing text", path, tc.line)
			}
			if got := strings.Contains(b, `hx-trigger="every 2s [!document.hidden]`); path == "/partials/update-status" && got != tc.poll {
				t.Errorf("%q: polling = %v", tc.line, got)
			}
			if got := strings.Contains(b, "Restart the device"); got != tc.hint {
				t.Errorf("%s %q: hint = %v", path, tc.line, got)
			}
		}
	}
	// junk lines and a symlink as status file show nothing
	u := newUpdEnv(t)
	u.setStatus(t, "ok ../../x")
	if b := u.get("/partials/update-status").Body.String(); strings.Contains(b, "is installed") {
		t.Error("junk status shown")
	}
	p := filepath.Join(u.cfg.Paths.RunDir, "update.status")
	os.Remove(p)
	real := filepath.Join(t.TempDir(), "r")
	os.WriteFile(real, []byte("ok 9.9.9\n"), 0o644)
	os.Symlink(real, p)
	if b := u.get("/partials/update-status").Body.String(); strings.Contains(b, "9.9.9") {
		t.Error("symlinked status followed")
	}
}

func TestUpdateRunningRefusesNewFile(t *testing.T) {
	u := newUpdEnv(t)
	u.setStatus(t, "running 1.2.0")
	w := u.uploadBundle(bytes.NewReader(u.bundleBytes(t, u.key, "rpi4", "1.2.0")), true)
	if !strings.Contains(w.Body.String(), "An update is already running.") {
		t.Errorf("body = %s", w.Body)
	}
	if _, err := os.Stat(u.staged()); !errors.Is(err, os.ErrNotExist) {
		t.Error("staged during a running update")
	}
	u.do("POST", "/system/update/install", nil)
	if u.installCalls() != 0 {
		t.Error("second install started")
	}
}

func TestUpdateCrossOriginPostsRejected(t *testing.T) {
	u := newUpdEnv(t)
	for _, p := range []string{"/system/update/upload", "/system/update/install", "/system/update/discard", "/usb/update", "/usb/update-list"} {
		req := httptest.NewRequest("POST", p, strings.NewReader(""))
		req.SetBasicAuth("u", "pw")
		req.Header.Set("Sec-Fetch-Site", "cross-site")
		if w := serve(u.h, req); w.Code != http.StatusForbidden {
			t.Errorf("%s = %d, want 403", p, w.Code)
		}
	}
	if u.installCalls() != 0 {
		t.Error("install called")
	}
}

// --- USB ---

func (u *updEnv) withStick(t *testing.T) string {
	t.Helper()
	stick := t.TempDir()
	u.fr.out["sudo -n /h usb-list"] = usbList2
	u.fr.out["sudo -n /h usb-mount "+usbDev] = stick + "\n"
	u.d.MountInfo = filepath.Join(t.TempDir(), "mountinfo")
	os.WriteFile(u.d.MountInfo, []byte("22 1 179:2 / / rw - ext4 /dev/mmcblk0p2 rw\n"), 0o644)
	u.rebuild()
	return stick
}

func (u *updEnv) usbPost(path, device, name string) *httptest.ResponseRecorder {
	return u.do("POST", path, url.Values{"device": {device}, "name": {name}})
}

func countCalls(fr *fakeRunner, line string) int {
	n := 0
	for _, c := range fr.called() {
		if c == line {
			n++
		}
	}
	return n
}

func TestUSBPageOffersUpdateFileSearch(t *testing.T) {
	u := newUpdEnv(t)
	u.withStick(t)
	b := u.get("/usb").Body.String()
	if !strings.Contains(b, `action="/usb/update-list"`) || !strings.Contains(b, "Find update files") {
		t.Error("no search button")
	}
}

func TestUSBListShowsEsuFilesOnly(t *testing.T) {
	u := newUpdEnv(t)
	stick := u.withStick(t)
	os.WriteFile(filepath.Join(stick, "good.esu"), u.bundleBytes(t, u.key, "rpi4", "1.2.0"), 0o644)
	os.WriteFile(filepath.Join(stick, "notes.txt"), []byte("x"), 0o644)
	os.Symlink(filepath.Join(stick, "good.esu"), filepath.Join(stick, "link.esu"))
	os.MkdirAll(filepath.Join(stick, "sub"), 0o755)
	os.WriteFile(filepath.Join(stick, "sub", "deep.esu"), []byte("x"), 0o644)
	w := u.usbPost("/usb/update-list", usbDev, "")
	b := w.Body.String()
	if !strings.Contains(b, "good.esu") || !strings.Contains(b, `action="/usb/update"`) {
		t.Errorf("good.esu missing: %s", b)
	}
	for _, bad := range []string{"notes.txt", "link.esu", "deep.esu"} {
		if strings.Contains(b, bad) {
			t.Errorf("%s listed", bad)
		}
	}
	// mounted once, unmounted once, nothing deleted
	if countCalls(u.fr, "sudo -n /h usb-mount "+usbDev) != 1 || countCalls(u.fr, "sudo -n /h usb-umount") != 1 {
		t.Errorf("calls = %v", u.fr.called())
	}
	if nb := u.usbPost("/usb/update-list", "/dev/nope", "").Body.String(); !strings.Contains(nb, "This USB stick is not available.") || strings.Contains(nb, "good.esu") {
		t.Errorf("unknown device: %s", nb)
	}
}

func TestUSBUseStagesChecksAndUnmounts(t *testing.T) {
	u := newUpdEnv(t)
	stick := u.withStick(t)
	data := u.bundleBytes(t, u.key, "rpi4", "1.2.0")
	os.WriteFile(filepath.Join(stick, "good.esu"), data, 0o644)
	w := u.usbPost("/usb/update", usbDev, "good.esu")
	if w.Code != 200 || w.Header().Get("HX-Redirect") != "/system#updates" {
		t.Fatalf("status %d headers %v body %s", w.Code, w.Header(), w.Body)
	}
	got, err := os.ReadFile(u.staged())
	if err != nil || !bytes.Equal(got, data) {
		t.Fatalf("staged: %v", err)
	}
	if countCalls(u.fr, "sudo -n /h usb-umount") != 1 || u.installCalls() != 0 {
		t.Errorf("calls = %v", u.fr.called())
	}
	if _, err := os.Stat(filepath.Join(stick, "good.esu")); err != nil {
		t.Error("stick file removed")
	}
}

func TestUSBUseRefusals(t *testing.T) {
	u := newUpdEnv(t)
	stick := u.withStick(t)
	good := u.bundleBytes(t, u.key, "rpi4", "1.2.0")
	os.WriteFile(filepath.Join(stick, "good.esu"), good, 0o644)
	os.Symlink(filepath.Join(stick, "good.esu"), filepath.Join(stick, "link.esu"))
	os.WriteFile(filepath.Join(stick, "bad.esu"), []byte("junk"), 0o644)
	os.WriteFile(filepath.Join(stick, "old.esu"), u.bundleBytes(t, u.key, "rpi4", "0.9.0"), 0o644)
	syscall.Mkfifo(filepath.Join(stick, "fifo.esu"), 0o644)
	if f, err := os.Create(filepath.Join(stick, "huge.esu")); err == nil {
		f.Truncate(314572800 + 1) // sparse
		f.Close()
	}
	tests := []struct{ name, dev, file, want string }{
		{"symlink", usbDev, "link.esu", "not a valid update bundle"},
		{"fifo", usbDev, "fifo.esu", "not a valid update bundle"},
		{"junk", usbDev, "bad.esu", "not a valid update bundle"},
		{"older", usbDev, "old.esu", "already installed or older"},
		{"missing", usbDev, "none.esu", "could not be copied"},
		{"too big", usbDev, "huge.esu", "The update file is too big."},
		{"path", usbDev, "../x.esu", "file name is not allowed"},
		{"other extension", usbDev, "good.txt", "file name is not allowed"},
		{"unknown stick", "/dev/nope", "good.esu", "not available"},
	}
	for _, tc := range tests {
		w := u.usbPost("/usb/update", tc.dev, tc.file)
		if w.Code < 400 || !strings.Contains(w.Header().Get("HX-Trigger"), tc.want) {
			t.Errorf("%s: status %d trigger %q", tc.name, w.Code, w.Header().Get("HX-Trigger"))
		}
		if _, err := os.Stat(u.staged()); !errors.Is(err, os.ErrNotExist) {
			t.Errorf("%s: staged file exists", tc.name)
			os.Remove(u.staged())
		}
	}
	if b, _ := os.ReadFile(filepath.Join(stick, "bad.esu")); string(b) != "junk" {
		t.Error("stick changed")
	}
	// every mount was unmounted again
	if m, n := countCalls(u.fr, "sudo -n /h usb-mount "+usbDev), countCalls(u.fr, "sudo -n /h usb-umount"); m != n {
		t.Errorf("mounts %d umounts %d", m, n)
	}
}

func TestUSBUseOldImageAndOff(t *testing.T) {
	u := newUpdEnv(t)
	stick := u.withStick(t)
	os.WriteFile(filepath.Join(stick, "good.esu"), u.bundleBytes(t, u.key, "rpi4", "1.2.0"), 0o644)
	u.d.UpdateSigners = []string{filepath.Join(t.TempDir(), "none")}
	u.rebuild()
	w := u.usbPost("/usb/update", usbDev, "good.esu")
	if !strings.Contains(w.Header().Get("HX-Trigger"), "Updates are off") || countCalls(u.fr, "sudo -n /h usb-mount "+usbDev) != 0 {
		t.Errorf("off: %q %v", w.Header().Get("HX-Trigger"), u.fr.called())
	}
	u.d.UpdateSigners = []string{u.signers}
	u.fr.errs[dpkgLine] = exitErr(1)
	u.rebuild()
	w = u.usbPost("/usb/update", usbDev, "good.esu")
	if !strings.Contains(w.Header().Get("HX-Trigger"), "cannot install updates yet") {
		t.Errorf("old: %q", w.Header().Get("HX-Trigger"))
	}
}

func TestUpdateLeftoverOfInstalledVersionIsRemovedSilently(t *testing.T) {
	u := newUpdEnv(t)
	u.fr.out[dpkgLine] = "1.2.0 rpi4"
	u.setStatus(t, "ok 1.2.0")
	put := func(version string) {
		os.MkdirAll(filepath.Dir(u.staged()), 0o700)
		os.WriteFile(u.staged(), u.bundleBytes(t, u.key, "rpi4", version), 0o600)
	}
	put("1.2.0")
	b := u.get("/system").Body.String()
	if strings.Contains(b, "already installed") || strings.Contains(b, "Install update") || !strings.Contains(b, "Version 1.2.0 is installed.") {
		t.Errorf("leftover shown: %s", b)
	}
	if _, err := os.Stat(u.staged()); !errors.Is(err, os.ErrNotExist) {
		t.Error("leftover stays")
	}
	// another old version still gets the message
	put("1.1.0")
	if b := u.get("/system").Body.String(); !strings.Contains(b, "already installed or older") {
		t.Error("old version: no message")
	}
}

func TestUpdatePageSkipsCheckWhileStagingChanges(t *testing.T) {
	u := newUpdEnv(t)
	u.uploadBundle(bytes.NewReader(u.bundleBytes(t, u.key, "rpi4", "1.2.0")), true)
	u.srv.updMu.Lock()
	b := u.get("/partials/update-status").Body.String()
	u.srv.updMu.Unlock()
	if !strings.Contains(b, "Checking") || strings.Contains(b, "Install update") {
		t.Errorf("body = %s", b)
	}
	if _, err := os.Stat(u.staged()); err != nil {
		t.Errorf("file touched: %v", err)
	}
}

func TestUSBUnmountGetsFreshTimeAfterSlowCopy(t *testing.T) {
	u := newUpdEnv(t)
	stick := u.withStick(t)
	os.WriteFile(filepath.Join(stick, "good.esu"), u.bundleBytes(t, u.key, "rpi4", "1.2.0"), 0o644)
	// priv calls fail when their context has ended
	var expired int
	var mu sync.Mutex
	u.fr.hook = nil
	cr := ctxRunner{updRunner{u.fr}, func() { mu.Lock(); expired++; mu.Unlock() }}
	u.d.Runner = cr
	u.d.Priv = priv.Priv{R: cr, Helper: "/h"}
	u.rebuild()
	oldM, oldH := updMountTimeout, afterStickOpen
	updMountTimeout = 100 * time.Millisecond
	afterStickOpen = func() { time.Sleep(250 * time.Millisecond) } // longer than the mount time
	defer func() { updMountTimeout, afterStickOpen = oldM, oldH }()
	w := u.usbPost("/usb/update", usbDev, "good.esu")
	if w.Code != 200 {
		t.Fatalf("status %d trigger %q", w.Code, w.Header().Get("HX-Trigger"))
	}
	mu.Lock()
	defer mu.Unlock()
	if expired != 0 {
		t.Errorf("%d helper calls ran with an ended context", expired)
	}
	if countCalls(u.fr, "sudo -n /h usb-umount") != 1 {
		t.Errorf("calls = %v", u.fr.called())
	}
}

// ctxRunner fails every call whose context has ended and counts those calls.
type ctxRunner struct {
	updRunner
	onExpired func()
}

func (c ctxRunner) Run(ctx context.Context, w io.Writer, name string, args ...string) error {
	if name == "sudo" && ctx.Err() != nil {
		c.onExpired()
		return ctx.Err()
	}
	return c.updRunner.Run(ctx, w, name, args...)
}
