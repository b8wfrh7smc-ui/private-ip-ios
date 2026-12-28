// Package hub is the central server: the API for the app, the API for the VPN servers, and the admin panel.
package hub

import (
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"hash/maphash"
	"log"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"
)

type Config struct {
	DB         string
	BundleID   string
	PublicURL  string // https://vpn.example.com
	NodeBinary string // the agent that install.sh downloads
	AppleRoot  string // fingerprint of the root that signs purchases; only tests change it
	TrustProxy bool   // read the caller from X-Forwarded-For, for use behind Caddy
}

type Hub struct {
	cfg     Config
	store   *store
	apple   appleVerifier
	now     func() time.Time
	changes *broadcast
	limits  *limiter
	admin   *admin
}

func New(cfg Config) (*Hub, error) {
	if cfg.AppleRoot == "" {
		cfg.AppleRoot = appleRootG3
	}
	s, err := openStore(cfg.DB)
	if err != nil {
		return nil, err
	}
	h := &Hub{cfg: cfg, store: s, now: time.Now, changes: newBroadcast(), limits: newLimiter(),
		apple: appleVerifier{bundleID: cfg.BundleID, products: []string{"privateip.monthly", "privateip.yearly"}, root: cfg.AppleRoot}}
	h.admin = newAdmin(h)
	return h, nil
}

func (h *Hub) Close() error { return h.store.db.Close() }

// Run does the hourly clean-up until ctx ends.
func (h *Hub) Run(ctx context.Context) {
	for {
		if err := h.store.cleanUp(h.now()); err != nil {
			log.Printf("clean-up: %v", err)
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(time.Hour):
		}
	}
}

func (h *Hub) Handler() http.Handler {
	m := http.NewServeMux()
	m.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) { w.Write([]byte("ok\n")) })
	h.appRoutes(m)
	h.nodeRoutes(m)
	h.admin.routes(m)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Strict-Transport-Security", "max-age=31536000")
		w.Header().Set("Cache-Control", "no-store")
		r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
		m.ServeHTTP(w, r)
	})
}

func reply(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(v)
}

// fail sends an error the app understands. Unknown errors are logged here and kept from the caller.
func fail(w http.ResponseWriter, err error) {
	code, name := http.StatusInternalServerError, "server_error"
	switch {
	case errors.Is(err, errSignature), errors.Is(err, errWrongApp):
		code, name = http.StatusForbidden, "bad_purchase"
	case errors.Is(err, errNoPlan):
		code, name = http.StatusPaymentRequired, "no_plan"
	case errors.Is(err, errTooMany):
		code, name = http.StatusConflict, "too_many_devices"
	case errors.Is(err, errKeyInUse):
		code, name = http.StatusConflict, "key_in_use"
	case errors.Is(err, errNotFound):
		code, name = http.StatusNotFound, "not_found"
	default:
		log.Printf("error: %v", err)
	}
	reply(w, code, map[string]string{"error": name})
}

func bad(w http.ResponseWriter, code int, name string) {
	reply(w, code, map[string]string{"error": name})
}

func bearer(r *http.Request) string {
	t, _ := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	return t
}

// ---- telling the VPN servers that something changed ----

type broadcast struct {
	mu sync.Mutex
	ch chan struct{}
}

func newBroadcast() *broadcast { return &broadcast{ch: make(chan struct{})} }

func (b *broadcast) wait() <-chan struct{} {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.ch
}

func (b *broadcast) notify() {
	b.mu.Lock()
	defer b.mu.Unlock()
	close(b.ch)
	b.ch = make(chan struct{})
}

// ---- rate limits ----

// limiter counts calls per address in memory. Addresses are hashed with a random seed and never written anywhere.
type limiter struct {
	mu   sync.Mutex
	seed maphash.Seed
	hits map[uint64][]time.Time
}

func newLimiter() *limiter { return &limiter{seed: maphash.MakeSeed(), hits: map[uint64][]time.Time{}} }

func (l *limiter) allow(key string, max int, per time.Duration, now time.Time) bool {
	id := maphash.String(l.seed, key)
	l.mu.Lock()
	defer l.mu.Unlock()
	if len(l.hits) > 50_000 {
		clear(l.hits)
	}
	recent := l.hits[id][:0]
	for _, t := range l.hits[id] {
		if now.Sub(t) < per {
			recent = append(recent, t)
		}
	}
	if len(recent) >= max {
		l.hits[id] = recent
		return false
	}
	l.hits[id] = append(recent, now)
	return true
}

func (h *Hub) allow(r *http.Request, action string, max int, per time.Duration) bool {
	caller, _, _ := net.SplitHostPort(r.RemoteAddr)
	if h.cfg.TrustProxy {
		// The proxy adds the real caller at the end. Anything before that came from the caller.
		list := strings.Split(r.Header.Get("X-Forwarded-For"), ",")
		if last := strings.TrimSpace(list[len(list)-1]); last != "" {
			caller = last
		}
	}
	return h.limits.allow(action+"|"+caller, max, per, h.now())
}
