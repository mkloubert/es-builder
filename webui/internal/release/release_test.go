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
package release

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

type fake struct {
	srv    *httptest.Server
	status int
	body   string
	hits   atomic.Int32
	ua     atomic.Value
	accept atomic.Value
	asset  func(w http.ResponseWriter, r *http.Request)
}

func newFake(t *testing.T) *fake {
	f := &fake{status: 200}
	f.srv = httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.hits.Add(1)
		if strings.HasPrefix(r.URL.Path, "/repos/") {
			f.ua.Store(r.Header.Get("User-Agent"))
			f.accept.Store(r.Header.Get("Accept"))
			if r.Header.Get("Authorization") != "" {
				t.Error("token sent")
			}
			w.WriteHeader(f.status)
			fmt.Fprint(w, f.body)
			return
		}
		if f.asset != nil {
			f.asset(w, r)
			return
		}
		fmt.Fprint(w, "BUNDLE")
	}))
	t.Cleanup(f.srv.Close)
	return f
}

func (f *fake) checker(t *testing.T, installed string) *Checker {
	u, _ := url.Parse(f.srv.URL)
	c := &Checker{
		URL: "https://github.com/o/r", Target: "rpi4", Installed: func() string { return installed },
		Client: f.srv.Client(), Version: "1.2.3", APIBase: f.srv.URL,
		AllowHost: func(x *url.URL) bool { return x.Scheme == "https" && x.Host == u.Host },
	}
	return c
}

func rel(f *fake, tag string, extra string, assets ...string) {
	var as []string
	for _, a := range assets {
		as = append(as, fmt.Sprintf(`{"name":%q,"size":6,"browser_download_url":"%s/dl/%s"}`, a, f.srv.URL, a))
	}
	f.body = fmt.Sprintf(`{"tag_name":%q%s,"assets":[%s]}`, tag, extra, strings.Join(as, ","))
}

func TestCheckRows(t *testing.T) {
	cases := []struct {
		name, installed, tag, extra string
		assets                      []string
		want                        string
	}{
		{"newer for this target", "1.0.0", "webui-v1.1.0", "", []string{"emustation-rpi4-1.1.0.esu"}, "1.1.0"},
		{"same version", "1.1.0", "webui-v1.1.0", "", []string{"emustation-rpi4-1.1.0.esu"}, ""},
		{"older version", "1.2.0", "webui-v1.1.0", "", []string{"emustation-rpi4-1.1.0.esu"}, ""},
		{"other target only", "1.0.0", "webui-v1.1.0", "", []string{"emustation-vm-amd64-1.1.0.esu"}, ""},
		{"asset of another version", "1.0.0", "webui-v1.1.0", "", []string{"emustation-rpi4-1.0.5.esu"}, ""},
		{"no assets", "1.0.0", "webui-v1.1.0", "", nil, ""},
		{"draft", "1.0.0", "webui-v1.1.0", `,"draft":true`, []string{"emustation-rpi4-1.1.0.esu"}, ""},
		{"prerelease", "1.0.0", "webui-v1.1.0", `,"prerelease":true`, []string{"emustation-rpi4-1.1.0.esu"}, ""},
		{"foreign tag", "1.0.0", "v1.1.0", "", []string{"emustation-rpi4-1.1.0.esu"}, ""},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := newFake(t)
			rel(f, tc.tag, tc.extra, tc.assets...)
			c := f.checker(t, tc.installed)
			info, err := c.Check(context.Background())
			if err != nil {
				t.Fatal(err)
			}
			if info.Version != tc.want {
				t.Fatalf("version %q, want %q", info.Version, tc.want)
			}
			if tc.want != "" && (info.Size != 6 || !strings.HasSuffix(info.AssetURL, "emustation-rpi4-1.1.0.esu") || info.CheckedAt.IsZero()) {
				t.Fatalf("bad info %+v", info)
			}
			if f.ua.Load() != "emustation-webui/1.2.3" || f.accept.Load() != "application/vnd.github+json" {
				t.Fatalf("headers %v %v", f.ua.Load(), f.accept.Load())
			}
		})
	}
}

func TestCheckRateLimitKeepsLastGood(t *testing.T) {
	f := newFake(t)
	rel(f, "webui-v1.1.0", "", "emustation-rpi4-1.1.0.esu")
	c := f.checker(t, "1.0.0")
	if _, err := c.Check(context.Background()); err != nil {
		t.Fatal(err)
	}
	f.status = 403
	if _, err := c.Check(context.Background()); err == nil {
		t.Fatal("want error")
	}
	info, at, ok := c.LastGood()
	if !ok || info.Version != "1.1.0" || at.IsZero() || !c.Failed() {
		t.Fatalf("last good %+v %v %v failed=%v", info, at, ok, c.Failed())
	}
}

