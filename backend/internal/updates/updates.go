// Package updates asks GitHub which releases exist.
package updates

import (
	"context"
	"encoding/json"
	"net/http"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/cloud"
)

// DefaultURL lists the releases of the upstream repository.
const DefaultURL = "https://api.github.com/repos/bergercookie/share-gphotos-immich/releases?per_page=30"

// Release is a published version.
type Release struct {
	Version   string    `json:"version"`
	URL       string    `json:"url"`
	Published time.Time `json:"published_at"`
}

// Latest holds the newest release of each channel. Nil means none exists.
type Latest struct {
	Stable  *Release `json:"stable"`
	Nightly *Release `json:"nightly"`
}

// Checker looks up releases, at most once a minute.
type Checker struct {
	url  string
	http *http.Client

	mu   sync.Mutex
	at   time.Time
	last Latest
}

// New returns a Checker for a releases address.
func New(url string) *Checker {
	return &Checker{url: url, http: &http.Client{Timeout: 15 * time.Second}}
}

var nightlyVersion = regexp.MustCompile(`\d+\.\d+\.\d+-nightly\.\d+`)

// Check returns the newest releases.
func (c *Checker) Check(ctx context.Context) (Latest, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if time.Since(c.at) < time.Minute {
		return c.last, nil
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, c.url, nil)
	if err != nil {
		return Latest{}, err
	}
	req.Header.Set("Accept", "application/vnd.github+json")
	req.Header.Set("User-Agent", "twofold")
	res, err := c.http.Do(req)
	if err != nil {
		return Latest{}, cloud.Unreachable("GitHub", err)
	}
	if res.StatusCode != http.StatusOK {
		return Latest{}, cloud.FromResponse("GitHub", res)
	}
	defer res.Body.Close()
	var rs []struct {
		Tag        string    `json:"tag_name"`
		Name       string    `json:"name"`
		URL        string    `json:"html_url"`
		Published  time.Time `json:"published_at"`
		Draft      bool      `json:"draft"`
		Prerelease bool      `json:"prerelease"`
	}
	if err := json.NewDecoder(res.Body).Decode(&rs); err != nil {
		return Latest{}, &cloud.Error{Kind: cloud.Transient, Message: "GitHub gave an unexpected answer", Cause: err}
	}
	var out Latest
	for _, r := range rs { // newest first
		rel := &Release{Version: strings.TrimPrefix(r.Tag, "v"), URL: r.URL, Published: r.Published}
		switch {
		case r.Draft:
		case r.Tag == "nightly":
			if rel.Version = nightlyVersion.FindString(r.Name); rel.Version != "" && out.Nightly == nil {
				out.Nightly = rel
			}
		case !r.Prerelease && out.Stable == nil:
			out.Stable = rel
		}
	}
	c.last, c.at = out, time.Now()
	return out, nil
}
