// Package gphotos is a client for the Google Photos Library API.
//
// Since 31 March 2025 Google only lets an app see and change albums and media
// that the same app created. Everything here works within that rule.
package gphotos

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/cloud"
)

const service = "Google Photos"

const (
	scopeAppend = "https://www.googleapis.com/auth/photoslibrary.appendonly"
	scopeRead   = "https://www.googleapis.com/auth/photoslibrary.readonly.appcreateddata"
)

// Endpoints are the Google addresses to use.
type Endpoints struct{ Auth, Token, Revoke, API string }

// DefaultEndpoints returns the real Google addresses.
func DefaultEndpoints() Endpoints {
	return Endpoints{ // #nosec G101 -- public addresses
		Auth:   "https://accounts.google.com/o/oauth2/v2/auth",
		Token:  "https://oauth2.googleapis.com/token",
		Revoke: "https://oauth2.googleapis.com/revoke",
		API:    "https://photoslibrary.googleapis.com",
	}
}

// EndpointsAt returns the addresses of a stand-in server for tests.
func EndpointsAt(base string) Endpoints {
	return Endpoints{Auth: base + "/o/oauth2/v2/auth", Token: base + "/token", Revoke: base + "/revoke", API: base}
}

// App identifies the owner's own Google Cloud OAuth client.
type App struct {
	ClientID     string
	ClientSecret string
	RedirectURI  string
}

// AuthURL returns the consent page address for one sign-in.
func AuthURL(e Endpoints, app App, state, verifier string) string {
	challenge := sha256.Sum256([]byte(verifier))
	return e.Auth + "?" + url.Values{
		"client_id":             {app.ClientID},
		"redirect_uri":          {app.RedirectURI},
		"response_type":         {"code"},
		"scope":                 {strings.Join([]string{"openid", "email", scopeAppend, scopeRead}, " ")},
		"access_type":           {"offline"},
		"prompt":                {"consent"},
		"state":                 {state},
		"code_challenge":        {base64.RawURLEncoding.EncodeToString(challenge[:])},
		"code_challenge_method": {"S256"},
	}.Encode()
}

// Grant is the result of a completed sign-in.
type Grant struct {
	RefreshToken string
	Subject      string
	Email        string
}

type tokenResponse struct {
	AccessToken  string `json:"access_token"`
	RefreshToken string `json:"refresh_token"`
	ExpiresIn    int    `json:"expires_in"`
	Scope        string `json:"scope"`
	IDToken      string `json:"id_token"`
	Error        string `json:"error"`
}

func postToken(ctx context.Context, hc *http.Client, e Endpoints, form url.Values) (tokenResponse, error) {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	var out tokenResponse
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, e.Token, strings.NewReader(form.Encode()))
	if err != nil {
		return out, err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	res, err := hc.Do(req)
	if err != nil {
		return out, cloud.Unreachable("Google", err)
	}
	defer res.Body.Close()
	if res.StatusCode >= 500 {
		return out, cloud.FromResponse("Google", res)
	}
	if err := json.NewDecoder(res.Body).Decode(&out); err != nil {
		return out, &cloud.Error{Kind: cloud.Transient, Message: "Google gave an unexpected answer", Cause: err}
	}
	switch out.Error {
	case "":
		return out, nil
	case "invalid_grant":
		return out, &cloud.Error{Kind: cloud.Auth, Message: "Google access has expired: connect again"}
	case "invalid_client", "unauthorized_client":
		return out, &cloud.Error{Kind: cloud.Auth, Message: "Google rejected the client ID or secret"}
	case "redirect_uri_mismatch":
		return out, &cloud.Error{Kind: cloud.Auth, Message: "The redirect address is not registered with your Google client"}
	default:
		return out, &cloud.Error{Kind: cloud.Auth, Message: "Google refused the sign-in", Cause: errors.New(out.Error)}
	}
}

// Exchange swaps the code from the consent page for a refresh token.
func Exchange(ctx context.Context, hc *http.Client, e Endpoints, app App, code, verifier string) (Grant, error) {
	t, err := postToken(ctx, hc, e, url.Values{
		"grant_type": {"authorization_code"}, "code": {code}, "code_verifier": {verifier},
		"client_id": {app.ClientID}, "client_secret": {app.ClientSecret}, "redirect_uri": {app.RedirectURI},
	})
	if err != nil {
		return Grant{}, err
	}
	granted := strings.Fields(t.Scope)
	for _, want := range []string{scopeAppend, scopeRead} {
		found := false
		for _, s := range granted {
			found = found || s == want
		}
		if !found {
			return Grant{}, &cloud.Error{Kind: cloud.Auth, Message: "Google Photos access was not ticked on the consent page: try again and allow both items"}
		}
	}
	if t.RefreshToken == "" {
		return Grant{}, &cloud.Error{Kind: cloud.Auth, Message: "Google did not grant lasting access: try again"}
	}
	g := Grant{RefreshToken: t.RefreshToken}
	// The ID token came straight from Google over TLS, so OpenID Connect allows
	// using it without checking the signature. It only labels the connection.
	if p := strings.Split(t.IDToken, "."); len(p) == 3 {
		if raw, err := base64.RawURLEncoding.DecodeString(p[1]); err == nil {
			var claims struct{ Sub, Email string }
			if json.Unmarshal(raw, &claims) == nil {
				g.Subject, g.Email = claims.Sub, claims.Email
			}
		}
	}
	if g.Subject == "" {
		return Grant{}, &cloud.Error{Kind: cloud.Auth, Message: "Google did not say which account signed in: try again"}
	}
	return g, nil
}

// Revoke withdraws a refresh token.
func Revoke(ctx context.Context, hc *http.Client, e Endpoints, token string) error {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, e.Revoke, strings.NewReader(url.Values{"token": {token}}.Encode()))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	res, err := hc.Do(req)
	if err != nil {
		return cloud.Unreachable("Google", err)
	}
	if res.StatusCode >= 300 {
		return cloud.FromResponse("Google", res)
	}
	return res.Body.Close()
}

// tokens hands out access tokens, refreshing them when needed.
type tokens struct {
	mu      sync.Mutex
	access  string
	expires time.Time
}

func (c *Client) token(ctx context.Context) (string, error) {
	c.tok.mu.Lock()
	defer c.tok.mu.Unlock()
	if c.tok.access != "" && time.Now().Before(c.tok.expires) {
		return c.tok.access, nil
	}
	t, err := postToken(ctx, c.http, c.endpoints, url.Values{
		"grant_type": {"refresh_token"}, "refresh_token": {c.refresh},
		"client_id": {c.app.ClientID}, "client_secret": {c.app.ClientSecret},
	})
	if err != nil {
		return "", err
	}
	c.tok.access = t.AccessToken
	c.tok.expires = time.Now().Add(time.Duration(t.ExpiresIn)*time.Second - time.Minute)
	return t.AccessToken, nil
}

func (c *Client) forgetToken() {
	c.tok.mu.Lock()
	defer c.tok.mu.Unlock()
	c.tok.access = ""
}