func TestCheckNoGoodBeforeFirstSuccess(t *testing.T) {
	f := newFake(t)
	f.status = 500
	c := f.checker(t, "1.0.0")
	if _, err := c.Check(context.Background()); err == nil {
		t.Fatal("want error")
	}
	if _, _, ok := c.LastGood(); ok {
		t.Fatal("no good answer yet")
	}
}

func TestCheckOff(t *testing.T) {
	f := newFake(t)
	for _, u := range []string{"", "http://github.com/o/r", "https://evil.example/o/r", "https://github.com/o/r.git", "https://github.com/o/r/x"} {
		c := f.checker(t, "1.0.0")
		c.URL = u
		if _, err := c.Check(context.Background()); err != ErrOff {
			t.Errorf("%q: err %v, want ErrOff", u, err)
		}
	}
	c := f.checker(t, "")
	if _, err := c.Check(context.Background()); err != ErrOff {
		t.Errorf("no installed version: %v", err)
	}
	c = f.checker(t, "1.0.0")
	c.Probe = func(context.Context) (string, string, bool) { return "", "", false }
	if _, err := c.Check(context.Background()); err != ErrOff {
		t.Errorf("old image: %v", err)
	}
	if f.hits.Load() != 0 {
		t.Fatalf("server was asked %d times", f.hits.Load())
	}
}

func TestCheckBigAssetRefused(t *testing.T) {
	f := newFake(t)
	f.body = fmt.Sprintf(`{"tag_name":"webui-v1.1.0","assets":[{"name":"emustation-rpi4-1.1.0.esu","size":%d,"browser_download_url":"%s/x"}]}`, MaxBytes+1, f.srv.URL)
	c := f.checker(t, "1.0.0")
	if _, err := c.Check(context.Background()); err != ErrTooBig {
		t.Fatalf("err %v", err)
	}
}

func TestCheckAssetForeignHostRefused(t *testing.T) {
	f := newFake(t)
	f.body = `{"tag_name":"webui-v1.1.0","assets":[{"name":"emustation-rpi4-1.1.0.esu","size":6,"browser_download_url":"https://evil.example/a.esu"}]}`
	c := f.checker(t, "1.0.0")
	if _, err := c.Check(context.Background()); err != ErrHost {
		t.Fatalf("err %v", err)
	}
}

func TestDownloadAtomicAndLimits(t *testing.T) {
	f := newFake(t)
	rel(f, "webui-v1.1.0", "", "emustation-rpi4-1.1.0.esu")
	c := f.checker(t, "1.0.0")
	info, err := c.Check(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	dst := filepath.Join(dir, "got.esu")
	if err := c.Download(context.Background(), info, dst); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(dst); string(b) != "BUNDLE" {
		t.Fatalf("content %q", b)
	}
	if es, _ := os.ReadDir(dir); len(es) != 1 {
		t.Fatalf("leftover files: %v", es)
	}

	// a failing server leaves no file and keeps an older dst
	f.asset = func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(404) }
	dst2 := filepath.Join(t.TempDir(), "x.esu")
	if err := c.Download(context.Background(), info, dst2); err == nil {
		t.Fatal("want error")
	}
	if _, err := os.Stat(dst2); err == nil {
		t.Fatal("file after error")
	}

	// the real size is checked, not the one of the API: stream more than the limit
	old := info
	old.Size = 6
	f.asset = func(w http.ResponseWriter, r *http.Request) {
		chunk := make([]byte, 1<<20)
		for i := 0; i < 301; i++ {
			if _, err := w.Write(chunk); err != nil {
				return
			}
		}
	}
	d3 := t.TempDir()
	if err := c.Download(context.Background(), old, filepath.Join(d3, "b.esu")); err != ErrTooBig {
		t.Fatalf("err %v", err)
	}
	if es, _ := os.ReadDir(d3); len(es) != 0 {
		t.Fatalf("leftover files: %v", es)
	}

	// API size over the limit: no request at all
	f.hits.Store(0)
	big := info
	big.Size = MaxBytes + 1
	if err := c.Download(context.Background(), big, filepath.Join(d3, "c.esu")); err != ErrTooBig || f.hits.Load() != 0 {
		t.Fatalf("err %v hits %d", err, f.hits.Load())
	}
}

