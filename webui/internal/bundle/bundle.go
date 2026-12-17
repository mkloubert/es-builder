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
// Package bundle reads and pre-checks an update bundle (.esu) in the web service. The web
// service never unpacks a deb and never installs: root checks everything again in
// esu.sh (package/usr/lib/emulationstation/esu.sh). The member rules here are the same as in
// esu_list and esu_check_manifest. This check only gives the user an early, friendly answer.
package bundle

import (
	"archive/tar"
	"errors"
	"fmt"
	"io"
	"os"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// Limits of a bundle. They are the same as in esu.sh.
const (
	MaxBytes    int64 = 314572800 // 300 MB
	MaxFiles          = 200
	maxManifest       = 65536
	maxDebName        = 200
	maxSig            = 65536
)

// The texts for the user. They are the only error texts that leave this package.
const (
	MsgInvalid     = "The update file is not a valid update bundle."
	MsgTooBig      = "The update file is too big."
	MsgOtherDevice = "This update is for another device."
	MsgNotNewer    = "This version is already installed or older."
	MsgNotSigned   = "The update file is not signed by a trusted key."
	MsgKeysOff     = "Updates are off. This image has no update key."
	MsgNewerImage  = "This update needs a newer image."
)

// Problem is a reason for the user why a bundle cannot be installed.
type Problem struct{ Msg string }

func (p *Problem) Error() string { return p.Msg }

func problem(msg string) error { return &Problem{Msg: msg} }

// File is one FILE= line of the manifest.
type File struct{ SHA256, Name string }

// Manifest is the parsed manifest of a bundle.
type Manifest struct {
	Format  int
	Target  string
	Version string
	Created time.Time
	Files   []File
}

var (
	debRe     = regexp.MustCompile(`^[a-z0-9][a-z0-9.+~_-]*\.deb$`)
	versionRe = regexp.MustCompile(`^[0-9][A-Za-z0-9.+~]{0,63}$`)
	createdRe = regexp.MustCompile(`^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$`)
	fileRe    = regexp.MustCompile(`^([0-9a-f]{64}) debs/([^/]+)$`)
	sysDebRe  = regexp.MustCompile(`^emulationstation-system_[^/]+\.deb$`)
	targets   = map[string]bool{"rpi4": true, "vm-arm64": true, "vm-amd64": true}
	// the only PAX records that are accepted (no sparse files, no odd extras)
	paxOK = map[string]bool{"path": true, "mtime": true, "atime": true, "ctime": true,
		"uid": true, "gid": true, "uname": true, "gname": true, "size": true}
)

// content is what scan finds in a bundle.
type content struct {
	manifest []byte
	sig      []byte // nil when there is no manifest.sig
	debs     []string
	size     int64
}

// scan reads the tar member list of the bundle at path and applies the rules of esu_list.
// It keeps manifest and manifest.sig in memory and never writes a file. maxSize is the
// biggest bundle that is accepted.
func scan(path string, maxSize int64) (*content, error) {
	// no symlink and no blocking on a FIFO: the path can be changed by the web user
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, problem(MsgInvalid)
	}
	defer f.Close()
	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() {
		return nil, problem(MsgInvalid)
	}
	if fi.Size() > maxSize {
		return nil, problem(MsgTooBig)
	}
	// an uncompressed tar has "ustar" at byte 257; this also refuses gzip and other compression
	head := make([]byte, 262)
	if _, err := io.ReadFull(f, head); err != nil || string(head[257:262]) != "ustar" {
		return nil, problem(MsgInvalid)
	}
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		return nil, problem(MsgInvalid)
	}
	c := &content{size: fi.Size()}
	seen := map[string]bool{}
	var total int64
	tr := tar.NewReader(f)
	for n := 0; ; n++ {
		h, err := tr.Next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return nil, problem(MsgInvalid)
		}
		if n >= MaxFiles {
			return nil, problem(MsgInvalid)
		}
		if h.Typeflag != tar.TypeReg && h.Typeflag != tar.TypeRegA {
			return nil, problem(MsgInvalid) // links, folders, devices, sparse, global headers
		}
		for k := range h.PAXRecords {
			if !paxOK[k] {
				return nil, problem(MsgInvalid)
			}
		}
		name := h.Name
		if err := checkName(name); err != nil {
			return nil, err
		}
		if seen[name] {
			return nil, problem(MsgInvalid)
		}
		seen[name] = true
		// a real member cannot be bigger than the file that holds it
		if h.Size < 0 || h.Size > c.size {
			return nil, problem(MsgInvalid)
		}
		total += h.Size
		if total > c.size {
			return nil, problem(MsgInvalid)
		}
		switch {
		case name == "manifest":
			if h.Size == 0 || h.Size > maxManifest {
				return nil, problem(MsgInvalid)
			}
			if c.manifest, err = io.ReadAll(tr); err != nil {
				return nil, problem(MsgInvalid)
			}
		case name == "manifest.sig":
			if h.Size > maxSig {
				return nil, problem(MsgInvalid)
			}
			if c.sig, err = io.ReadAll(tr); err != nil {
				return nil, problem(MsgInvalid)
			}
		default:
			c.debs = append(c.debs, strings.TrimPrefix(name, "debs/"))
		}
	}
	if !seen["manifest"] {
		return nil, problem(MsgInvalid)
	}
	return c, nil
}

