package gphotos

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"time"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/cloud"
)

const (
	// MaxBatch is how many items one BatchCreate call may hold.
	MaxBatch = 50
	// Files over this size go up in chunks, so a dropped connection does not
	// restart the whole transfer.
	resumableOver = 32 << 20
	chunkSize     = 16 << 20
)

// Client talks to Google Photos for one account.
type Client struct {
	http      *http.Client
	endpoints Endpoints
	app       App
	refresh   string
	tok       tokens
	backoff   time.Duration
}

// NewHTTPClient returns the transport for Google calls.
func NewHTTPClient() *http.Client {
	t := http.DefaultTransport.(*http.Transport).Clone()
	t.ResponseHeaderTimeout = 5 * time.Minute
	return &http.Client{Transport: t}
}

// New returns a client that signs in with a refresh token.
func New(hc *http.Client, e Endpoints, app App, refreshToken string) *Client {
	return &Client{http: hc, endpoints: e, app: app, refresh: refreshToken, backoff: 500 * time.Millisecond}
}

func (c *Client) do(ctx context.Context, method, target string, header http.Header, body io.Reader, length int64) (*http.Response, error) {
	tok, err := c.token(ctx)
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, method, target, body)
	if err != nil {
		return nil, err
	}
	for k, v := range header {
		req.Header[k] = v
	}
	req.Header.Set("Authorization", "Bearer "+tok)
	req.ContentLength = length
	res, err := c.http.Do(req)
	if err != nil {
		return nil, cloud.Unreachable(service, err)
	}
	if res.StatusCode == http.StatusUnauthorized {
		c.forgetToken()
		_ = res.Body.Close()
		// The next attempt asks for a fresh token. If access was really
		// withdrawn, that request reports it.
		return nil, &cloud.Error{Kind: cloud.Transient, Message: "Google Photos asked to sign in again"}
	}
	if res.StatusCode >= 300 {
		return nil, cloud.FromResponse(service, res)
	}
	return res, nil
}

func (c *Client) call(ctx context.Context, method, path string, in, out any) error {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	header := http.Header{}
	var body io.Reader
	var length int64
	if in != nil {
		b, err := json.Marshal(in)
		if err != nil {
			return err
		}
		body, length = bytes.NewReader(b), int64(len(b))
		header.Set("Content-Type", "application/json")
	}
	res, err := c.do(ctx, method, c.endpoints.API+path, header, body, length)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if err := json.NewDecoder(res.Body).Decode(out); err != nil {
		return &cloud.Error{Kind: cloud.Transient, Message: "Google Photos gave an unexpected answer", Cause: err}
	}
	return nil
}

// Album is an album that this app created.
type Album struct {
	ID    string `json:"id"`
	Title string `json:"title"`
	URL   string `json:"productUrl"`
	Count int    `json:"mediaItemsCount,string"`
}

// Albums lists the albums this app created.
func (c *Client) Albums(ctx context.Context) ([]Album, error) {
	out := []Album{}
	page := ""
	for {
		q := url.Values{"pageSize": {"50"}, "excludeNonAppCreatedData": {"true"}}
		if page != "" {
			q.Set("pageToken", page)
		}
		var r struct {
			Albums []Album `json:"albums"`
			Next   string  `json:"nextPageToken"`
		}
		if err := c.call(ctx, http.MethodGet, "/v1/albums?"+q.Encode(), nil, &r); err != nil {
			return nil, err
		}
		out = append(out, r.Albums...)
		if r.Next == "" || r.Next == page {
			return out, nil
		}
		page = r.Next
	}
}

// Album fetches one album.
func (c *Client) Album(ctx context.Context, id string) (Album, error) {
	var a Album
	err := c.call(ctx, http.MethodGet, "/v1/albums/"+url.PathEscape(id), nil, &a)
	return a, err
}

// CreateAlbum makes an empty album.
func (c *Client) CreateAlbum(ctx context.Context, title string) (Album, error) {
	var a Album
	err := c.call(ctx, http.MethodPost, "/v1/albums", map[string]any{"album": map[string]string{"title": title}}, &a)
	return a, err
}

// UploadBytes sends a file and returns a token for BatchCreate. The token is
// valid for one day.
func (c *Client) UploadBytes(ctx context.Context, mime string, size int64, file io.ReaderAt) (string, error) {
	if size > resumableOver {
		return c.uploadResumable(ctx, mime, size, file)
	}
	h := http.Header{}
	h.Set("Content-Type", "application/octet-stream")
	h.Set("X-Goog-Upload-Content-Type", mime)
	h.Set("X-Goog-Upload-Protocol", "raw")
	res, err := c.do(ctx, http.MethodPost, c.endpoints.API+"/v1/uploads", h, io.NewSectionReader(file, 0, size), size)
	if err != nil {
		return "", err
	}
	return readToken(res)
}

func readToken(res *http.Response) (string, error) {
	defer res.Body.Close()
	b, err := io.ReadAll(io.LimitReader(res.Body, 16<<10))
	if err != nil {
		return "", cloud.Unreachable(service, err)
	}
	if len(b) == 0 {
		return "", &cloud.Error{Kind: cloud.Transient, Message: "Google Photos did not confirm the upload"}
	}
	return string(b), nil
}

