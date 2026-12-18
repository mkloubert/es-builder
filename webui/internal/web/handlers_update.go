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
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"time"

	"emulationstation/webui/internal/bundle"
	"emulationstation/webui/internal/priv"
	"emulationstation/webui/internal/release"
	"emulationstation/webui/internal/usb"
)

// handleHealthz answers the update health check. It is open to the loopback only.
func (s *Server) handleHealthz(w http.ResponseWriter, r *http.Request) {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	ip := net.ParseIP(host)
	if err != nil || ip == nil || !ip.IsLoopback() {
		http.NotFound(w, r)
		return
	}
	b, _ := json.Marshal(map[string]string{"version": s.d.Version})
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(append(b, '\n'))
}

// Texts of the update section.
const (
	msgUpdStagedFirst = "Discard the staged update file first."
	msgUpdDownload    = "The update could not be downloaded. Try again."
	msgUpdOld         = "This image cannot install updates yet. See the README."
	msgUpdCheckFail   = "The update file could not be checked. Try again."
	msgUpdRunning     = "An update is already running."
	msgUpdNoFile      = "There is no update file. Choose a file first."
	msgUpdStartFail   = "The update could not be started. Try again."
	msgUpdUpload      = "The upload failed. Try again."
	msgUpdNoMount     = "The USB stick could not be mounted. Check that it uses FAT32, exFAT or NTFS."
	msgUpdOK          = "Version %s is installed."
	msgUpdRunningNow  = "The update is running \u2026"
	msgUpdRolled      = "The update failed. The old version runs again."
	msgUpdFailed      = "The update failed. Connect with SSH and look at journalctl -u emulationstation-update."
	// Ruling: the web UI cannot see which files a bundle changed, so the hint is shown after
	// every successful update (the status file lives in /run, so a restart clears it).
	msgUpdRestartHint = "Restart the device to finish the update."

	updateTimeout  = 30 * time.Second
	updateMaxExtra = 1 << 20 // multipart overhead on top of the bundle size limit
	stagedName     = "incoming.esu"
	defaultStatus  = "update.status"
)

// defaultSigners are the signer files of the image (release key and device key).
var defaultSigners = []string{
	"/etc/emulationstation-system/signers/release",
	"/etc/emulationstation-system/signers/device",
}

// DefaultSigners returns the signer files of the image.
func DefaultSigners() []string { return append([]string(nil), defaultSigners...) }

func (s *Server) updateRoutes(mux *http.ServeMux) {
	mux.HandleFunc("POST /system/update/upload", s.handleUpdateUpload)
	mux.HandleFunc("POST /system/update/install", s.handleUpdateInstall)
	mux.HandleFunc("POST /system/update/discard", s.handleUpdateDiscard)
	mux.HandleFunc("POST /system/update/download", s.handleUpdateDownload)
	mux.HandleFunc("GET /partials/update-status", s.handleUpdateStatus)
	mux.HandleFunc("POST /usb/update-list", s.handleUSBUpdateList)
	mux.HandleFunc("POST /usb/update", s.handleUSBUpdate)
}

func (s *Server) signerFiles() []string {
	if s.d.UpdateSigners != nil {
		return s.d.UpdateSigners
	}
	return defaultSigners
}

// updateDir is the staging folder of the web user.
func (s *Server) updateDir() string { return filepath.Join(s.d.Config().Paths.StateDir, "update") }

func (s *Server) stagedPath() string { return filepath.Join(s.updateDir(), stagedName) }

func (s *Server) statusPath() string {
	if s.d.UpdateStatus != "" {
		return s.d.UpdateStatus
	}
	return filepath.Join(s.d.Config().Paths.RunDir, defaultStatus)
}

var statusRe = regexp.MustCompile(`^(running|ok|rolled-back|failed) ([0-9][A-Za-z0-9.+~]{0,63})$`)

