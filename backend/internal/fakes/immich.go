// Package fakes imitates Immich and Google for tests. The imitations are
// strict about the rules that the real services enforce.
package fakes

import (
	"crypto/sha1" // #nosec G505 -- Immich's checksum
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"slices"
	"strconv"
	"sync"
	"time"
)

// ImmichKey is the API key the fake accepts.
const ImmichKey = "fake-immich-key"

type fakeAsset struct {
	ID, Name, Type, Checksum string
	Taken                    time.Time
	Data                     []byte
}

type fakeAlbum struct {
	ID, Name string
	Assets   []string
}

// Immich is a fake Immich server.
type Immich struct {
	Major int

	mu          sync.Mutex
	next        int
	assets      map[string]*fakeAsset
	albums      []*fakeAlbum
	Permissions []string
	Down        bool
	Uploads     int
}

// NewImmich returns an empty server of a major version.
func NewImmich(major int) *Immich {
	return &Immich{Major: major, assets: map[string]*fakeAsset{}, Permissions: []string{"all"}}
}

func (f *Immich) id() string {
	f.next++
	return fmt.Sprintf("00000000-0000-4000-8000-%012d", f.next)
}

// AddAlbum creates an album.
func (f *Immich) AddAlbum(name string) string {
	f.mu.Lock()
	defer f.mu.Unlock()
	a := &fakeAlbum{ID: f.id(), Name: name}
	f.albums = append(f.albums, a)
	return a.ID
}

// AddPhoto stores a photo and puts it in an album.
func (f *Immich) AddPhoto(albumID, name string, data []byte) string {
	f.mu.Lock()
	defer f.mu.Unlock()
	id, _ := f.store(name, data, time.Now())
	f.album(albumID).Assets = append(f.album(albumID).Assets, id)
	return id
}

// AlbumFiles returns the names in an album.
func (f *Immich) AlbumFiles(albumID string) []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	var out []string
	for _, id := range f.album(albumID).Assets {
		out = append(out, f.assets[id].Name)
	}
	return out
}

// Set changes the server's behaviour while it runs.
func (f *Immich) Set(fn func(*Immich)) {
	f.mu.Lock()
	defer f.mu.Unlock()
	fn(f)
}

func (f *Immich) album(id string) *fakeAlbum {
	for _, a := range f.albums {
		if a.ID == id {
			return a
		}
	}
	return nil
}

func (f *Immich) store(name string, data []byte, taken time.Time) (id string, dup bool) {
	sum := sha1.Sum(data) // #nosec G401 -- Immich's checksum
	c := base64.StdEncoding.EncodeToString(sum[:])
	for _, a := range f.assets {
		if a.Checksum == c {
			return a.ID, true
		}
	}
	a := &fakeAsset{ID: f.id(), Name: name, Type: "IMAGE", Checksum: c, Taken: taken, Data: data}
	f.assets[a.ID] = a
	return a.ID, false
}

func reply(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func (f *Immich) albumJSON(a *fakeAlbum) map[string]any {
	var cover any
	if len(a.Assets) > 0 {
		cover = a.Assets[0]
	}
	return map[string]any{"id": a.ID, "albumName": a.Name, "assetCount": len(a.Assets), "albumThumbnailAssetId": cover}
}

// ServeHTTP implements the used part of the Immich API.
func (f *Immich) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/server/version", func(w http.ResponseWriter, _ *http.Request) {
		reply(w, 200, map[string]int{"major": f.Major, "minor": 0, "patch": 1})
	})
	handle := func(pattern, permission string, h http.HandlerFunc) {
		mux.HandleFunc(pattern, func(w http.ResponseWriter, r *http.Request) {
			if r.Header.Get("x-api-key") != ImmichKey {
				reply(w, 401, map[string]any{"message": "Invalid API key"})
				return
			}
			// Uploads lock later, so that a slow one does not block the rest.
			if r.URL.Path != "/api/assets" {
				f.mu.Lock()
				defer f.mu.Unlock()
			}
			if permission != "" && !slices.Contains(f.Permissions, "all") && !slices.Contains(f.Permissions, permission) {
				reply(w, 403, map[string]any{"message": "Missing required permission: " + permission})
				return
			}
			h(w, r)
		})
	}
	handle("GET /api/users/me", "user.read", func(w http.ResponseWriter, _ *http.Request) {
		reply(w, 200, map[string]any{"id": "user-1", "name": "Nikos", "email": "me@example.com"})
	})
	handle("GET /api/api-keys/me", "", func(w http.ResponseWriter, _ *http.Request) {
		reply(w, 200, map[string]any{"permissions": f.Permissions})
	})
	handle("GET /api/albums", "album.read", func(w http.ResponseWriter, _ *http.Request) {
		out := []any{}
		for _, a := range f.albums {
			out = append(out, f.albumJSON(a))
		}
		reply(w, 200, out)
	})
	handle("POST /api/albums", "album.create", func(w http.ResponseWriter, r *http.Request) {
		var in struct {
			Name string `json:"albumName"`
		}
		_ = json.NewDecoder(r.Body).Decode(&in)
		a := &fakeAlbum{ID: f.id(), Name: in.Name}
		f.albums = append(f.albums, a)
		reply(w, 201, f.albumJSON(a))
	})
	handle("GET /api/albums/{id}", "album.read", func(w http.ResponseWriter, r *http.Request) {
		if a := f.album(r.PathValue("id")); a != nil {
			reply(w, 200, f.albumJSON(a))
			return
		}
		reply(w, 400, map[string]any{"message": "Not found or no album.read access"})
	})
	handle("PUT /api/albums/{id}/assets", "albumAsset.create", func(w http.ResponseWriter, r *http.Request) {
		a := f.album(r.PathValue("id"))
		var in struct {
			IDs []string `json:"ids"`
		}
		_ = json.NewDecoder(r.Body).Decode(&in)
		if a == nil {
			reply(w, 400, map[string]any{"message": "Not found or no albumAsset.create access"})
			return
		}
		out := []any{}
		for _, id := range in.IDs {
			switch {
			case f.assets[id] == nil:
				out = append(out, map[string]any{"id": id, "success": false, "error": "no_permission"})
			case slices.Contains(a.Assets, id):
				out = append(out, map[string]any{"id": id, "success": false, "error": "duplicate"})
			default:
				a.Assets = append(a.Assets, id)
				out = append(out, map[string]any{"id": id, "success": true})
			}
		}
		reply(w, 200, out)
	})
	handle("POST /api/search/metadata", "asset.read", f.search)
	handle("POST /api/assets", "asset.upload", f.upload)
	handle("GET /api/assets/{id}/original", "asset.download", f.file)
	handle("GET /api/assets/{id}/thumbnail", "asset.view", f.file)

	f.mu.Lock()
	down := f.Down
	f.mu.Unlock()
	if down {
		reply(w, 502, map[string]any{})
		return
	}
	mux.ServeHTTP(w, r)
}

