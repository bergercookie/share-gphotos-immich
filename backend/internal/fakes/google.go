package fakes

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
)

// The OAuth client that the fake accepts.
const (
	GoogleClientID     = "fake.apps.googleusercontent.com"
	GoogleClientSecret = "fake-google-secret" // #nosec G101 -- not a real credential
)

const granularity = 256 << 10

type googleAlbum struct {
	ID, Title string
	Items     []string
}

type session struct {
	data []byte
	size int
	done bool
}

// Google is a fake of Google sign-in and the Google Photos Library API.
type Google struct {
	Base string // its own address

	mu       sync.Mutex
	next     int
	codes    map[string]string // code to PKCE challenge
	albums   []*googleAlbum
	tokens   map[string][]byte
	names    map[string]string
	sessions map[string]*session
	inBatch  atomic.Int32

	Revoked  bool
	Subject  string
	Scopes   string // overrides the granted scopes
	Throttle int    // answers this many uploads with 429
	DropAt   int    // breaks one resumable upload at this offset
	Overlaps int    // counts parallel batchCreate calls, which Google forbids
	Batches  int
}

// NewGoogle returns an empty fake.
func NewGoogle() *Google {
	return &Google{codes: map[string]string{}, tokens: map[string][]byte{}, names: map[string]string{}, sessions: map[string]*session{}, Subject: "sub-1"}
}

func (g *Google) id(prefix string) string {
	g.next++
	return prefix + strconv.Itoa(g.next)
}

// Set changes the fake's behaviour while it runs.
func (g *Google) Set(fn func(*Google)) {
	g.mu.Lock()
	defer g.mu.Unlock()
	fn(g)
}

// AlbumFiles returns the names in an album, or nil if there is none.
func (g *Google) AlbumFiles(title string) []string {
	g.mu.Lock()
	defer g.mu.Unlock()
	for _, a := range g.albums {
		if a.Title == title {
			out := []string{}
			for _, id := range a.Items {
				out = append(out, g.names[id])
			}
			return out
		}
	}
	return nil
}

func gerr(w http.ResponseWriter, status int, msg string) {
	reply(w, status, map[string]any{"error": map[string]any{"code": status, "message": msg}})
}

// ServeHTTP implements the used part of Google's APIs.
func (g *Google) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /o/oauth2/v2/auth", g.consent)
	mux.HandleFunc("POST /token", g.token)
	mux.HandleFunc("POST /revoke", func(w http.ResponseWriter, _ *http.Request) {
		g.Set(func(g *Google) { g.Revoked = true })
		reply(w, 200, map[string]any{})
	})
	api := func(pattern string, h http.HandlerFunc) {
		mux.HandleFunc(pattern, func(w http.ResponseWriter, r *http.Request) {
			if r.Header.Get("Authorization") != "Bearer fake-access" {
				gerr(w, 401, "Request had invalid authentication credentials.")
				return
			}
			h(w, r)
		})
	}
	api("GET /v1/albums", g.listAlbums)
	api("POST /v1/albums", g.createAlbum)
	api("GET /v1/albums/{id}", g.getAlbum)
	api("POST /v1/uploads", g.upload)
	api("POST /v1/uploads/{session}", g.chunk)
	api("POST /v1/mediaItems:batchCreate", g.batchCreate)
	mux.ServeHTTP(w, r)
}

func (g *Google) consent(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	if q.Get("client_id") != GoogleClientID || q.Get("code_challenge_method") != "S256" || q.Get("state") == "" || q.Get("access_type") != "offline" {
		http.Error(w, "bad authorization request", http.StatusBadRequest)
		return
	}
	g.mu.Lock()
	code := g.id("code-")
	g.codes[code] = q.Get("code_challenge")
	g.mu.Unlock()
	http.Redirect(w, r, q.Get("redirect_uri")+"?"+url.Values{"code": {code}, "state": {q.Get("state")}}.Encode(), http.StatusFound)
}

func (g *Google) token(w http.ResponseWriter, r *http.Request) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if r.FormValue("client_id") != GoogleClientID || r.FormValue("client_secret") != GoogleClientSecret {
		reply(w, 401, map[string]string{"error": "invalid_client"})
		return
	}
	out := map[string]any{"access_token": "fake-access", "expires_in": 3599, "scope": "openid https://www.googleapis.com/auth/photoslibrary.appendonly https://www.googleapis.com/auth/photoslibrary.readonly.appcreateddata"}
	if g.Scopes != "" {
		out["scope"] = g.Scopes
	}
	if r.FormValue("grant_type") == "authorization_code" {
		sum := sha256.Sum256([]byte(r.FormValue("code_verifier")))
		want, ok := g.codes[r.FormValue("code")]
		delete(g.codes, r.FormValue("code"))
		if !ok || base64.RawURLEncoding.EncodeToString(sum[:]) != want {
			reply(w, 400, map[string]string{"error": "invalid_grant"})
			return
		}
		g.Revoked = false
		out["refresh_token"] = "fake-refresh"
		claims, _ := json.Marshal(map[string]string{"sub": g.Subject, "email": "me@gmail.example"})
		out["id_token"] = "e30." + base64.RawURLEncoding.EncodeToString(claims) + ".sig"
	} else if g.Revoked || r.FormValue("refresh_token") != "fake-refresh" {
		reply(w, 400, map[string]string{"error": "invalid_grant"})
		return
	}
	reply(w, 200, out)
}

func (g *Google) json(a *googleAlbum) map[string]any {
	return map[string]any{"id": a.ID, "title": a.Title, "productUrl": "https://photos.google.com/lr/album/" + a.ID, "mediaItemsCount": strconv.Itoa(len(a.Items))}
}

