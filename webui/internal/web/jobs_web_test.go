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
	"net/http"
	"net/url"
	"strings"
	"testing"

	"emulationstation/webui/internal/jobs"
)

// blockJob submits a job that runs until the test ends or it is stopped.
func (e *env) blockJob(t *testing.T, kind string, opts ...jobs.Option) jobs.Job {
	t.Helper()
	stop := make(chan struct{})
	started := make(chan struct{})
	t.Cleanup(func() { close(stop) })
	j := e.d.Jobs.Submit(kind, "Long job", func(ctx context.Context, r jobs.Reporter) error {
		close(started)
		select {
		case <-stop:
			return nil
		case <-ctx.Done():
			return ctx.Err()
		}
	}, opts...)
	<-started
	return j
}

func TestJobCancelRoute(t *testing.T) {
	e := newEnv(t)
	j := e.blockJob(t, "scrape", jobs.Cancelable())
	w := e.do("POST", "/jobs/"+j.ID+"/cancel", url.Values{})
	if w.Code != http.StatusOK {
		t.Fatalf("cancel = %d %q", w.Code, w.Header().Get("HX-Trigger"))
	}
	if tm := toastFull(t, w.Header().Get("HX-Trigger")); tm.Kind != toastOK || tm.Msg != "The job is stopping." {
		t.Errorf("toast %+v", tm)
	}
	if got := e.waitJob(t, j.ID); got.Status != jobs.StatusAborted {
		t.Errorf("status %s", got.Status)
	}
	// already ended
	w = e.do("POST", "/jobs/"+j.ID+"/cancel", url.Values{})
	if w.Code != http.StatusConflict || toastOf(t, w.Header().Get("HX-Trigger")) != "This job has already ended." {
		t.Errorf("ended: %d %q", w.Code, w.Header().Get("HX-Trigger"))
	}
	// unknown
	if w := e.do("POST", "/jobs/nope/cancel", url.Values{}); w.Code != http.StatusNotFound {
		t.Errorf("unknown: %d", w.Code)
	}
}

func TestJobCancelRefusesApt(t *testing.T) {
	e := newEnv(t)
	j := e.blockJob(t, "apt", jobs.NoSteps())
	w := e.do("POST", "/jobs/"+j.ID+"/cancel", url.Values{})
	if w.Code != http.StatusConflict {
		t.Fatalf("code %d", w.Code)
	}
	tm := toastFull(t, w.Header().Get("HX-Trigger"))
	if tm.Kind != toastError || tm.Msg != "This job cannot be stopped." {
		t.Errorf("toast %+v", tm)
	}
	if got, _ := e.d.Jobs.Get(j.ID); got.Status != jobs.StatusRunning {
		t.Errorf("status %s", got.Status)
	}
}

func TestJobPageStopButtonAndSteps(t *testing.T) {
	e := newEnv(t)
	sc := e.blockJob(t, "scrape", jobs.Cancelable())
	b := e.get("/jobs/" + sc.ID).Body.String()
	for _, want := range []string{
		`hx-post="/jobs/` + sc.ID + `/cancel"`,
		`data-confirm-label="Stop"`,
		`Stop this job? Work that is done stays done.`,
		`data-steps="true"`,
	} {
		if !strings.Contains(b, want) {
			t.Errorf("scrape job page misses %q", want)
		}
	}
	apt := e.d.Jobs.Submit("apt", "Upgrade packages", func(ctx context.Context, r jobs.Reporter) error { return nil },
		jobs.NoSteps(), jobs.WithLink("/system#updates"))
	b = e.get("/jobs/" + apt.ID).Body.String()
	if strings.Contains(b, "/cancel") {
		t.Error("apt job page has a Stop button")
	}
	if !strings.Contains(b, `data-steps="false"`) || !strings.Contains(b, "bar-indeterminate") {
		t.Error("apt job page shows a percent bar")
	}
}

func TestJobPageNextLinkByKind(t *testing.T) {
	cases := []struct {
		kind, link, label string
	}{
		{"scrape", "/games/snes", "Back to games"},
		{"apt", "/system#updates", "Back to System"},
		{"usb-import", "/upload/abc", "Review files"},
	}
	for _, c := range cases {
		e := newEnv(t)
		j := e.d.Jobs.Submit(c.kind, "x", func(ctx context.Context, r jobs.Reporter) error { return nil }, jobs.WithLink(c.link))
		e.waitJob(t, j.ID)
		b := e.get("/jobs/" + j.ID).Body.String()
		if !strings.Contains(b, `href="`+c.link+`"`) || !strings.Contains(b, c.label) {
			t.Errorf("%s: no %q link to %s", c.kind, c.label, c.link)
		}
		if strings.Contains(b, "Go to games") {
			t.Errorf("%s: the fixed Go to games link is still there", c.kind)
		}
	}
}

