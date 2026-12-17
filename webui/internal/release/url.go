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
// Package release talks to the GitHub releases of the update source (online update check).
package release

import "regexp"

const maxURLLen = 512

var repoRe = regexp.MustCompile(`^https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$`)

// ParseRepoURL <s> : splits an update URL into owner and repo. Only
// https://github.com/<owner>/<repo> is allowed (letters, digits, _ . -; no .git, no more path).
// The same rules and rows live in config_check_update_url (builder/lib/config.sh). Keep both equal.
func ParseRepoURL(s string) (owner, repo string, ok bool) {
	if s == "" || len(s) > maxURLLen {
		return "", "", false
	}
	m := repoRe.FindStringSubmatch(s)
	if m == nil {
		return "", "", false
	}
	owner, repo = m[1], m[2]
	if owner == "." || owner == ".." || repo == "." || repo == ".." || len(repo) >= 4 && repo[len(repo)-4:] == ".git" {
		return "", "", false
	}
	return owner, repo, true
}
