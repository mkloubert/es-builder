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

package priv

import (
	"errors"
	"os"
	"testing"
)

func TestHelperPath(t *testing.T) {
	tests := []struct {
		name  string
		exist map[string]bool
		want  string
	}{
		{"new path exists", map[string]bool{DefaultHelper: true}, DefaultHelper},
		{"both exist", map[string]bool{DefaultHelper: true, LegacyHelper: true}, DefaultHelper},
		{"only the legacy path exists", map[string]bool{LegacyHelper: true}, LegacyHelper},
		{"none exists", map[string]bool{}, DefaultHelper},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			stat := func(p string) (os.FileInfo, error) {
				if tc.exist[p] {
					return nil, nil
				}
				return nil, errors.New("missing")
			}
			if got := HelperPath(stat); got != tc.want {
				t.Fatalf("HelperPath = %q, want %q", got, tc.want)
			}
		})
	}
}