func (c *Client) uploadResumable(ctx context.Context, mime string, size int64, file io.ReaderAt) (string, error) {
	h := http.Header{}
	h.Set("X-Goog-Upload-Command", "start")
	h.Set("X-Goog-Upload-Content-Type", mime)
	h.Set("X-Goog-Upload-Protocol", "resumable")
	h.Set("X-Goog-Upload-Raw-Size", strconv.FormatInt(size, 10))
	res, err := c.do(ctx, http.MethodPost, c.endpoints.API+"/v1/uploads", h, nil, 0)
	if err != nil {
		return "", err
	}
	_ = res.Body.Close()
	session := res.Header.Get("X-Goog-Upload-URL")
	if session == "" {
		return "", &cloud.Error{Kind: cloud.Transient, Message: "Google Photos did not start the upload"}
	}
	chunk := int64(chunkSize)
	if g, err := strconv.ParseInt(res.Header.Get("X-Goog-Upload-Chunk-Granularity"), 10, 64); err == nil && g > 0 && chunk%g != 0 {
		chunk = (chunk/g + 1) * g
	}

	var offset int64
	for failures := 0; ; {
		n := min(chunk, size-offset)
		h := http.Header{}
		h.Set("X-Goog-Upload-Command", "upload")
		if offset+n == size {
			h.Set("X-Goog-Upload-Command", "upload, finalize")
		}
		h.Set("X-Goog-Upload-Offset", strconv.FormatInt(offset, 10))
		res, err := c.do(ctx, http.MethodPost, session, h, io.NewSectionReader(file, offset, n), n)
		if err == nil {
			if offset+n == size {
				return readToken(res)
			}
			_ = res.Body.Close()
			offset += n
			failures = 0
			continue
		}
		if cloud.KindOf(err) != cloud.Transient || failures >= 5 || ctx.Err() != nil {
			return "", err
		}
		failures++
		select {
		case <-ctx.Done():
			return "", ctx.Err()
		case <-time.After(c.backoff << failures):
		}
		got, qerr := c.received(ctx, session)
		if qerr != nil {
			if cloud.KindOf(qerr) != cloud.Transient {
				return "", qerr
			}
			continue
		}
		if got < 0 || got > size {
			return "", err // the session is gone: start over on the next attempt
		}
		offset = got
	}
}

// received asks how many bytes of an upload arrived, or -1 if it was ended.
func (c *Client) received(ctx context.Context, session string) (int64, error) {
	h := http.Header{}
	h.Set("X-Goog-Upload-Command", "query")
	res, err := c.do(ctx, http.MethodPost, session, h, nil, 0)
	if err != nil {
		return 0, err
	}
	_ = res.Body.Close()
	if s := res.Header.Get("X-Goog-Upload-Status"); s != "" && s != "active" {
		return -1, nil
	}
	return strconv.ParseInt(res.Header.Get("X-Goog-Upload-Size-Received"), 10, 64)
}

// NewItem is an uploaded file to turn into a photo.
type NewItem struct{ Token, Name string }

// Created is the outcome for one NewItem.
type Created struct {
	ID  string
	Err error
}

// BatchCreate turns uploads into photos inside an album. Google asks that
// calls for one account never run in parallel.
func (c *Client) BatchCreate(ctx context.Context, albumID string, items []NewItem) ([]Created, error) {
	type simple struct {
		UploadToken string `json:"uploadToken"`
		FileName    string `json:"fileName"`
	}
	type item struct {
		Simple simple `json:"simpleMediaItem"`
	}
	in := struct {
		AlbumID string `json:"albumId"`
		Items   []item `json:"newMediaItems"`
	}{AlbumID: albumID}
	for _, it := range items {
		in.Items = append(in.Items, item{simple{it.Token, it.Name}})
	}
	var out struct {
		Results []struct {
			Status struct {
				Code    int    `json:"code"`
				Message string `json:"message"`
			} `json:"status"`
			MediaItem *struct {
				ID string `json:"id"`
			} `json:"mediaItem"`
		} `json:"newMediaItemResults"`
	}
	if err := c.call(ctx, http.MethodPost, "/v1/mediaItems:batchCreate", in, &out); err != nil {
		return nil, err
	}
	if len(out.Results) != len(items) {
		return nil, &cloud.Error{Kind: cloud.Transient, Message: "Google Photos gave an unexpected answer"}
	}
	res := make([]Created, len(items))
	for i, r := range out.Results {
		if r.MediaItem != nil && r.MediaItem.ID != "" {
			res[i].ID = r.MediaItem.ID
			continue
		}
		e := &cloud.Error{Kind: cloud.Transient, Message: "Google Photos could not save the photo", Cause: fmt.Errorf("code %d: %s", r.Status.Code, r.Status.Message)}
		switch r.Status.Code { // google.rpc.Code
		case 3, 9, 11: // INVALID_ARGUMENT, FAILED_PRECONDITION, OUT_OF_RANGE
			e.Kind = cloud.Permanent
			e.Message = "Google Photos rejected the file (" + r.Status.Message + ")"
		case 8: // RESOURCE_EXHAUSTED: quota or full storage
			e.Kind, e.RetryAfter = cloud.Throttled, 10*time.Minute
			e.Message = "Google Photos is out of quota or storage"
		}
		res[i].Err = e
	}
	return res, nil
}
