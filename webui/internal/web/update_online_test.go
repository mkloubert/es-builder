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
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"emulationstation/webui/internal/release"
)

// onlineEnv is an update env with a fake GitHub server and a checker that already checked.
func onlineEnv(t *testing.T, version string, asset func(w http.ResponseWriter, r *http.Request)) *updEnv {
	t.Helper()
	u := newUpdEnv(t)
	var gh *httptest.Server
	gh = httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.URL.Path, "/repos/") {
			fmt.Fprintf(w, `{"tag_name":"webui-v%s","assets":[{"name":"emustation-rpi4-%s.esu","size":100,"browser_download_url":"%s/dl/a.esu"}]}`, version, version, gh.URL)
			return
		}
		asset(w, r)
	}))
	t.Cleanup(gh.Close)
	pu, _ := url.Parse(gh.URL)
	rc := &release.Checker{URL: "https://github.com/o/r", Client: gh.Client(), APIBase: gh.URL,
		AllowHost: func(x *url.URL) bool { return x.Host == pu.Host },
		Probe:     func(context.Context) (string, string, bool) { return "1.0.0", "rpi4", true }}
	if _, err := rc.Check(context.Background()); err != nil {
		t.Fatal(err)
	}
	u.d.Release = rc
	u.rebuild()
	return u
}

func TestOnlineNoteAndButton(t *testing.T) {
	u := onlineEnv(t, "1.2.0", func(w http.ResponseWriter, r *http.Request) {})
	for _, p := range []string{"/system", "/"} {
		b := u.get(p).Body.String()
		if !strings.Contains(b, "Version 1.2.0 is available.") || !strings.Contains(b, `href="/system#updates"`) {
			t.Errorf("%s: note missing", p)
		}
	}
	b := u.get("/system").Body.String()
	for _, w := range []string{"Download update", "Last check:", "is available online"} {
		if !strings.Contains(b, w) {
			t.Errorf("missing %q", w)
		}
	}
}

func TestOnlineOffOnOldImageAndNoChecker(t *testing.T) {
	u := onlineEnv(t, "1.2.0", func(w http.ResponseWriter, r *http.Request) {})
	u.fr.errs[dpkgLine] = exitErr(1) // package not installed: old image
	if b := u.get("/system").Body.String(); strings.Contains(b, "Download update") || !strings.Contains(b, "This image cannot install updates yet.") {
		t.Error("old image must not offer a download")
	}
	if w := u.do("POST", "/system/update/download", nil); strings.Contains(w.Body.String(), "Download update") {
		t.Error("old image downloads")
	}
	u2 := newUpdEnv(t)
	if b := u2.get("/system").Body.String(); strings.Contains(b, "Download update") || strings.Contains(b, "is available.") {
		t.Error("no checker: no note")
	}
}

func TestOnlineDownloadStagesAndChecks(t *testing.T) {
	var u *updEnv
	var data []byte
	u = onlineEnv(t, "1.2.0", func(w http.ResponseWriter, r *http.Request) { w.Write(data) })
	data = u.bundleBytes(t, u.key, "rpi4", "1.2.0")
	w := u.do("POST", "/system/update/download", nil)
	b := w.Body.String()
	if w.Code != 200 || !strings.Contains(b, "Install update") || !strings.Contains(b, "1.2.0") {
		t.Fatalf("status %d body %s", w.Code, b)
	}
	if _, err := os.Stat(u.staged()); err != nil {
		t.Fatal(err)
	}
	if u.installCalls() != 0 {
		t.Error("download must not install")
	}
	ents, _ := os.ReadDir(u.cfg.Paths.StateDir + "/update")
	if len(ents) != 1 {
		t.Errorf("staging folder: %v", ents)
	}
}

func TestOnlineDownloadBadBundleIsDeleted(t *testing.T) {
	u := onlineEnv(t, "1.2.0", func(w http.ResponseWriter, r *http.Request) { w.Write([]byte(strings.Repeat("x", 100))) })
	b := u.do("POST", "/system/update/download", nil).Body.String()
	if !strings.Contains(b, "The update file is not a valid update bundle.") {
		t.Errorf("body %s", b)
	}
	if _, err := os.Stat(u.staged()); err == nil {
		t.Error("bad file stays")
	}
}

func TestOnlineDownloadFailureShowsGeneralText(t *testing.T) {
	u := onlineEnv(t, "1.2.0", func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(500) })
	b := u.do("POST", "/system/update/download", nil).Body.String()
	if !strings.Contains(b, "The update could not be downloaded. Try again.") || strings.Contains(b, "500") || strings.Contains(b, "release:") {
		t.Errorf("body %s", b)
	}
	if _, err := os.Stat(u.staged()); err == nil {
		t.Error("file staged")
	}
}

func TestOnlineDownloadRefusedWhenRunningOrNotNewer(t *testing.T) {
	called := 0
	u := onlineEnv(t, "1.2.0", func(w http.ResponseWriter, r *http.Request) { called++ })
	u.setStatus(t, "running 1.2.0")
	b := u.do("POST", "/system/update/download", nil).Body.String()
	if called != 0 || strings.Contains(b, "Install update") {
		t.Errorf("downloaded while running (%d)", called)
	}
	// installed version moved on: nothing newer
	u.setStatus(t, "ok 1.2.0")
	u.fr.out[dpkgLine] = "1.2.0 rpi4"
	u.do("POST", "/system/update/download", nil)
	if called != 0 {
		t.Errorf("downloaded a version that is installed (%d)", called)
	}
}

func TestOnlineNoteOffWithoutSigners(t *testing.T) {
	u := onlineEnv(t, "1.2.0", func(w http.ResponseWriter, r *http.Request) {})
	u.d.UpdateSigners = []string{filepath.Join(t.TempDir(), "none")}
	u.rebuild()
	b := u.get("/system").Body.String()
	if strings.Contains(b, "is available") || strings.Contains(b, "Download update") || !strings.Contains(b, "Updates are off.") {
		t.Errorf("updates off, but online offer shown")
	}
}

func TestOnlineDownloadKeepsFileStagedMeanwhile(t *testing.T) {
	var u *updEnv
	u = onlineEnv(t, "1.2.0", func(w http.ResponseWriter, r *http.Request) {
		// an upload lands while the download runs
		os.MkdirAll(filepath.Dir(u.staged()), 0o700)
		os.WriteFile(u.staged(), []byte("UPLOADED"), 0o600)
		w.Write(u.bundleBytes(t, u.key, "rpi4", "1.2.0"))
	})
	b := u.do("POST", "/system/update/download", nil).Body.String()
	if !strings.Contains(b, "Discard the staged update file first.") {
		t.Errorf("body %s", b)
	}
	// the staged check may delete the bad upload; the download itself must not have replaced it
	if d, err := os.ReadFile(u.staged()); err == nil && string(d) != "UPLOADED" {
		t.Errorf("staged file replaced: %d bytes", len(d))
	}
	ents, _ := os.ReadDir(filepath.Dir(u.staged()))
	for _, e := range ents {
		if strings.HasPrefix(e.Name(), ".download-") {
			t.Errorf("temp left: %s", e.Name())
		}
	}
}
