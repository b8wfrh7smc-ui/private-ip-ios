package hub

import (
	"encoding/base64"
	"time"
)

// SeedForTests adds a few servers that look online, and returns the token of one more that is not set up yet.
// Used by cmd/testhub only.
func (h *Hub) SeedForTests() string {
	key := base64.StdEncoding.EncodeToString(make([]byte, 32))
	for i, c := range []string{"New York", "Amsterdam", "Singapore"} {
		id, _, _ := h.store.addNode(c, "203.0.113."+string(rune('1'+i)), 51820)
		h.store.reportNode(id, key, .1*float64(i+1), 100, 3, h.now().Add(time.Hour))
	}
	_, token, _ := h.store.addNode("Paris", "192.0.2.1", 51820)
	return token
}