func (g *Google) listAlbums(w http.ResponseWriter, _ *http.Request) {
	g.mu.Lock()
	defer g.mu.Unlock()
	out := []any{}
	for _, a := range g.albums {
		out = append(out, g.json(a))
	}
	reply(w, 200, map[string]any{"albums": out})
}

func (g *Google) find(id string) *googleAlbum {
	for _, a := range g.albums {
		if a.ID == id {
			return a
		}
	}
	return nil
}

func (g *Google) getAlbum(w http.ResponseWriter, r *http.Request) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if a := g.find(r.PathValue("id")); a != nil {
		reply(w, 200, g.json(a))
		return
	}
	gerr(w, 404, "Requested entity was not found.")
}

func (g *Google) createAlbum(w http.ResponseWriter, r *http.Request) {
	var in struct{ Album struct{ Title string } }
	_ = json.NewDecoder(r.Body).Decode(&in)
	g.mu.Lock()
	defer g.mu.Unlock()
	a := &googleAlbum{ID: g.id("album-"), Title: in.Album.Title}
	g.albums = append(g.albums, a)
	reply(w, 200, g.json(a))
}

func (g *Google) upload(w http.ResponseWriter, r *http.Request) {
	g.mu.Lock()
	throttled := g.Throttle > 0
	if throttled {
		g.Throttle--
	}
	g.mu.Unlock()
	if throttled {
		gerr(w, 429, "Quota exceeded")
		return
	}
	switch r.Header.Get("X-Goog-Upload-Protocol") {
	case "raw":
		if r.ContentLength < 1 {
			gerr(w, 411, "length required")
			return
		}
		b, err := io.ReadAll(r.Body)
		if err != nil {
			return
		}
		g.finish(w, b)
	case "resumable":
		size, _ := strconv.Atoi(r.Header.Get("X-Goog-Upload-Raw-Size"))
		g.mu.Lock()
		defer g.mu.Unlock()
		id := g.id("session-")
		g.sessions[id] = &session{size: size}
		w.Header().Set("X-Goog-Upload-URL", g.Base+"/v1/uploads/"+id)
		w.Header().Set("X-Goog-Upload-Chunk-Granularity", strconv.Itoa(granularity))
	default:
		gerr(w, 400, "unknown protocol")
	}
}

func (g *Google) finish(w http.ResponseWriter, b []byte) {
	g.mu.Lock()
	defer g.mu.Unlock()
	t := g.id("upload-")
	g.tokens[t] = b
	_, _ = io.WriteString(w, t)
}

func (g *Google) chunk(w http.ResponseWriter, r *http.Request) {
	g.mu.Lock()
	s := g.sessions[r.PathValue("session")]
	g.mu.Unlock()
	if s == nil {
		gerr(w, 404, "no such upload")
		return
	}
	cmd := r.Header.Get("X-Goog-Upload-Command")
	if cmd == "query" {
		status := "active"
		if s.done {
			status = "final"
		}
		w.Header().Set("X-Goog-Upload-Status", status)
		w.Header().Set("X-Goog-Upload-Size-Received", strconv.Itoa(len(s.data)))
		return
	}
	offset, _ := strconv.Atoi(r.Header.Get("X-Goog-Upload-Offset"))
	last := strings.Contains(cmd, "finalize")
	if offset != len(s.data) || !last && r.ContentLength%granularity != 0 {
		gerr(w, 400, "bad offset or chunk size")
		return
	}
	b, err := io.ReadAll(r.Body)
	if err != nil {
		return
	}
	g.mu.Lock()
	drop := g.DropAt > 0 && offset+len(b) > g.DropAt
	if drop {
		g.DropAt = 0
	}
	g.mu.Unlock()
	if drop {
		s.data = append(s.data, b[:granularity]...)
		gerr(w, 503, "backend error")
		return
	}
	s.data = append(s.data, b...)
	if last {
		if len(s.data) != s.size {
			gerr(w, 400, "size mismatch")
			return
		}
		s.done = true
		g.finish(w, s.data)
	}
}

func (g *Google) batchCreate(w http.ResponseWriter, r *http.Request) {
	overlap := g.inBatch.Add(1) > 1
	defer g.inBatch.Add(-1)
	var in struct {
		AlbumID string `json:"albumId"`
		Items   []struct {
			Simple struct {
				Token string `json:"uploadToken"`
				Name  string `json:"fileName"`
			} `json:"simpleMediaItem"`
		} `json:"newMediaItems"`
	}
	_ = json.NewDecoder(r.Body).Decode(&in)
	g.mu.Lock()
	defer g.mu.Unlock()
	g.Batches++
	if overlap {
		g.Overlaps++
	}
	a := g.find(in.AlbumID)
	if a == nil || len(in.Items) == 0 || len(in.Items) > 50 {
		gerr(w, 400, "Request contains an invalid argument.")
		return
	}
	out := []any{}
	for _, it := range in.Items {
		data, ok := g.tokens[it.Simple.Token]
		if !ok || strings.HasPrefix(string(data), "corrupt") {
			out = append(out, map[string]any{"uploadToken": it.Simple.Token, "status": map[string]any{"code": 3, "message": "Failed: could not be processed"}})
			continue
		}
		// Google stores identical bytes once.
		id := fmt.Sprintf("media-%x", sha256.Sum256(data))
		g.names[id] = it.Simple.Name
		found := false
		for _, have := range a.Items {
			found = found || have == id
		}
		if !found {
			a.Items = append(a.Items, id)
		}
		out = append(out, map[string]any{"uploadToken": it.Simple.Token, "status": map[string]any{"message": "Success"}, "mediaItem": map[string]any{"id": id}})
	}
	reply(w, 200, map[string]any{"newMediaItemResults": out})
}
