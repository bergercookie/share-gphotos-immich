// Package api serves the HTTP API and the web app.
package api

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/netip"
	"strconv"
	"strings"
	"time"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/accounts"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/auth"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/cloud"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/config"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/store"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/syncer"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/updates"
)

const (
	webSession = 30 * 24 * time.Hour
	appSession = 180 * 24 * time.Hour
	maxJSON    = 64 << 10
)

// Server handles HTTP requests.
type Server struct {
	Config   *config.Config
	Version  string
	Store    *store.Store
	Accounts *accounts.Accounts
	Engine   *syncer.Engine
	Updates  *updates.Checker
	Log      *slog.Logger

	checker *auth.Checker
	limiter *auth.Limiter
}

type apiError struct {
	status  int
	code    string
	message string
}

func (e *apiError) Error() string { return e.message }

func fail(status int, code, message string) error { return &apiError{status, code, message} }

type handler func(http.ResponseWriter, *http.Request) error

// Handler returns the complete HTTP handler.
func (s *Server) Handler() (http.Handler, error) {
	s.checker = auth.NewChecker(s.Config.Username, s.Config.PasswordHash)
	s.limiter = auth.NewLimiter(time.Now)

	mux := http.NewServeMux()
	open := func(pattern string, h handler) { mux.Handle(pattern, s.wrap(h)) }
	private := func(pattern string, h handler) { mux.Handle(pattern, s.wrap(s.requireSession(h))) }

	open("GET /api/v1/health", s.health)
	open("POST /api/v1/auth/login", s.login)
	open("GET "+CallbackPath, s.googleCallback)

	private("POST /api/v1/auth/logout", s.logout)
	private("POST /api/v1/auth/logout-all", s.logoutAll)
	private("GET /api/v1/status", s.status)
	private("PUT /api/v1/immich", s.connectImmich)
	private("PUT /api/v1/google/client", s.setGoogleClient)
	private("POST /api/v1/google/authorize", s.authorizeGoogle)
	private("DELETE /api/v1/connections/{side}", s.disconnect)
	private("POST /api/v1/connections/{side}/resume", s.resume)
	private("GET /api/v1/immich/albums", s.immichAlbums)
	private("GET /api/v1/google/albums", s.googleAlbums)
	private("GET /api/v1/links", s.links)
	private("POST /api/v1/links", s.createLink)
	private("PATCH /api/v1/links/{id}", s.updateLink)
	private("DELETE /api/v1/links/{id}", s.deleteLink)
	private("POST /api/v1/links/{id}/sync", s.syncLink)
	private("GET /api/v1/links/{id}/cover", s.cover)
	private("GET /api/v1/links/{id}/waiting", s.waiting)
	private("POST /api/v1/links/{id}/handed-over", s.handedOver)
	private("POST /api/v1/uploads", s.upload)
	private("GET /api/v1/items", s.activity)
	private("GET /api/v1/items/{id}/file", s.itemFile)
	private("GET /api/v1/items/{id}/thumbnail", s.itemThumbnail)
	private("POST /api/v1/items/{id}/retry", s.retryItem)
	private("POST /api/v1/items/{id}/dismiss", s.dismissItem)
	private("POST /api/v1/items/retry", s.retryAll)
	private("PUT /api/v1/settings", s.updateSettings)
	private("GET /api/v1/updates", s.checkUpdates)
	open("/api/", func(http.ResponseWriter, *http.Request) error {
		return fail(http.StatusNotFound, "not_found", "There is nothing at this address")
	})
	if s.Config.WebDir != "" {
		mux.Handle("/", webApp(s.Config.WebDir))
	}

	csrf := http.NewCrossOriginProtection()
	if err := csrf.AddTrustedOrigin(s.Config.PublicURL.Scheme + "://" + s.Config.PublicURL.Host); err != nil {
		return nil, err
	}
	return s.securityHeaders(csrf.Handler(mux)), nil
}