// updateStatus reads the status file of the last update. kind is "" when there is none or it
// is not valid.
func (s *Server) updateStatus() (kind, version string) {
	f, err := os.OpenFile(s.statusPath(), os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return "", ""
	}
	defer f.Close()
	if fi, err := f.Stat(); err != nil || !fi.Mode().IsRegular() {
		return "", ""
	}
	b, _ := io.ReadAll(io.LimitReader(f, 256))
	line, _, _ := strings.Cut(string(b), "\n")
	m := statusRe.FindStringSubmatch(strings.TrimSpace(line))
	if m == nil {
		return "", ""
	}
	return m[1], m[2]
}

// updStaged is the check result of the staged bundle for the page.
type updStaged struct {
	Version, Target, Signer, Packages, Size string
}

// updView is the data of the update section.
type updView struct {
	Old, Off   bool   // old image, or no signer key
	SourceURL  string // README link on an old image ("" = none)
	Installed  string // installed bundle version
	Staged     *updStaged
	Problem    string
	Status     string // text of the status file
	StatusKind string // running, ok, rolled-back, failed or ""
	Running    bool
	Checking   bool // a change of the staged file is in progress
	Hint       string
	// online check (only when no file is staged)
	OnlineVersion, OnlineSize, OnlineChecked string
	OnlineFailed                             bool
}

func humanSize(n int64) string {
	if n >= 1<<20 {
		return fmt.Sprintf("%.1f MB", float64(n)/(1<<20))
	}
	return fmt.Sprintf("%.1f KB", float64(n)/1024)
}

// updateBase finds out whether this image can install updates. It returns the installed
// version and target. old is true for an image without the package or with the legacy helper.
func (s *Server) updateBase(ctx context.Context) (version, target string, old bool) {
	if s.d.Runner == nil || s.d.Priv.R == nil || s.d.Priv.Helper == priv.LegacyHelper {
		return "", "", true
	}
	ctx, cancel := context.WithTimeout(ctx, updateTimeout)
	defer cancel()
	version, target, err := bundle.Installed(ctx, s.d.Runner)
	if err != nil {
		if !errors.Is(err, bundle.ErrNoPackage) {
			s.logf("update: dpkg-query: %v", err)
		}
		return "", "", true
	}
	return version, target, false
}

// updateView builds the section. problem is a text of the action that just ran. started is
// true right after the helper started the install (the status file may not be there yet).
// With a staged file it checks the bundle again; a bad bundle is deleted.
func (s *Server) updateView(ctx context.Context, problem string, started, locked bool) updView {
	v := updView{Problem: problem}
	installed, target, old := s.updateBase(ctx)
	if old {
		v.Old = true
		if cfg := s.d.Config(); cfg != nil {
			v.SourceURL = safeSourceURL(cfg.SourceURL)
		}
		return v
	}
	v.Installed = installed
	kind, ver := s.updateStatus()
	v.StatusKind = kind
	switch kind {
	case "running":
		v.Status = msgUpdRunningNow
	case "ok":
		v.Status = fmt.Sprintf(msgUpdOK, ver)
		v.Hint = msgUpdRestartHint
	case "rolled-back":
		v.Status = msgUpdRolled
	case "failed":
		v.Status = msgUpdFailed
	}
	if started && kind != "running" {
		v.StatusKind, v.Status, v.Hint = "running", msgUpdRunningNow, ""
	}
	v.Running = v.StatusKind == "running"
	if !bundle.HasSigners(s.signerFiles()) {
		v.Off = true
		return v
	}
	if v.Running {
		return v
	}
	if !locked {
		// a page load must not delete a file that an upload has just renamed into place
		if !s.updMu.TryLock() {
			v.Checking = true
			return v
		}
		defer s.updMu.Unlock()
	}
	res, msg := s.checkStaged(ctx, installed, target)
	if res != nil {
		v.Staged = &updStaged{Version: res.Version, Target: res.Target, Signer: res.Signer,
			Packages: strings.Join(res.Packages, ", "), Size: humanSize(res.Size)}
	}
	if msg != "" && v.Problem == "" {
		v.Problem = msg
	}
	if res == nil {
		s.fillOnline(&v, installed)
	}
	return v
}

