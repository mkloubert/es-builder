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
package bundle

import (
	"os/exec"
	"testing"
)

func TestCompareVersions(t *testing.T) {
	tests := []struct {
		a, b string
		want int
	}{
		{"1.3.0", "1.3.0+own.1", -1},
		{"1.3.0+own.1", "1.3.1", -1},
		{"1.3.0", "1.3.1", -1},
		{"0.10.0", "0.9.9", 1},
		{"1.0.0~rc1", "1.0.0", -1},
		{"1.0.0~rc1", "1.0.0~rc2", -1},
		{"1.0.0~~", "1.0.0~", -1},
		{"1.0.0", "1.0.0", 0},
		{"1.0", "1.0.0", -1},
		{"1.0.0", "1.0.0+own.1", -1},
		{"1.0.0+own.2", "1.0.0+own.10", -1},
		{"1.0.0a", "1.0.0+", -1},
		{"1.4.0", "1:0.1", -1},
		{"2:1.0", "1:9.9", 1},
		{"1.0-1", "1.0-2", -1},
		{"1.0-10", "1.0-9", 1},
		{"1.0", "1.0-0", 0},
		{"01.5", "1.5", 0},
		{"10", "9", 1},
		{"1.4.0", "1.4.0", 0},
		{"2026.12.17", "2026.2.1", 1},
	}
	for _, tc := range tests {
		if got := CompareVersions(tc.a, tc.b); got != tc.want {
			t.Errorf("CompareVersions(%q, %q) = %d, want %d", tc.a, tc.b, got, tc.want)
		}
		if got := CompareVersions(tc.b, tc.a); got != -tc.want {
			t.Errorf("CompareVersions(%q, %q) = %d, want %d", tc.b, tc.a, got, -tc.want)
		}
	}
}

// With dpkg on the host, the rows must agree with dpkg --compare-versions.
func TestCompareVersionsAgreesWithDpkg(t *testing.T) {
	if _, err := exec.LookPath("dpkg"); err != nil {
		t.Skip("dpkg is not installed")
	}
	vs := []string{"1.3.0", "1.3.0+own.1", "1.3.1", "0.10.0", "0.9.9", "1.0.0~rc1", "1.0.0", "1.0.0~~", "1:0.1", "1.0-1", "1.0-10", "1.0-9", "1.0.0a", "2026.12.17", "2026.2.1", "01.5", "1.5"}
	for _, a := range vs {
		for _, b := range vs {
			want := 0
			if exec.Command("dpkg", "--compare-versions", a, "lt", b).Run() == nil {
				want = -1
			} else if exec.Command("dpkg", "--compare-versions", a, "gt", b).Run() == nil {
				want = 1
			}
			if got := CompareVersions(a, b); got != want {
				t.Errorf("CompareVersions(%q, %q) = %d, dpkg says %d", a, b, got, want)
			}
		}
	}
}
