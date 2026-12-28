package main

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"golang.org/x/term"
	"privateip/internal/hub"
)

func env(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func main() {
	log.SetFlags(0)
	h, err := hub.New(hub.Config{
		DB:         env("HUB_DB", "hub.db"),
		BundleID:   env("HUB_BUNDLE_ID", "com.example.privateip"),
		PublicURL:  strings.TrimSuffix(env("HUB_URL", "https://localhost"), "/"),
		NodeBinary: env("HUB_NODE_BINARY", "privateip-node"),
		TrustProxy: os.Getenv("HUB_TRUST_PROXY") == "1",
	})
	if err != nil {
		log.Fatal(err)
	}
	defer h.Close()

	if len(os.Args) > 1 {
		if os.Args[1] != "set-admin" {
			log.Fatal("usage: privateip-hub [set-admin]")
		}
		setAdmin(h)
		return
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	go h.Run(ctx)
	srv := &http.Server{Addr: env("HUB_LISTEN", "127.0.0.1:8080"), Handler: h.Handler(),
		ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 30 * time.Second, WriteTimeout: 60 * time.Second, IdleTimeout: 2 * time.Minute}
	go func() {
		<-ctx.Done()
		end, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		srv.Shutdown(end)
	}()
	log.Printf("listening on %s", srv.Addr)
	if err := srv.ListenAndServe(); !errors.Is(err, http.ErrServerClosed) {
		log.Fatal(err)
	}
}

func setAdmin(h *hub.Hub) {
	fmt.Print("New admin password (12 characters or more): ")
	var password string
	if fd := int(os.Stdin.Fd()); term.IsTerminal(fd) {
		b, err := term.ReadPassword(fd)
		if err != nil {
			log.Fatal(err)
		}
		password = string(b)
	} else {
		line, _ := bufio.NewReader(os.Stdin).ReadString('\n')
		password = strings.TrimRight(line, "\r\n")
	}
	secret, err := h.SetAdmin(password)
	if err != nil {
		log.Fatalf("\n%v", err)
	}
	fmt.Printf("\nSaved. Add this key to your authenticator app (time based, 6 digits):\n\n  %s\n\n", secret)
}
