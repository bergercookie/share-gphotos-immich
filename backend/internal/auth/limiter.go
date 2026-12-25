package auth

import (
	"net/netip"
	"sync"
	"time"
)

const (
	freeAttempts = 5
	baseLockout  = 30 * time.Second
	maxLockout   = 15 * time.Minute
	forgetAfter  = time.Hour
	maxTracked   = 10_000
)

type attempts struct {
	failures int
	last     time.Time
	until    time.Time
}

// Limiter slows down password guessing per client address.
type Limiter struct {
	mu   sync.Mutex
	seen map[netip.Prefix]*attempts
	now  func() time.Time
}

// NewLimiter returns an empty Limiter.
func NewLimiter(now func() time.Time) *Limiter {
	return &Limiter{seen: map[netip.Prefix]*attempts{}, now: now}
}

func bucket(ip netip.Addr) netip.Prefix {
	ip = ip.Unmap()
	bits := 32
	if ip.Is6() {
		bits = 64 // one household usually holds a whole /64
	}
	p, _ := ip.Prefix(bits)
	return p
}

// Reserve counts an attempt as failed before the password is checked, so
// parallel guesses cannot all slip through. It returns how long to wait when
// the client is locked out.
func (l *Limiter) Reserve(ip netip.Addr) (wait time.Duration, ok bool) {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := l.now()
	key := bucket(ip)
	a := l.seen[key]
	if a != nil && now.Sub(a.last) > forgetAfter {
		a = nil
	}
	if a == nil {
		if len(l.seen) >= maxTracked {
			l.prune(now)
		}
		a = &attempts{}
		l.seen[key] = a
	}
	if now.Before(a.until) {
		return a.until.Sub(now), false
	}
	a.failures++
	a.last = now
	if over := a.failures - freeAttempts; over >= 0 {
		lock := maxLockout
		if over < 5 {
			lock = min(baseLockout<<over, maxLockout)
		}
		a.until = now.Add(lock)
	}
	return 0, true
}

// Succeeded clears the history of a client that logged in.
func (l *Limiter) Succeeded(ip netip.Addr) {
	l.mu.Lock()
	defer l.mu.Unlock()
	delete(l.seen, bucket(ip))
}

func (l *Limiter) prune(now time.Time) {
	for k, a := range l.seen {
		if now.Sub(a.last) > forgetAfter || len(l.seen) >= maxTracked && !now.Before(a.until) {
			delete(l.seen, k)
		}
	}
}
