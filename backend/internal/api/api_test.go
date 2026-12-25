package api

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/auth"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/config"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/fakes"
)

const password = "correct horse battery"

var passwordHash = func() string {
	h, err := auth.NewHash(password)
	if err != nil {
		panic(err)
	}
	return h.String()
}()

type rig struct {
	t      *testing.T
	url    string
	dir    string
	immich *fakes.Immich
	google *fakes.Google
	imURL  string
	client *http.Client
	engine interface{ Sync(int64) bool }
	origin string
}

func newRig(t *testing.T, major int) *rig {
	t.Helper()
	r := &rig{t: t, dir: t.TempDir(), immich: fakes.NewImmich(major), google: fakes.NewGoogle()}
	im := httptest.NewServer(r.immich)
	gp := httptest.NewServer(r.google)
	r.google.Base, r.imURL = gp.URL, im.URL

	var h http.Handler
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) { h.ServeHTTP(w, q) }))
	r.url = srv.URL
	web := filepath.Join(r.dir, "web")
	_ = os.MkdirAll(web, 0o700)
	_ = os.WriteFile(filepath.Join(web, "index.html"), []byte("<title>app</title>"), 0o600)
	env := map[string]string{
		"TWOFOLD_PUBLIC_URL": srv.URL, "TWOFOLD_USERNAME": "nikos", "TWOFOLD_PASSWORD_HASH": passwordHash,
		"TWOFOLD_DATA_DIR": filepath.Join(r.dir, "data"), "TWOFOLD_KEY_FILE": filepath.Join(r.dir, "keys", "k"),
		"TWOFOLD_DEV_GOOGLE_BASE": gp.URL, "TWOFOLD_WEB_DIR": web, "TWOFOLD_MAX_UPLOAD_MB": "60",
	}
	cfg, err := config.Load(func(k string) string { return env[k] })
	if err != nil {
		t.Fatal(err)
	}
	_ = os.MkdirAll(cfg.DataDir, 0o700)
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	ctx, cancel := context.WithCancel(context.Background())
	app, err := Build(ctx, cfg, "1.2.3", "http://127.0.0.1:1", 5*time.Millisecond, log)
	if err != nil {
		t.Fatal(err)
	}
	h, r.engine = app.Handler, app.Engine
	done := make(chan struct{})
	go func() { app.Engine.Run(ctx); close(done) }()
	t.Cleanup(func() {
		cancel()
		<-done
		srv.Close()
		im.Close()
		gp.Close()
		_ = app.Store.Close()
	})
	jar, _ := cookiejar.New(nil)
	r.client = &http.Client{Jar: jar}
	return r
}

func (r *rig) do(method, path string, body any) (int, []byte) {
	r.t.Helper()
	var rd io.Reader
	switch b := body.(type) {
	case nil:
	case []byte:
		rd = bytes.NewReader(b)
	default:
		j, _ := json.Marshal(b)
		rd = bytes.NewReader(j)
	}
	req, _ := http.NewRequest(method, r.url+path, rd)
	if r.origin != "" {
		req.Header.Set("Origin", r.origin)
	}
	res, err := r.client.Do(req)
	if err != nil {
		r.t.Fatal(err)
	}
	defer res.Body.Close()
	out, _ := io.ReadAll(res.Body)
	return res.StatusCode, out
}

func (r *rig) must(method, path string, body, out any) {
	r.t.Helper()
	code, b := r.do(method, path, body)
	if code >= 300 {
		r.t.Fatalf("%s %s: %d %s", method, path, code, b)
	}
	if out != nil {
		if err := json.Unmarshal(b, out); err != nil {
			r.t.Fatal(err)
		}
	}
}

type obj = map[string]any

func (r *rig) login() {
	r.t.Helper()
	r.must("POST", "/api/v1/auth/login", obj{"username": "nikos", "password": password, "client": "web"}, nil)
}

func (r *rig) connectImmich() {
	r.t.Helper()
	r.must("PUT", "/api/v1/immich", obj{"url": r.imURL + "/api/", "api_key": fakes.ImmichKey}, nil)
}

