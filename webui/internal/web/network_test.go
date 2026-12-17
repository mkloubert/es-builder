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
	"encoding/hex"
	"encoding/json"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"emulationstation/webui/internal/network"
)

type codeErr int

func (c codeErr) Error() string { return "exit status" }
func (c codeErr) ExitCode() int { return int(c) }

const showCmd = "sudo -n /h wifi-show"

func hexOf(s string) string { return hex.EncodeToString([]byte(s)) }

func showOut(mode, client, hotspot string) string {
	return "WIFI_DEVICE=yes\nMODE=" + mode + "\nCLIENT_SSID_HEX=" + hexOf(client) +
		"\nHOTSPOT_SSID_HEX=" + hexOf(hotspot) + "\nHOTSPOT_ADDRESS=10.42.0.1\n"
}

func netEnv(t *testing.T, show string) (*env, *fakeRunner) {
	t.Helper()
	e := newEnv(t)
	fr := &fakeRunner{out: map[string]string{showCmd: show}}
	e.withRunner(fr)
	return e, fr
}

func toastOf(t *testing.T, h string) string {
	t.Helper()
	var m map[string]string
	if err := json.Unmarshal([]byte(h), &m); err != nil {
		t.Fatalf("trigger %q: %v", h, err)
	}
	return m["toast"]
}

func TestNetworkPageShowsState(t *testing.T) {
	e, _ := netEnv(t, showOut("hotspot", "Home Wifi", "Spiel-Zone"))
	w := e.get("/network")
	if w.Code != 200 {
		t.Fatal(w.Code)
	}
	b := w.Body.String()
	for _, want := range []string{"Home Wifi", "Spiel-Zone", "10.42.0.1", "Join a Wi-Fi network", "Open own hotspot",
		`name="mode" value="hotspot" checked`, `hx-confirm="The connection will drop. In hotspot mode, join the hotspot network and open https://10.42.0.1:11944. In client mode, find the new address in your router. If the settings are wrong, you can only fix them with a cable or with emulationstation.txt on the SD card."`} {
		if !strings.Contains(b, want) {
			t.Errorf("page lacks %q", want)
		}
	}
	if !strings.Contains(b, "example.com") {
		t.Error("page lacks the host the browser used")
	}
	for _, n := range []string{"client_password", "hotspot_password"} {
		if !strings.Contains(b, `name="`+n+`"`) || strings.Contains(b, `name="`+n+`" value=`) {
			t.Errorf("password field %s missing or prefilled", n)
		}
	}
	if !strings.Contains(b, `href="/network"`) || !strings.Contains(b, ">Network<") {
		t.Error("nav lacks Network")
	}
}

func TestNetworkNavOnEveryPage(t *testing.T) {
	e := newEnv(t)
	if b := e.get("/settings").Body.String(); !strings.Contains(b, `href="/network"`) {
		t.Error("settings page lacks the Network link")
	}
}

func TestNetworkPageHotspotPlaceholderHostName(t *testing.T) {
	e, _ := netEnv(t, showOut("client", "Home", ""))
	b := e.get("/network").Body.String()
	if !strings.Contains(b, `name="hotspot_ssid" value="" placeholder="emubox" maxlength="32"`) {
		t.Errorf("hotspot SSID field: want empty value and placeholder=\"emubox\"")
	}
}

func TestNetworkPageStates(t *testing.T) {
	cases := []struct {
		name string
		show string
		err  error
		want string
	}{
		{"old image", "", codeErr(2), "This image cannot change network settings. Build a new image to use this page."},
		{"no device", "WIFI_DEVICE=no\n", nil, "This device has no Wi-Fi."},
		{"unreadable", "WIFI_DEVICE=yes\nMODE=weird\n", nil, "The network settings cannot be read right now. Try again later."},
		{"no mode", "WIFI_DEVICE=yes\n", nil, "The network settings cannot be read right now. Try again later."},
		{"other error", "", codeErr(1), "The network settings cannot be read right now. Try again later."},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			e, fr := netEnv(t, c.show)
			if c.err != nil {
				fr.errs = map[string]error{showCmd: c.err}
			}
			w := e.get("/network")
			b := w.Body.String()
			if w.Code != 200 || !strings.Contains(b, c.want) {
				t.Fatalf("code=%d, lacks %q", w.Code, c.want)
			}
			if strings.Contains(b, "<form method=\"post\" action=\"/network\"") || strings.Contains(b, "exit status") {
				t.Error("form shown or raw error leaked")
			}
		})
	}
}