// fillOnline adds the result of the online check to the view.
func (s *Server) fillOnline(v *updView, installed string) {
	rc := s.d.Release
	if rc == nil {
		return
	}
	info, at, ok := rc.LastGood()
	v.OnlineFailed = rc.Failed()
	if ok {
		v.OnlineChecked = at.Local().Format("2006-01-02 15:04")
		if info.Version != "" && bundle.CompareVersions(info.Version, installed) > 0 {
			v.OnlineVersion, v.OnlineSize = info.Version, humanSize(info.Size)
		}
	}
}

// updateNote returns the newer version that the online check knows, or "". It does not run
// a check and does not touch dpkg: a restart after an install clears it.
func (s *Server) updateNote() string {
	if s.d.Release == nil || !bundle.HasSigners(s.signerFiles()) {
		return ""
	}
	info, _, ok := s.d.Release.LastGood()
	if !ok || info.Version == "" {
		return ""
	}
	return info.Version
}

// handleUpdateDownload downloads the update that the online check found and stages it like an
// upload. The version and address come from the check, never from the request.
func (s *Server) handleUpdateDownload(w http.ResponseWriter, r *http.Request) {
	if !s.dlBusy.CompareAndSwap(false, true) {
		s.updateRespond(w, r, msgUpdRunning, false)
		return
	}
	defer s.dlBusy.Store(false)
	rc := s.d.Release
	installed, _, old := s.updateBase(r.Context())
	if old || rc == nil || !bundle.HasSigners(s.signerFiles()) || s.updateBusy() {
		msg := ""
		if s.updateBusy() {
			msg = msgUpdRunning
		}
		s.updateRespond(w, r, msg, false)
		return
	}
	info, _, ok := rc.LastGood()
	if !ok || info.Version == "" || bundle.CompareVersions(info.Version, installed) <= 0 {
		s.updateRespond(w, r, "", false)
		return
	}
	dir := s.updateDir()
	tmp := filepath.Join(dir, fmt.Sprintf(".download-%d", s.now().UnixNano()))
	if err := rc.Download(r.Context(), info, tmp); err != nil {
		s.logf("update: download: %v", err)
		msg := msgUpdDownload
		if errors.Is(err, release.ErrTooBig) {
			msg = bundle.MsgTooBig
		}
		s.updateRespond(w, r, msg, false)
		return
	}
	defer os.Remove(tmp) // no-op after the rename
	s.updMu.Lock()
	defer s.updMu.Unlock()
	if s.updateBusy() {
		s.updateRespond(w, r, msgUpdRunning, false)
		return
	}
	// Ruling: a file that was staged while the download ran is never replaced — the user decides
	// (discard first) — cost if wrong: one more click.
	if _, err := os.Lstat(s.stagedPath()); err == nil {
		s.updateRespond(w, r, msgUpdStagedFirst, false)
		return
	}
	if err := os.Rename(tmp, s.stagedPath()); err != nil {
		s.logf("update: stage download: %v", err)
		s.updateRespond(w, r, msgUpdDownload, false)
		return
	}
	s.updateRespond(w, r, "", false) // checks the staged file; a problem deletes it
}

// checkStaged checks the staged bundle. It returns (nil, "") when nothing is staged. A bundle
// with a problem is deleted and the text of the problem is returned. An internal error keeps
// the file and returns a general text.
func (s *Server) checkStaged(ctx context.Context, installed, target string) (*bundle.CheckResult, string) {
	p := s.stagedPath()
	if _, err := os.Lstat(p); err != nil {
		return nil, ""
	}
	ctx, cancel := context.WithTimeout(ctx, updateTimeout)
	defer cancel()
	res, err := bundle.Check(ctx, s.d.Runner, p, target, installed, s.signerFiles())
	if err == nil {
		return &res, ""
	}
	var pr *bundle.Problem
	if errors.As(err, &pr) {
		if pr.Msg == bundle.MsgNotNewer && s.isInstalledLeftover(p) {
			_ = os.Remove(p)
			return nil, ""
		}
		_ = os.Remove(p)
		return nil, pr.Msg
	}
	s.logf("update: check: %v", err)
	return nil, msgUpdCheckFail
}

// isInstalledLeftover reports whether the staged bundle at p has the version of the last
// successful update (status "ok <version>"). Then it is a leftover and is removed without a
// message.
func (s *Server) isInstalledLeftover(p string) bool {
	kind, ver := s.updateStatus()
	if kind != "ok" {
		return false
	}
	m, err := bundle.Read(p, bundle.MaxBytes)
	return err == nil && m.Version == ver
}

