package hub

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"
)

func (h *Hub) appRoutes(m *http.ServeMux) {
	m.HandleFunc("GET /v1/servers", h.listServers)
	m.HandleFunc("POST /v1/devices", h.addDevice)
	m.HandleFunc("GET /v1/devices", h.signedIn(h.listDevices))
	m.HandleFunc("DELETE /v1/devices/{id}", h.signedIn(h.removeDevice))
	m.HandleFunc("POST /v1/plan", h.signedIn(h.updatePlan))
	m.HandleFunc("GET /v1/messages", h.signedIn(h.listMessages))
	m.HandleFunc("POST /v1/messages", h.signedIn(h.sendMessage))
	m.HandleFunc("DELETE /v1/account", h.signedIn(h.deleteAccount))
	m.HandleFunc("POST /apple/notifications", h.appleNotification)
}

type deviceHandler func(http.ResponseWriter, *http.Request, device)

// signedIn finds the device by its token. The plan may have ended: people can still get support and delete their data.
func (h *Hub) signedIn(next deviceHandler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		d, err := h.store.deviceByToken(bearer(r))
		if err != nil {
			bad(w, http.StatusUnauthorized, "signed_out")
			return
		}
		next(w, r, d)
	}
}

func decode(w http.ResponseWriter, r *http.Request, v any) bool {
	if err := json.NewDecoder(r.Body).Decode(v); err != nil {
		bad(w, http.StatusBadRequest, "bad_request")
		return false
	}
	return true
}

type serverJSON struct {
	ID        string  `json:"id"`
	City      string  `json:"city"`
	ShortName string  `json:"shortName"`
	Region    string  `json:"region"`
	Latitude  float64 `json:"latitude"`
	Longitude float64 `json:"longitude"`
	Host      string  `json:"host"`
	Port      int     `json:"port"`
	PublicKey string  `json:"publicKey"`
	Load      float64 `json:"load"`
}

// listServers only shows servers that are on and answering.
func (h *Hub) listServers(w http.ResponseWriter, r *http.Request) {
	nodes, err := h.store.nodes()
	if err != nil {
		fail(w, err)
		return
	}
	out := []serverJSON{}
	for _, n := range nodes {
		c, ok := cities[n.City]
		if !ok || !n.Enabled || !n.Online(h.now()) {
			continue
		}
		out = append(out, serverJSON{n.ID, n.City, c.Short, c.Region, c.Lat, c.Lon, n.Host, n.Port, n.PublicKey, n.Load})
	}
	reply(w, http.StatusOK, map[string]any{"servers": out})
}

func validKey(k string) bool {
	b, err := base64.StdEncoding.DecodeString(k)
	return err == nil && len(b) == 32 && base64.StdEncoding.EncodeToString(b) == k
}

func (h *Hub) addDevice(w http.ResponseWriter, r *http.Request) {
	if !h.allow(r, "devices", 20, time.Hour) {
		bad(w, http.StatusTooManyRequests, "slow_down")
		return
	}
	var in struct{ Transaction, PublicKey, Name, Replace string }
	if !decode(w, r, &in) {
		return
	}
	if !validKey(in.PublicKey) {
		bad(w, http.StatusBadRequest, "bad_key")
		return
	}
	c, err := h.apple.transaction(in.Transaction)
	if err == nil {
		c, err = h.store.saveCustomer(c)
	}
	if err == nil && !c.Active(h.now()) {
		err = errNoPlan
	}
	if err != nil {
		fail(w, err)
		return
	}
	name := in.Name
	if name != "iPad" {
		name = "iPhone" // only the kind of device, never the name its owner gave it
	}
	// Someone at the limit can swap one of their own devices for this one.
	if in.Replace != "" {
		if err := h.store.deleteDevice(c.ID, in.Replace); err != nil && !errors.Is(err, errNotFound) {
			fail(w, err)
			return
		}
	}
	d, token, err := h.store.addDevice(c.ID, name, in.PublicKey, h.now())
	if errors.Is(err, errTooMany) {
		list, err := h.deviceList(c.ID, "")
		if err != nil {
			fail(w, err)
			return
		}
		reply(w, http.StatusConflict, map[string]any{"error": "too_many_devices", "devices": list})
		return
	}
	if err != nil {
		fail(w, err)
		return
	}
	h.changes.notify()
	reply(w, http.StatusCreated, map[string]any{"token": token, "id": d.ID, "ipv4": d.IPv4(), "ipv6": d.IPv6()})
}

