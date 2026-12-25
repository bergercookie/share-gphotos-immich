// Package accounts manages the connections to Immich and Google Photos.
package accounts

import (
	"context"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/auth"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/cloud"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/gphotos"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/immich"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/store"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/vault"
)

// ErrNotConnected is returned when a service has not been set up.
var ErrNotConnected = errors.New("not connected")

const signInTTL = 10 * time.Minute

type signIn struct {
	verifier string
	app      gphotos.App
	expires  time.Time
}

// Accounts holds the two service connections.
type Accounts struct {
	store     *store.Store
	vault     *vault.Vault
	endpoints gphotos.Endpoints
	redirect  string
	immichH   *http.Client
	googleH   *http.Client

	mu       sync.Mutex
	immich   *immich.Client
	google   *gphotos.Client
	signIns  map[string]signIn
	onChange func()
}

// New returns the account manager. RedirectURI is where Google sends the
// browser after consent.
func New(st *store.Store, v *vault.Vault, e gphotos.Endpoints, redirectURI string) *Accounts {
	return &Accounts{
		store: st, vault: v, endpoints: e, redirect: redirectURI,
		immichH: immich.NewHTTPClient(), googleH: gphotos.NewHTTPClient(),
		signIns: map[string]signIn{}, onChange: func() {},
	}
}

// OnChange registers a function to call after a connection changes.
func (a *Accounts) OnChange(fn func()) { a.onChange = fn }

func (a *Accounts) changed() {
	a.mu.Lock()
	a.immich, a.google = nil, nil
	a.mu.Unlock()
	a.onChange()
}

func (a *Accounts) secret(ctx context.Context, name string) (string, error) {
	sealed, err := a.store.Secret(ctx, name)
	if err != nil || sealed == nil {
		return "", err
	}
	b, err := a.vault.Unseal(name, sealed)
	return string(b), err
}

func (a *Accounts) seal(name, value string) []byte { return a.vault.Seal(name, []byte(value)) }

// Status describes both connections without revealing any credential.
type Status struct {
	Immich ImmichStatus `json:"immich"`
	Google GoogleStatus `json:"google"`
}

// ImmichStatus describes the Immich connection.
type ImmichStatus struct {
	Connected   bool     `json:"connected"`
	URL         string   `json:"url"`
	User        string   `json:"user"`
	Problem     string   `json:"problem"`
	Permissions []string `json:"permissions"`
}

// GoogleStatus describes the Google Photos connection.
type GoogleStatus struct {
	Configured  bool   `json:"configured"`
	Connected   bool   `json:"connected"`
	ClientID    string `json:"client_id"`
	Email       string `json:"email"`
	Problem     string `json:"problem"`
	RedirectURI string `json:"redirect_uri"`
}

// Status returns the state of both connections.
func (a *Accounts) Status(ctx context.Context) (Status, error) {
	v := map[string]string{}
	for _, k := range []string{"immich.url", "immich.user", "immich.problem", "google.client_id", "google.email", "google.subject", "google.problem"} {
		s, err := a.store.Setting(ctx, k)
		if err != nil {
			return Status{}, err
		}
		v[k] = s
	}
	return Status{
		Immich: ImmichStatus{Connected: v["immich.url"] != "", URL: v["immich.url"], User: v["immich.user"], Problem: v["immich.problem"], Permissions: immich.Permissions},
		Google: GoogleStatus{
			Configured: v["google.client_id"] != "", Connected: v["google.subject"] != "", ClientID: v["google.client_id"],
			Email: v["google.email"], Problem: v["google.problem"], RedirectURI: a.redirect,
		},
	}, nil
}

// Broken reports whether a side waits for the owner to fix the connection.
func (a *Accounts) Broken(ctx context.Context, side string) (bool, error) {
	p, err := a.store.Setting(ctx, side+".problem")
	return p != "", err
}

// MarkBroken records that a side cannot continue without the owner.
func (a *Accounts) MarkBroken(ctx context.Context, side, problem string) error {
	return a.store.Put(ctx, map[string]string{side + ".problem": problem}, nil)
}

// Resume clears a recorded problem, for when it was fixed at the other end.
func (a *Accounts) Resume(ctx context.Context, side string) error {
	name := "immich.key"
	if side == store.Google {
		name = "google.refresh"
	}
	if sealed, err := a.store.Secret(ctx, name); err != nil {
		return err
	} else if sealed == nil {
		return ErrNotConnected
	}
	if err := a.store.Put(ctx, map[string]string{side + ".problem": ""}, nil); err != nil {
		return err
	}
	a.changed()
	return nil
}

