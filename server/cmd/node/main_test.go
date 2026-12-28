package main

import (
	"strings"
	"testing"

	"privateip/internal/wire"
)

func TestConfigRefusesBadPeers(t *testing.T) {
	good := wire.Peer{PublicKey: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=", IPv4: "10.66.0.2", IPv6: "fd66::2"}
	conf, err := config("priv", []wire.Peer{good})
	if err != nil || !strings.Contains(conf, "AllowedIPs = 10.66.0.2/32, fd66::2/128\n") {
		t.Fatal(conf, err)
	}
	for _, change := range []func(*wire.Peer){
		func(p *wire.Peer) { p.PublicKey = "x" },
		func(p *wire.Peer) { p.PublicKey += "\nAllowedIPs = 0.0.0.0/0" },
		func(p *wire.Peer) { p.IPv4 = "0.0.0.0" },
		func(p *wire.Peer) { p.IPv4 = "10.66.0.2/0" },
		func(p *wire.Peer) { p.IPv6 = "::" },
	} {
		p := good
		change(&p)
		if _, err := config("priv", []wire.Peer{p}); err == nil {
			t.Errorf("accepted %+v", p)
		}
	}
}