func (s *Server) securityHeaders(next http.Handler) http.Handler {
	// Flutter compiles CanvasKit from WebAssembly, writes inline styles, and
	// loads images through blobs. Everything comes from this server.
	const csp = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; " +
		"img-src 'self' blob: data:; font-src 'self'; connect-src 'self' blob:; worker-src 'self' blob:; manifest-src 'self'; " +
		"base-uri 'self'; form-action 'self'; frame-ancestors 'none'"
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Content-Security-Policy", csp)
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("X-Frame-Options", "DENY")
		h.Set("Referrer-Policy", "no-referrer")
		h.Set("Cross-Origin-Opener-Policy", "same-origin")
		h.Set("Cross-Origin-Resource-Policy", "same-origin")
		h.Set("Permissions-Policy", "camera=(), geolocation=(), microphone=(), payment=(), usb=()")
		if s.Config.Secure() {
			h.Set("Strict-Transport-Security", "max-age=31536000")
		}
		next.ServeHTTP(w, r)
	})
}

func (s *Server) wrap(h handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		err := h(w, r)
		if err == nil || r.Context().Err() != nil {
			return
		}
		status, code, message := s.explain(err)
		if status >= 500 {
			s.Log.Error("request failed", "method", r.Method, "route", r.Pattern, "err", err)
		}
		writeJSON(w, status, map[string]any{"error": map[string]string{"code": code, "message": message}})
	})
}

func (s *Server) explain(err error) (status int, code, message string) {
	var ae *apiError
	var ce *cloud.Error
	var tooBig *http.MaxBytesError
	switch {
	case errors.As(err, &ae):
		return ae.status, ae.code, ae.message
	case errors.As(err, &tooBig):
		return http.StatusRequestEntityTooLarge, "too_large", "This is larger than the server accepts"
	case errors.Is(err, store.ErrNotFound):
		return http.StatusNotFound, "not_found", "This no longer exists"
	case errors.Is(err, store.ErrExists):
		return http.StatusConflict, "exists", "These two albums are already paired"
	case errors.Is(err, accounts.ErrNotConnected):
		return http.StatusConflict, "not_connected", "Connect the service first"
	case errors.As(err, &ce):
		s.Log.Warn("remote service", "err", err)
		// Never 401: the app would take it as its own session ending.
		return http.StatusUnprocessableEntity, "remote", ce.Message
	}
	return http.StatusInternalServerError, "internal", "Something went wrong on the server; its log has the details"
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func ok(w http.ResponseWriter, v any) error {
	if v == nil {
		w.WriteHeader(http.StatusNoContent)
		return nil
	}
	writeJSON(w, http.StatusOK, v)
	return nil
}

func readJSON(w http.ResponseWriter, r *http.Request, v any) error {
	d := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxJSON))
	d.DisallowUnknownFields()
	if err := d.Decode(v); err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			return err
		}
		return fail(http.StatusBadRequest, "bad_request", "The request could not be understood")
	}
	return nil
}

func pathID(r *http.Request) (int64, error) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id < 1 {
		return 0, store.ErrNotFound
	}
	return id, nil
}

func (s *Server) health(w http.ResponseWriter, r *http.Request) error {
	if _, err := s.Store.Setting(r.Context(), "health"); err != nil {
		return err
	}
	return ok(w, map[string]string{"status": "ok"})
}

func (s *Server) cookieName() string {
	if s.Config.Secure() {
		return "__Host-twofold"
	}
	return "twofold"
}

func (s *Server) setCookie(w http.ResponseWriter, value string, age time.Duration) {
	http.SetCookie(w, &http.Cookie{ // #nosec G124 -- plain http is only possible on localhost
		Name: s.cookieName(), Value: value, Path: "/", MaxAge: int(age / time.Second),
		Secure: s.Config.Secure(), HttpOnly: true, SameSite: http.SameSiteStrictMode,
	})
}

func (s *Server) clientIP(r *http.Request) netip.Addr {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return netip.Addr{}
	}
	ip, err := netip.ParseAddr(host)
	if err != nil {
		return netip.Addr{}
	}
	trusted := func(ip netip.Addr) bool {
		for _, p := range s.Config.TrustedProxies {
			if p.Contains(ip.Unmap()) {
				return true
			}
		}
		return false
	}
	// Walk back from the nearest hop and stop at the first address that is not
	// one of our proxies: anything before it could be made up by the client.
	hops := strings.Split(strings.Join(r.Header.Values("X-Forwarded-For"), ","), ",")
	for i := len(hops) - 1; i >= 0 && trusted(ip); i-- {
		next, err := netip.ParseAddr(strings.TrimSpace(hops[i]))
		if err != nil {
			break
		}
		ip = next
	}
	return ip
}

