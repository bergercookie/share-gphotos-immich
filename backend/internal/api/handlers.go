package api

import (
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unicode/utf8"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/cloud"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/media"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/store"
)

// diskReserve stays free so that the database can always be written.
const diskReserve = 256 << 20

type linkView struct {
	ID         int64      `json:"id"`
	ImmichID   string     `json:"immich_id"`
	ImmichName string     `json:"immich_name"`
	GoogleMode string     `json:"google_mode"`
	GoogleName string     `json:"google_name"`
	GoogleURL  string     `json:"google_url"`
	Cover      string     `json:"cover"`
	AutoSync   bool       `json:"auto_sync"`
	Syncing    bool       `json:"syncing"`
	SyncedAt   *time.Time `json:"synced_at"`
	SyncError  string     `json:"sync_error"`
	Total      int        `json:"total"`
	Pending    int        `json:"pending"`
	Failed     int        `json:"failed"`
	Waiting    int        `json:"waiting"`
}

func (s *Server) viewLink(l store.Link) linkView {
	v := linkView{
		ID: l.ID, ImmichID: l.ImmichID, ImmichName: l.ImmichName, GoogleMode: l.GoogleMode, GoogleName: l.GoogleName, GoogleURL: l.GoogleURL,
		Cover: l.CoverID, AutoSync: l.AutoSync, Syncing: s.Engine.Syncing(l.ID), SyncError: l.SyncError,
		Total: l.Total, Pending: l.Pending, Failed: l.Failed, Waiting: l.Manual,
	}
	if !l.SyncedAt.IsZero() {
		v.SyncedAt = &l.SyncedAt
	}
	return v
}

func (s *Server) linkViews(r *http.Request) ([]linkView, error) {
	links, err := s.Store.Links(r.Context())
	if err != nil {
		return nil, err
	}
	out := make([]linkView, 0, len(links))
	for _, l := range links {
		out = append(out, s.viewLink(l))
	}
	return out, nil
}

// status returns everything the app needs to draw its frame.
func (s *Server) status(w http.ResponseWriter, r *http.Request) error {
	conn, err := s.Accounts.Status(r.Context())
	if err != nil {
		return err
	}
	links, err := s.linkViews(r)
	if err != nil {
		return err
	}
	q, err := s.Store.QueueCounts(r.Context())
	if err != nil {
		return err
	}
	every, err := s.Engine.Interval(r.Context())
	if err != nil {
		return err
	}
	return ok(w, map[string]any{
		"username": s.Config.Username, "version": s.Version, "connections": conn, "links": links,
		"queue": map[string]int{"pending": q.Pending, "failed": q.Failed, "waiting": q.Manual}, "sync_minutes": int(every / time.Minute),
	})
}

func (s *Server) connectImmich(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		URL string `json:"url"`
		Key string `json:"api_key"`
	}
	if err := readJSON(w, r, &in); err != nil {
		return err
	}
	if err := s.Accounts.ConnectImmich(r.Context(), in.URL, in.Key); err != nil {
		return err
	}
	return ok(w, nil)
}

func (s *Server) setGoogleClient(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		ID     string `json:"client_id"`
		Secret string `json:"client_secret"`
	}
	if err := readJSON(w, r, &in); err != nil {
		return err
	}
	if err := s.Accounts.SetGoogleApp(r.Context(), in.ID, in.Secret); err != nil {
		return err
	}
	return ok(w, nil)
}

func (s *Server) authorizeGoogle(w http.ResponseWriter, r *http.Request) error {
	u, err := s.Accounts.BeginGoogle(r.Context())
	if err != nil {
		return err
	}
	return ok(w, map[string]string{"url": u})
}

func side(r *http.Request) (string, error) {
	if v := r.PathValue("side"); v == store.Immich || v == store.Google {
		return v, nil
	}
	return "", store.ErrNotFound
}

func (s *Server) disconnect(w http.ResponseWriter, r *http.Request) error {
	sd, err := side(r)
	if err != nil {
		return err
	}
	if err := s.Accounts.Disconnect(r.Context(), sd); err != nil {
		return err
	}
	return ok(w, nil)
}

func (s *Server) resume(w http.ResponseWriter, r *http.Request) error {
	sd, err := side(r)
	if err != nil {
		return err
	}
	if err := s.Accounts.Resume(r.Context(), sd); err != nil {
		return err
	}
	return ok(w, nil)
}

type albumView struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Count int    `json:"count"`
}

