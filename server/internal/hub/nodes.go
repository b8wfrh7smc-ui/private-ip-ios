package hub

import (
	"crypto/sha256"
	_ "embed"
	"encoding/hex"
	"encoding/json"
	"math"
	"net/http"
	"os"
	"time"

	"privateip/internal/wire"
)

//go:embed web/install.sh
var installScript []byte

const longPoll = 20 * time.Second

func (h *Hub) nodeRoutes(m *http.ServeMux) {
	m.HandleFunc("GET /node/peers", h.fromNode(h.nodePeers))
	m.HandleFunc("POST /node/report", h.fromNode(h.nodeReport))
	m.HandleFunc("GET /install.sh", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/x-shellscript")
		w.Write(installScript)
	})
	m.HandleFunc("GET /download/node", func(w http.ResponseWriter, r *http.Request) {
		if _, err := os.Stat(h.cfg.NodeBinary); err != nil {
			bad(w, http.StatusNotFound, "not_found")
			return
		}
		w.Header().Set("Content-Type", "application/octet-stream")
		http.ServeFile(w, r, h.cfg.NodeBinary)
	})
}

func (h *Hub) fromNode(next func(http.ResponseWriter, *http.Request, node)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		n, err := h.store.nodeByToken(bearer(r))
		if err != nil {
			bad(w, http.StatusUnauthorized, "signed_out")
			return
		}
		next(w, r, n)
	}
}

// nodePeers answers at once if the list changed, and otherwise waits for a change.
// That is how a new device can connect right after it registers.
func (h *Hub) nodePeers(w http.ResponseWriter, r *http.Request, n node) {
	deadline := time.After(longPoll)
	for {
		changed := h.changes.wait()
		body, tag, err := h.peerList(n.ID)
		if err != nil {
			fail(w, err)
			return
		}
		if tag != r.Header.Get("If-None-Match") {
			w.Header().Set("ETag", tag)
			w.Header().Set("Content-Type", "application/json")
			w.Write(body)
			return
		}
		select {
		case <-changed:
		case <-deadline:
			w.WriteHeader(http.StatusNotModified)
			return
		case <-r.Context().Done():
			return
		}
	}
}

func (h *Hub) peerList(nodeID string) (body []byte, tag string, err error) {
	out := wire.Peers{Peers: []wire.Peer{}}
	nodes, err := h.store.nodes()
	if err != nil {
		return nil, "", err
	}
	for _, n := range nodes {
		if n.ID != nodeID || !n.Enabled {
			continue
		}
		devices, err := h.store.activeDevices(h.now())
		if err != nil {
			return nil, "", err
		}
		for _, d := range devices {
			out.Peers = append(out.Peers, wire.Peer{PublicKey: d.PublicKey, IPv4: d.IPv4(), IPv6: d.IPv6()})
		}
	}
	body, err = json.Marshal(out)
	sum := sha256.Sum256(body)
	return body, `"` + hex.EncodeToString(sum[:16]) + `"`, err
}

func (h *Hub) nodeReport(w http.ResponseWriter, r *http.Request, n node) {
	var in wire.Report
	if !decode(w, r, &in) {
		return
	}
	if !validKey(in.PublicKey) || math.IsNaN(in.Load) {
		bad(w, http.StatusBadRequest, "bad_report")
		return
	}
	if err := h.store.reportNode(n.ID, in.PublicKey, min(max(in.Load, 0), 1), max(in.Mbps, 0), max(in.Active, 0), h.now()); err != nil {
		fail(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