// updateRespond answers a POST: the section for htmx, the System page otherwise.
func (s *Server) updateRespond(w http.ResponseWriter, r *http.Request, problem string, started bool) {
	v := s.updateView(r.Context(), problem, started, true)
	if isHTMX(r) {
		s.partial(w, http.StatusOK, "update_section", v)
		return
	}
	s.systemPage(w, r, v)
}

// writeStaged copies src to a temp file in the staging folder and renames it to incoming.esu.
// It stops after max bytes (bundle.MsgTooBig as a *bundle.Problem). A failed copy leaves no file.
func (s *Server) writeStaged(src io.Reader, max int64) error {
	dir := s.updateDir()
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".incoming-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name()) // no-op after the rename
	n, err := io.Copy(tmp, io.LimitReader(src, max+1))
	if err == nil && n > max {
		err = &bundle.Problem{Msg: bundle.MsgTooBig}
	}
	if err == nil {
		err = tmp.Sync()
	}
	if cerr := tmp.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		return err
	}
	return os.Rename(tmp.Name(), s.stagedPath())
}

// stageFailText maps an error of writeStaged or of a request body to a text for the user.
func (s *Server) stageFailText(err error) string {
	var pr *bundle.Problem
	var mbe *http.MaxBytesError
	switch {
	case errors.As(err, &pr):
		return pr.Msg
	case errors.As(err, &mbe):
		return bundle.MsgTooBig
	}
	s.logf("update: stage: %v", err)
	return msgUpdUpload
}

// updateBusy reports a running update (status file) and tells why a new file is refused.
func (s *Server) updateBusy() bool {
	k, _ := s.updateStatus()
	return k == "running"
}

// updateUnitLoaded reports that the update unit exists (an update really runs). Any error or an
// empty or "not-found" answer counts as "no".
func (s *Server) updateUnitLoaded(ctx context.Context) bool {
	var out bytes.Buffer
	if err := s.runner().Run(ctx, &out, "systemctl", "show", "-P", "LoadState", "emulationstation-update"); err != nil {
		return false
	}
	v := strings.TrimSpace(out.String())
	return v != "" && v != "not-found"
}

func (s *Server) handleUpdateUpload(w http.ResponseWriter, r *http.Request) {
	s.updMu.Lock()
	defer s.updMu.Unlock()
	if _, _, old := s.updateBase(r.Context()); old {
		s.updateRespond(w, r, "", false)
		return
	}
	if !bundle.HasSigners(s.signerFiles()) || s.updateBusy() {
		msg := ""
		if s.updateBusy() {
			msg = msgUpdRunning
		}
		s.updateRespond(w, r, msg, false)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, bundle.MaxBytes+updateMaxExtra)
	mr, err := r.MultipartReader()
	if err != nil {
		s.updateRespond(w, r, bundle.MsgInvalid, false)
		return
	}
	staged := false
	for {
		part, err := mr.NextPart()
		if err == io.EOF {
			break
		}
		if err != nil {
			s.updateRespond(w, r, s.stageFailText(err), false)
			return
		}
		if part.FormName() != "bundle" || part.FileName() == "" || staged {
			continue
		}
		if err := s.writeStaged(part, bundle.MaxBytes); err != nil {
			s.updateRespond(w, r, s.stageFailText(err), false)
			return
		}
		staged = true
	}
	if !staged {
		s.updateRespond(w, r, msgUpdNoFile, false)
		return
	}
	s.updateRespond(w, r, "", false) // checks the staged file; a problem deletes it
}

// exitCode returns the exit code inside err, or -1.
func exitCode(err error) int {
	var ec interface{ ExitCode() int }
	if errors.As(err, &ec) {
		return ec.ExitCode()
	}
	return -1
}