func (f *Immich) file(w http.ResponseWriter, r *http.Request) {
	a := f.assets[r.PathValue("id")]
	if a == nil {
		reply(w, 400, map[string]any{"message": "Not found or no asset.view access"})
		return
	}
	w.Header().Set("Content-Type", http.DetectContentType(a.Data))
	_, _ = w.Write(a.Data)
}

func (f *Immich) search(w http.ResponseWriter, r *http.Request) {
	var in map[string]json.RawMessage
	_ = json.NewDecoder(r.Body).Decode(&in)
	var ids []string
	start := 0
	if f.Major >= 4 {
		// The old fields are deprecated, so using them here counts as a bug.
		if in["albumIds"] != nil || in["page"] != nil {
			reply(w, 400, map[string]any{"message": "deprecated search fields"})
			return
		}
		var filter struct {
			AlbumIDs struct{ Any []string } `json:"albumIds"`
		}
		_ = json.Unmarshal(in["filter"], &filter)
		ids = filter.AlbumIDs.Any
		var cursor string
		_ = json.Unmarshal(in["cursor"], &cursor)
		start, _ = strconv.Atoi(cursor)
	} else {
		if in["filter"] != nil || in["cursor"] != nil {
			reply(w, 400, map[string]any{"message": "unknown search fields"})
			return
		}
		_ = json.Unmarshal(in["albumIds"], &ids)
		page := 1
		_ = json.Unmarshal(in["page"], &page)
		start = (page - 1) * 2
	}
	items := []any{}
	var next any
	if len(ids) == 1 && f.album(ids[0]) != nil {
		all := f.album(ids[0]).Assets
		end := min(start+2, len(all)) // tiny pages, to exercise paging
		for _, id := range all[min(start, len(all)):end] {
			a := f.assets[id]
			items = append(items, map[string]any{"id": a.ID, "type": a.Type, "checksum": a.Checksum, "originalFileName": a.Name, "fileCreatedAt": a.Taken, "isTrashed": false})
		}
		if end < len(all) {
			next = strconv.Itoa(end)
			if f.Major < 4 {
				next = strconv.Itoa(end/2 + 1)
			}
		}
	}
	res := map[string]any{"items": items, "count": len(items), "nextPage": next}
	if f.Major >= 4 {
		res["nextCursor"], res["nextPage"] = next, nil
	}
	reply(w, 200, map[string]any{"assets": res})
}

func (f *Immich) upload(w http.ResponseWriter, r *http.Request) {
	form, err := r.MultipartReader()
	if err != nil {
		reply(w, 400, map[string]any{"message": err.Error()})
		return
	}
	fields := map[string]string{}
	var data []byte
	var name string
	for {
		p, err := form.NextPart()
		if err == io.EOF {
			break
		}
		if err != nil {
			reply(w, 400, map[string]any{"message": err.Error()})
			return
		}
		b, err := io.ReadAll(p)
		if err != nil {
			reply(w, 400, map[string]any{"message": err.Error()})
			return
		}
		if p.FormName() == "assetData" {
			data, name = b, p.FileName()
		} else {
			fields[p.FormName()] = string(b)
		}
	}
	need := []string{"fileCreatedAt", "fileModifiedAt"}
	if f.Major < 3 {
		need = append(need, "deviceAssetId", "deviceId")
	}
	for _, k := range need {
		if fields[k] == "" {
			reply(w, 400, map[string]any{"message": k + " should not be empty"})
			return
		}
	}
	if n := fields["filename"]; n != "" {
		name = n
	}
	taken, err := time.Parse(time.RFC3339Nano, fields["fileCreatedAt"])
	if err != nil || len(data) == 0 {
		reply(w, 400, map[string]any{"message": "bad upload"})
		return
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	f.Uploads++
	id, dup := f.store(name, data, taken)
	if dup {
		reply(w, 200, map[string]any{"id": id, "status": "duplicate"})
		return
	}
	reply(w, 201, map[string]any{"id": id, "status": "created"})
}