type deviceJSON struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Added   string `json:"added"`
	Current bool   `json:"current"`
}

func (h *Hub) deviceList(customerID, current string) ([]deviceJSON, error) {
	list, err := h.store.devices(customerID)
	out := []deviceJSON{}
	for _, d := range list {
		out = append(out, deviceJSON{d.ID, d.Name, d.AddedDay, d.ID == current})
	}
	return out, err
}

func (h *Hub) listDevices(w http.ResponseWriter, r *http.Request, me device) {
	out, err := h.deviceList(me.CustomerID, me.ID)
	if err != nil {
		fail(w, err)
		return
	}
	reply(w, http.StatusOK, map[string]any{"devices": out, "max": maxDevices})
}

func (h *Hub) removeDevice(w http.ResponseWriter, r *http.Request, me device) {
	if err := h.store.deleteDevice(me.CustomerID, r.PathValue("id")); err != nil {
		fail(w, err)
		return
	}
	h.changes.notify()
	w.WriteHeader(http.StatusNoContent)
}

// updatePlan is how the app reports a renewal, in case Apple's own message has not arrived.
func (h *Hub) updatePlan(w http.ResponseWriter, r *http.Request, me device) {
	var in struct{ Transaction string }
	if !decode(w, r, &in) {
		return
	}
	c, err := h.apple.transaction(in.Transaction)
	if err == nil && c.ID != me.CustomerID {
		err = errWrongApp // this device now uses another purchase, so it must register again
	}
	if err == nil {
		c, err = h.store.saveCustomer(c)
	}
	if err != nil {
		fail(w, err)
		return
	}
	h.changes.notify()
	reply(w, http.StatusOK, map[string]any{"active": c.Active(h.now())})
}

func (h *Hub) listMessages(w http.ResponseWriter, r *http.Request, me device) {
	list, err := h.store.messages(me.CustomerID)
	if err != nil {
		fail(w, err)
		return
	}
	type item struct {
		ID        int64  `json:"id"`
		FromHuman bool   `json:"fromSupport"`
		Text      string `json:"text"`
		At        int64  `json:"at"`
	}
	out := []item{}
	for _, m := range list {
		out = append(out, item{m.ID, m.FromAdmin, m.Text, m.At.Unix()})
	}
	reply(w, http.StatusOK, map[string]any{"messages": out})
}

func (h *Hub) sendMessage(w http.ResponseWriter, r *http.Request, me device) {
	var in struct{ Text string }
	if !decode(w, r, &in) {
		return
	}
	text := strings.TrimSpace(in.Text)
	if text == "" || utf8.RuneCountInString(text) > 2000 {
		bad(w, http.StatusBadRequest, "bad_message")
		return
	}
	n, err := h.store.recentMessageCount(me.CustomerID, h.now().Add(-time.Hour))
	if err == nil && n >= 30 {
		bad(w, http.StatusTooManyRequests, "slow_down")
		return
	}
	if err == nil {
		err = h.store.addMessage(me.CustomerID, text, false, h.now())
	}
	if err != nil {
		fail(w, err)
		return
	}
	w.WriteHeader(http.StatusCreated)
}

func (h *Hub) deleteAccount(w http.ResponseWriter, r *http.Request, me device) {
	if err := h.store.deleteCustomer(me.CustomerID); err != nil {
		fail(w, err)
		return
	}
	h.changes.notify()
	w.WriteHeader(http.StatusNoContent)
}

// appleNotification receives renewals, refunds and cancellations from Apple.
func (h *Hub) appleNotification(w http.ResponseWriter, r *http.Request) {
	var in struct{ SignedPayload string }
	if !decode(w, r, &in) {
		return
	}
	c, ok, err := h.apple.notification(in.SignedPayload)
	if err != nil {
		fail(w, err)
		return
	}
	if ok {
		// Only for people we already know. Apple's message must not bring back someone who deleted their data.
		if _, err := h.store.customer(c.ID); err == nil {
			if _, err := h.store.saveCustomer(c); err != nil {
				fail(w, err)
				return
			}
			h.changes.notify()
		}
	}
	w.WriteHeader(http.StatusOK)
}