func (s *Server) immichAlbums(w http.ResponseWriter, r *http.Request) error {
	c, err := s.Accounts.Immich(r.Context())
	if err != nil {
		return err
	}
	albums, err := c.Albums(r.Context())
	if err != nil {
		return err
	}
	out := make([]albumView, 0, len(albums))
	for _, a := range albums {
		out = append(out, albumView{a.ID, a.Name, a.Count})
	}
	return ok(w, out)
}

func (s *Server) googleAlbums(w http.ResponseWriter, r *http.Request) error {
	c, err := s.Accounts.Google(r.Context())
	if err != nil {
		return err
	}
	albums, err := c.Albums(r.Context())
	if err != nil {
		return err
	}
	out := make([]albumView, 0, len(albums))
	for _, a := range albums {
		out = append(out, albumView{a.ID, a.Title, a.Count})
	}
	return ok(w, out)
}

func (s *Server) links(w http.ResponseWriter, r *http.Request) error {
	out, err := s.linkViews(r)
	if err != nil {
		return err
	}
	return ok(w, out)
}

type albumChoice struct {
	ID     string `json:"id"`     // an album that exists
	Create string `json:"create"` // or the name of one to create
}

func (a *albumChoice) valid() bool {
	a.Create = strings.TrimSpace(a.Create)
	return (a.ID == "") != (a.Create == "") && utf8.RuneCountInString(a.Create) <= 200
}

// googleLink accepts only addresses of Google Photos, because the app offers
// this link to the owner to open.
func googleLink(raw string) (string, bool) {
	if raw = strings.TrimSpace(raw); raw == "" {
		return "", true
	}
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || (u.Host != "photos.google.com" && u.Host != "photos.app.goo.gl") {
		return "", false
	}
	return u.String(), true
}

func (s *Server) createLink(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		Immich albumChoice `json:"immich"`
		Google struct {
			albumChoice
			// Existing names an album that Twofold did not create.
			Existing string `json:"existing"`
			URL      string `json:"url"`
		} `json:"google"`
		Backfill bool `json:"backfill"`
	}
	if err := readJSON(w, r, &in); err != nil {
		return err
	}
	ctx := r.Context()
	in.Google.Existing = strings.TrimSpace(in.Google.Existing)
	handoff := in.Google.Existing != ""
	if !in.Immich.valid() || !handoff && !in.Google.valid() ||
		handoff && (in.Google.ID+in.Google.Create != "" || utf8.RuneCountInString(in.Google.Existing) > 200) {
		return fail(http.StatusBadRequest, "bad_request", "Choose one album on each side")
	}
	link := store.Link{Backfill: in.Backfill, AutoSync: true, CreatedAt: time.Now()}
	im, err := s.Accounts.Immich(ctx)
	if err != nil {
		return err
	}
	// Check what exists before creating anything, so a failure leaves nothing behind.
	if in.Immich.ID != "" {
		a, err := im.Album(ctx, in.Immich.ID)
		if err != nil {
			return err
		}
		link.ImmichID, link.ImmichName = a.ID, a.Name
		if a.CoverID != nil {
			link.CoverID = *a.CoverID
		}
	}

	created := ""
	if handoff {
		link.GoogleMode, link.GoogleName = store.Handoff, in.Google.Existing
		link.GoogleID = "handoff:" + strings.ToLower(in.Google.Existing)
		var valid bool
		if link.GoogleURL, valid = googleLink(in.Google.URL); !valid {
			return fail(http.StatusBadRequest, "bad_url", "Paste a link that starts with https://photos.google.com or https://photos.app.goo.gl")
		}
	} else {
		gp, err := s.Accounts.Google(ctx)
		if err != nil {
			return err
		}
		link.GoogleMode = store.Auto
		if in.Google.ID != "" {
			a, err := gp.Album(ctx, in.Google.ID)
			if err != nil {
				return err
			}
			link.GoogleID, link.GoogleName, link.GoogleURL = a.ID, a.Title, a.URL
		} else {
			a, err := gp.CreateAlbum(ctx, in.Google.Create)
			if err != nil {
				return err
			}
			created = in.Google.Create
			link.GoogleID, link.GoogleName, link.GoogleURL = a.ID, in.Google.Create, a.URL
		}
	}
	if in.Immich.Create != "" {
		a, err := im.CreateAlbum(ctx, in.Immich.Create)
		if err != nil {
			if created != "" {
				var ce *cloud.Error
				if errors.As(err, &ce) {
					return &cloud.Error{Kind: ce.Kind, Cause: err, Message: fmt.Sprintf("%s. The Google album “%s” was already created: pick it from the list when you try again", ce.Message, created)}
				}
			}
			return err
		}
		link.ImmichID, link.ImmichName = a.ID, in.Immich.Create
	}
	id, err := s.Store.AddLink(ctx, link)
	if err != nil {
		return err
	}
	s.Engine.Sync(id)
	l, err := s.Store.Link(ctx, id)
	if err != nil {
		return err
	}
	writeJSON(w, http.StatusCreated, s.viewLink(l))
	return nil
}

