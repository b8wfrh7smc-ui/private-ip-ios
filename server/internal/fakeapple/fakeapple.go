// Package fakeapple signs purchases the way Apple does, with its own root. Only for tests.
package fakeapple

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/asn1"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"math/big"
	"time"
)

type Apple struct {
	chain []string
	key   *ecdsa.PrivateKey
	Root  string
}

func must[T any](v T, err error) T {
	if err != nil {
		panic(err)
	}
	return v
}

func New(marked bool) *Apple {
	ext := func(last ...int) []pkix.Extension {
		if !marked {
			return nil
		}
		return []pkix.Extension{{Id: append(asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6}, last...), Value: []byte{5, 0}}}
	}
	make := func(name string, ca bool, e []pkix.Extension, parent *x509.Certificate, signer *ecdsa.PrivateKey) (*x509.Certificate, *ecdsa.PrivateKey) {
		k := must(ecdsa.GenerateKey(elliptic.P256(), rand.Reader))
		t := &x509.Certificate{SerialNumber: big.NewInt(time.Now().UnixNano()), Subject: pkix.Name{CommonName: name}, NotBefore: time.Now().AddDate(-1, 0, 0),
			NotAfter: time.Now().AddDate(1, 0, 0), IsCA: ca, BasicConstraintsValid: true, KeyUsage: x509.KeyUsageDigitalSignature | x509.KeyUsageCertSign, ExtraExtensions: e}
		if parent == nil {
			parent, signer = t, k
		}
		return must(x509.ParseCertificate(must(x509.CreateCertificate(rand.Reader, t, parent, &k.PublicKey, signer)))), k
	}
	root, rootKey := make("root", true, nil, nil, nil)
	mid, midKey := make("mid", true, ext(2, 1), root, rootKey)
	leaf, key := make("leaf", false, ext(11, 1), mid, midKey)
	fp := sha256.Sum256(root.Raw)
	a := &Apple{key: key, Root: hex.EncodeToString(fp[:])}
	for _, c := range []*x509.Certificate{leaf, mid, root} {
		a.chain = append(a.chain, base64.StdEncoding.EncodeToString(c.Raw))
	}
	return a
}

func (a *Apple) Sign(payload map[string]any) string {
	e := base64.RawURLEncoding
	text := e.EncodeToString(must(json.Marshal(map[string]any{"alg": "ES256", "x5c": a.chain}))) + "." + e.EncodeToString(must(json.Marshal(payload)))
	sum := sha256.Sum256([]byte(text))
	r, s, err := ecdsa.Sign(rand.Reader, a.key, sum[:])
	if err != nil {
		panic(err)
	}
	sig := make([]byte, 64)
	r.FillBytes(sig[:32])
	s.FillBytes(sig[32:])
	return text + "." + e.EncodeToString(sig)
}

func Purchase(id string, expires, signed time.Time) map[string]any {
	return map[string]any{"originalTransactionId": id, "bundleId": "com.example.privateip", "productId": "privateip.yearly",
		"expiresDate": expires.UnixMilli(), "signedDate": signed.UnixMilli(), "environment": "Sandbox"}
}
