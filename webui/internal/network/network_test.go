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

package network

import (
	"errors"
	"strings"
	"testing"
)

func TestPSKVectors(t *testing.T) {
	tests := []struct{ ssid, pass, want string }{
		{"IEEE", "password", "f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e"},
		{"Spiel-Zone äö", " pa ss\\# ", "823f5252c6346c9ab5be36ba1eea46cd1348a6bae1b941bb85bbe595cf9f528d"},
		{"x", strings.Repeat("AB", 32), strings.Repeat("ab", 32)},
	}
	for _, tt := range tests {
		if got := PSK(tt.ssid, tt.pass); got != tt.want {
			t.Errorf("PSK(%q,%q)=%s want %s", tt.ssid, tt.pass, got, tt.want)
		}
	}
}

func TestParseShow(t *testing.T) {
	out := "WIFI_DEVICE=yes\nMODE=hotspot\nCLIENT_SSID_HEX=4865\nHOTSPOT_SSID_HEX=\nHOTSPOT_ADDRESS=10.42.0.1\nFUTURE=1\n"
	s, err := ParseShow([]byte(out))
	if err != nil {
		t.Fatal(err)
	}
	want := State{Device: true, Mode: ModeHotspot, ClientSSID: "He", HotspotAddress: "10.42.0.1"}
	if s != want {
		t.Fatalf("got %+v", s)
	}
	for _, bad := range []string{"MODE=other\n", "CLIENT_SSID_HEX=zz\n", "CLIENT_SSID_HEX=abc\n", "WIFI_DEVICE=maybe\n"} {
		if _, err := ParseShow([]byte(bad)); err == nil {
			t.Errorf("want error for %q", bad)
		}
	}
}

func hx(s string) string {
	const d = "0123456789abcdef"
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		b.WriteByte(d[s[i]>>4])
		b.WriteByte(d[s[i]&15])
	}
	return b.String()
}

func TestSSIDRoundTrip(t *testing.T) {
	ssids := []string{" lead", "trail ", "12345", "a;b=c\\d", "Spiel-Zone äö", "🎮 Zone", "x"}
	for _, ssid := range ssids {
		cur := State{Device: true, Mode: ModeClient, ClientSSID: ssid, HotspotSSID: "Hot"}
		in, err := SetInput(cur, Change{Mode: ModeClient, ClientSSID: ssid, HotspotSSID: "Hot"})
		if err != nil {
			t.Fatalf("%q: %v", ssid, err)
		}
		want := "MODE=client\nCLIENT_SSID_HEX=" + hx(ssid) + "\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=" + hx("Hot") + "\nHOTSPOT_PSK=\n"
		if string(in) != want {
			t.Errorf("%q: got %q", ssid, in)
		}
		s, err := ParseShow([]byte("WIFI_DEVICE=yes\nMODE=client\nCLIENT_SSID_HEX=" + hx(ssid) + "\nHOTSPOT_SSID_HEX=\nHOTSPOT_ADDRESS=10.42.0.1\n"))
		if err != nil || s.ClientSSID != ssid {
			t.Errorf("%q: parse %+v %v", ssid, s, err)
		}
	}
}

func TestSetInputPasswords(t *testing.T) {
	cur := State{Device: true, Mode: ModeClient, ClientSSID: "Home"}
	in, err := SetInput(cur, Change{Mode: ModeHotspot, ClientSet: true, ClientSSID: "", HotspotSet: true, HotspotSSID: "IEEE", HotspotPassword: "password"})
	if err != nil {
		t.Fatal(err)
	}
	want := "MODE=hotspot\nCLIENT_SSID_HEX=\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=49454545\nHOTSPOT_PSK=f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e\n"
	if string(in) != want {
		t.Fatalf("got %q", in)
	}
}