func (s *Server) updateLink(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var in struct {
		AutoSync *bool `json:"auto_sync"`
	}
	if err := readJSON(w, r, &in); err != nil {
		return err
	}
	if in.AutoSync != nil {
		if err := s.Store.SetAutoSync(r.Context(), id, *in.AutoSync); err != nil {
			return err
		}
	}
	return ok(w, nil)
}

func (s *Server) deleteLink(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	if err := s.Store.DeleteLink(r.Context(), id); err != nil {
		return err
	}
	s.Engine.Tidy(r.Context())
	return ok(w, nil)
}

func (s *Server) syncLink(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	if _, err := s.Store.Link(r.Context(), id); err != nil {
		return err
	}
	if !s.Engine.Sync(id) {
		return fail(http.StatusTooManyRequests, "busy", "Too many syncs are waiting already")
	}
	w.WriteHeader(http.StatusAccepted)
	return nil
}

func (s *Server) cover(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	l, err := s.Store.Link(r.Context(), id)
	if err != nil {
		return err
	}
	return s.thumbnail(w, r, l.CoverID, "preview")
}

func (s *Server) itemThumbnail(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	it, err := s.Store.Item(r.Context(), id)
	if err != nil {
		return err
	}
	return s.thumbnail(w, r, it.ImmichAsset, "thumbnail")
}

func (s *Server) thumbnail(w http.ResponseWriter, r *http.Request, asset, size string) error {
	if asset == "" {
		return store.ErrNotFound
	}
	c, err := s.Accounts.Immich(r.Context())
	if err != nil {
		return err
	}
	body, ct, err := c.Thumbnail(r.Context(), asset, size)
	if err != nil {
		return store.ErrNotFound // still being generated, or deleted: the app draws a stand-in
	}
	defer body.Close()
	switch ct, _, _ = strings.Cut(ct, ";"); ct {
	case "image/jpeg", "image/webp", "image/png":
	default:
		return store.ErrNotFound
	}
	w.Header().Set("Content-Type", ct)
	w.Header().Set("Cache-Control", "private, max-age=86400")
	_, err = io.Copy(w, body)
	_ = err // the headers are out, so there is nobody left to tell
	return nil
}

type deliveryView struct {
	State   string     `json:"state"`
	Error   string     `json:"error"`
	RetryAt *time.Time `json:"retry_at"`
}

type itemView struct {
	ID        int64        `json:"id"`
	LinkID    int64        `json:"link_id"`
	Name      string       `json:"name"`
	MIME      string       `json:"mime"`
	Source    string       `json:"source"`
	Thumb     bool         `json:"thumb"`
	CreatedAt time.Time    `json:"created_at"`
	Immich    deliveryView `json:"immich"`
	Google    deliveryView `json:"google"`
}

func viewItems(items []store.Item) []itemView {
	del := func(d store.Delivery) deliveryView {
		v := deliveryView{State: d.State, Error: d.Error}
		if d.State == store.Pending && !d.NextAt.IsZero() {
			v.RetryAt = &d.NextAt
		}
		return v
	}
	out := make([]itemView, 0, len(items))
	for _, it := range items {
		out = append(out, itemView{
			ID: it.ID, LinkID: it.LinkID, Name: it.Name, MIME: it.MIME, Source: it.Source, Thumb: it.ImmichAsset != "", CreatedAt: it.CreatedAt,
			Immich: del(it.Immich), Google: del(it.Google),
		})
	}
	return out
}

func (s *Server) activity(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	before, _ := strconv.ParseInt(q.Get("before"), 10, 64)
	state := q.Get("state")
	switch state {
	case "", store.Pending, store.Failed, store.Manual:
	default:
		return fail(http.StatusBadRequest, "bad_request", "Unknown filter")
	}
	items, err := s.Store.Activity(r.Context(), max(before, 0), state, 50)
	if err != nil {
		return err
	}
	return ok(w, viewItems(items))
}