func TestNetworkPostValidateErrors(t *testing.T) {
	show := showOut("client", "Home", "")
	rows := []struct {
		form map[string]string
		want string
	}{
		{map[string]string{"mode": "client", "client_ssid": ""}, "Enter the name of the Wi-Fi network."},
		{map[string]string{"mode": "hotspot"}, "Enter a password for the new network."}, // host name is used
		{map[string]string{"mode": "x"}, "Choose client or hotspot."},
		{map[string]string{"mode": "client", "client_ssid": "Other"}, "Enter the password again when you change the network name."},
		{map[string]string{"mode": "hotspot", "hotspot_ssid": "Box", "hotspot_password": "short"}, "The hotspot password needs 8 to 63 characters."},
	}
	for _, r := range rows {
		e, fr := netEnv(t, show)
		form := map[string][]string{}
		for k, v := range r.form {
			form[k] = []string{v}
		}
		w := e.do("POST", "/network", form)
		if w.Code != 400 || toastOf(t, w.Header().Get("HX-Trigger")) != r.want {
			t.Errorf("%v: code=%d toast=%q", r.form, w.Code, w.Header().Get("HX-Trigger"))
		}
		if len(fr.stdins()) != 0 {
			t.Errorf("%v: wifi-set was called", r.form)
		}
	}
}

func TestNetworkPostSaves(t *testing.T) {
	e, fr := netEnv(t, showOut("client", "Home", ""))
	form := map[string][]string{"mode": {"hotspot"}, "client_ssid": {"Home"}, "hotspot_ssid": {"Spiel-Zone"}, "hotspot_password": {"secret-pass-1"}}
	w := e.do("POST", "/network", form)
	if w.Code != 200 {
		t.Fatalf("code=%d %s", w.Code, w.Header().Get("HX-Trigger"))
	}
	want, err := network.SetInput(network.State{Device: true, Mode: network.ModeClient, ClientSSID: "Home"},
		network.Change{Mode: network.ModeHotspot, ClientSSID: "Home", HotspotSSID: "Spiel-Zone", HotspotPassword: "secret-pass-1"})
	if err != nil {
		t.Fatal(err)
	}
	if got := fr.stdins(); len(got) != 1 || got[0] != string(want) {
		t.Fatalf("stdin=%q want %q", got, want)
	}
	b := w.Body.String()
	if !strings.Contains(b, "Saved. The connection drops in a few seconds. Join the network Spiel-Zone and open https://10.42.0.1:11944.") {
		t.Errorf("panel text: %q", b)
	}
	if strings.Contains(b, "<html") || strings.Contains(b, "<form") {
		t.Error("htmx answer must be the panel only")
	}
	if w.Header().Get("HX-Redirect") != "" || strings.Contains(w.Header().Get("HX-Trigger")+b, "secret-pass-1") {
		t.Error("redirect or password echoed")
	}
}

func TestNetworkPostSavedPanelClientMode(t *testing.T) {
	e, _ := netEnv(t, showOut("hotspot", "Home", "Zone"))
	w := e.do("POST", "/network", map[string][]string{"mode": {"client"}, "client_ssid": {"Home"}})
	if w.Code != 200 || !strings.Contains(w.Body.String(), "Saved. The connection drops in a few seconds. Find the new address of this device in your router.") {
		t.Fatalf("code=%d %q", w.Code, w.Body.String())
	}
	if strings.Contains(w.Body.String(), "10.42.0.1") {
		t.Error("client text must not name the hotspot address")
	}
}