func (r *rig) signIn() (int, string) {
	r.t.Helper()
	var a struct{ URL string }
	r.must("POST", "/api/v1/google/authorize", nil, &a)
	// The consent page may open in a browser without a session.
	res, err := http.Get(a.URL)
	if err != nil {
		r.t.Fatal(err)
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(res.Body)
	return res.StatusCode, string(b)
}

func (r *rig) connectAll() {
	r.t.Helper()
	r.login()
	r.connectImmich()
	r.must("PUT", "/api/v1/google/client", obj{"client_id": fakes.GoogleClientID, "client_secret": fakes.GoogleClientSecret}, nil)
	if code, page := r.signIn(); code != 200 || !strings.Contains(page, "is connected") {
		r.t.Fatal(code, page)
	}
}

func (r *rig) link(immich, google obj, backfill bool) linkView {
	r.t.Helper()
	var l linkView
	r.must("POST", "/api/v1/links", obj{"immich": immich, "google": google, "backfill": backfill}, &l)
	return l
}

func (r *rig) upload(name string, data []byte, links ...int64) {
	r.t.Helper()
	ids := strings.Trim(strings.ReplaceAll(fmt.Sprint(links), " ", ","), "[]")
	r.must("POST", "/api/v1/uploads?"+url.Values{"name": {name}, "links": {ids}, "taken": {"1700000000000"}}.Encode(), data, nil)
}

func (r *rig) items(state string) []itemView {
	r.t.Helper()
	var out []itemView
	r.must("GET", "/api/v1/items?state="+state, nil, &out)
	return out
}

func (r *rig) eventually(what string, ok func() bool) {
	r.t.Helper()
	for deadline := time.Now().Add(30 * time.Second); time.Now().Before(deadline); {
		if ok() {
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	b, _ := json.Marshal(r.items(""))
	r.t.Fatalf("never happened: %s\nitems: %s", what, b)
}

func same(got []string, want ...string) bool {
	got = slices.Clone(got)
	slices.Sort(got)
	slices.Sort(want)
	return slices.Equal(got, want)
}

func (r *rig) noFiles() bool {
	f, _ := os.ReadDir(filepath.Join(r.dir, "data", "files"))
	in, _ := os.ReadDir(filepath.Join(r.dir, "data", "incoming"))
	return len(f)+len(in) == 0
}

func TestEverythingPrivateNeedsLogin(t *testing.T) {
	t.Parallel()
	r := newRig(t, 4)
	for _, route := range []string{
		"POST /auth/logout", "POST /auth/logout-all", "GET /status", "PUT /immich", "PUT /google/client", "POST /google/authorize",
		"DELETE /connections/immich", "POST /connections/immich/resume", "GET /immich/albums", "GET /google/albums", "GET /links", "POST /links",
		"PATCH /links/1", "DELETE /links/1", "POST /links/1/sync", "GET /links/1/cover", "GET /links/1/waiting", "POST /links/1/handed-over",
		"POST /uploads", "GET /items", "GET /items/1/file", "GET /items/1/thumbnail", "POST /items/1/retry", "POST /items/1/dismiss",
		"POST /items/retry", "PUT /settings", "GET /updates",
	} {
		method, path, _ := strings.Cut(route, " ")
		if code, _ := r.do(method, "/api/v1"+path, nil); code != 401 {
			t.Errorf("%s: %d", route, code)
		}
	}
	if code, b := r.do("GET", "/api/v1/health", nil); code != 200 || strings.Contains(string(b), "1.2.3") {
		t.Error("health", code, string(b))
	}
}

func TestLogin(t *testing.T) {
	t.Parallel()
	r := newRig(t, 4)
	res, err := r.client.Post(r.url+"/api/v1/auth/login", "application/json", strings.NewReader(`{"username":"nikos","password":"`+password+`","client":"web"}`))
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(res.Body)
	res.Body.Close()
	c := res.Header.Get("Set-Cookie")
	if !strings.Contains(c, "HttpOnly") || !strings.Contains(c, "SameSite=Strict") {
		t.Fatal(c)
	}
	if strings.Contains(string(body), "token") {
		t.Fatal("a script on the page could read the web session token")
	}
	r.must("GET", "/api/v1/status", nil, nil)

	r.origin = "https://evil.example"
	if code, _ := r.do("POST", "/api/v1/auth/logout-all", nil); code != 403 {
		t.Fatalf("cross-site request: %d", code)
	}
	r.origin = ""

	var tok struct{ Token string }
	r.must("POST", "/api/v1/auth/login", obj{"username": "nikos", "password": password, "client": "app"}, &tok)
	bearer := func() int {
		q, _ := http.NewRequest("GET", r.url+"/api/v1/status", nil)
		q.Header.Set("Authorization", "Bearer "+tok.Token)
		res, err := http.DefaultClient.Do(q)
		if err != nil {
			t.Fatal(err)
		}
		res.Body.Close()
		return res.StatusCode
	}
	if bearer() != 200 {
		t.Fatal("app token refused")
	}
	r.must("POST", "/api/v1/auth/logout", nil, nil)
	if code, _ := r.do("GET", "/api/v1/status", nil); code != 401 {
		t.Fatal("still logged in")
	}
	if bearer() != 200 {
		t.Fatal("logging out the browser ended the phone session")
	}
	r.login()
	r.must("POST", "/api/v1/auth/logout-all", nil, nil)
	if bearer() != 401 {
		t.Fatal("phone session survived logging out everywhere")
	}
}

func TestLoginLockout(t *testing.T) {
	t.Parallel()
	r := newRig(t, 4)
	bad := obj{"username": "nikos", "password": "wrong", "client": "web"}
	for range 5 {
		if code, _ := r.do("POST", "/api/v1/auth/login", bad); code != 401 {
			t.Fatal(code)
		}
	}
	bad["password"] = password
	if code, b := r.do("POST", "/api/v1/auth/login", bad); code != 429 {
		t.Fatal(code, string(b))
	}
}

func TestWebApp(t *testing.T) {
	t.Parallel()
	r := newRig(t, 4)
	if code, b := r.do("GET", "/activity", nil); code != 200 || !strings.Contains(string(b), "app") {
		t.Error("app route", code)
	}
	for _, p := range []string{"/missing.js", "/../data/twofold.db", "/%2e%2e/data/twofold.db", "/api/nope"} {
		if code, _ := r.do("GET", p, nil); code != 404 {
			t.Error(p, code)
		}
	}
	res, _ := http.Get(r.url + "/")
	res.Body.Close()
	if !strings.Contains(res.Header.Get("Content-Security-Policy"), "default-src 'none'") {
		t.Error("no CSP")
	}
}

func TestConnectImmichExplainsProblems(t *testing.T) {
	t.Parallel()
	r := newRig(t, 4)
	r.login()
	try := func(u, key, want string) {
		t.Helper()
		code, b := r.do("PUT", "/api/v1/immich", obj{"url": u, "api_key": key})
		if code != 422 || !strings.Contains(string(b), want) {
			t.Errorf("%s: %d %s", u, code, b)
		}
	}
	try("photos.example.com", "k", "https://")
	try(r.imURL, "wrong", "no longer accepts")
	try("http://127.0.0.1:1", "k", "could not be reached")
	try(r.google.Base, "k", "Immich")
	r.immich.Set(func(f *fakes.Immich) { f.Permissions = []string{"album.read"} })
	try(r.imURL, fakes.ImmichKey, "asset.upload")
}

func TestAutomaticPair(t *testing.T) {
	t.Parallel()
	for _, major := range []int{2, 3, 4} {
		t.Run(fmt.Sprint("immich v", major), func(t *testing.T) {
			t.Parallel()
			r := newRig(t, major)
			r.connectAll()
			album := r.immich.AddAlbum("Crete")
			for i := range 5 {
				r.immich.AddPhoto(album, fmt.Sprintf("old%d.jpg", i), fmt.Appendf(nil, "old %d", i))
			}
			l := r.link(obj{"id": album}, obj{"create": "Crete 2025"}, true)
			r.eventually("existing photos reach Google", func() bool {
				return same(r.google.AlbumFiles("Crete 2025"), "old0.jpg", "old1.jpg", "old2.jpg", "old3.jpg", "old4.jpg")
			})
			r.upload("new.jpg", []byte("new"), l.ID)
			r.eventually("shared photo reaches both", func() bool {
				return slices.Contains(r.google.AlbumFiles("Crete 2025"), "new.jpg") && slices.Contains(r.immich.AlbumFiles(album), "new.jpg")
			})
			r.immich.AddPhoto(album, "phone.jpg", []byte("phone"))
			r.must("POST", fmt.Sprintf("/api/v1/links/%d/sync", l.ID), nil, nil)
			r.eventually("photo added in Immich reaches Google", func() bool { return len(r.google.AlbumFiles("Crete 2025")) == 7 })
			r.upload("new.jpg", []byte("new"), l.ID)
			r.eventually("queue empties", func() bool { return len(r.items("pending")) == 0 && r.noFiles() })
			if n := len(r.immich.AlbumFiles(album)); n != 7 {
				t.Errorf("Immich has %d photos", n)
			}
			if len(r.items("")) != 7 || len(r.items("failed")) != 0 {
				t.Errorf("items: %+v", r.items(""))
			}
			if r.google.Overlaps > 0 {
				t.Error("batchCreate ran in parallel")
			}
			if major == 4 && r.google.Batches > 8 {
				t.Errorf("%d batches: photos are not grouped", r.google.Batches)
			}
		})
	}
}

func TestSeveralPairsAndNoBackfill(t *testing.T) {
	t.Parallel()
	r := newRig(t, 4)
	r.connectAll()
	album := r.immich.AddAlbum("A")
	r.immich.AddPhoto(album, "old.jpg", []byte("old"))
	a := r.link(obj{"id": album}, obj{"create": "GA"}, false)
	b := r.link(obj{"create": "B"}, obj{"create": "GB"}, false)
	if code, body := r.do("POST", "/api/v1/links", obj{"immich": obj{"id": album}, "google": obj{"id": "album-" + "x"}}); code != 422 {
		t.Error(code, string(body))
	}
	r.eventually("first look finishes", func() bool {
		var ls []linkView
		r.must("GET", "/api/v1/links", nil, &ls)
		return len(ls) == 2 && ls[0].SyncedAt != nil && ls[1].SyncedAt != nil
	})
	r.upload("one.jpg", []byte("one"), a.ID, b.ID)
	r.eventually("both pairs get it", func() bool {
		return same(r.google.AlbumFiles("GA"), "one.jpg") && same(r.google.AlbumFiles("GB"), "one.jpg") && same(r.immich.AlbumFiles(b.ImmichID), "one.jpg") && r.noFiles()
	})
	if r.immich.Uploads != 1 {
		t.Errorf("sent the file to Immich %d times", r.immich.Uploads)
	}
	r.upload("old.jpg", []byte("old"), a.ID)
	r.eventually("sharing a skipped photo delivers it", func() bool { return same(r.google.AlbumFiles("GA"), "old.jpg", "one.jpg") })
	r.must("DELETE", fmt.Sprintf("/api/v1/links/%d", a.ID), nil, nil)
	if len(r.immich.AlbumFiles(album)) != 2 || len(r.google.AlbumFiles("GA")) != 2 {
		t.Error("removing a pair touched photos")
	}
}

func TestHandoffPairWorksWithoutGoogle(t *testing.T) {
	t.Parallel()
	r := newRig(t, 4)
	r.login()
	r.connectImmich()
	album := r.immich.AddAlbum("A")
	r.immich.AddPhoto(album, "old.jpg", []byte("old"))
	if code, _ := r.do("POST", "/api/v1/links", obj{"immich": obj{"id": album}, "google": obj{"existing": "Family", "url": "javascript:alert(1)"}}); code != 400 {
		t.Fatal("bad album link accepted")
	}
	l := r.link(obj{"id": album}, obj{"existing": "Family", "url": "https://photos.app.goo.gl/abc"}, false)
	r.eventually("first look", func() bool { return len(r.items("")) == 1 })
	r.upload("new.jpg", []byte("new"), l.ID)
	r.eventually("Immich gets it and the server drops its copy", func() bool { return len(r.immich.AlbumFiles(album)) == 2 && r.noFiles() })
	var w []itemView
	r.must("GET", fmt.Sprintf("/api/v1/links/%d/waiting", l.ID), nil, &w)
	if len(w) != 1 || w[0].Name != "new.jpg" || w[0].Google.State != "manual" {
		t.Fatalf("%+v", w)
	}
	if code, b := r.do("GET", fmt.Sprintf("/api/v1/items/%d/file", w[0].ID), nil); code != 200 || string(b) != "new" {
		t.Fatal(code, string(b))
	}
	if !r.noFiles() {
		t.Error("the fetched copy was left on disk")
	}
	r.must("POST", fmt.Sprintf("/api/v1/links/%d/handed-over", l.ID), obj{"items": []int64{w[0].ID}}, nil)
	if len(r.items("manual")) != 0 {
		t.Error("still waiting")
	}
}

func TestGoogleTrouble(t *testing.T) {
	t.Parallel()
	r := newRig(t, 4)
	r.connectAll()
	l := r.link(obj{"create": "A"}, obj{"create": "G"}, true)

	r.google.Set(func(g *fakes.Google) { g.DropAt = 20 << 20 })
	big := bytes.Repeat([]byte("0123456789abcdef"), 40<<16) // 40 MiB
	r.upload("film.mp4", big, l.ID)
	r.eventually("a dropped resumable upload continues", func() bool { return same(r.google.AlbumFiles("G"), "film.mp4") })

	r.upload("bad.jpg", []byte("corrupt"), l.ID)
	r.upload("clip.webm", []byte("webm"), l.ID)
	r.upload("good.jpg", []byte("good"), l.ID)
	r.eventually("bad files fail alone", func() bool {
		return same(r.google.AlbumFiles("G"), "film.mp4", "good.jpg") && len(r.items("failed")) == 2 && len(r.immich.AlbumFiles(l.ImmichID)) == 4
	})
	for _, it := range r.items("failed") {
		r.must("POST", fmt.Sprintf("/api/v1/items/%d/dismiss", it.ID), nil, nil)
	}
	if !r.noFiles() {
		t.Error("dismissed files stay on disk")
	}

	r.google.Set(func(g *fakes.Google) { g.Revoked = true })
	r.must("POST", "/api/v1/connections/google/resume", nil, nil) // drops the cached access token
	r.upload("late.jpg", []byte("late"), l.ID)
	problem := func() string {
		var st struct {
			Connections struct{ Google struct{ Problem string } }
		}
		r.must("GET", "/api/v1/status", nil, &st)
		return st.Connections.Google.Problem
	}
	r.eventually("expired access is reported", func() bool { return strings.Contains(problem(), "connect again") })
	r.google.Set(func(g *fakes.Google) { g.Subject = "someone-else" })
	if code, page := r.signIn(); code != 400 || !strings.Contains(page, "me@gmail.example") {
		t.Fatal("another account took over the pairs", page)
	}
	r.google.Set(func(g *fakes.Google) { g.Subject = "sub-1" })
	r.signIn()
	r.eventually("reconnecting continues", func() bool { return slices.Contains(r.google.AlbumFiles("G"), "late.jpg") && problem() == "" })
}

func TestGoogleSignInChecks(t *testing.T) {
	t.Parallel()
	r := newRig(t, 4)
	r.connectAll()
	res, _ := http.Get(r.url + CallbackPath + "?state=guess&code=x")
	res.Body.Close()
	if res.StatusCode != 400 {
		t.Error("made-up state accepted")
	}
	r.google.Set(func(g *fakes.Google) { g.Scopes = "openid email" })
	if code, page := r.signIn(); code != 400 || !strings.Contains(page, "ticked") {
		t.Error(code, page)
	}
}

func TestImmichOutage(t *testing.T) {
	t.Parallel()
	r := newRig(t, 4)
	r.connectAll()
	l := r.link(obj{"create": "A"}, obj{"create": "G"}, true)
	r.eventually("first look", func() bool { return r.engine != nil && len(r.google.AlbumFiles("G")) == 0 })
	r.immich.Set(func(f *fakes.Immich) { f.Down = true })
	r.upload("a.jpg", []byte("a"), l.ID)
	r.eventually("Google does not wait for Immich", func() bool { return same(r.google.AlbumFiles("G"), "a.jpg") })
	r.immich.Set(func(f *fakes.Immich) { f.Down = false })
	r.eventually("Immich catches up", func() bool { return same(r.immich.AlbumFiles(l.ImmichID), "a.jpg") && r.noFiles() })
}

func TestUploadRules(t *testing.T) {
	t.Parallel()
	r := newRig(t, 4)
	r.connectAll()
	l := r.link(obj{"create": "A"}, obj{"create": "G"}, true)
	for q, want := range map[string]int{
		"name=a.exe&links=1": 415, "name=a.jpg&links=": 400, "name=a.jpg&links=99": 404, "name=a.jpg": 400,
	} {
		if code, _ := r.do("POST", "/api/v1/uploads?"+q, []byte("x")); code != want {
			t.Errorf("%s: %d want %d", q, code, want)
		}
	}
	path := fmt.Sprintf("/api/v1/uploads?name=a.jpg&links=%d", l.ID)
	if code, _ := r.do("POST", path, []byte{}); code != 400 {
		t.Error("empty file", code)
	}
	if code, _ := r.do("POST", path, make([]byte, 61<<20)); code != 413 {
		t.Error("huge file", code)
	}
	if !r.noFiles() {
		t.Error("rejected uploads left files behind")
	}
}

func TestNoCredentialLeaks(t *testing.T) {
	t.Parallel()
	r := newRig(t, 4)
	r.connectAll()
	_, status := r.do("GET", "/api/v1/status", nil)
	db := []byte{}
	files, _ := filepath.Glob(filepath.Join(r.dir, "data", "twofold.db*"))
	for _, f := range files {
		b, _ := os.ReadFile(f)
		db = append(db, b...)
	}
	for _, secret := range []string{fakes.ImmichKey, fakes.GoogleClientSecret, "fake-refresh", "fake-access"} {
		if bytes.Contains(status, []byte(secret)) {
			t.Errorf("status reveals %s", secret)
		}
		if bytes.Contains(db, []byte(secret)) {
			t.Errorf("%s is stored in the clear", secret)
		}
	}
	u, _ := url.Parse(r.url)
	for _, c := range r.client.Jar.Cookies(u) {
		if bytes.Contains(db, []byte(c.Value)) {
			t.Error("the session token is stored in the clear")
		}
	}
}