func (s *Server) login(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		Username string `json:"username"`
		Password string `json:"password"`
		Client   string `json:"client"`
	}
	if err := readJSON(w, r, &in); err != nil {
		return err
	}
	if in.Client != "web" && in.Client != "app" {
		return fail(http.StatusBadRequest, "bad_request", "The request could not be understood")
	}
	ip := s.clientIP(r)
	if wait, allowed := s.limiter.Reserve(ip); !allowed {
		secs := int(wait/time.Second) + 1
		w.Header().Set("Retry-After", strconv.Itoa(secs))
		return fail(http.StatusTooManyRequests, "locked", "Too many attempts. Try again in "+waitText(secs))
	}
	if !s.checker.Check(in.Username, in.Password) {
		s.Log.Warn("login refused", "ip", ip)
		return fail(http.StatusUnauthorized, "bad_login", "That username and password do not match")
	}
	s.limiter.Succeeded(ip)

	token, ttl := auth.NewToken(), webSession
	if in.Client == "app" {
		ttl = appSession
	}
	now := time.Now()
	if err := s.Store.AddSession(r.Context(), auth.TokenID(token), in.Client, now, now.Add(ttl)); err != nil {
		return err
	}
	s.Log.Info("login", "ip", ip, "client", in.Client)
	if in.Client == "web" {
		s.setCookie(w, token, ttl)
		return ok(w, map[string]string{})
	}
	return ok(w, map[string]string{"token": token})
}

func waitText(secs int) string {
	if secs < 60 {
		return strconv.Itoa(secs) + " seconds"
	}
	if m := (secs + 59) / 60; m > 1 {
		return strconv.Itoa(m) + " minutes"
	}
	return "a minute"
}

type sessionKey struct{}

func (s *Server) requireSession(next handler) handler {
	return func(w http.ResponseWriter, r *http.Request) error {
		ttl := webSession
		token, bearer := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
		if bearer {
			ttl = appSession
		} else if c, err := r.Cookie(s.cookieName()); err == nil {
			token = c.Value
		}
		if token == "" {
			return fail(http.StatusUnauthorized, "signed_out", "Log in to continue")
		}
		id := auth.TokenID(token)
		valid, err := s.Store.TouchSession(r.Context(), id, time.Now(), ttl)
		if err != nil {
			return err
		}
		if !valid {
			return fail(http.StatusUnauthorized, "signed_out", "Your session has ended. Log in again")
		}
		if !bearer {
			s.setCookie(w, token, ttl)
		}
		return next(w, r.WithContext(context.WithValue(r.Context(), sessionKey{}, id)))
	}
}

func (s *Server) logout(w http.ResponseWriter, r *http.Request) error {
	id, _ := r.Context().Value(sessionKey{}).(string)
	if id == "" { // an empty ID would end every session
		return errors.New("no session in context")
	}
	if err := s.Store.DropSession(r.Context(), id); err != nil {
		return err
	}
	w.Header().Del("Set-Cookie")
	s.setCookie(w, "", -time.Second)
	return ok(w, nil)
}

func (s *Server) logoutAll(w http.ResponseWriter, r *http.Request) error {
	if err := s.Store.DropSession(r.Context(), ""); err != nil {
		return err
	}
	w.Header().Del("Set-Cookie")
	s.setCookie(w, "", -time.Second)
	return ok(w, nil)
}

// deadlineReader lets a large upload take as long as it needs, but ends one
// that stops sending.
type deadlineReader struct {
	r  io.Reader
	rc *http.ResponseController
}

func (d deadlineReader) Read(p []byte) (int, error) {
	_ = d.rc.SetReadDeadline(time.Now().Add(time.Minute))
	return d.r.Read(p)
}