// Immich returns the connected Immich client.
func (a *Accounts) Immich(ctx context.Context) (*immich.Client, error) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.immich != nil {
		return a.immich, nil
	}
	base, err := a.store.Setting(ctx, "immich.url")
	if err != nil {
		return nil, err
	}
	key, err := a.secret(ctx, "immich.key")
	if err != nil {
		return nil, err
	}
	if base == "" || key == "" {
		return nil, ErrNotConnected
	}
	m, err := a.store.Setting(ctx, "immich.major")
	if err != nil {
		return nil, err
	}
	major, _ := strconv.Atoi(m)
	a.immich = immich.New(a.immichH, base, key, major)
	return a.immich, nil
}

func (a *Accounts) refuseSwitch(ctx context.Context, idKey, newID, labelKey, serviceName string) error {
	old, err := a.store.Setting(ctx, idKey)
	if err != nil || old == "" || old == newID {
		return err
	}
	links, err := a.store.Links(ctx)
	if err != nil || len(links) == 0 {
		return err
	}
	label, err := a.store.Setting(ctx, labelKey)
	if err != nil {
		return err
	}
	return &cloud.Error{Kind: cloud.Permanent, Message: "Your pairs belong to the " + serviceName + " account " + label + ". Use that account, or remove the pairs first"}
}

// ConnectImmich checks and saves an Immich address and API key.
func (a *Accounts) ConnectImmich(ctx context.Context, rawURL, key string) error {
	base, err := immich.NormalizeURL(rawURL)
	if err != nil {
		return err
	}
	c := immich.New(a.immichH, base, strings.TrimSpace(key), 0)
	major, err := c.ServerMajor(ctx)
	if err != nil {
		return err
	}
	missing, err := c.MissingPermissions(ctx)
	if err != nil {
		return err
	}
	if len(missing) > 0 {
		return &cloud.Error{Kind: cloud.Permanent, Message: "The API key is missing these permissions: " + strings.Join(missing, ", ")}
	}
	me, err := c.Me(ctx)
	if err != nil {
		return err
	}
	if err := a.refuseSwitch(ctx, "immich.user_id", me.ID, "immich.user", "Immich"); err != nil {
		return err
	}
	name := me.Name
	if name == "" {
		name = me.Email
	}
	err = a.store.Put(ctx, map[string]string{
		"immich.url": base, "immich.major": strconv.Itoa(major), "immich.user_id": me.ID, "immich.user": name, "immich.problem": "",
	}, map[string][]byte{"immich.key": a.seal("immich.key", strings.TrimSpace(key))})
	if err != nil {
		return err
	}
	a.changed()
	return nil
}

// RefreshImmichVersion notices when the Immich server was upgraded.
func (a *Accounts) RefreshImmichVersion(ctx context.Context, c *immich.Client) error {
	major, err := c.ServerMajor(ctx)
	if err != nil {
		return err
	}
	return a.store.Put(ctx, map[string]string{"immich.major": strconv.Itoa(major)}, nil)
}

func (a *Accounts) googleApp(ctx context.Context) (gphotos.App, error) {
	id, err := a.store.Setting(ctx, "google.client_id")
	if err != nil {
		return gphotos.App{}, err
	}
	secret, err := a.secret(ctx, "google.client_secret")
	if err != nil {
		return gphotos.App{}, err
	}
	if id == "" || secret == "" {
		return gphotos.App{}, ErrNotConnected
	}
	return gphotos.App{ClientID: id, ClientSecret: secret, RedirectURI: a.redirect}, nil
}

// SetGoogleApp saves the owner's Google Cloud OAuth client. Refresh tokens
// belong to the client that obtained them, so a new client needs a new sign-in.
func (a *Accounts) SetGoogleApp(ctx context.Context, id, secret string) error {
	id, secret = strings.TrimSpace(id), strings.TrimSpace(secret)
	if !strings.HasSuffix(id, ".apps.googleusercontent.com") {
		return &cloud.Error{Kind: cloud.Permanent, Message: "A client ID ends in .apps.googleusercontent.com"}
	}
	if secret == "" {
		return &cloud.Error{Kind: cloud.Permanent, Message: "Enter the client secret"}
	}
	old, err := a.store.Setting(ctx, "google.client_id")
	if err != nil {
		return err
	}
	settings := map[string]string{"google.client_id": id}
	secrets := map[string][]byte{"google.client_secret": a.seal("google.client_secret", secret)}
	if old != "" && old != id {
		links, err := a.store.Links(ctx)
		if err != nil {
			return err
		}
		if len(links) > 0 {
			return &cloud.Error{Kind: cloud.Permanent, Message: "Google only lets the client that created an album add to it. Remove the pairs before switching clients"}
		}
		settings["google.subject"], settings["google.email"], settings["google.problem"] = "", "", ""
		secrets["google.refresh"] = nil
	}
	if err := a.store.Put(ctx, settings, secrets); err != nil {
		return err
	}
	a.changed()
	return nil
}