func (s *Server) waiting(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	items, err := s.Store.Waiting(r.Context(), id, 50)
	if err != nil {
		return err
	}
	return ok(w, viewItems(items))
}

func (s *Server) handedOver(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var in struct {
		Items []int64 `json:"items"`
	}
	if err := readJSON(w, r, &in); err != nil {
		return err
	}
	if err := s.Store.HandedOver(r.Context(), id, in.Items, time.Now()); err != nil {
		return err
	}
	return ok(w, nil)
}

func (s *Server) itemFile(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	it, err := s.Store.Item(r.Context(), id)
	if err != nil {
		return err
	}
	f, size, err := s.Engine.OpenItem(r.Context(), it)
	if err != nil {
		return err
	}
	defer f.Close()
	h := w.Header()
	h.Set("Content-Type", "application/octet-stream")
	h.Set("Content-Length", strconv.FormatInt(size, 10))
	h.Set("Content-Disposition", "attachment")
	_, _ = io.Copy(w, f)
	return nil
}

func (s *Server) retryItem(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	return s.retry(w, r, id)
}

func (s *Server) retryAll(w http.ResponseWriter, r *http.Request) error { return s.retry(w, r, 0) }

func (s *Server) retry(w http.ResponseWriter, r *http.Request, id int64) error {
	if err := s.Store.Retry(r.Context(), id, time.Now()); err != nil {
		return err
	}
	s.Engine.Wake()
	return ok(w, nil)
}

func (s *Server) dismissItem(w http.ResponseWriter, r *http.Request) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	if err := s.Store.Dismiss(r.Context(), id, time.Now()); err != nil {
		return err
	}
	s.Engine.Tidy(r.Context())
	return ok(w, nil)
}

// upload takes one file as the raw request body and queues it for the pairs
// named in the query.
func (s *Server) upload(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	name := media.CleanName(q.Get("name"))
	if media.Type(name) == "" {
		return fail(http.StatusUnsupportedMediaType, "unsupported", "Only photos and videos can be shared")
	}
	var links []int64
	for _, raw := range strings.Split(q.Get("links"), ",") {
		id, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || len(links) >= 50 {
			return fail(http.StatusBadRequest, "bad_request", "Choose at least one pair")
		}
		if _, err := s.Store.Link(r.Context(), id); err != nil {
			return err
		}
		links = append(links, id)
	}
	taken := time.Now()
	if ms, err := strconv.ParseInt(q.Get("taken"), 10, 64); err == nil && ms > 0 && time.UnixMilli(ms).Before(taken) {
		taken = time.UnixMilli(ms)
	}
	if r.ContentLength > s.Config.MaxUploadBytes {
		return &http.MaxBytesError{Limit: s.Config.MaxUploadBytes}
	}
	var disk syscall.Statfs_t
	if err := syscall.Statfs(s.Engine.IncomingDir(), &disk); err == nil {
		free := int64(disk.Bavail) * int64(disk.Bsize) // #nosec G115 -- far below the limit on real disks
		if free-max(r.ContentLength, 0) < diskReserve {
			return fail(http.StatusInsufficientStorage, "disk_full", "The Twofold server is out of disk space")
		}
	}
	body := deadlineReader{http.MaxBytesReader(w, r.Body, s.Config.MaxUploadBytes), http.NewResponseController(w)}
	in, err := s.Engine.Receive(body)
	if err != nil {
		return err
	}
	if in.Size == 0 {
		in.Discard()
		return fail(http.StatusBadRequest, "empty", "The file is empty")
	}
	items, err := s.Engine.Queue(r.Context(), in, name, taken, links)
	if err != nil {
		in.Discard()
		return err
	}
	writeJSON(w, http.StatusAccepted, viewItems(items))
	return nil
}

func (s *Server) updateSettings(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		Minutes int `json:"sync_minutes"`
	}
	if err := readJSON(w, r, &in); err != nil {
		return err
	}
	if in.Minutes < 5 || in.Minutes > 1440 {
		return fail(http.StatusBadRequest, "bad_request", "Choose between 5 minutes and 24 hours")
	}
	if err := s.Engine.SetInterval(r.Context(), time.Duration(in.Minutes)*time.Minute); err != nil {
		return err
	}
	return ok(w, nil)
}

func (s *Server) checkUpdates(w http.ResponseWriter, r *http.Request) error {
	latest, err := s.Updates.Check(r.Context())
	if err != nil {
		return err
	}
	return ok(w, latest)
}
