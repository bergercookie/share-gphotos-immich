package api

import (
	"context"
	"log/slog"
	"net/http"
	"path/filepath"
	"time"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/accounts"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/config"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/store"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/syncer"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/updates"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/vault"
)

// App is the assembled application.
type App struct {
	Handler http.Handler
	Engine  *syncer.Engine
	Store   *store.Store
}

// Build wires all parts together. Retry is the first delay after a failed
// delivery.
func Build(ctx context.Context, cfg *config.Config, version, updatesURL string, retry time.Duration, log *slog.Logger) (*App, error) {
	v, err := vault.Open(cfg.KeyFile)
	if err != nil {
		return nil, err
	}
	st, err := store.Open(ctx, filepath.Join(cfg.DataDir, "twofold.db"))
	if err != nil {
		return nil, err
	}
	acc := accounts.New(st, v, cfg.Google, cfg.PublicURL.String()+CallbackPath)
	engine, err := syncer.New(st, acc, cfg.DataDir, log, retry)
	if err != nil {
		return nil, err
	}
	acc.OnChange(engine.Wake)
	h, err := (&Server{Config: cfg, Version: version, Store: st, Accounts: acc, Engine: engine, Updates: updates.New(updatesURL), Log: log}).Handler()
	if err != nil {
		return nil, err
	}
	return &App{Handler: h, Engine: engine, Store: st}, nil
}