func TestValidate(t *testing.T) {
	cur := State{Device: true, Mode: ModeClient, ClientSSID: "Home", HotspotSSID: "Hot"}
	long := strings.Repeat("a", 33)
	tests := []struct {
		name string
		cur  State
		c    Change
		msg  string
	}{
		{"no device", State{}, Change{Mode: ModeClient, ClientSSID: "a", ClientPassword: "12345678"}, "This device has no Wi-Fi."},
		{"hotspot empty ssid", cur, Change{Mode: ModeHotspot}, "Enter a name for the hotspot."},
		{"client empty ssid", cur, Change{Mode: ModeClient}, "Enter the name of the Wi-Fi network."},
		{"long ssid", cur, Change{Mode: ModeClient, ClientSSID: long, ClientPassword: "12345678"}, "The network name can have at most 32 bytes."},
		{"changed ssid no pass", cur, Change{Mode: ModeClient, ClientSSID: "Other"}, "Enter the password again when you change the network name."},
		{"new network no pass", State{Device: true, Mode: ModeClient, ClientSSID: "Home"}, Change{Mode: ModeHotspot, ClientSSID: "Home", HotspotSSID: "New"}, "Enter a password for the new network."},
		{"client short pass", cur, Change{Mode: ModeClient, ClientSSID: "Home", ClientPassword: "1234567"}, "The Wi-Fi password needs 8 to 63 characters."},
		{"hotspot non-ascii", cur, Change{Mode: ModeHotspot, HotspotSSID: "Hot", HotspotPassword: "ääääääää"}, "The hotspot password can only use letters A–Z, digits and simple symbols."},
		{"hotspot 64 hex", cur, Change{Mode: ModeHotspot, HotspotSSID: "Hot", HotspotPassword: strings.Repeat("a", 64)}, "The hotspot password needs 8 to 63 characters."},
		{"control char", cur, Change{Mode: ModeClient, ClientSSID: "a\nb", ClientPassword: "12345678"}, "The network name has characters that are not allowed."},
		{"tab", cur, Change{Mode: ModeClient, ClientSSID: "a\tb", ClientPassword: "12345678"}, "The network name has characters that are not allowed."},
		{"escape", cur, Change{Mode: ModeClient, ClientSSID: "a\x1bb", ClientPassword: "12345678"}, "The network name has characters that are not allowed."},
		{"delete", cur, Change{Mode: ModeClient, ClientSSID: "a\x7fb", ClientPassword: "12345678"}, "The network name has characters that are not allowed."},
		{"next line U+0085", cur, Change{Mode: ModeClient, ClientSSID: "a\u0085b", ClientPassword: "12345678"}, "The network name has characters that are not allowed."},
		{"nul", cur, Change{Mode: ModeClient, ClientSSID: "a\x00b", ClientPassword: "12345678"}, "The network name has characters that are not allowed."},
		{"bad utf8", cur, Change{Mode: ModeClient, ClientSSID: "a\xffb", ClientPassword: "12345678"}, "The network name has characters that are not allowed."},
		{"bad mode", cur, Change{Mode: "x", ClientSSID: "Home"}, "Choose client or hotspot."},
	}
	for _, tt := range tests {
		err := Validate(tt.cur, tt.c)
		var fe *FormError
		if !errors.As(err, &fe) || fe.Msg != tt.msg {
			t.Errorf("%s: got %v want %q", tt.name, err, tt.msg)
		}
	}
	ok := []Change{
		{Mode: ModeClient, ClientSSID: "Home", HotspotSSID: "Hot"},
		{Mode: ModeClient, ClientSSID: "Home", ClientPassword: strings.Repeat("A", 64)},
		{Mode: ModeHotspot, HotspotSSID: "Hot", HotspotPassword: "pass word!"},
	}
	for i, c := range ok {
		if err := Validate(cur, c); err != nil {
			t.Errorf("ok %d: %v", i, err)
		}
	}
}

// TestSetInputKeepAndForget checks that an absent section keeps the saved
// network and that "forget" removes only the one network.
func TestSetInputKeepAndForget(t *testing.T) {
	both := State{Device: true, Mode: ModeClient, ClientSSID: "Home", HotspotSSID: "Hot"}
	onHot := State{Device: true, Mode: ModeHotspot, ClientSSID: "Home", HotspotSSID: "Hot"}
	line := func(mode, client, hot string) string {
		return "MODE=" + mode + "\nCLIENT_SSID_HEX=" + hx(client) + "\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=" + hx(hot) + "\nHOTSPOT_PSK=\n"
	}
	tests := []struct {
		name string
		cur  State
		c    Change
		want string
	}{
		{"client mode, hotspot absent keeps hotspot", both,
			Change{Mode: ModeClient, ClientSet: true, ClientSSID: "Home"}, line("client", "Home", "Hot")},
		{"hotspot mode, client absent keeps client", both,
			Change{Mode: ModeHotspot, HotspotSet: true, HotspotSSID: "Hot"}, line("hotspot", "Home", "Hot")},
		{"absent section ignores its empty name", both,
			Change{Mode: ModeClient, ClientSet: true, ClientSSID: "Home", HotspotSSID: ""}, line("client", "Home", "Hot")},
		{"sent empty hotspot name removes it", both,
			Change{Mode: ModeClient, ClientSet: true, ClientSSID: "Home", HotspotSet: true}, line("client", "Home", "")},
		{"forget hotspot", both,
			Change{Forget: "hotspot"}, line("client", "Home", "")},
		{"forget client", onHot,
			Change{Forget: "client"}, line("hotspot", "", "Hot")},
		{"forget ignores the other form fields", both,
			Change{Mode: ModeHotspot, HotspotSet: true, HotspotSSID: "New", HotspotPassword: "password", Forget: "hotspot"}, line("client", "Home", "")},
	}
	for _, tt := range tests {
		in, err := SetInput(tt.cur, tt.c)
		if err != nil || string(in) != tt.want {
			t.Errorf("%s: got %q %v want %q", tt.name, in, err, tt.want)
		}
	}
	bad := []struct {
		name  string
		cur   State
		c     Change
		msg   string
		field string
	}{
		{"forget active client", both, Change{Mode: ModeClient, Forget: "client"},
			"You cannot forget the network that is in use. Switch to the other mode first.", ""},
		{"forget active hotspot", onHot, Change{Forget: "hotspot"},
			"You cannot forget the network that is in use. Switch to the other mode first.", ""},
		{"forget unknown", both, Change{Forget: "all"}, "Choose the network to forget.", ""},
		{"forget not saved", State{Device: true, Mode: ModeClient, ClientSSID: "Home"}, Change{Forget: "hotspot"},
			"There is no saved network to forget.", ""},
	}
	for _, tt := range bad {
		_, err := SetInput(tt.cur, tt.c)
		var fe *FormError
		if !errors.As(err, &fe) || fe.Msg != tt.msg || fe.Field != tt.field {
			t.Errorf("%s: got %v", tt.name, err)
		}
	}
}
