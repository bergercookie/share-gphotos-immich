// Package immich is a client for the parts of the Immich API Twofold needs.
// It speaks to servers from v1.133 up to v4.
package immich

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"net/textproto"
	"net/url"
	"strings"
	"sync/atomic"
	"time"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/cloud"
)

const service = "Immich"

// Permissions lists what the API key must be allowed to do.
var Permissions = []string{
	"user.read", "album.read", "album.create", "albumAsset.create",
	"asset.read", "asset.view", "asset.upload", "asset.download",
}

// Client talks to one Immich server.
type Client struct {
	base  string
	key   string
	major atomic.Int32
	http  *http.Client
}

// NewHTTPClient returns the transport for Immich calls. It does not follow
// redirects, because Go would forward the x-api-key header to the new host.
func NewHTTPClient() *http.Client {
	t := http.DefaultTransport.(*http.Transport).Clone()
	t.ResponseHeaderTimeout = 5 * time.Minute // Immich hashes an upload before it answers
	return &http.Client{
		Transport:     t,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
}

// NormalizeURL cleans up a server address typed by a person.
func NormalizeURL(raw string) (string, error) {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" || u.User != nil {
		return "", &cloud.Error{Kind: cloud.Permanent, Message: "Enter the full address, starting with https://"}
	}
	u.RawQuery, u.Fragment = "", ""
	u.Path = strings.TrimSuffix(strings.TrimRight(u.Path, "/"), "/api")
	return strings.TrimRight(u.String(), "/"), nil
}

// New returns a client. The major server version selects the request format;
// see ServerMajor.
func New(hc *http.Client, base, key string, major int) *Client {
	c := &Client{base: base, key: key, http: hc}
	c.major.Store(int32(major)) // #nosec G115 -- a version number
	return c
}

func (c *Client) request(ctx context.Context, method, path string, body io.Reader) (*http.Request, error) {
	req, err := http.NewRequestWithContext(ctx, method, c.base+"/api"+path, body)
	if err != nil {
		return nil, err
	}
	req.Header.Set("x-api-key", c.key)
	req.Header.Set("Accept", "application/json")
	return req, nil
}

func (c *Client) call(ctx context.Context, method, path string, in, out any) error {
	ctx, cancel := context.WithTimeout(ctx, time.Minute)
	defer cancel()
	var body io.Reader
	if in != nil {
		b, err := json.Marshal(in)
		if err != nil {
			return err
		}
		body = bytes.NewReader(b)
	}
	req, err := c.request(ctx, method, path, body)
	if err != nil {
		return err
	}
	if in != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	res, err := c.http.Do(req)
	if err != nil {
		return cloud.Unreachable(service, err)
	}
	if res.StatusCode >= 300 {
		return cloud.FromResponse(service, res)
	}
	defer res.Body.Close()
	if err := json.NewDecoder(res.Body).Decode(out); err != nil {
		return &cloud.Error{Kind: cloud.Transient, Message: "This address did not answer like an Immich server", Cause: err}
	}
	return nil
}

// ServerMajor asks the server for its major version.
func (c *Client) ServerMajor(ctx context.Context) (int, error) {
	var v struct {
		Major *int `json:"major"`
	}
	if err := c.call(ctx, http.MethodGet, "/server/version", nil, &v); err != nil {
		return 0, err
	}
	if v.Major == nil {
		return 0, &cloud.Error{Kind: cloud.Permanent, Message: "This address did not answer like an Immich server"}
	}
	c.major.Store(int32(*v.Major)) // #nosec G115 -- a version number
	return *v.Major, nil
}

// User is the account behind the API key.
type User struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Email string `json:"email"`
}

// Me returns the account behind the API key.
func (c *Client) Me(ctx context.Context) (User, error) {
	var u User
	err := c.call(ctx, http.MethodGet, "/users/me", nil, &u)
	return u, err
}

