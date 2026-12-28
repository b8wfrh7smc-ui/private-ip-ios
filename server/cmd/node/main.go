// The agent on each VPN server. It lets paying devices in and reports how busy the server is.
// It never reads who is connected from where.
package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/exec"
	"os/signal"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"

	"privateip/internal/wire"
)

const (
	iface     = "wg0"
	probeAddr = ":51821"         // the app times a connection to this to show the delay
	speedAddr = "10.66.0.1:7000" // speed test, only reachable through the VPN
	speedMax  = 60 << 20         // bytes per test
)

type agent struct {
	hub, token, wan, privateKey, publicKey string
	client                                 *http.Client
}

func main() {
	log.SetFlags(0)
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	key, err := os.ReadFile(env("WG_KEY", "/etc/privateip/wg.key"))
	if err != nil {
		log.Fatal(err)
	}
	a := &agent{hub: strings.TrimSuffix(os.Getenv("HUB_URL"), "/"), token: os.Getenv("NODE_TOKEN"), wan: os.Getenv("WAN"),
		privateKey: strings.TrimSpace(string(key)), client: &http.Client{Timeout: 40 * time.Second}}
	if a.publicKey, err = wg(ctx, a.privateKey+"\n", "pubkey"); err != nil {
		log.Fatal(err)
	}
	go serve(ctx, probeAddr, func(c net.Conn) {})
	go serve(ctx, speedAddr, speedTest)
	go a.report(ctx)
	a.syncPeers(ctx)
}

func env(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func wg(ctx context.Context, stdin string, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, "wg", args...)
	cmd.Stdin = strings.NewReader(stdin)
	var errOut bytes.Buffer
	cmd.Stderr = &errOut
	out, err := cmd.Output()
	if err != nil {
		return "", fmt.Errorf("wg %s: %v %s", args[0], err, errOut.String())
	}
	return strings.TrimSpace(string(out)), nil
}

func (a *agent) call(ctx context.Context, method, path, tag string, body any) (*http.Response, error) {
	var r io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return nil, err
		}
		r = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, a.hub+path, r)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+a.token)
	if tag != "" {
		req.Header.Set("If-None-Match", tag)
	}
	return a.client.Do(req)
}

// syncPeers keeps the list of allowed devices the same as the hub's.
// If the hub is away, everyone who is already allowed stays connected.
func (a *agent) syncPeers(ctx context.Context) {
	tag, wait := "", time.Second
	for ctx.Err() == nil {
		next, err := a.syncOnce(ctx, tag)
		if err == nil {
			tag, wait = next, time.Second
			continue
		}
		if ctx.Err() == nil {
			log.Printf("sync: %v", err)
		}
		select {
		case <-ctx.Done():
		case <-time.After(wait):
			wait = min(wait*2, 30*time.Second)
		}
	}
}

func (a *agent) syncOnce(ctx context.Context, tag string) (string, error) {
	resp, err := a.call(ctx, http.MethodGet, "/node/peers", tag, nil)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotModified {
		return tag, nil
	}
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("hub answered %s", resp.Status)
	}
	var list wire.Peers
	if err := json.NewDecoder(resp.Body).Decode(&list); err != nil {
		return "", err
	}
	conf, err := config(a.privateKey, list.Peers)
	if err != nil {
		return "", err
	}
	if _, err := wg(ctx, conf, "syncconf", iface, "/dev/stdin"); err != nil {
		return "", err
	}
	log.Printf("%d devices allowed", len(list.Peers))
	return resp.Header.Get("ETag"), nil
}

// config checks every value, so that nothing from the network can add its own lines.
func config(privateKey string, peers []wire.Peer) (string, error) {
	var b strings.Builder
	fmt.Fprintf(&b, "[Interface]\nPrivateKey = %s\nListenPort = 51820\n", privateKey)
	for _, p := range peers {
		key, err := base64.StdEncoding.DecodeString(p.PublicKey)
		v4, err4 := netip.ParseAddr(p.IPv4)
		v6, err6 := netip.ParseAddr(p.IPv6)
		if err := errors.Join(err, err4, err6); err != nil {
			return "", err
		}
		if len(key) != 32 || !netip.MustParsePrefix("10.66.0.0/16").Contains(v4) || !netip.MustParsePrefix("fd66::/64").Contains(v6) {
			return "", fmt.Errorf("bad device from hub")
		}
		fmt.Fprintf(&b, "[Peer]\nPublicKey = %s\nAllowedIPs = %s/32, %s/128\n", base64.StdEncoding.EncodeToString(key), v4, v6)
	}
	return b.String(), nil
}

