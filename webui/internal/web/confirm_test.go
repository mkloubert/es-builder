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
	"io/fs"
	"os"
	"regexp"
	"strings"
	"testing"
)

// Every confirm names its action on the button (spec 5.1).
func TestEveryConfirmHasALabel(t *testing.T) {
	// An opening tag that has hx-confirm (template actions may hold ">").
	tagRe := regexp.MustCompile(`<(form|button|a)\b(?:[^<>]|\{\{[^}]*\}\})*?:?hx-confirm=`)
	nextTagRe := regexp.MustCompile(`\n\s*<`)
	err := fs.WalkDir(os.DirFS("templates"), ".", func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		b, err := os.ReadFile("templates/" + p)
		if err != nil {
			return err
		}
		src := string(b)
		for _, loc := range tagRe.FindAllStringIndex(src, -1) {
			// The tag may span lines; it ends before the next line that starts a tag.
			end := len(src) - loc[1]
			if m := nextTagRe.FindStringIndex(src[loc[1]:]); m != nil {
				end = m[0]
			}
			tag := src[loc[0] : loc[1]+end]
			if !strings.Contains(tag, "data-confirm-label=") {
				t.Errorf("%s: hx-confirm without data-confirm-label: %.120s", p, tag)
			}
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}

func TestConfirmDialogFocusAndLabel(t *testing.T) {
	b, err := os.ReadFile("templates/layout.html")
	if err != nil {
		t.Fatal(err)
	}
	l := string(b)
	for _, want := range []string{
		`x-effect="if (dialog.open &amp;&amp; dialog.danger) $nextTick(() => $el.focus())">Cancel`,
		`x-effect="if (dialog.open &amp;&amp; !dialog.danger) $nextTick(() => $el.focus())"`,
		`x-text="dialog.label || 'Confirm'"`,
		`label: d.label || ''`,
	} {
		if !strings.Contains(l, want) {
			t.Errorf("layout lacks %q", want)
		}
	}
	js, err := os.ReadFile("static/app.js")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(js), "data-confirm-label") || !strings.Contains(string(js), "label: confirmLabel(elt)") {
		t.Error("app.js does not pass the confirm label")
	}
}