// BeginGoogle starts a sign-in and returns the consent page address.
func (a *Accounts) BeginGoogle(ctx context.Context) (string, error) {
	app, err := a.googleApp(ctx)
	if err != nil {
		return "", err
	}
	state, verifier := auth.NewToken(), auth.NewToken()
	a.mu.Lock()
	defer a.mu.Unlock()
	now := time.Now()
	for k, s := range a.signIns {
		if now.After(s.expires) || len(a.signIns) >= 20 {
			delete(a.signIns, k)
		}
	}
	a.signIns[state] = signIn{verifier, app, now.Add(signInTTL)}
	return gphotos.AuthURL(a.endpoints, app, state, verifier), nil
}

// FinishGoogle completes a sign-in. The state proves that this server's owner
// started it, and works once.
func (a *Accounts) FinishGoogle(ctx context.Context, state, code, problem string) (email string, err error) {
	a.mu.Lock()
	s, ok := a.signIns[state]
	delete(a.signIns, state)
	a.mu.Unlock()
	if !ok || time.Now().After(s.expires) {
		return "", &cloud.Error{Kind: cloud.Permanent, Message: "This sign-in has expired: start again from Twofold"}
	}
	if problem != "" || code == "" {
		return "", &cloud.Error{Kind: cloud.Permanent, Message: "Google sign-in was cancelled"}
	}
	g, err := gphotos.Exchange(ctx, a.googleH, a.endpoints, s.app, code, s.verifier)
	if err != nil {
		return "", err
	}
	if err := a.refuseSwitch(ctx, "google.subject", g.Subject, "google.email", "Google"); err != nil {
		return "", err
	}
	err = a.store.Put(ctx, map[string]string{"google.subject": g.Subject, "google.email": g.Email, "google.problem": ""},
		map[string][]byte{"google.refresh": a.seal("google.refresh", g.RefreshToken)})
	if err != nil {
		return "", err
	}
	a.changed()
	return g.Email, nil
}

// Google returns the connected Google Photos client.
func (a *Accounts) Google(ctx context.Context) (*gphotos.Client, error) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.google != nil {
		return a.google, nil
	}
	app, err := a.googleApp(ctx)
	if err != nil {
		return nil, err
	}
	refresh, err := a.secret(ctx, "google.refresh")
	if err != nil {
		return nil, err
	}
	if refresh == "" {
		return nil, ErrNotConnected
	}
	a.google = gphotos.New(a.googleH, a.endpoints, app, refresh)
	return a.google, nil
}

// Disconnect forgets the credentials for a side and, for Google, withdraws
// the access that was granted. Pairs stay and continue after reconnecting.
func (a *Accounts) Disconnect(ctx context.Context, side string) error {
	if side == store.Immich {
		// The user ID stays so that pairs cannot end up on another account.
		if err := a.store.Put(ctx, map[string]string{"immich.url": "", "immich.problem": ""}, map[string][]byte{"immich.key": nil}); err != nil {
			return err
		}
		a.changed()
		return nil
	}
	refresh, err := a.secret(ctx, "google.refresh")
	if err != nil {
		return err
	}
	if refresh != "" {
		if err := gphotos.Revoke(ctx, a.googleH, a.endpoints, refresh); err != nil && cloud.KindOf(err) == cloud.Transient {
			return &cloud.Error{Kind: cloud.Transient, Message: "Google could not be reached to withdraw access: try again", Cause: err}
		}
	}
	links, err := a.store.Links(ctx)
	if err != nil {
		return err
	}
	settings := map[string]string{"google.problem": ""}
	if len(links) == 0 {
		settings["google.subject"], settings["google.email"] = "", ""
	} else {
		settings["google.problem"] = "Disconnected: connect again to continue syncing"
	}
	if err := a.store.Put(ctx, settings, map[string][]byte{"google.refresh": nil}); err != nil {
		return err
	}
	a.changed()
	return nil
}
