package api

import (
	"net/http"
	"net/netip"
	"testing"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/config"
)

func TestClientIP(t *testing.T) {
	s := &Server{Config: &config.Config{TrustedProxies: []netip.Prefix{netip.MustParsePrefix("172.16.0.0/12")}}}
	for _, tc := range []struct{ remote, xff, want string }{
		{"198.51.100.1:1", "", "198.51.100.1"},
		{"198.51.100.1:1", "203.0.113.9", "198.51.100.1"}, // not our proxy: header ignored
		{"172.18.0.2:1", "203.0.113.9", "203.0.113.9"},
		{"172.18.0.2:1", "1.1.1.1, 203.0.113.9", "203.0.113.9"}, // forged first hop
		{"172.18.0.2:1", "junk", "172.18.0.2"},
	} {
		r := &http.Request{RemoteAddr: tc.remote, Header: http.Header{}}
		if tc.xff != "" {
			r.Header.Set("X-Forwarded-For", tc.xff)
		}
		if got := s.clientIP(r).String(); got != tc.want {
			t.Errorf("%+v: %s", tc, got)
		}
	}
}
