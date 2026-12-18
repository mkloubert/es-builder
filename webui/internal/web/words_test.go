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
	"errors"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"

	"emulationstation/webui/internal/bios"
	"emulationstation/webui/internal/jobs"
	"emulationstation/webui/internal/sysinfo"
)

// tpl returns the source of an embedded template.
func tpl(t *testing.T, name string) string {
	t.Helper()
	b, err := assets.ReadFile("templates/" + name)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// Spec 6.5: the words table, row by row (old text gone, new text there).
func TestPlainWords(t *testing.T) {
	for _, c := range []struct{ file, old, new string }{
		{"partials/status.html", "Restart ES<", "Restart EmulationStation<"},
		{"partials/status.html", "Start ES<", "Start EmulationStation<"},
		{"partials/status.html", "Stop ES<", "Stop EmulationStation<"},
		{"partials/status.html", `>Load</dt>`, `>CPU load</dt>`},
		{"partials/status.html", `{{printf "%.2f" .Info.Load1}}<`, `{{printf "%.2f" .Info.Load1}} (1 min)<`},
		{"partials/system_shared.html", `"Banned addresses"`, `"Blocked logins"`},
		{"partials/system_shared.html", "No banned addresses.", "Addresses that are blocked after 5 wrong logins."},
		{"partials/update.html", `>Packages</dt>`, `>Included packages</dt>`},
		{"layout.html", "Please renew it", "The person who builds the images can make a new one with ./build.sh cert."},
		{"partials/custom_ui.html", "{{.Err}}", "Details are in the web UI log (System → Logs)."},
		{"job.html", `data-err=`, "The job failed. The log below shows what happened."},
		{"bios.html", `name="target"`, "This is a different version of the file. Some games may not start. Try another file."},
	} {
		src := tpl(t, c.file)
		if strings.Contains(src, c.old) {
			t.Errorf("%s still has %q", c.file, c.old)
		}
		if !strings.Contains(src, c.new) {
			t.Errorf("%s lacks %q", c.file, c.new)
		}
	}
	// GUID only in "Technical details".
	ctl := tpl(t, "controllers.html")
	if !regexp.MustCompile(`(?s)<details[^>]*>\s*<summary[^>]*>Technical details</summary>.*?\{\{\.GUID\}\}.*?</details>`).MatchString(ctl) {
		t.Error("controllers: the GUID must be inside a <details> \"Technical details\"")
	}
	// The PIN note is next to the Scan button, not in the collapsed help.
	bt := tpl(t, "partials/bluetooth.html")
	note := "This device accepts pairing requests without a PIN while it scans."
	if i, d := strings.Index(bt, note), strings.Index(bt, "<details"); i < 0 || d < 0 || i > d {
		t.Error("bluetooth: the PIN note must come before the help <details>")
	}
	if strings.Contains(bt, "During scanning and pairing the device accepts") {
		t.Error("bluetooth: the old PIN note is still there")
	}
}

// Spec 6.5: "See the README" links to SOURCE_URL; the TLS banner too.
func TestReadmeLinks(t *testing.T) {
	d, _ := newDeps(t)
	d.Config().SourceURL = "https://github.com/mkloubert/es-builder"
	d.Sysinfo = sysinfo.Collector{Root: "../sysinfo/testdata/root", CertPath: writeCert(t, 10*24*time.Hour)}
	b := serve(NewHandler(d), authed(httptest.NewRequest("GET", "/", nil))).Body.String()
	if !strings.Contains(b, `The person who builds the images can make a new one with ./build.sh cert. <a href="https://github.com/mkloubert/es-builder#readme"`) {
		t.Error("TLS banner has no README link")
	}
	u := tpl(t, "partials/update.html")
	if !strings.Contains(u, `<a href="{{.SourceURL}}#readme"`) {
		t.Error("update section: See the README is no link")
	}
}

// A failed job never shows its raw error; the log has it.
func TestJobPageHidesRawError(t *testing.T) {
	e := newEnv(t)
	j := e.d.Jobs.Submit("test", "Test job", func(ctx context.Context, r jobs.Reporter) error {
		return errors.New("open /x: permission denied")
	})
	e.waitJob(t, j.ID)
	b := e.get("/jobs/" + j.ID).Body.String()
	if strings.Contains(b, `data-err=`) {
		t.Error("job page still passes the raw error")
	}
	logAttr := regexp.MustCompile(`data-log="([^"]*)"`).FindStringSubmatch(b)
	if logAttr == nil || !strings.Contains(logAttr[1], "Error: open /x: permission denied") {
		t.Errorf("the log must end with the error: %v", logAttr)
	}
	if !strings.Contains(b, "The job failed. The log below shows what happened.") {
		t.Error("no failure text")
	}
}

// A broken custom template shows no parse error text on the page.
func TestCustomUIErrorHasNoRawText(t *testing.T) {
	d, _ := newDeps(t)
	dir := t.TempDir()
	d.Config().UIDir = dir
	writeCustom(t, dir, map[string]string{"templates/dashboard.html": `{{define "content"}}{{.Nope`})
	s, h := newServer(d)
	raw := s.ui.Load().Err
	b := serve(h, authed(httptest.NewRequest("GET", "/system", nil))).Body.String()
	if raw == "" || strings.Contains(b, raw) {
		t.Errorf("raw error %q on the page", raw)
	}
	if !strings.Contains(b, "Custom templates have an error. The built-in web UI is in use.") {
		t.Error("no custom UI error text")
	}
}

// Spec 6.6: no target select; the BIOS head shows how many are missing.
func TestBiosFormAndMissingCount(t *testing.T) {
	e := newEnv(t)
	b := e.get("/bios").Body.String()
	if strings.Contains(b, `name="target"`) {
		t.Error("BIOS page still has the target select")
	}
	if !regexp.MustCompile(`<span class="panel-info">\d+ missing</span>`).MatchString(b) {
		t.Error("BIOS files head has no missing count")
	}
	// Only required files that are missing count: not optional ones, not a
	// wrong checksum, not files that are there.
	var want int
	dir := t.TempDir()
	e.cfg.Paths.BIOS = dir
	for i, r := range bios.Requirements {
		switch {
		case i == 0:
			_ = os.WriteFile(filepath.Join(dir, r.File), []byte("wrong"), 0o644) // mismatch or ok
		case !r.Optional && i%2 == 1:
			_ = os.MkdirAll(filepath.Dir(filepath.Join(dir, r.File)), 0o755)
			_ = os.WriteFile(filepath.Join(dir, r.File), []byte("x"), 0o644)
		}
	}
	for _, st := range bios.Check(dir) {
		if st.State == "missing" && !st.Optional {
			want++
		}
	}
	got := regexp.MustCompile(`<span class="panel-info">(\d+) missing</span>`).FindStringSubmatch(e.get("/bios").Body.String())
	if got == nil || got[1] != strconv.Itoa(want) {
		t.Errorf("missing count = %v, want %d", got, want)
	}
	// Nothing missing: no count.
	for _, r := range bios.Requirements {
		_ = os.MkdirAll(filepath.Dir(filepath.Join(dir, r.File)), 0o755)
		_ = os.WriteFile(filepath.Join(dir, r.File), []byte("x"), 0o644)
	}
	if b := e.get("/bios").Body.String(); strings.Contains(b, " missing</span>") {
		t.Error("count shown with nothing missing")
	}
}

// A list that could not be read shows no count ("0" would be wrong).
func TestBlockedLoginsNoCountOnError(t *testing.T) {
	e := newEnv(t)
	b := e.get("/system").Body.String()
	head := regexp.MustCompile(`(?s)<h2 id="bans-title" class="panel-title">Blocked logins</h2>(<span class="panel-info">[^<]*</span>)?`).FindStringSubmatch(b)
	if head == nil {
		t.Fatal("no Blocked logins head")
	}
	// The test device has no ban helper, so the list cannot be read.
	if !strings.Contains(b, "The list of blocked addresses could not be read.") {
		t.Fatal("expected the read error on the test device")
	}
	if head[1] != "" {
		t.Errorf("count shown with a read error: %q", head[1])
	}
}
