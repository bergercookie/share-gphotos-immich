package auth

import (
	"net/netip"
	"strings"
	"testing"
	"time"
)

func TestHashRoundTrip(t *testing.T) {
	h, err := NewHash("correct horse battery")
	if err != nil {
		t.Fatal(err)
	}
	s := h.String()
	if strings.ContainsAny(s, "$ '\"\\#") {
		t.Fatalf("hash %q needs quoting in an env file", s)
	}
	p, err := ParseHash(s)
	if err != nil {
		t.Fatal(err)
	}
	if !p.Matches("correct horse battery") || p.Matches("correct horse batterz") {
		t.Fatal("wrong match result")
	}
}

func TestHashRejects(t *testing.T) {
	if _, err := NewHash("short"); err == nil {
		t.Error("short password accepted")
	}
	for _, s := range []string{"", "hunter2hunter2", "argon2id:m=1,t=1,p=1:AAAA:AAAA", "argon2id:m=65536,t=3,p=2:!!:!!"} {
		if _, err := ParseHash(s); err == nil {
			t.Errorf("ParseHash(%q) accepted", s)
		}
	}
}

func TestChecker(t *testing.T) {
	h, _ := NewHash("correct horse battery")
	c := NewChecker("nikos", h)
	for _, tc := range []struct {
		u, p string
		want bool
	}{{"nikos", "correct horse battery", true}, {"nikos", "x", false}, {"root", "correct horse battery", false}, {"", "", false}} {
		if got := c.Check(tc.u, tc.p); got != tc.want {
			t.Errorf("Check(%q,%q)=%v", tc.u, tc.p, got)
		}
	}
}

func TestLimiter(t *testing.T) {
	now := time.Unix(1_000_000, 0)
	l := NewLimiter(func() time.Time { return now })
	ip := netip.MustParseAddr("203.0.113.7")
	for i := range freeAttempts {
		if _, ok := l.Reserve(ip); !ok {
			t.Fatalf("attempt %d blocked", i)
		}
	}
	wait, ok := l.Reserve(ip)
	if ok || wait != baseLockout {
		t.Fatalf("wait=%v ok=%v", wait, ok)
	}
	if _, ok := l.Reserve(netip.MustParseAddr("203.0.113.8")); !ok {
		t.Fatal("another client was blocked")
	}
	now = now.Add(baseLockout)
	if _, ok := l.Reserve(ip); !ok {
		t.Fatal("still blocked after the lockout")
	}
	if wait, _ := l.Reserve(ip); wait != 2*baseLockout {
		t.Fatalf("lockout did not grow: %v", wait)
	}
	for range 40 {
		now = now.Add(maxLockout)
		l.Reserve(ip)
	}
	if wait, _ := l.Reserve(ip); wait != maxLockout {
		t.Fatalf("lockout not capped: %v", wait)
	}
	l.Succeeded(ip)
	if _, ok := l.Reserve(ip); !ok {
		t.Fatal("blocked after success")
	}
	a, b := netip.MustParseAddr("2001:db8::1"), netip.MustParseAddr("2001:db8::ffff")
	if bucket(a) != bucket(b) {
		t.Fatal("addresses in one /64 are counted apart")
	}
}
