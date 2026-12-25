// Package config reads and validates the server configuration from the environment.
package config

import (
	"errors"
	"fmt"
	"net"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/auth"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/gphotos"
)

// Config is the validated server configuration.
type Config struct {
	Listen         string
	PublicURL      *url.URL
	Username       string
	PasswordHash   auth.Hash
	DataDir        string
	KeyFile        string
	WebDir         string
	TrustedProxies []netip.Prefix
	MaxUploadBytes int64
	Google         gphotos.Endpoints
}

// Secure reports whether the public address is served over TLS.
func (c *Config) Secure() bool { return c.PublicURL.Scheme == "https" }

// Load builds a Config from getenv, reporting every problem at once.
func Load(getenv func(string) string) (*Config, error) {
	var errs []error
	get := func(key, def string) string {
		if v := strings.TrimSpace(getenv(key)); v != "" {
			return v
		}
		return def
	}

	c := &Config{
		Listen:         get("TWOFOLD_LISTEN", ":8080"),
		DataDir:        get("TWOFOLD_DATA_DIR", "/data"),
		WebDir:         get("TWOFOLD_WEB_DIR", ""),
		Username:       get("TWOFOLD_USERNAME", ""),
		MaxUploadBytes: 20 << 30,
		Google:         gphotos.DefaultEndpoints(),
	}
	c.KeyFile = get("TWOFOLD_KEY_FILE", filepath.Join(c.DataDir, "master.key"))

	if c.Username == "" {
		errs = append(errs, errors.New("TWOFOLD_USERNAME is required"))
	}

	if raw := get("TWOFOLD_PASSWORD_HASH", ""); raw == "" {
		errs = append(errs, errors.New("TWOFOLD_PASSWORD_HASH is required; create one with `just hash-password`"))
	} else if h, err := auth.ParseHash(raw); err != nil {
		errs = append(errs, fmt.Errorf("TWOFOLD_PASSWORD_HASH: %w", err))
	} else {
		c.PasswordHash = h
	}

	if u, err := parsePublicURL(get("TWOFOLD_PUBLIC_URL", "")); err != nil {
		errs = append(errs, err)
	} else {
		c.PublicURL = u
	}

	for _, p := range strings.Split(get("TWOFOLD_TRUSTED_PROXIES", ""), ",") {
		if p = strings.TrimSpace(p); p == "" {
			continue
		}
		prefix, err := netip.ParsePrefix(p)
		if err != nil {
			errs = append(errs, fmt.Errorf("TWOFOLD_TRUSTED_PROXIES: %q is not a CIDR range", p))
			continue
		}
		c.TrustedProxies = append(c.TrustedProxies, prefix)
	}

	if raw := get("TWOFOLD_MAX_UPLOAD_MB", ""); raw != "" {
		mb, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || mb < 1 || mb > 1<<20 {
			errs = append(errs, errors.New("TWOFOLD_MAX_UPLOAD_MB must be a whole number of megabytes"))
		} else {
			c.MaxUploadBytes = mb << 20
		}
	}

	// Points the Google client at a stand-in server. Tokens would be sent
	// there, so it is limited to loopback addresses and is for tests only.
	if raw := get("TWOFOLD_DEV_GOOGLE_BASE", ""); raw != "" {
		u, err := url.Parse(raw)
		if err != nil || !isLoopback(u.Hostname()) {
			errs = append(errs, errors.New("TWOFOLD_DEV_GOOGLE_BASE must be a loopback address"))
		} else {
			c.Google = gphotos.EndpointsAt(strings.TrimRight(raw, "/"))
		}
	}

	if len(errs) > 0 {
		return nil, errors.Join(errs...)
	}
	return c, nil
}

// FromEnv loads the configuration from the process environment.
func FromEnv() (*Config, error) { return Load(os.Getenv) }

func parsePublicURL(raw string) (*url.URL, error) {
	if raw == "" {
		return nil, errors.New("TWOFOLD_PUBLIC_URL is required, e.g. https://photos-sync.example.com")
	}
	u, err := url.Parse(strings.TrimRight(raw, "/"))
	if err != nil || u.Host == "" || u.User != nil || (u.Scheme != "https" && u.Scheme != "http") {
		return nil, errors.New("TWOFOLD_PUBLIC_URL must look like https://photos-sync.example.com")
	}
	if u.Path != "" || u.RawQuery != "" || u.Fragment != "" {
		return nil, errors.New("TWOFOLD_PUBLIC_URL must not contain a path: serve Twofold on its own hostname")
	}
	if u.Scheme == "http" && !isLoopback(u.Hostname()) {
		return nil, errors.New("TWOFOLD_PUBLIC_URL must use https unless it is localhost: the login password would cross the network unencrypted")
	}
	return u, nil
}

func isLoopback(host string) bool {
	if host == "localhost" {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}
