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
	return toastFull(t, h).Msg
}

// toastFull decodes the toast object of an HX-Trigger header.
func toastFull(t *testing.T, h string) toastMsg {
	t.Helper()
	var m map[string]json.RawMessage
	if err := json.Unmarshal([]byte(h), &m); err != nil {
		t.Fatalf("trigger %q: %v", h, err)
	}
	var tm toastMsg
	if err := json.Unmarshal(m["toast"], &tm); err != nil {
		t.Fatalf("toast in %q: %v", h, err)
	}
	return tm
}

func TestNetworkPageShowsState(t *testing.T) {
	e, _ := netEnv(t, showOut("hotspot", "Home Wifi", "Spiel-Zone"))
	w := e.get("/network")
	if w.Code != 200 {
		t.Fatal(w.Code)
	}
	b := w.Body.String()
	for _, want := range []string{"Home Wifi", "Spiel-Zone", "10.42.0.1", "Join a Wi-Fi network", "Start a hotspot on this device",
		`name="mode" value="hotspot" checked`} {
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
		form  map[string]string
		want  string
		field string
	}{
		{map[string]string{"mode": "client", "client_ssid": ""}, "Enter the name of the Wi-Fi network.", "client_ssid"},
		{map[string]string{"mode": "hotspot"}, "Enter a password for the new network.", "hotspot_password"}, // host name is used
		{map[string]string{"mode": "x"}, "Choose client or hotspot.", "mode"},
		{map[string]string{"mode": "client", "client_ssid": "Other"}, "Enter the password again when you change the network name.", "client_password"},
		{map[string]string{"mode": "hotspot", "hotspot_ssid": "Box", "hotspot_password": "short"}, "The hotspot password needs 8 to 63 characters.", "hotspot_password"},
		{map[string]string{"mode": "client", "client_ssid": "Home", "client_password": "pass\x01word"}, "The Wi-Fi password can only use letters A–Z, digits and simple symbols.", "client_password"},
	}
	for _, r := range rows {
		e, fr := netEnv(t, show)
		form := map[string][]string{}
		for k, v := range r.form {
			form[k] = []string{v}
		}
		w := e.do("POST", "/network", form)
		tm := toastFull(t, w.Header().Get("HX-Trigger"))
		if w.Code != 400 || tm.Msg != r.want || tm.Kind != toastError || tm.Field != r.field {
			t.Errorf("%v: code=%d toast=%+v", r.form, w.Code, tm)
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
		network.Change{Mode: network.ModeHotspot, ClientSet: true, ClientSSID: "Home", HotspotSet: true, HotspotSSID: "Spiel-Zone", HotspotPassword: "secret-pass-1"})
	if err != nil {
		t.Fatal(err)
	}
	if got := fr.stdins(); len(got) != 1 || got[0] != string(want) {
		t.Fatalf("stdin=%q want %q", got, want)
	}
	b := w.Body.String()
	if !strings.Contains(b, `Saved. The connection drops in a few seconds. Join the network Spiel-Zone and open <a href="https://10.42.0.1:11944" class="text-accent-fg underline underline-offset-4">https://10.42.0.1:11944</a>.`) {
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
		!strings.Contains(b, `Join the network Zone and open <a href="https://10.42.0.1:11944"`) || strings.Contains(b, "<form method=\"post\" action=\"/network\"") {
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

func TestNetworkPageModeMarkup(t *testing.T) {
	e, _ := netEnv(t, showOut("client", "Home", "Hot"))
	b := e.get("/network").Body.String()
	for _, want := range []string{
		"Join a Wi-Fi network or start a hotspot on this device.",
		`class="radio" type="radio" name="mode" value="client"`,
		`class="radio" type="radio" name="mode" value="hotspot"`,
		`x-show="mode === 'client'"`,
		`x-show="mode === 'hotspot'"`,
		`data-confirm-label="Switch network"`,
		// confirm texts of spec 5.4, built by Alpine with the entered name
		`:hx-confirm="ask()"`,
		"Switch to the hotspot “",
		"”? The connection drops. Join “",
		"”, then open ",
		"Join the Wi-Fi “",
		"”? The connection drops. Find the new address of this device in your router.",
		"If something is wrong, you can only fix it with a cable or with emulationstation.txt on the SD card.",
		"Leave a password empty to keep the saved one.",
	} {
		if !strings.Contains(b, want) {
			t.Errorf("page lacks %q", want)
		}
	}
	for _, bad := range []string{"Leave a network name empty", "Open own hotspot", "open the own hotspot"} {
		if strings.Contains(b, bad) {
			t.Errorf("page still has %q", bad)
		}
	}
	inputs := map[string][]string{
		"client_ssid":      {`:disabled="mode !== 'client'"`, `maxlength="32"`, `autocapitalize="off"`, `autocorrect="off"`, `spellcheck="false"`},
		"hotspot_ssid":     {`:disabled="mode !== 'hotspot'"`, `maxlength="32"`, `autocapitalize="off"`, `autocorrect="off"`, `spellcheck="false"`},
		"client_password":  {`:disabled="mode !== 'client'"`, `autocomplete="new-password"`, `maxlength="64"`},
		"hotspot_password": {`:disabled="mode !== 'hotspot'"`, `autocomplete="new-password"`, `minlength="8"`, `maxlength="63"`},
	}
	for name, wants := range inputs {
		tag := inputTag(b, name)
		if tag == "" {
			t.Errorf("no input %s", name)
			continue
		}
		for _, want := range wants {
			if !strings.Contains(tag, want) {
				t.Errorf("input %s lacks %s: %s", name, want, tag)
			}
		}
	}
}

// inputTag returns the <input ...> tag with the given name, or "".
func inputTag(b, name string) string {
	i := strings.Index(b, `name="`+name+`"`)
	if i < 0 {
		return ""
	}
	start := strings.LastIndex(b[:i], "<input")
	end := strings.Index(b[i:], ">")
	if start < 0 || end < 0 {
		return ""
	}
	return b[start : i+end+1]
}

func TestNetworkPageForgetButton(t *testing.T) {
	rows := []struct {
		name          string
		show          string
		client, hspot bool
	}{
		{"client active, hotspot saved", showOut("client", "Home", "Hot"), false, true},
		{"hotspot active, client saved", showOut("hotspot", "Home", "Hot"), true, false},
		{"client active, no hotspot", showOut("client", "Home", ""), false, false},
		{"hotspot active, no client", showOut("hotspot", "", "Hot"), false, false},
	}
	for _, r := range rows {
		t.Run(r.name, func(t *testing.T) {
			e, _ := netEnv(t, r.show)
			b := e.get("/network").Body.String()
			for who, want := range map[string]bool{"client": r.client, "hotspot": r.hspot} {
				has := strings.Contains(b, `hx-vals='{"forget":"`+who+`"}'`)
				if has != want {
					t.Errorf("forget %s button shown=%v want %v", who, has, want)
				}
			}
			if r.client || r.hspot {
				for _, want := range []string{"Forget this network", `data-confirm-label="Forget network"`, `class="btn btn-danger"`} {
					if !strings.Contains(b, want) {
						t.Errorf("page lacks %q", want)
					}
				}
			}
		})
	}
	e, _ := netEnv(t, showOut("client", "Home", "Hot"))
	b := e.get("/network").Body.String()
	if !strings.Contains(b, "Forget the hotspot “Hot”? To use it again, enter its name and password.") {
		t.Error("forget confirm text missing")
	}
}

func TestNetworkPostAbsentSectionKeepsSaved(t *testing.T) {
	rows := []struct {
		name string
		show string
		form map[string][]string
		want string
	}{
		{"client mode keeps hotspot", showOut("client", "Home", "Hot"),
			map[string][]string{"mode": {"client"}, "client_ssid": {"Home"}, "client_password": {""}},
			"MODE=client\nCLIENT_SSID_HEX=" + hexOf("Home") + "\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=" + hexOf("Hot") + "\nHOTSPOT_PSK=\n"},
		{"hotspot mode keeps client", showOut("client", "Home", "Hot"),
			map[string][]string{"mode": {"hotspot"}, "hotspot_ssid": {"Hot"}},
			"MODE=hotspot\nCLIENT_SSID_HEX=" + hexOf("Home") + "\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=" + hexOf("Hot") + "\nHOTSPOT_PSK=\n"},
		{"sent empty hotspot name removes it", showOut("client", "Home", "Hot"),
			map[string][]string{"mode": {"client"}, "client_ssid": {"Home"}, "hotspot_ssid": {""}},
			"MODE=client\nCLIENT_SSID_HEX=" + hexOf("Home") + "\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=\nHOTSPOT_PSK=\n"},
	}
	for _, r := range rows {
		t.Run(r.name, func(t *testing.T) {
			e, fr := netEnv(t, r.show)
			w := e.do("POST", "/network", r.form)
			if got := fr.stdins(); w.Code != 200 || len(got) != 1 || got[0] != r.want {
				t.Fatalf("code=%d stdin=%q want %q", w.Code, got, r.want)
			}
		})
	}
}

func TestNetworkPostForget(t *testing.T) {
	e, fr := netEnv(t, showOut("client", "Home", "Hot"))
	// The button sits in the form, so htmx also sends the form fields; they are ignored.
	w := e.do("POST", "/network", map[string][]string{"forget": {"hotspot"}, "mode": {"hotspot"}, "hotspot_ssid": {"Hot"}})
	want := "MODE=client\nCLIENT_SSID_HEX=" + hexOf("Home") + "\nCLIENT_PSK=\nHOTSPOT_SSID_HEX=\nHOTSPOT_PSK=\n"
	if got := fr.stdins(); w.Code != 200 || len(got) != 1 || got[0] != want {
		t.Fatalf("code=%d stdin=%q", w.Code, got)
	}
	tm := toastFull(t, w.Header().Get("HX-Trigger"))
	if tm.Kind != toastOK || tm.Msg != "The network was forgotten." {
		t.Errorf("toast %+v", tm)
	}
	if b := w.Body.String(); !strings.Contains(b, `<form method="post" action="/network"`) || strings.Contains(b, "<html") || strings.Contains(b, "Saved. The connection drops") {
		t.Errorf("want the form again: %q", b)
	}

	e, fr = netEnv(t, showOut("client", "Home", "Hot"))
	w = e.do("POST", "/network", map[string][]string{"forget": {"client"}, "mode": {"hotspot"}})
	tm = toastFull(t, w.Header().Get("HX-Trigger"))
	if w.Code != 400 || tm.Kind != toastError || tm.Msg != "You cannot forget the network that is in use. Switch to the other mode first." || len(fr.stdins()) != 0 {
		t.Fatalf("code=%d toast=%+v stdins=%v", w.Code, tm, fr.stdins())
	}
}