// MissingPermissions returns the permissions the API key lacks.
func (c *Client) MissingPermissions(ctx context.Context) ([]string, error) {
	var k struct {
		Permissions []string `json:"permissions"`
	}
	if err := c.call(ctx, http.MethodGet, "/api-keys/me", nil, &k); err != nil {
		if kind := cloud.KindOf(err); kind == cloud.Missing || kind == cloud.Permanent {
			return nil, nil // older servers cannot tell; a missing right shows up on use
		}
		return nil, err
	}
	have := map[string]bool{}
	for _, p := range k.Permissions {
		have[p] = true
	}
	var missing []string
	for _, p := range Permissions {
		if !have["all"] && !have[p] {
			missing = append(missing, p)
		}
	}
	return missing, nil
}

// Album is an Immich album.
type Album struct {
	ID      string  `json:"id"`
	Name    string  `json:"albumName"`
	Count   int     `json:"assetCount"`
	CoverID *string `json:"albumThumbnailAssetId"`
}

// Albums lists every album the account can see.
func (c *Client) Albums(ctx context.Context) ([]Album, error) {
	var out []Album
	if err := c.call(ctx, http.MethodGet, "/albums", nil, &out); err != nil {
		return nil, err
	}
	return out, nil
}

// Album fetches one album.
func (c *Client) Album(ctx context.Context, id string) (Album, error) {
	var a Album
	err := c.call(ctx, http.MethodGet, "/albums/"+url.PathEscape(id), nil, &a)
	return a, err
}

// CreateAlbum makes an empty album.
func (c *Client) CreateAlbum(ctx context.Context, name string) (Album, error) {
	var a Album
	err := c.call(ctx, http.MethodPost, "/albums", map[string]string{"albumName": name}, &a)
	return a, err
}

// Asset is a photo or video in Immich.
type Asset struct {
	ID       string    `json:"id"`
	Type     string    `json:"type"`
	Checksum string    `json:"checksum"` // base64 SHA-1
	Name     string    `json:"originalFileName"`
	Taken    time.Time `json:"fileCreatedAt"`
	Trashed  bool      `json:"isTrashed"`
}

// SHA1 returns the checksum in hexadecimal, or "" when it is unusable.
func (a Asset) SHA1() string {
	b, err := base64.StdEncoding.DecodeString(a.Checksum)
	if err != nil || len(b) != 20 {
		return ""
	}
	return hex.EncodeToString(b)
}

// AlbumAssets calls yield for each page of an album's photos and videos.
func (c *Client) AlbumAssets(ctx context.Context, albumID string, yield func([]Asset) error) error {
	const pageSize = 500
	modern := c.major.Load() >= 4
	page := 1
	cursor := ""
	for {
		q := map[string]any{"size": pageSize}
		if modern {
			q["filter"] = map[string]any{"albumIds": map[string]any{"any": []string{albumID}}}
			if cursor != "" {
				q["cursor"] = cursor
			}
		} else {
			q["albumIds"] = []string{albumID}
			q["page"] = page
		}
		var r struct {
			Assets struct {
				Items      []Asset `json:"items"`
				NextPage   *string `json:"nextPage"`
				NextCursor *string `json:"nextCursor"`
			} `json:"assets"`
		}
		if err := c.call(ctx, http.MethodPost, "/search/metadata", q, &r); err != nil {
			return err
		}
		if err := yield(r.Assets.Items); err != nil {
			return err
		}
		next := r.Assets.NextPage
		if modern {
			next = r.Assets.NextCursor
		}
		if next == nil || *next == "" || len(r.Assets.Items) == 0 || *next == cursor {
			return nil
		}
		cursor = *next
		page++
	}
}

// Upload is a file to store in Immich.
type Upload struct {
	Name  string
	MIME  string
	SHA1  string // hexadecimal
	Size  int64
	Taken time.Time
	Body  io.Reader
}

