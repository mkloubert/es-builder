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

import "testing"

// The rows are the same as in test/bats/config.bats (config_check_update_url).
func TestParseRepoURL(t *testing.T) {
	good := []struct{ in, owner, repo string }{
		{"https://github.com/mkloubert/es-builder", "mkloubert", "es-builder"},
		{"https://github.com/a/b", "a", "b"},
		{"https://github.com/A_b.c-1/r.e_p-o", "A_b.c-1", "r.e_p-o"},
	}
	for _, tc := range good {
		o, r, ok := ParseRepoURL(tc.in)
		if !ok || o != tc.owner || r != tc.repo {
			t.Errorf("ParseRepoURL(%q) = %q %q %v", tc.in, o, r, ok)
		}
	}
	bad := []string{"", "http://github.com/a/b", "https://gitlab.com/a/b", "https://github.com/a", "https://github.com/",
		"https://github.com", "https://github.com/a/b/c", "https://github.com/a/b/", "https://github.com/a/b.git",
		"https://github.com//b", "https://github.com/a/", "https://GitHub.com/a/b", "HTTPS://github.com/a/b",
		"https://u@github.com/a/b", "https://github.com:443/a/b", "https://github.com/a/b?x=1", "https://github.com/a/b#x",
		"https://github.com/a/b c", "https://github.com/a/b\n", "https://github.com/a/b%20", "https://github.com/a/b(1)",
		"https://github.com/a/b'x", "https://github.com/a/..", "https://github.com/../b", "https://github.com/./b",
		"ssh://git@github.com/a/b", "git@github.com:a/b.git", "file:///mnt/repo", "/mnt/repo", "ext::sh -c x"}
	for _, in := range bad {
		if o, r, ok := ParseRepoURL(in); ok || o != "" || r != "" {
			t.Errorf("ParseRepoURL(%q) = %q %q %v, want refused", in, o, r, ok)
		}
	}
}

func TestParseRepoURLLength(t *testing.T) {
	long := "https://github.com/a/"
	for len(long) < 513 {
		long += "b"
	}
	if _, _, ok := ParseRepoURL(long); ok {
		t.Error("a URL longer than 512 bytes must be refused")
	}
}
