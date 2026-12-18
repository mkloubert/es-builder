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
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"strings"
	"testing"
)

// htmxReq returns a POST request marked as htmx.
func htmxReq() *http.Request {
	r := httptest.NewRequest("POST", "/x", nil)
	r.Header.Set("HX-Request", "true")
	return r
}

func TestToastHelpersSetKindAndField(t *testing.T) {
	s := &Server{}
	rows := []struct {
		name             string
		call             func(w http.ResponseWriter)
		code             int
		msg, kind, field string
		event            string
	}{
		{"fail", func(w http.ResponseWriter) { s.fail(w, htmxReq(), 400, "Bad.") }, 400, "Bad.", toastError, "", ""},
		{"failField", func(w http.ResponseWriter) { s.failField(w, htmxReq(), 422, "name", "Name?") }, 422, "Name?", toastError, "name", ""},
		{"ok", func(w http.ResponseWriter) { s.ok(w, htmxReq(), "Done.", "/", "changes-updated") }, 200, "Done.", toastOK, "", "changes-updated"},
		{"info", func(w http.ResponseWriter) { toast(w, "Note.") }, 200, "Note.", toastInfo, "", ""},
		{"unicode", func(w http.ResponseWriter) { s.ok(w, htmxReq(), "„Zelda“ 🎮", "/") }, 200, "„Zelda“ 🎮", toastOK, "", ""},
	}
	for _, r := range rows {
		t.Run(r.name, func(t *testing.T) {
			w := httptest.NewRecorder()
			r.call(w)
			h := w.Header().Get("HX-Trigger")
			for _, c := range h {
				if c > 0x7e {
					t.Fatalf("header not ASCII: %q", h)
				}
			}
			tm := toastFull(t, h)
			if w.Code != r.code || tm.Msg != r.msg || tm.Kind != r.kind || tm.Field != r.field {
				t.Fatalf("code=%d toast=%+v", w.Code, tm)
			}
			if r.event != "" && !strings.Contains(h, `"`+r.event+`":""`) {
				t.Fatalf("event %q missing in %q", r.event, h)
			}
			if r.field == "" && strings.Contains(h, `"field"`) {
				t.Fatalf("empty field must be left out: %q", h)
			}
		})
	}
}

func TestFailPlainRequestIsText(t *testing.T) {
	w := httptest.NewRecorder()
	(&Server{}).failField(w, httptest.NewRequest("POST", "/x", nil), 400, "name", "Name?")
	if w.Code != 400 || w.Header().Get("HX-Trigger") != "" || !strings.Contains(w.Body.String(), "Name?") {
		t.Fatalf("code=%d trigger=%q body=%q", w.Code, w.Header().Get("HX-Trigger"), w.Body)
	}
}

func TestSettingsPasswordErrorsNameTheField(t *testing.T) {
	rows := []struct {
		form  url.Values
		field string
	}{
		{url.Values{"user": {""}, "password": {"abcd"}, "password2": {"abcd"}}, "user"},
		{url.Values{"user": {"me"}, "password": {""}, "password2": {""}}, "password"},
		{url.Values{"user": {"a:b"}, "password": {"abcd"}, "password2": {"abcd"}}, "user"},
		{url.Values{"user": {"me"}, "password": {"abcd"}, "password2": {"abce"}}, "password2"},
		{url.Values{"user": {"me"}, "password": {"abc"}, "password2": {"abc"}}, "password"},
		{url.Values{"user": {"me"}, "password": {"ab\x01cd"}, "password2": {"ab\x01cd"}}, "password"},
	}
	for _, r := range rows {
		e := newEnv(t)
		w := e.do("POST", "/settings/password", r.form)
		tm := toastFull(t, w.Header().Get("HX-Trigger"))
		if w.Code != 400 || tm.Kind != toastError || tm.Field != r.field {
			t.Errorf("%v: code=%d toast=%+v", r.form, w.Code, tm)
		}
	}
	e := newEnv(t)
	w := e.do("POST", "/settings/screenscraper", url.Values{"user": {"me"}, "pass": {"x\x01"}})
	if tm := toastFull(t, w.Header().Get("HX-Trigger")); tm.Field != "pass" {
		t.Errorf("screenscraper: toast=%+v", tm)
	}
}

func TestRenameEmptyNameMarksField(t *testing.T) {
	e := newEnv(t)
	e.write(t, "snes/Mario.sfc", "rom")
	w := e.do("POST", "/games/snes/rename", url.Values{"rel": {"Mario.sfc"}, "name": {"  "}})
	tm := toastFull(t, w.Header().Get("HX-Trigger"))
	if w.Code != 400 || tm.Field != "name" || tm.Kind != toastError {
		t.Fatalf("code=%d toast=%+v", w.Code, tm)
	}
}

func TestToastClientMarkup(t *testing.T) {
	layout, err := os.ReadFile("templates/layout.html")
	if err != nil {
		t.Fatal(err)
	}
	js, err := os.ReadFile("static/app.js")
	if err != nil {
		t.Fatal(err)
	}
	l, j := string(layout), string(js)
	css, err := os.ReadFile("../../assets/input.css")
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{".toast-ok", ".toast-error", ".toast-info", ".field-error"} {
		if !strings.Contains(string(css), want) {
			t.Errorf("input.css lacks %q", want)
		}
	}
	for _, want := range []string{`role="alert"`, `aria-live="polite"`, `'toast-' + t.kind`, `icon "check"`, `icon "circle-alert"`, `icon "info"`} {
		if !strings.Contains(l, want) {
			t.Errorf("layout lacks %q", want)
		}
	}
	if strings.Count(l, `role="alert" aria-live`) > 1 || strings.Count(l, `id="toasts-error"`) != 1 {
		t.Errorf("the error live region must exist exactly once")
	}
	if !strings.Contains(l, `@toast.window="toast($event.detail, $event.target)"`) {
		t.Error("layout must pass the whole event detail: htmx puts an object toast there, not in detail.value")
	}
	for _, want := range []string{"field-error", "aria-invalid", "aria-describedby", "fieldError", `"value" in d ? d.value : d`} {
		if !strings.Contains(j, want) {
			t.Errorf("app.js lacks %q", want)
		}
	}
}