func TestSubmitSetsJobOptions(t *testing.T) {
	e := newEnv(t)
	cfg := e.d.Config()
	srv, _ := newServer(e.d)
	one := srv.submitScrape(cfg, "x", map[string][]string{"snes": {"a.sfc"}})
	two := srv.submitScrape(cfg, "x", map[string][]string{"snes": {"a.sfc"}, "psx": {"b.cue"}})
	if !one.Cancelable || one.Link != "/games/snes" || two.Link != "/games" {
		t.Errorf("scrape: %+v / %+v", one, two)
	}
	w := e.do("POST", "/system/upgrade", url.Values{})
	id := strings.TrimPrefix(w.Header().Get("HX-Redirect"), "/jobs/")
	apt, ok := e.d.Jobs.Get(id)
	if !ok || apt.Cancelable || apt.Steps || apt.Link != "/system#updates" {
		t.Errorf("apt: %+v", apt)
	}
}

func TestRunningJobsInLayout(t *testing.T) {
	e := newEnv(t)
	if b := e.get("/games").Body.String(); strings.Contains(b, "job running") {
		t.Error("no job runs, but the layout says so")
	}
	j := e.blockJob(t, "scrape", jobs.Cancelable())
	b := e.get("/games").Body.String()
	if strings.Count(b, `href="/jobs/`+j.ID+`"`) < 2 || !strings.Contains(b, "1 job running") {
		t.Error("layout misses the running job link (sidebar and phone bar)")
	}
	e.d.Jobs.Submit("scrape", "y", func(ctx context.Context, r jobs.Reporter) error { return nil })
	if b := e.get("/games").Body.String(); !strings.Contains(b, "2 jobs running") {
		t.Error("no count for two jobs")
	}
}

func TestUSBPageLinksRunningImport(t *testing.T) {
	e := newEnv(t)
	e.withUSB(t, usbList2)
	j := e.blockJob(t, "usb-import", jobs.Cancelable())
	b := e.get("/usb").Body.String()
	if !strings.Contains(b, `<a href="/jobs/`+j.ID+`"`) {
		t.Error("USB page does not link the import job")
	}
}

// The jobs link updates itself while jobs run (spec 11.1).
func TestJobsPartialPolls(t *testing.T) {
	e := newEnv(t)
	for _, place := range []string{"side", "bar"} {
		b := e.get("/partials/jobs?place=" + place).Body.String()
		if !strings.Contains(b, `id="jobs-`+place+`"`) || strings.Contains(b, "hx-get") || strings.Contains(b, "job running") {
			t.Errorf("%s without jobs: %s", place, b)
		}
	}
	j := e.blockJob(t, "scrape", jobs.Cancelable())
	for _, place := range []string{"side", "bar"} {
		b := e.get("/partials/jobs?place=" + place).Body.String()
		for _, want := range []string{`id="jobs-` + place + `"`, `hx-get="/partials/jobs?place=` + place + `"`, `every 5s`, `hx-swap="outerHTML"`, `href="/jobs/` + j.ID + `"`, "1 job running"} {
			if !strings.Contains(b, want) {
				t.Errorf("%s: misses %q", place, want)
			}
		}
	}
	if w := e.get("/partials/jobs?place=x"); w.Code != http.StatusBadRequest {
		t.Errorf("bad place: %d", w.Code)
	}
	b := e.get("/games").Body.String()
	if !strings.Contains(b, `id="jobs-side"`) || !strings.Contains(b, `id="jobs-bar"`) {
		t.Error("layout misses a jobs wrapper")
	}
	if strings.Contains(b, `class="btn btn-icon ml-auto" aria-label="Open menu"`) {
		t.Error("the burger still has ml-auto")
	}
}

// Without jobs the layout still has the (empty) wrappers, without polling.
func TestJobsWrappersWithoutJobs(t *testing.T) {
	e := newEnv(t)
	b := e.get("/games").Body.String()
	if !strings.Contains(b, `id="jobs-side"`) || !strings.Contains(b, `id="jobs-bar"`) || strings.Contains(b, `hx-get="/partials/jobs`) {
		t.Error("wrappers missing, or they poll without jobs")
	}
}
