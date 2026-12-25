package config

import (
	"strings"
	"testing"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/auth"
)

func TestLoad(t *testing.T) {
	h, _ := auth.NewHash("correct horse battery")
	base := map[string]string{"TWOFOLD_PUBLIC_URL": "https://p.example.com/", "TWOFOLD_USERNAME": "n", "TWOFOLD_PASSWORD_HASH": h.String()}
	load := func(k, v string) (*Config, error) {
		return Load(func(key string) string {
			if key == k {
				return v
			}
			return base[key]
		})
	}
	c, err := load("", "")
	if err != nil || !c.Secure() || c.PublicURL.String() != "https://p.example.com" {
		t.Fatal(c, err)
	}
	for k, bad := range map[string][]string{
		"TWOFOLD_PUBLIC_URL":      {"", "http://p.example.com", "https://p.example.com/sub", "ftp://x"},
		"TWOFOLD_USERNAME":        {""},
		"TWOFOLD_PASSWORD_HASH":   {"", "my plain password"},
		"TWOFOLD_TRUSTED_PROXIES": {"10.0.0.1"},
		"TWOFOLD_DEV_GOOGLE_BASE": {"https://google.evil.example"},
		"TWOFOLD_MAX_UPLOAD_MB":   {"0", "x"},
	} {
		for _, v := range bad {
			if _, err := load(k, v); err == nil || !strings.Contains(err.Error(), k) {
				t.Errorf("%s=%q: %v", k, v, err)
			}
			if v != "" && err != nil && strings.Contains(err.Error(), "my plain password") {
				t.Error("the error repeats the password")
			}
		}
	}
	if _, err := load("TWOFOLD_PUBLIC_URL", "http://localhost:8080"); err != nil {
		t.Error(err)
	}
}
