// Package wire holds the messages between the hub and the VPN servers.
package wire

type Peer struct {
	PublicKey string `json:"publicKey"`
	IPv4      string `json:"ipv4"`
	IPv6      string `json:"ipv6"`
}

type Peers struct {
	Peers []Peer `json:"peers"`
}

// Report has totals only. It must never carry anything about one user.
type Report struct {
	PublicKey string  `json:"publicKey"`
	Load      float64 `json:"load"`
	Active    int     `json:"active"`
	Mbps      float64 `json:"mbps"`
}
