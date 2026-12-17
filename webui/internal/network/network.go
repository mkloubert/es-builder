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

// Package network holds the Wi-Fi mode state, the form checks and the input
// lines for "priv wifi-set".
package network

import (
	"crypto/sha1"
	"encoding/hex"
	"fmt"
	"strings"
	"unicode"
	"unicode/utf8"

	"golang.org/x/crypto/pbkdf2"
)

// Mode is the Wi-Fi mode.
type Mode string

const (
	ModeClient  Mode = "client"
	ModeHotspot Mode = "hotspot"
)

// State is the current Wi-Fi setup, read from "priv wifi-show".
type State struct {
	Device                                  bool
	Mode                                    Mode
	ClientSSID, HotspotSSID, HotspotAddress string
}

// Change is what the form sends.
type Change struct {
	Mode                         Mode
	ClientSSID, ClientPassword   string
	HotspotSSID, HotspotPassword string
}

// FormError is an error with a text for the user.
type FormError struct{ Msg string }

func (e *FormError) Error() string { return e.Msg }

func formErr(m string) error { return &FormError{Msg: m} }

func decodeSSID(h string) (string, error) {
	b, err := hex.DecodeString(h)
	if err != nil || len(b) > 32 {
		return "", fmt.Errorf("bad ssid hex")
	}
	return string(b), nil
}

// ParseShow reads the output of "priv wifi-show". Unknown keys are ignored.
func ParseShow(out []byte) (State, error) {
	var s State
	for _, line := range strings.Split(string(out), "\n") {
		k, v, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		var err error
		switch k {
		case "WIFI_DEVICE":
			switch v {
			case "yes":
				s.Device = true
			case "no":
			default:
				err = fmt.Errorf("bad WIFI_DEVICE")
			}
		case "MODE":
			if v != string(ModeClient) && v != string(ModeHotspot) {
				err = fmt.Errorf("bad MODE")
			}
			s.Mode = Mode(v)
		case "CLIENT_SSID_HEX":
			s.ClientSSID, err = decodeSSID(v)
		case "HOTSPOT_SSID_HEX":
			s.HotspotSSID, err = decodeSSID(v)
		case "HOTSPOT_ADDRESS":
			s.HotspotAddress = v
		}
		if err != nil {
			return State{}, fmt.Errorf("wifi-show: %s: %w", k, err)
		}
	}
	return s, nil
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F') {
			return false
		}
	}
	return true
}

// PSK returns the 64-digit WPA key for a pass phrase. A client pass of 64 hex
// digits already is the key and is returned in lower case.
func PSK(ssid, pass string) string {
	if isHex64(pass) {
		return strings.ToLower(pass)
	}
	return hex.EncodeToString(pbkdf2.Key([]byte(pass), []byte(ssid), 4096, 32, sha1.New))
}

func printable(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] > 0x7e {
			return false
		}
	}
	return true
}

// checkNet checks one network that has a name in the form.
func checkNet(curSSID, ssid, pass, who string, hotspot bool) error {
	if len(ssid) > 32 {
		return formErr("The network name can have at most 32 bytes.")
	}
	if !utf8.ValidString(ssid) || strings.IndexFunc(ssid, unicode.IsControl) >= 0 {
		return formErr("The network name has characters that are not allowed.")
	}
	if pass == "" {
		if curSSID == "" {
			return formErr("Enter a password for the new network.")
		}
		if curSSID != ssid {
			return formErr("Enter the password again when you change the network name.")
		}
		return nil
	}
	if !hotspot && isHex64(pass) {
		return nil
	}
	if !printable(pass) {
		return formErr("The " + who + " password can only use letters A–Z, digits and simple symbols.")
	}
	if len(pass) < 8 || len(pass) > 63 {
		return formErr("The " + who + " password needs 8 to 63 characters.")
	}
	return nil
}

// Validate checks a change against the current state.
func Validate(cur State, c Change) error {
	if !cur.Device {
		return formErr("This device has no Wi-Fi.")
	}
	switch c.Mode {
	case ModeClient:
		if c.ClientSSID == "" {
			return formErr("Enter the name of the Wi-Fi network.")
		}
	case ModeHotspot:
		if c.HotspotSSID == "" {
			return formErr("Enter a name for the hotspot.")
		}
	default:
		return formErr("Choose client or hotspot.")
	}
	if c.ClientSSID != "" {
		if err := checkNet(cur.ClientSSID, c.ClientSSID, c.ClientPassword, "Wi-Fi", false); err != nil {
			return err
		}
	}
	if c.HotspotSSID != "" {
		if err := checkNet(cur.HotspotSSID, c.HotspotSSID, c.HotspotPassword, "hotspot", true); err != nil {
			return err
		}
	}
	return nil
}

func netLines(ssid, pass string) (string, string) {
	if ssid == "" {
		return "", ""
	}
	if pass == "" {
		return hex.EncodeToString([]byte(ssid)), ""
	}
	return hex.EncodeToString([]byte(ssid)), PSK(ssid, pass)
}

// SetInput validates the change and builds the five stdin lines for
// "priv wifi-set".
func SetInput(cur State, c Change) ([]byte, error) {
	if err := Validate(cur, c); err != nil {
		return nil, err
	}
	cs, cp := netLines(c.ClientSSID, c.ClientPassword)
	hs, hp := netLines(c.HotspotSSID, c.HotspotPassword)
	return []byte("MODE=" + string(c.Mode) + "\n" +
		"CLIENT_SSID_HEX=" + cs + "\n" + "CLIENT_PSK=" + cp + "\n" +
		"HOTSPOT_SSID_HEX=" + hs + "\n" + "HOTSPOT_PSK=" + hp + "\n"), nil
}