// Upload stores a file and returns its asset ID. Immich recognises files it
// already has, so uploading twice is harmless.
func (c *Client) Upload(ctx context.Context, u Upload) (string, error) {
	pr, pw := io.Pipe()
	defer pr.Close()
	form := multipart.NewWriter(pw)
	go func() { pw.CloseWithError(writeForm(form, u, int(c.major.Load()))) }()

	req, err := c.request(ctx, http.MethodPost, "/assets", pr)
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", form.FormDataContentType())
	req.Header.Set("x-immich-checksum", u.SHA1)
	res, err := c.http.Do(req)
	if err != nil {
		return "", cloud.Unreachable(service, err)
	}
	if res.StatusCode >= 300 {
		return "", cloud.FromResponse(service, res)
	}
	defer res.Body.Close()
	var out struct {
		ID string `json:"id"`
	}
	if err := json.NewDecoder(res.Body).Decode(&out); err != nil || out.ID == "" {
		return "", &cloud.Error{Kind: cloud.Transient, Message: "Immich gave an unexpected answer to an upload", Cause: err}
	}
	return out.ID, nil
}

func writeForm(form *multipart.Writer, u Upload, major int) error {
	when := u.Taken.UTC().Format("2006-01-02T15:04:05.000Z")
	// Immich reads the fields while the file streams in, so they come first.
	fields := [][2]string{{"fileCreatedAt", when}, {"fileModifiedAt", when}, {"filename", u.Name}}
	if major < 3 {
		fields = append(fields, [2]string{"deviceAssetId", "twofold-" + u.SHA1}, [2]string{"deviceId", "twofold"}, [2]string{"metadata", "[]"})
	}
	for _, f := range fields {
		if err := form.WriteField(f[0], f[1]); err != nil {
			return err
		}
	}
	h := textproto.MIMEHeader{}
	h.Set("Content-Disposition", multipart.FileContentDisposition("assetData", u.Name))
	h.Set("Content-Type", u.MIME)
	w, err := form.CreatePart(h)
	if err != nil {
		return err
	}
	if n, err := io.Copy(w, u.Body); err != nil {
		return err
	} else if n != u.Size {
		return fmt.Errorf("file is %d bytes, expected %d", n, u.Size)
	}
	return form.Close()
}

// AddToAlbum puts an asset in an album. Adding it twice is not an error.
func (c *Client) AddToAlbum(ctx context.Context, albumID, assetID string) error {
	var out []struct {
		Success bool   `json:"success"`
		Error   string `json:"error"`
	}
	err := c.call(ctx, http.MethodPut, "/albums/"+url.PathEscape(albumID)+"/assets", map[string][]string{"ids": {assetID}}, &out)
	if err != nil {
		return err
	}
	if len(out) != 1 {
		return &cloud.Error{Kind: cloud.Transient, Message: "Immich gave an unexpected answer when adding to the album"}
	}
	if out[0].Success || out[0].Error == "duplicate" {
		return nil
	}
	return &cloud.Error{Kind: cloud.Permanent, Message: "Immich could not add the photo to the album (" + out[0].Error + ")"}
}

// Original streams the untouched original file of an asset.
func (c *Client) Original(ctx context.Context, assetID string) (io.ReadCloser, error) {
	return c.stream(ctx, "/assets/"+url.PathEscape(assetID)+"/original", nil)
}

// Thumbnail streams a preview image and returns its media type.
func (c *Client) Thumbnail(ctx context.Context, assetID, size string) (io.ReadCloser, string, error) {
	var ct string
	b, err := c.stream(ctx, "/assets/"+url.PathEscape(assetID)+"/thumbnail?size="+url.QueryEscape(size), &ct)
	return b, ct, err
}

func (c *Client) stream(ctx context.Context, path string, contentType *string) (io.ReadCloser, error) {
	req, err := c.request(ctx, http.MethodGet, path, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "*/*")
	res, err := c.http.Do(req)
	if err != nil {
		if errors.Is(err, context.Canceled) {
			return nil, err
		}
		return nil, cloud.Unreachable(service, err)
	}
	if res.StatusCode != http.StatusOK {
		return nil, cloud.FromResponse(service, res)
	}
	if contentType != nil {
		*contentType = res.Header.Get("Content-Type")
	}
	return res.Body, nil
}
