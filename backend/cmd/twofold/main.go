// Command twofold is the server that shares photos to Immich and Google Photos.
package main

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"golang.org/x/term"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/api"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/auth"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/config"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/updates"
)

var version = "dev" // set by the linker

func main() {
	cmd := "serve"
	if len(os.Args) > 1 {
		cmd = os.Args[1]
	}
	var err error
	switch cmd {
	case "serve":
		err = serve()
	case "hash-password":
		err = hashPassword()
	case "healthcheck":
		err = healthcheck()
	case "version":
		fmt.Println(version)
	default:
		err = fmt.Errorf("unknown command %q; use serve, hash-password, healthcheck or version", cmd)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "twofold:", err)
		os.Exit(1)
	}
}

func serve() error {
	log := slog.New(slog.NewTextHandler(os.Stderr, nil))
	cfg, err := config.FromEnv()
	if err != nil {
		return fmt.Errorf("configuration:\n%w", err)
	}
	if err := os.MkdirAll(cfg.DataDir, 0o700); err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	app, err := api.Build(ctx, cfg, version, updates.DefaultURL, 30*time.Second, log)
	if err != nil {
		return err
	}
	defer app.Store.Close()
	done := make(chan struct{})
	go func() { app.Engine.Run(ctx); close(done) }()

	srv := &http.Server{
		Addr: cfg.Listen, Handler: app.Handler,
		ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 30 * time.Second, // uploads extend this while data flows
		IdleTimeout: 2 * time.Minute, MaxHeaderBytes: 32 << 10,
		ErrorLog: slog.NewLogLogger(log.Handler(), slog.LevelDebug),
	}
	failed := make(chan error, 1)
	go func() { failed <- srv.ListenAndServe() }()
	log.Info("twofold is running", "version", version, "listen", cfg.Listen, "url", cfg.PublicURL.String())

	select {
	case err := <-failed:
		return err
	case <-ctx.Done():
	}
	bye, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	err = srv.Shutdown(bye)
	<-done
	if errors.Is(err, context.DeadlineExceeded) {
		return srv.Close()
	}
	return err
}

func hashPassword() error {
	password, err := readPassword()
	if err != nil {
		return err
	}
	h, err := auth.NewHash(password)
	if err != nil {
		return err
	}
	fmt.Println(h)
	return nil
}

func readPassword() (string, error) {
	fd := int(os.Stdin.Fd()) // #nosec G115 -- a file descriptor
	if !term.IsTerminal(fd) {
		line, err := bufio.NewReader(os.Stdin).ReadString('\n')
		if err != nil && !errors.Is(err, io.EOF) {
			return "", err
		}
		return strings.TrimRight(line, "\r\n"), nil
	}
	ask := func(prompt string) (string, error) {
		fmt.Fprint(os.Stderr, prompt)
		b, err := term.ReadPassword(fd)
		fmt.Fprintln(os.Stderr)
		return string(b), err
	}
	first, err := ask(fmt.Sprintf("Password (at least %d characters): ", auth.MinPasswordLength))
	if err != nil {
		return "", err
	}
	second, err := ask("Again: ")
	if err != nil {
		return "", err
	}
	if first != second {
		return "", errors.New("the two entries differ")
	}
	return first, nil
}

func healthcheck() error {
	addr := os.Getenv("TWOFOLD_LISTEN")
	if addr == "" {
		addr = ":8080"
	}
	_, port, err := net.SplitHostPort(addr)
	if err != nil {
		return err
	}
	c := http.Client{Timeout: 5 * time.Second}
	res, err := c.Get("http://127.0.0.1:" + port + "/api/v1/health") // #nosec G704 -- always this machine
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return fmt.Errorf("status %d", res.StatusCode)
	}
	return nil
}
