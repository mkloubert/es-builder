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
	"context"
	"net"
	"net/http"
	"strings"

	"emulationstation/webui/internal/network"
	"emulationstation/webui/internal/priv"
)

const (
	netTextOldImage   = "This image cannot change network settings. Build a new image to use this page."
	netTextNoWifi     = "This device has no Wi-Fi."
	netTextUnreadable = "The network settings cannot be read right now. Try again later."
	netTextNotSaved   = "The network settings could not be saved."
)

func (s *Server) networkRoutes(mux *http.ServeMux) {
	mux.HandleFunc("GET /network", s.handleNetwork)
	mux.HandleFunc("POST /network", s.handleNetworkSave)
}

type networkView struct {
	Notice      string // set instead of the form
	State       network.State
	Host        string // address the browser used
	HotspotHint string // placeholder for the hotspot name field (host name)
	HotspotAddr string // address of the web UI in hotspot mode
	Saved       bool   // show the result panel instead of the form
	SavedMode   string // "client" or "hotspot"
	SavedSSID   string // hotspot name, for the hotspot text
}

// hotspotAddr <st> : the hotspot address of the state if it is a plain IPv4
// address, else the default 10.42.0.1.
func hotspotAddr(st network.State) string {
	if ip := net.ParseIP(st.HotspotAddress); ip != nil && ip.To4() != nil && !strings.Contains(st.HotspotAddress, ":") {
		return st.HotspotAddress
	}
	return "10.42.0.1"
}

// readNetwork reads the Wi-Fi state. notice is a text for the user when the
// state cannot be used; the raw error is only logged.
func (s *Server) readNetwork(ctx context.Context) (st network.State, notice string) {
	out, err := s.d.Priv.WifiShow(ctx)
	if err != nil {
		if priv.IsUsage(err) {
			return st, netTextOldImage
		}
		s.logf("wifi-show: %v", err)
		return st, netTextUnreadable
	}
	st, err = network.ParseShow(out)
	if err == nil && !st.Device {
		return st, netTextNoWifi
	}
	if err != nil || st.Mode == "" {
		s.logf("wifi-show: unusable output: %v", err)
		return network.State{}, netTextUnreadable
	}
	return st, ""
}

// requestHost returns the host name or address of the request without the port.
func requestHost(r *http.Request) string {
	if h, _, err := net.SplitHostPort(r.Host); err == nil {
		return h
	}
	return strings.Trim(r.Host, "[]")
}

// hostName returns the host name if it fits an SSID, else "".
func (s *Server) hostName() string {
	if info, _ := s.d.Sysinfo.Collect(s.now()); len(info.Hostname) <= 32 {
		return info.Hostname
	}
	return ""
}

// formView <r> : reads the Wi-Fi state and builds the view of the form page.
func (s *Server) formView(r *http.Request) networkView {
	st, notice := s.readNetwork(r.Context())
	v := networkView{Notice: notice, State: st, Host: requestHost(r), HotspotAddr: hotspotAddr(st)}
	if notice == "" && st.HotspotSSID == "" {
		v.HotspotHint = s.hostName()
	}
	return v
}

func (s *Server) handleNetwork(w http.ResponseWriter, r *http.Request) {
	s.page(w, r, "network", "Network", s.formView(r))
}

// sent <r> <key> : true when the form field key was sent (even when empty).
// The inputs of the hidden mode are disabled, so the browser does not send them.
func sent(r *http.Request, key string) bool {
	_, ok := r.PostForm[key]
	return ok
}

func (s *Server) handleNetworkSave(w http.ResponseWriter, r *http.Request) {
	_ = r.ParseForm()
	st, notice := s.readNetwork(r.Context())
	if notice != "" {
		s.fail(w, r, http.StatusInternalServerError, notice)
		return
	}
	c := network.Change{
		Mode:            network.Mode(r.PostFormValue("mode")),
		ClientSet:       sent(r, "client_ssid"),
		ClientSSID:      r.PostFormValue("client_ssid"),
		ClientPassword:  r.PostFormValue("client_password"),
		HotspotSet:      sent(r, "hotspot_ssid"),
		HotspotSSID:     r.PostFormValue("hotspot_ssid"),
		HotspotPassword: r.PostFormValue("hotspot_password"),
		Forget:          r.PostFormValue("forget"),
	}
	if c.Forget == "" && c.Mode == network.ModeHotspot && c.HotspotSSID == "" && st.HotspotSSID == "" {
		c.HotspotSSID = s.hostName() // the field shows the host name as a hint
		c.HotspotSet = true
	}
	in, err := network.SetInput(st, c)
	if err != nil {
		if fe, ok := err.(*network.FormError); ok {
			s.failField(w, r, http.StatusBadRequest, fe.Field, fe.Msg)
			return
		}
		s.logf("wifi-set input: %v", err)
		s.fail(w, r, http.StatusInternalServerError, netTextNotSaved)
		return
	}
	if err := s.d.Priv.WifiSet(r.Context(), in); err != nil {
		s.logf("wifi-set: %v", err) // the error text has no input data
		s.fail(w, r, http.StatusInternalServerError, netTextNotSaved)
		return
	}
	if c.Forget != "" {
		// The mode stays the same, so the page can show the form again.
		v := s.formView(r)
		if isHTMX(r) {
			toastWith(w, toastMsg{Msg: "The network was forgotten.", Kind: toastOK})
			s.block(w, "network", "network_body", v)
			return
		}
		http.Redirect(w, r, "/network", http.StatusSeeOther)
		return
	}
	// A lasting panel, not a redirect: a redirect fetch can race the connection drop.
	rc, _ := network.Resolve(st, c) // cannot fail: SetInput already ran it
	v := networkView{Saved: true, SavedMode: string(rc.Mode), SavedSSID: rc.HotspotSSID, HotspotAddr: hotspotAddr(st)}
	if isHTMX(r) {
		s.block(w, "network", "network_saved", v)
		return
	}
	s.page(w, r, "network", "Network", v)
}
