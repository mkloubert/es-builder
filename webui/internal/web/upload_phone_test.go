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
	"os"
	"strings"
	"testing"
)

func appJS(t *testing.T) string {
	t.Helper()
	b, err := assets.ReadFile("static/app.js")
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// The drop zone speaks to the pointer: drop only with a fine pointer (spec 8).
func TestUploadPagePhoneTexts(t *testing.T) {
	e := newEnv(t)
	b := e.get("/upload").Body.String()
	for _, want := range []string{
		`<p class="only-fine text-sm text-fg">Choose files or drop them here</p>`,
		`<p class="only-coarse text-sm text-fg">Pick ROMs or ZIP archives from this device.</p>`,
		`id="upload-count"`, `x-text="countText"`,
	} {
		if !strings.Contains(b, want) {
			t.Errorf("upload page misses %q", want)
		}
	}
	cb, err := os.ReadFile("../../assets/input.css")
	if err != nil {
		t.Fatal(err)
	}
	css := string(cb)
	for _, want := range []string{"@media (pointer: coarse)", ".only-fine", ".only-coarse"} {
		if !strings.Contains(css, want) {
			t.Errorf("input.css misses %q", want)
		}
	}
}

// Leaving the page asks first, but only while an upload runs.
func TestUploadLeaveGuardOnlyWhileBusy(t *testing.T) {
	js := appJS(t)
	for _, want := range []string{
		`window.addEventListener("beforeunload", this.guard)`,
		`window.removeEventListener("beforeunload", this.guard)`,
		`" of " + this.items.length + " files uploaded"`,
	} {
		if !strings.Contains(js, want) {
			t.Errorf("app.js misses %q", want)
		}
	}
	if strings.Count(js, "beforeunload") != 2 {
		t.Error("beforeunload is used outside the upload guard")
	}
	if strings.Contains(js, `"Upload failed (error " + xhr.status`) {
		t.Error("app.js still shows the raw status code")
	}
}