func (s *Server) handleUpdateInstall(w http.ResponseWriter, r *http.Request) {
	s.updMu.Lock()
	defer s.updMu.Unlock()
	installed, target, old := s.updateBase(r.Context())
	if old || !bundle.HasSigners(s.signerFiles()) {
		s.updateRespond(w, r, "", false)
		return
	}
	if s.updateBusy() {
		s.updateRespond(w, r, msgUpdRunning, true)
		return
	}
	res, msg := s.checkStaged(r.Context(), installed, target)
	if res == nil {
		if msg == "" {
			msg = msgUpdNoFile
		}
		s.updateRespond(w, r, msg, false)
		return
	}
	// the install goes on even if the browser goes away
	ctx, cancel := context.WithTimeout(context.WithoutCancel(r.Context()), updateTimeout)
	defer cancel()
	if err := s.d.Priv.UpdateInstall(ctx); err != nil {
		switch {
		case priv.IsUsage(err):
			_ = os.Remove(s.stagedPath())
			s.updateRespond(w, r, bundle.MsgInvalid, false)
		case exitCode(err) == 1 && s.updateUnitLoaded(ctx):
			s.updateRespond(w, r, msgUpdRunning, true)
		default:
			s.logf("update-install: %v", err)
			s.updateRespond(w, r, msgUpdStartFail, false)
		}
		return
	}
	// root uses its own copy; the staged file is not needed any more
	if err := os.Remove(s.stagedPath()); err != nil && !errors.Is(err, os.ErrNotExist) {
		s.logf("update: remove staged: %v", err)
	}
	s.updateRespond(w, r, "", true)
}

func (s *Server) handleUpdateDiscard(w http.ResponseWriter, r *http.Request) {
	s.updMu.Lock()
	defer s.updMu.Unlock()
	if s.updateBusy() {
		s.updateRespond(w, r, msgUpdRunning, true)
		return
	}
	if err := os.Remove(s.stagedPath()); err != nil && !errors.Is(err, os.ErrNotExist) {
		s.logf("update: discard: %v", err)
	}
	s.updateRespond(w, r, "", false)
}

func (s *Server) handleUpdateStatus(w http.ResponseWriter, r *http.Request) {
	s.partial(w, http.StatusOK, "update_section", s.updateView(r.Context(), "", false, false))
}

// usbUpdFile is one update file on a stick.
type usbUpdFile struct {
	Name, Size string
	TooBig     bool // bigger than the limit: listed, but cannot be used
}

type usbUpdList struct {
	Device string
	Files  []usbUpdFile
	Error  string
}

// usbUpdateDevice checks that device is one of the sticks and returns true if so.
func (s *Server) usbUpdateDevice(ctx context.Context, device string) (bool, string) {
	devs, err := s.usbDevices(ctx)
	if err != nil {
		s.logf("usb-list: %v", err)
		return false, msgUSBListFailed
	}
	for _, d := range devs {
		if d.Path == device {
			return true, ""
		}
	}
	return false, "This USB stick is not available."
}

// usbCopyTimeout is the time for the work on a mounted stick (copy of up to 300 MB);
// updMountTimeout is for the mount and for the unmount. Variables for tests.
var (
	usbCopyTimeout  = 15 * time.Minute
	updMountTimeout = usbEjectTimeout
	afterStickOpen  = func() {} // test hook: runs inside the copy
)

// withStick mounts the stick, runs fn on the mount folder and unmounts again. The caller holds
// usbMu. The mount, the work and the unmount each have their own time, and the unmount does
// not depend on the request or on the time the work used.
func (s *Server) withStick(r *http.Request, device string, fn func(ctx context.Context, mount string) error) (mounted bool, err error) {
	base := context.WithoutCancel(r.Context())
	mctx, mcancel := context.WithTimeout(base, updMountTimeout)
	mount, err := s.d.Priv.USBMount(mctx, device)
	mcancel()
	if err != nil {
		s.logf("usb-mount %s: %v", device, err)
		return false, err
	}
	defer func() {
		uctx, ucancel := context.WithTimeout(context.Background(), updMountTimeout)
		defer ucancel()
		if uerr := s.d.Priv.USBUmount(uctx); uerr != nil {
			s.logf("usb-umount: %v", uerr)
		}
	}()
	wctx, wcancel := context.WithTimeout(base, usbCopyTimeout)
	defer wcancel()
	return true, fn(wctx, mount)
}

