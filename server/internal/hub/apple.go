package hub

import (
	"crypto/ecdsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/asn1"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"math/big"
	"strings"
	"time"
)

// SHA-256 fingerprint of "Apple Root CA - G3". Everything Apple signs for us must lead back to it.
const appleRootG3 = "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179"

var (
	errSignature = errors.New("not signed by Apple")
	errWrongApp  = errors.New("purchase is for another app")

	oidLeaf         = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6, 11, 1}
	oidIntermediate = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6, 2, 1}
)

type appleVerifier struct {
	bundleID string
	products []string
	root     string
}

type appleTransaction struct {
	OriginalID  string `json:"originalTransactionId"`
	BundleID    string `json:"bundleId"`
	ProductID   string `json:"productId"`
	Expires     int64  `json:"expiresDate"`
	Revoked     int64  `json:"revocationDate"`
	Signed      int64  `json:"signedDate"`
	OfferType   int    `json:"offerType"`
	Environment string `json:"environment"`
}

// transaction checks a signed purchase and turns it into a customer.
// Sandbox purchases are accepted because App Review and TestFlight use them. Only Apple can sign those too.
func (v appleVerifier) transaction(jws string) (customer, error) {
	var t appleTransaction
	if err := v.verify(jws, &t); err != nil {
		return customer{}, err
	}
	known := false
	for _, p := range v.products {
		known = known || p == t.ProductID
	}
	if t.BundleID != v.bundleID || !known || t.OriginalID == "" || t.Expires == 0 {
		return customer{}, errWrongApp
	}
	return customer{ID: t.OriginalID, Product: t.ProductID, Trial: t.OfferType == 1, Revoked: t.Revoked != 0,
		Expires: time.UnixMilli(t.Expires), SignedAt: t.Signed}, nil
}

// notification handles App Store Server Notifications V2. ok is false for messages without a purchase, such as a test.
func (v appleVerifier) notification(jws string) (c customer, ok bool, err error) {
	var n struct {
		Data struct {
			Transaction string `json:"signedTransactionInfo"`
			Renewal     string `json:"signedRenewalInfo"`
		} `json:"data"`
	}
	if err = v.verify(jws, &n); err != nil || n.Data.Transaction == "" {
		return
	}
	if c, err = v.transaction(n.Data.Transaction); err != nil || n.Data.Renewal == "" {
		return c, err == nil, err
	}
	// Apple gives people extra days when a card fails. They keep the VPN for that time.
	var r struct {
		Grace int64 `json:"gracePeriodExpiresDate"`
	}
	if err = v.verify(n.Data.Renewal, &r); err == nil && r.Grace > c.Expires.UnixMilli() {
		c.Expires = time.UnixMilli(r.Grace)
	}
	return c, err == nil, err
}

func (v appleVerifier) verify(jws string, into any) error {
	parts := strings.Split(jws, ".")
	if len(parts) != 3 {
		return errSignature
	}
	var raw [3][]byte
	for i, p := range parts {
		b, err := base64.RawURLEncoding.DecodeString(p)
		if err != nil {
			return errSignature
		}
		raw[i] = b
	}
	var header struct {
		Alg string   `json:"alg"`
		X5c []string `json:"x5c"`
	}
	var dated struct {
		Signed int64 `json:"signedDate"`
	}
	if json.Unmarshal(raw[0], &header) != nil || header.Alg != "ES256" || len(header.X5c) != 3 ||
		json.Unmarshal(raw[1], &dated) != nil || dated.Signed <= 0 {
		return errSignature
	}
	var certs [3]*x509.Certificate
	for i, s := range header.X5c {
		der, err := base64.StdEncoding.DecodeString(s)
		if err != nil {
			return errSignature
		}
		if certs[i], err = x509.ParseCertificate(der); err != nil {
			return errSignature
		}
	}
	leaf, mid, root := certs[0], certs[1], certs[2]
	if fp := sha256.Sum256(root.Raw); hex.EncodeToString(fp[:]) != v.root {
		return errSignature
	}
	roots, mids := x509.NewCertPool(), x509.NewCertPool()
	roots.AddCert(root)
	mids.AddCert(mid)
	if _, err := leaf.Verify(x509.VerifyOptions{Roots: roots, Intermediates: mids, CurrentTime: time.UnixMilli(dated.Signed),
		KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageAny}}); err != nil {
		return errSignature
	}
	if !hasExtension(leaf, oidLeaf) || !hasExtension(mid, oidIntermediate) {
		return errSignature
	}
	key, ok := leaf.PublicKey.(*ecdsa.PublicKey)
	if !ok || len(raw[2]) != 64 {
		return errSignature
	}
	digest := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	if !ecdsa.Verify(key, digest[:], new(big.Int).SetBytes(raw[2][:32]), new(big.Int).SetBytes(raw[2][32:])) {
		return errSignature
	}
	return json.Unmarshal(raw[1], into)
}

func hasExtension(c *x509.Certificate, id asn1.ObjectIdentifier) bool {
	for _, e := range c.Extensions {
		if e.Id.Equal(id) {
			return true
		}
	}
	return false
}
