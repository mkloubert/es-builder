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

package usb

import (
	"errors"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"syscall"
)

// BundleNameRe is the rule for the name of an update bundle in the root of a stick.
var BundleNameRe = regexp.MustCompile(`^[^/\x00]{1,200}\.esu$`)

// Bundle is an update bundle file in the root of a stick.
type Bundle struct {
	Name string
	Size int64
}

// ErrBundle means the file is not a plain file of the allowed size and name.
var ErrBundle = errors.New("usb: not a usable update file")

// ErrTooBig means the file is a plain file but bigger than the limit.
var ErrTooBig = errors.New("usb: update file is too big")

// ListBundles <mount> : lists the *.esu files in the root of the mounted stick (no sub folders,
// no symlinks, only plain files), sorted by name. It writes nothing.
func ListBundles(mount string) ([]Bundle, error) {
	ents, err := os.ReadDir(mount)
	if err != nil {
		return nil, err
	}
	var out []Bundle
	for _, e := range ents {
		if !BundleNameRe.MatchString(e.Name()) || !e.Type().IsRegular() {
			continue
		}
		fi, err := e.Info()
		if err != nil || !fi.Mode().IsRegular() {
			continue
		}
		out = append(out, Bundle{Name: e.Name(), Size: fi.Size()})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Name < out[j].Name })
	return out, nil
}

// OpenBundle <mount> <name> <maxSize> : opens the bundle <name> in the root of the stick for
// reading. It never follows a symlink and never blocks on a FIFO: the file is checked with
// lstat, opened with O_NOFOLLOW and checked again after the open. It returns ErrBundle for a
// bad name or a file that is not a plain file, and ErrTooBig for a file bigger than maxSize. The caller closes
// the file and reads at most maxSize bytes. Nothing on the stick is changed.
func OpenBundle(mount, name string, maxSize int64) (*os.File, int64, error) {
	if !BundleNameRe.MatchString(name) {
		return nil, 0, ErrBundle
	}
	p := filepath.Join(mount, name)
	li, err := os.Lstat(p)
	if err != nil {
		return nil, 0, err
	}
	if !li.Mode().IsRegular() {
		return nil, 0, ErrBundle
	}
	f, err := os.OpenFile(p, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, 0, err
	}
	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() || !os.SameFile(li, fi) {
		f.Close()
		return nil, 0, ErrBundle
	}
	if fi.Size() > maxSize {
		f.Close()
		return nil, 0, ErrTooBig
	}
	return f, fi.Size(), nil
}