func TestNetworkPostSavedPanelEscapesSSID(t *testing.T) {
	e, _ := netEnv(t, showOut("client", "Home", ""))
	w := e.do("POST", "/network", map[string][]string{"mode": {"hotspot"}, "client_ssid": {"Home"}, "hotspot_ssid": {"<b>&Zone"}, "hotspot_password": {"secret-pass-1"}})
	b := w.Body.String()
	if w.Code != 200 || !strings.Contains(b, "Join the network &lt;b&gt;&amp;Zone and open") || strings.Contains(b, "<b>&Zone") {
		t.Fatalf("code=%d %q", w.Code, b)
	}
}

func TestNetworkPostPlainFormRendersFullPage(t *testing.T) {
	e, fr := netEnv(t, showOut("client", "Home", ""))
	req := httptest.NewRequest("POST", "/network", strings.NewReader(url.Values{"mode": {"hotspot"}, "client_ssid": {"Home"}, "hotspot_ssid": {"Zone"}, "hotspot_password": {"secret-pass-1"}}.Encode()))
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.SetBasicAuth("u", "pw")
	w := serve(e.h, req)
	b := w.Body.String()
	if w.Code != 200 || w.Header().Get("Location") != "" || !strings.Contains(b, "<html") ||
		!strings.Contains(b, "Join the network Zone and open https://10.42.0.1:11944.") || strings.Contains(b, "<form method=\"post\" action=\"/network\"") {
		t.Fatalf("code=%d loc=%q body=%q", w.Code, w.Header().Get("Location"), b)
	}
	if len(fr.stdins()) != 1 {
		t.Errorf("stdins=%v", fr.stdins())
	}
}

func TestNetworkPostSetFails(t *testing.T) {
	e, fr := netEnv(t, showOut("client", "Home", ""))
	fr.errs = map[string]error{"sudo -n /h wifi-set": codeErr(1)}
	var log strings.Builder
	e.d.LogW = &log
	e.h = NewHandler(e.d)
	w := e.do("POST", "/network", map[string][]string{"mode": {"client"}, "client_ssid": {"Home"}, "client_password": {"secret-pass-1"}})
	if w.Code != 500 || toastOf(t, w.Header().Get("HX-Trigger")) != "The network settings could not be saved." {
		t.Fatalf("code=%d %q", w.Code, w.Header().Get("HX-Trigger"))
	}
	if strings.Contains(log.String(), "secret-pass-1") {
		t.Error("password logged")
	}
}

func TestNetworkPostUnreadableState(t *testing.T) {
	e, fr := netEnv(t, "")
	fr.errs = map[string]error{showCmd: codeErr(2)}
	w := e.do("POST", "/network", map[string][]string{"mode": {"client"}, "client_ssid": {"Home"}, "client_password": {"secret-pass-1"}})
	if w.Code != 500 || len(fr.stdins()) != 0 {
		t.Fatalf("code=%d stdins=%v", w.Code, fr.stdins())
	}
}

func TestNetworkPostClientModeEmptyHotspotField(t *testing.T) {
	e, fr := netEnv(t, showOut("client", "Home", ""))
	w := e.do("POST", "/network", map[string][]string{"mode": {"client"}, "client_ssid": {"Home"}})
	got := fr.stdins()
	if w.Code != 200 || len(got) != 1 || !strings.Contains(got[0], "HOTSPOT_SSID_HEX=\n") {
		t.Fatalf("code=%d stdin=%q", w.Code, got)
	}
}

func TestNetworkPostHotspotModeUsesHostName(t *testing.T) {
	e, fr := netEnv(t, showOut("client", "Home", ""))
	w := e.do("POST", "/network", map[string][]string{"mode": {"hotspot"}, "client_ssid": {"Home"}, "hotspot_password": {"secret-pass-1"}})
	got := fr.stdins()
	if w.Code != 200 || len(got) != 1 || !strings.Contains(got[0], "HOTSPOT_SSID_HEX="+hexOf("emubox")+"\n") {
		t.Fatalf("code=%d stdin=%q", w.Code, got)
	}
}