func TestDownloadRedirects(t *testing.T) {
	other := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "EVIL") }))
	defer other.Close()
	f := newFake(t)
	rel(f, "webui-v1.1.0", "", "emustation-rpi4-1.1.0.esu")
	c := f.checker(t, "1.0.0")
	info, err := c.Check(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	// redirect inside the allowed host works
	f.asset = func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/dl/final" {
			fmt.Fprint(w, "BUNDLE")
			return
		}
		http.Redirect(w, r, "/dl/final", http.StatusFound)
	}
	dir := t.TempDir()
	if err := c.Download(context.Background(), info, filepath.Join(dir, "a.esu")); err != nil {
		t.Fatal(err)
	}
	// redirect to a foreign host is refused (Review Focus 4)
	f.asset = func(w http.ResponseWriter, r *http.Request) { http.Redirect(w, r, other.URL+"/x", http.StatusFound) }
	if err := c.Download(context.Background(), info, filepath.Join(dir, "b.esu")); err == nil {
		t.Fatal("redirect to a foreign host must fail")
	}
	if _, err := os.Stat(filepath.Join(dir, "b.esu")); err == nil {
		t.Fatal("file written")
	}
	// redirect loop stops after 5
	f.asset = func(w http.ResponseWriter, r *http.Request) { http.Redirect(w, r, "/dl/loop", http.StatusFound) }
	if err := c.Download(context.Background(), info, filepath.Join(dir, "c.esu")); err == nil {
		t.Fatal("redirect loop must fail")
	}
	// redirect loop stops after 5 redirects (default of Go: 10)
	var loopHits atomic.Int32
	f.asset = func(w http.ResponseWriter, r *http.Request) {
		loopHits.Add(1)
		http.Redirect(w, r, "/dl/loop", http.StatusFound)
	}
	if err := c.Download(context.Background(), info, filepath.Join(dir, "c.esu")); err == nil {
		t.Fatal("redirect loop must fail")
	}
	if n := loopHits.Load(); n > 6 {
		t.Fatalf("%d requests in the loop, want at most 6", n)
	}
}

func TestCheckRedirectForeignRefused(t *testing.T) {
	f := newFake(t)
	// the API call itself must not follow a redirect to a foreign host either: the foreign
	// server answers with a VALID newer release, so only the redirect policy can refuse it
	foreign := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintf(w, `{"tag_name":"webui-v1.1.0","assets":[{"name":"emustation-rpi4-1.1.0.esu","size":6,"browser_download_url":"%s/a"}]}`, f.srv.URL)
	}))
	defer foreign.Close()
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, foreign.URL+"/repos/o/r/releases/latest", http.StatusFound)
	}))
	defer srv.Close()
	su, _ := url.Parse(srv.URL)
	fu, _ := url.Parse(foreign.URL)
	pool := x509.NewCertPool()
	pool.AddCert(srv.Certificate())
	pool.AddCert(foreign.Certificate())
	c2 := f.checker(t, "1.0.0")
	c2.APIBase = srv.URL
	c2.Client = &http.Client{Transport: &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool}}}
	c2.AllowHost = func(x *url.URL) bool { return x.Host == su.Host || x.Host == f.srv.Listener.Addr().String() }
	if fu.Host == su.Host {
		t.Fatal("test servers share a host")
	}
	if info, err := c2.Check(context.Background()); err == nil {
		t.Fatalf("API redirect to a foreign host must fail, got %+v", info)
	}
}

func TestDownloadForeignAssetURLRefused(t *testing.T) {
	f := newFake(t)
	c := f.checker(t, "1.0.0")
	f.hits.Store(0)
	dst := filepath.Join(t.TempDir(), "a.esu")
	for _, u := range []string{"https://evil.example/a.esu", "http://github.com/a.esu", "https://github.com.evil.example/a"} {
		info := Info{Version: "1.1.0", AssetURL: u, Size: 6}
		if err := c.Download(context.Background(), info, dst); err != ErrHost {
			t.Errorf("%s: err %v", u, err)
		}
	}
	if f.hits.Load() != 0 {
		t.Fatal("a request was made")
	}
	if _, err := os.Stat(dst); err == nil {
		t.Fatal("file written")
	}
}

func TestHostPolicy(t *testing.T) {
	c := &Checker{}
	for u, want := range map[string]bool{
		"https://github.com/a":                           true,
		"https://api.github.com/a":                       true,
		"https://objects.githubusercontent.com/a":        true,
		"https://release-assets.githubusercontent.com/a": true,
		"http://github.com/a":                            false,
		"https://github.com.evil.example/a":              false,
		"https://evilgithub.com/a":                       false,
		"https://githubusercontent.com/a":                false,
		"https://x.githubusercontent.com.evil.io/a":      false,
		"https://user@github.com/a":                      false,
		"https://github.com:8443/a":                      false,
		"ftp://github.com/a":                             false,
	} {
		pu, _ := url.Parse(u)
		if got := c.hostAllowed(pu); got != want {
			t.Errorf("%s: %v, want %v", u, got, want)
		}
	}
}

func TestLoop(t *testing.T) {
	f := newFake(t)
	rel(f, "webui-v1.1.0", "", "emustation-rpi4-1.1.0.esu")
	c := f.checker(t, "1.0.0")
	c.first, c.every = 10*time.Millisecond, 20*time.Millisecond
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { c.Loop(ctx); close(done) }()
	deadline := time.Now().Add(3 * time.Second)
	for f.hits.Load() < 2 && time.Now().Before(deadline) {
		time.Sleep(5 * time.Millisecond)
	}
	cancel()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("Loop did not stop")
	}
	if f.hits.Load() < 2 {
		t.Fatalf("only %d checks", f.hits.Load())
	}
	if _, _, ok := c.LastGood(); !ok {
		t.Fatal("no last good")
	}
}
