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
	"bytes"
	"context"
	"errors"
	"os/exec"
	"regexp"
	"strings"

	"emulationstation/webui/internal/priv"
)

// ErrNoPackage means the package emulationstation-system is not installed. An image that was
// made before the package move is like that: it cannot install updates yet.
var ErrNoPackage = errors.New("bundle: emulationstation-system is not installed")

var installedVersionRe = regexp.MustCompile(`^[0-9A-Za-z.+~:-]{1,100}$`)

// Installed <ctx> <r> : returns the installed version and the target (rpi4, vm-arm64 or
// vm-amd64) of the package emulationstation-system. It runs dpkg-query as the web user.
func Installed(ctx context.Context, r priv.Runner) (version, target string, err error) {
	var out bytes.Buffer
	err = r.Run(ctx, &out, "dpkg-query", "-W", "-f=${Version} ${X-Emustation-Target}", "emulationstation-system")
	if err != nil {
		if errors.Is(err, exec.ErrNotFound) || ctx.Err() != nil {
			return "", "", err
		}
		return "", "", ErrNoPackage
	}
	f := strings.Fields(out.String())
	if len(f) < 1 || len(f) > 2 || !installedVersionRe.MatchString(f[0]) {
		return "", "", ErrNoPackage
	}
	if len(f) == 2 {
		if !targets[f[1]] {
			return "", "", ErrNoPackage
		}
		target = f[1]
	}
	return f[0], target, nil
}
