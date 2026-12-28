// A hub with a fake Apple and one fake server, for testing the app's client. Never deploy this.
package main

import (
	"fmt"
	"log"
	"net/http"
	"os"
	"time"

	"privateip/internal/fakeapple"
	"privateip/internal/hub"
)

func main() {
	apple := fakeapple.New(true)
	h, err := hub.New(hub.Config{DB: os.Args[1] + "/hub.db", BundleID: "com.example.privateip", PublicURL: "https://hub.test", AppleRoot: apple.Root})
	if err != nil {
		log.Fatal(err)
	}
	os.WriteFile(os.Args[1]+"/node.token", []byte(h.SeedForTests()), 0o600)
	if secret, err := h.SetAdmin("only for tests"); err == nil {
		os.WriteFile(os.Args[1]+"/totp", []byte(secret), 0o600)
	}
	now := time.Now()
	os.WriteFile(os.Args[1]+"/active.jws", []byte(apple.Sign(fakeapple.Purchase("1001", now.AddDate(1, 0, 0), now))), 0o600)
	os.WriteFile(os.Args[1]+"/ended.jws", []byte(apple.Sign(fakeapple.Purchase("1002", now.AddDate(0, 0, -30), now))), 0o600)
	fmt.Println("ready")
	log.Fatal(http.ListenAndServe("127.0.0.1:8099", h.Handler()))
}
