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
	"net/http/httptest"
	"os"
	"strings"
	"testing"
)

func TestHealthzLoopbackOnlyNoAuth(t *testing.T) {
	e := newEnv(t)
	e.d.Version = "1.2.3"
	e.h = NewHandler(e.d)
	for _, tc := range []struct {
		addr string
		code int
	}{
		{"127.0.0.1:1234", 200}, {"[::1]:1234", 200}, {"192.0.2.1:1234", 404}, {"[2001:db8::1]:1", 404}, {"junk", 404},
	} {
		req := httptest.NewRequest("GET", "/healthz", nil)
		req.RemoteAddr = tc.addr
		w := serve(e.h, req)
		if w.Code != tc.code {
			t.Errorf("%s: code = %d, want %d", tc.addr, w.Code, tc.code)
		}
		if tc.code == 200 {
			if got := strings.TrimSpace(w.Body.String()); got != `{"version":"1.2.3"}` {
				t.Errorf("body = %q", got)
			}
			if w.Header().Get("X-Content-Type-Options") != "nosniff" {
				t.Error("security headers missing")
			}
		}
	}
}

// The git self-update is gone, so nothing sets the "#restart" job link any
// more; the device restart uses the power end state (spec 2026-12-17-webui-ux-pass 5.2).
func TestJobPageHasNoRestartLink(t *testing.T) {
	for _, p := range []string{"static/app.js", "templates/job.html"} {
		b, err := os.ReadFile(p)
		if err != nil {
			t.Fatal(err)
		}
		if strings.Contains(string(b), "#restart") {
			t.Errorf("%s still handles #restart", p)
		}
	}
}
