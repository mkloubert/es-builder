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
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"

	"emulationstation/webui/internal/bundle"
)

const (
	// MaxBytes is the biggest bundle the device downloads (300 MB).
	MaxBytes = 314572800
	// maxAPIBytes limits the answer of the releases API.
	maxAPIBytes = 2 << 20
	maxRedirect = 5
	checkTime   = 30 * time.Second
	// DownloadTime is the time limit of one download.
	DownloadTime = 15 * time.Minute
	firstDelay   = 2 * time.Minute
	every        = 4 * time.Hour
	defaultAPI   = "https://api.github.com"
)

// Errors of the checker. The web UI shows a general text for all of them.
var (
	ErrOff     = errors.New("release: online check is off")
	ErrTooBig  = errors.New("release: asset is too big")
	ErrHost    = errors.New("release: address is not allowed")
	ErrStatus  = errors.New("release: bad answer of the server")
	ErrBadInfo = errors.New("release: bad release data")
)

var tagRe = regexp.MustCompile(`^webui-v([0-9]+\.[0-9]+\.[0-9]+)$`)
var targetRe = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,30}$`)

// Info is a newer version found online. A zero Info (Version "") means there is none.
type Info struct {
	Version   string
	AssetURL  string
	Size      int64
	CheckedAt time.Time
}

// Checker asks the GitHub releases of the update source. It never installs anything.
type Checker struct {
	URL       string                                                      // https://github.com/<owner>/<repo>; "" = off
	Target    string                                                      // target of this device, for example "rpi4"
	Installed func() string                                               // installed version
	Probe     func(ctx context.Context) (version, target string, ok bool) // replaces Target and Installed when set; ok=false: this image cannot update
	Client    *http.Client                                                // nil = a client with the system proxy settings and TLS checks
	Now       func() time.Time                                            // nil = time.Now
	Version   string                                                      // web UI version for the User-Agent

	APIBase   string                // for tests only
	AllowHost func(u *url.URL) bool // for tests only
	first     time.Duration         // for tests only
	every     time.Duration         // for tests only

	mu     sync.Mutex
	good   Info
	goodAt time.Time
	hasOK  bool
	failed bool
}

// hostAllowed <u> : reports whether u is an https address of an allowed GitHub host.
func (c *Checker) hostAllowed(u *url.URL) bool {
	if c.AllowHost != nil {
		return c.AllowHost(u)
	}
	if u.Scheme != "https" || u.User != nil {
		return false
	}
	h := strings.ToLower(u.Hostname())
	if u.Port() != "" && u.Port() != "443" {
		return false
	}
	switch h {
	case "github.com", "api.github.com", "objects.githubusercontent.com":
		return true
	}
	return strings.HasSuffix(h, ".githubusercontent.com") && len(h) > len(".githubusercontent.com")
}

// client <timeout> : the HTTP client with the redirect policy and the time limit.
func (c *Checker) client(timeout time.Duration) *http.Client {
	var cl http.Client
	if c.Client != nil {
		cl = *c.Client
	} else {
		// Ruling: the default transport keeps ProxyFromEnvironment — an owner behind a proxy
		// must still reach GitHub; TLS checks stay on — cost if wrong: none, no proxy is set.
		cl.Transport = http.DefaultTransport
	}
	cl.Timeout = timeout
	cl.CheckRedirect = func(req *http.Request, via []*http.Request) error {
		if len(via) > maxRedirect {
			return ErrHost
		}
		if !c.hostAllowed(req.URL) {
			return ErrHost
		}
		return nil
	}
	return &cl
}

func (c *Checker) now() time.Time {
	if c.Now != nil {
		return c.Now()
	}
	return time.Now()
}

// probe returns the installed version and the target, or ok=false.
func (c *Checker) probe(ctx context.Context) (version, target string, ok bool) {
	if c.Probe != nil {
		version, target, ok = c.Probe(ctx)
	} else if c.Installed != nil {
		version, target, ok = c.Installed(), c.Target, true
	}
	return version, target, ok && version != "" && targetRe.MatchString(target)
}

func (c *Checker) get(ctx context.Context, rawURL, accept string, timeout time.Duration) (*http.Response, context.CancelFunc, error) {
	u, err := url.Parse(rawURL)
	if err != nil || !c.hostAllowed(u) {
		return nil, nil, ErrHost
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		cancel()
		return nil, nil, err
	}
	ver := c.Version
	if ver == "" {
		ver = "0"
	}
	req.Header.Set("User-Agent", "emustation-webui/"+ver)
	req.Header.Set("Accept", accept)
	resp, err := c.client(timeout).Do(req)
	if err != nil {
		cancel()
		return nil, nil, err
	}
	return resp, cancel, nil
}

type apiRelease struct {
	TagName    string `json:"tag_name"`
	Draft      bool   `json:"draft"`
	Prerelease bool   `json:"prerelease"`
	Assets     []struct {
		Name string `json:"name"`
		Size int64  `json:"size"`
		URL  string `json:"browser_download_url"`
	} `json:"assets"`
}

// Check <ctx> : asks the latest release. It returns the newer version for this device, or a zero
// Info when there is none. The result is remembered (LastGood); an error keeps the last good one.
func (c *Checker) Check(ctx context.Context) (Info, error) {
	info, err := c.check(ctx)
	if errors.Is(err, ErrOff) {
		return Info{}, err
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if err != nil {
		c.failed = true
		return Info{}, err
	}
	c.failed = false
	info.CheckedAt = c.now()
	c.good, c.goodAt, c.hasOK = info, info.CheckedAt, true
	return info, nil
}

func (c *Checker) check(ctx context.Context) (Info, error) {
	owner, repo, ok := ParseRepoURL(c.URL)
	if !ok {
		return Info{}, ErrOff
	}
	installed, target, ok := c.probe(ctx)
	if !ok {
		return Info{}, ErrOff
	}
	base := defaultAPI
	if c.APIBase != "" {
		base = c.APIBase
	}
	resp, cancel, err := c.get(ctx, fmt.Sprintf("%s/repos/%s/%s/releases/latest", base, owner, repo), "application/vnd.github+json", checkTime)
	if err != nil {
		return Info{}, err
	}
	defer cancel()
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return Info{}, fmt.Errorf("%w: %d", ErrStatus, resp.StatusCode)
	}
	var rel apiRelease
	if err := json.NewDecoder(io.LimitReader(resp.Body, maxAPIBytes)).Decode(&rel); err != nil {
		return Info{}, fmt.Errorf("%w: %v", ErrBadInfo, err)
	}
	m := tagRe.FindStringSubmatch(rel.TagName)
	if m == nil || rel.Draft || rel.Prerelease {
		return Info{}, nil
	}
	version := m[1]
	if bundle.CompareVersions(version, installed) <= 0 {
		return Info{}, nil
	}
	want := fmt.Sprintf("emustation-%s-%s.esu", target, version)
	for _, a := range rel.Assets {
		if a.Name != want {
			continue
		}
		if a.Size <= 0 || a.Size > MaxBytes {
			return Info{}, ErrTooBig
		}
		u, err := url.Parse(a.URL)
		if err != nil || !c.hostAllowed(u) {
			return Info{}, ErrHost
		}
		return Info{Version: version, AssetURL: a.URL, Size: a.Size}, nil
	}
	return Info{}, nil
}

// LastGood : the last successful answer, when it was got, and whether there is one.
func (c *Checker) LastGood() (Info, time.Time, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.good, c.goodAt, c.hasOK
}

// Failed : reports whether the last check failed.
func (c *Checker) Failed() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.failed
}

// Download <ctx> <info> <dst> : downloads the asset of info to dst (temp file in the same folder,
// then rename). A failed or too big download leaves no file.
func (c *Checker) Download(ctx context.Context, info Info, dst string) error {
	if info.Version == "" || info.Size <= 0 || info.Size > MaxBytes {
		return ErrTooBig
	}
	resp, cancel, err := c.get(ctx, info.AssetURL, "application/octet-stream", DownloadTime)
	if err != nil {
		return err
	}
	defer cancel()
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("%w: %d", ErrStatus, resp.StatusCode)
	}
	if resp.ContentLength > MaxBytes {
		return ErrTooBig
	}
	dir := filepath.Dir(dst)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".download-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name()) // no-op after the rename
	n, err := io.Copy(tmp, io.LimitReader(resp.Body, MaxBytes+1))
	if err == nil && n > MaxBytes {
		err = ErrTooBig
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
	return os.Rename(tmp.Name(), dst)
}

// Loop <ctx> : checks 2 minutes after the start and then every 4 hours, until ctx ends.
func (c *Checker) Loop(ctx context.Context) {
	first, ev := firstDelay, every
	if c.first > 0 {
		first = c.first
	}
	if c.every > 0 {
		ev = c.every
	}
	t := time.NewTimer(first)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
		_, _ = c.Check(ctx)
		t.Reset(ev)
	}
}