// ctxReader stops reading when the context ends.
type ctxReader struct {
	ctx context.Context
	r   io.Reader
}

func (c ctxReader) Read(p []byte) (int, error) {
	if err := c.ctx.Err(); err != nil {
		return 0, err
	}
	return c.r.Read(p)
}

// handleUSBUpdateList shows the *.esu files in the root of a stick (mount, list, unmount).
func (s *Server) handleUSBUpdateList(w http.ResponseWriter, r *http.Request) {
	_ = r.ParseForm()
	device := r.PostFormValue("device")
	v := usbUpdList{Device: device}
	s.usbMu.Lock()
	defer s.usbMu.Unlock()
	switch {
	case s.usbBusy():
		v.Error = msgUSBBusy
	default:
		if ok, msg := s.usbUpdateDevice(r.Context(), device); !ok {
			v.Error = msg
			break
		}
		mounted, err := s.withStick(r, device, func(_ context.Context, mount string) error {
			files, err := usb.ListBundles(mount)
			for _, f := range files {
				v.Files = append(v.Files, usbUpdFile{Name: f.Name, Size: humanSize(f.Size), TooBig: f.Size > bundle.MaxBytes})
			}
			return err
		})
		if err != nil {
			s.logf("usb update list: %v", err)
			v.Files = nil
			v.Error = msgUpdNoMount
			if mounted {
				v.Error = "The USB stick could not be read."
			}
		}
	}
	s.partial(w, http.StatusOK, "usb_updates", v)
}

// handleUSBUpdate copies one *.esu file from a stick to the staging path and checks it.
func (s *Server) handleUSBUpdate(w http.ResponseWriter, r *http.Request) {
	_ = r.ParseForm()
	device, name := r.PostFormValue("device"), r.PostFormValue("name")
	if !usb.BundleNameRe.MatchString(name) {
		s.fail(w, r, http.StatusBadRequest, "This file name is not allowed.")
		return
	}
	s.usbMu.Lock()
	defer s.usbMu.Unlock()
	s.updMu.Lock()
	defer s.updMu.Unlock()
	if s.usbBusy() {
		s.fail(w, r, http.StatusConflict, msgUSBBusy)
		return
	}
	installed, target, old := s.updateBase(r.Context())
	switch {
	case old:
		s.fail(w, r, http.StatusConflict, msgUpdOld)
		return
	case !bundle.HasSigners(s.signerFiles()):
		s.fail(w, r, http.StatusConflict, bundle.MsgKeysOff)
		return
	case s.updateBusy():
		s.fail(w, r, http.StatusConflict, msgUpdRunning)
		return
	}
	if ok, msg := s.usbUpdateDevice(r.Context(), device); !ok {
		s.fail(w, r, http.StatusBadRequest, msg)
		return
	}
	mounted, err := s.withStick(r, device, func(ctx context.Context, mount string) error {
		f, _, err := usb.OpenBundle(mount, name, bundle.MaxBytes)
		if err != nil {
			return err
		}
		defer f.Close()
		afterStickOpen()
		return s.writeStaged(ctxReader{ctx, f}, bundle.MaxBytes)
	})
	if err != nil {
		var pr *bundle.Problem
		switch {
		case !mounted:
			s.fail(w, r, http.StatusInternalServerError, msgUpdNoMount)
		case errors.As(err, &pr):
			s.fail(w, r, http.StatusUnprocessableEntity, pr.Msg)
		case errors.Is(err, usb.ErrTooBig):
			s.fail(w, r, http.StatusUnprocessableEntity, bundle.MsgTooBig)
		case errors.Is(err, usb.ErrBundle):
			s.fail(w, r, http.StatusUnprocessableEntity, bundle.MsgInvalid)
		default:
			s.logf("usb update copy: %v", err)
			s.fail(w, r, http.StatusInternalServerError, "The file could not be copied from the USB stick.")
		}
		return
	}
	if res, msg := s.checkStaged(r.Context(), installed, target); res == nil {
		if msg == "" {
			msg = msgUpdCheckFail
		}
		s.fail(w, r, http.StatusUnprocessableEntity, msg)
		return
	}
	redirect(w, r, "/system#updates")
}