// ---- how busy the server is ----

func (a *agent) report(ctx context.Context) {
	capacity := linkMbps(a.wan)
	last, lastAt := traffic(a.wan), time.Now()
	tick := time.NewTicker(10 * time.Second)
	defer tick.Stop()
	for {
		now := traffic(a.wan)
		var mbps float64
		if s := time.Since(lastAt).Seconds(); s > 1 && now >= last {
			mbps = float64(now-last) * 8 / 1e6 / s
		}
		last, lastAt = now, time.Now()
		r := wire.Report{PublicKey: a.publicKey, Load: min(max(cpuLoad(), mbps/capacity), 1), Mbps: mbps, Active: a.active(ctx)}
		if resp, err := a.call(ctx, http.MethodPost, "/node/report", "", r); err != nil {
			if ctx.Err() == nil {
				log.Printf("report: %v", err)
			}
		} else {
			resp.Body.Close()
			if resp.StatusCode >= 300 {
				log.Printf("report: hub answered %s", resp.Status)
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
		}
	}
}

// active counts devices with a fresh connection. Only the number leaves this function.
func (a *agent) active(ctx context.Context) (n int) {
	out, err := wg(ctx, "", "show", iface, "latest-handshakes")
	if err != nil {
		return 0
	}
	cut := time.Now().Add(-3 * time.Minute).Unix()
	for _, line := range strings.Split(out, "\n") {
		if f := strings.Fields(line); len(f) == 2 {
			if at, _ := strconv.ParseInt(f[1], 10, 64); at > cut {
				n++
			}
		}
	}
	return
}

func cpuLoad() float64 {
	b, _ := os.ReadFile("/proc/loadavg")
	first, _, _ := strings.Cut(string(b), " ")
	v, _ := strconv.ParseFloat(first, 64)
	return v / float64(runtime.NumCPU())
}

func linkMbps(dev string) float64 {
	if v, err := strconv.ParseFloat(os.Getenv("CAPACITY_MBPS"), 64); err == nil && v > 0 {
		return v
	}
	b, _ := os.ReadFile("/sys/class/net/" + dev + "/speed")
	if v, err := strconv.ParseFloat(strings.TrimSpace(string(b)), 64); err == nil && v > 0 {
		return v
	}
	return 1000
}

// traffic is the busier direction of the network card, in bytes since start.
func traffic(dev string) uint64 {
	read := func(name string) uint64 {
		b, _ := os.ReadFile("/sys/class/net/" + dev + "/statistics/" + name)
		v, _ := strconv.ParseUint(strings.TrimSpace(string(b)), 10, 64)
		return v
	}
	return max(read("rx_bytes"), read("tx_bytes"))
}

// ---- delay and speed ----

func serve(ctx context.Context, addr string, handle func(net.Conn)) {
	for ctx.Err() == nil {
		l, err := net.Listen("tcp", addr)
		if err != nil {
			log.Printf("listen %s: %v", addr, err)
			time.Sleep(5 * time.Second)
			continue
		}
		slots := make(chan struct{}, 200)
		stop := context.AfterFunc(ctx, func() { l.Close() })
		for {
			c, err := l.Accept()
			if err != nil {
				if errors.Is(err, net.ErrClosed) {
					break
				}
				time.Sleep(50 * time.Millisecond)
				continue
			}
			select {
			case slots <- struct{}{}:
				go func() { defer func() { c.Close(); <-slots }(); handle(c) }()
			default:
				c.Close()
			}
		}
		stop()
	}
}

func speedTest(c net.Conn) {
	c.SetDeadline(time.Now().Add(6 * time.Second))
	block := make([]byte, 256<<10)
	rand.Read(block)
	for sent := 0; sent < speedMax; {
		n, err := c.Write(block)
		if err != nil {
			return
		}
		sent += n
	}
}