// checkName applies the name rule of esu_list: manifest, manifest.sig or debs/<deb-name>.
func checkName(name string) error {
	switch name {
	case "manifest", "manifest.sig":
		return nil
	}
	base, ok := strings.CutPrefix(name, "debs/")
	if !ok || len(base) > maxDebName || !debRe.MatchString(base) {
		return problem(MsgInvalid)
	}
	return nil
}

// Read <path> <maxSize> : reads the tar of the bundle directly and returns its manifest. It
// checks the member rules like esu_list and the manifest like esu_check_manifest (except the
// sha256 sums of the debs: root checks them). It does not unpack anything. The error is a
// *Problem with a text for the user.
func Read(path string, maxSize int64) (Manifest, error) {
	c, err := scan(path, maxSize)
	if err != nil {
		return Manifest{}, err
	}
	return parseManifest(c.manifest, c.debs)
}

// parseManifest checks the manifest bytes. debs are the deb names in the bundle.
func parseManifest(b []byte, debs []string) (Manifest, error) {
	var m Manifest
	for _, ch := range b {
		if ch != '\n' && (ch < ' ' || ch > '~') {
			return Manifest{}, problem(MsgInvalid)
		}
	}
	text := string(b)
	text = strings.TrimSuffix(text, "\n")
	count := map[string]int{}
	val := map[string]string{}
	named := map[string]bool{}
	for _, line := range strings.Split(text, "\n") {
		key, v, _ := strings.Cut(line, "=")
		switch key {
		case "FORMAT", "TARGET", "VERSION", "CREATED":
			count[key]++
			val[key] = v
		case "FILE":
			mm := fileRe.FindStringSubmatch(v)
			if mm == nil || len(mm[2]) > maxDebName || !debRe.MatchString(mm[2]) || named[mm[2]] {
				return Manifest{}, problem(MsgInvalid)
			}
			named[mm[2]] = true
			m.Files = append(m.Files, File{SHA256: mm[1], Name: mm[2]})
		default:
			return Manifest{}, problem(MsgInvalid)
		}
	}
	for _, k := range []string{"FORMAT", "TARGET", "VERSION", "CREATED"} {
		if count[k] != 1 {
			return Manifest{}, problem(MsgInvalid)
		}
	}
	if val["FORMAT"] != "1" {
		if n, err := strconv.Atoi(val["FORMAT"]); err == nil && n > 1 && val["FORMAT"] == strconv.Itoa(n) {
			return Manifest{}, problem(MsgNewerImage)
		}
		return Manifest{}, problem(MsgInvalid)
	}
	m.Format = 1
	if !targets[val["TARGET"]] || !versionRe.MatchString(val["VERSION"]) || !createdRe.MatchString(val["CREATED"]) {
		return Manifest{}, problem(MsgInvalid)
	}
	created, err := time.Parse("2006-01-02T15:04:05Z", val["CREATED"])
	if err != nil {
		return Manifest{}, problem(MsgInvalid)
	}
	m.Target, m.Version, m.Created = val["TARGET"], val["VERSION"], created
	// every FILE line names a member, and every deb member has a FILE line
	have := map[string]bool{}
	for _, d := range debs {
		have[d] = true
		if !named[d] {
			return Manifest{}, problem(MsgInvalid)
		}
	}
	for n := range named {
		if !have[n] {
			return Manifest{}, problem(MsgInvalid)
		}
	}
	return m, nil
}

// debPackage returns the package name part of a deb file name (before the first "_").
func debPackage(name string) string {
	p, _, _ := strings.Cut(name, "_")
	return p
}

// String shows a manifest for logs.
func (m Manifest) String() string {
	return fmt.Sprintf("%s %s (%d files)", m.Target, m.Version, len(m.Files))
}
