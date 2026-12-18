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
	"regexp"
	"strings"
	"testing"
)

var fileInputRe = regexp.MustCompile(`<input[^>]*type="file"[^>]*>`)

// Spec 12.2: BIOS, Controllers and the update form use one file picker.
func TestOneFilePicker(t *testing.T) {
	e := newEnv(t)
	for _, c := range []struct {
		path, name, accept, button string
		multiple                   bool
	}{
		{"/bios", "file", "", "Choose files", true},
		{"/controllers", "file", ".xml,application/xml,text/xml", "Choose file", false},
		{"/system", "bundle", ".esu", "Choose file", false},
	} {
		b := e.get(c.path).Body.String()
		if c.path == "/system" {
			b = newUpdEnv(t).get("/system").Body.String() // the update form needs an update key
		}
		ins := fileInputRe.FindAllString(b, -1)
		if len(ins) != 1 {
			t.Errorf("%s: %d file inputs, want 1", c.path, len(ins))
			continue
		}
		in := ins[0]
		for _, want := range []string{`name="` + c.name + `"`, `class="sr-only"`, "required", `tabindex="-1"`, `aria-hidden="true"`} {
			if !strings.Contains(in, want) {
				t.Errorf("%s: input misses %q: %s", c.path, want, in)
			}
		}
		if c.accept != "" && !strings.Contains(in, `accept="`+c.accept+`"`) {
			t.Errorf("%s: accept lost: %s", c.path, in)
		}
		if strings.Contains(in, " multiple") != c.multiple {
			t.Errorf("%s: multiple = %v: %s", c.path, !c.multiple, in)
		}
		for _, want := range []string{`<use href="/static/icons.svg#file-up"></use></svg>` + c.button + `</button>`, `x-text="names || 'No file chosen'"`, `-btn" aria-describedby="fp-`, `aria-live="polite"`} {
			if !strings.Contains(b, want) {
				t.Errorf("%s: picker misses %q", c.path, want)
			}
		}
	}
}

// Spec 13.3: the submit button waits for a file.
func TestFilePickerSubmitWaitsForFile(t *testing.T) {
	e := newEnv(t)
	pages := map[string]string{"/bios": "Upload", "/controllers": "Import", "/system": "Upload and check"}
	for path, label := range pages {
		b := e.get(path).Body.String()
		if path == "/system" {
			b = newUpdEnv(t).get("/system").Body.String()
		}
		if !strings.Contains(b, `x-data="{ picked: false }" @picked="picked = $event.detail.any"`) {
			t.Errorf("%s: form does not keep picked", path)
		}
		re := regexp.MustCompile(`<button[^>]*:disabled="!picked"[^>]*>(?:<svg[^<]*<use[^<]*</use></svg>)?` + regexp.QuoteMeta(label) + `</button>`)
		if !re.MatchString(b) {
			t.Errorf("%s: %q is not bound to picked", path, label)
		}
	}
	src, err := assets.ReadFile("templates/partials/file_pick.html")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(src), `$dispatch('picked', { any: names !== '' })`) {
		t.Error("the picker does not send picked")
	}
}
