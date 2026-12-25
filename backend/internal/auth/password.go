// Package auth holds password hashing, login throttling and session tokens.
package auth

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"fmt"
	"strings"
	"unicode/utf8"

	"golang.org/x/crypto/argon2"
)

// MinPasswordLength is the shortest password hash-password accepts.
const MinPasswordLength = 12

const (
	argonMemory  = 64 * 1024 // KiB
	argonTime    = 3
	argonThreads = 2
	saltLen      = 16
	keyLen       = 32
)

// Hash is a parsed argon2id password hash.
type Hash struct {
	memory, time uint32
	threads      uint8
	salt, key    []byte
}

// NewHash hashes a password with a fresh salt.
func NewHash(password string) (Hash, error) {
	if utf8.RuneCountInString(password) < MinPasswordLength {
		return Hash{}, fmt.Errorf("use at least %d characters", MinPasswordLength)
	}
	if len(password) > 1024 {
		return Hash{}, errors.New("use at most 1024 bytes")
	}
	h := Hash{memory: argonMemory, time: argonTime, threads: argonThreads, salt: make([]byte, saltLen)}
	if _, err := rand.Read(h.salt); err != nil {
		return Hash{}, err
	}
	h.key = argon2.IDKey([]byte(password), h.salt, h.time, h.memory, h.threads, keyLen)
	return h, nil
}

// String encodes the hash. The format has no '$', which docker compose and
// shells would try to expand, so it can be pasted into an env file as it is.
func (h Hash) String() string {
	b := base64.RawURLEncoding
	return fmt.Sprintf("argon2id:m=%d,t=%d,p=%d:%s:%s", h.memory, h.time, h.threads, b.EncodeToString(h.salt), b.EncodeToString(h.key))
}

// ParseHash decodes the output of Hash.String.
func ParseHash(s string) (Hash, error) {
	bad := errors.New("not a hash made by `just hash-password` (a plaintext password is never accepted here)")
	parts := strings.Split(s, ":")
	if len(parts) != 4 || parts[0] != "argon2id" {
		return Hash{}, bad
	}
	var h Hash
	if _, err := fmt.Sscanf(parts[1], "m=%d,t=%d,p=%d", &h.memory, &h.time, &h.threads); err != nil {
		return Hash{}, bad
	}
	if h.memory < 19*1024 || h.memory > 1<<20 || h.time < 1 || h.time > 20 || h.threads < 1 {
		return Hash{}, errors.New("argon2id parameters are out of range")
	}
	var err error
	if h.salt, err = base64.RawURLEncoding.DecodeString(parts[2]); err != nil || len(h.salt) < saltLen {
		return Hash{}, bad
	}
	if h.key, err = base64.RawURLEncoding.DecodeString(parts[3]); err != nil || len(h.key) != keyLen {
		return Hash{}, bad
	}
	return h, nil
}

// Matches reports whether password produced this hash.
func (h Hash) Matches(password string) bool {
	if len(password) > 1024 {
		return false
	}
	got := argon2.IDKey([]byte(password), h.salt, h.time, h.memory, h.threads, keyLen)
	return subtle.ConstantTimeCompare(got, h.key) == 1
}

// Checker verifies logins against the single configured account.
type Checker struct {
	username [32]byte
	hash     Hash
	slots    chan struct{}
}

// NewChecker returns a Checker for one account.
func NewChecker(username string, hash Hash) *Checker {
	// Each check uses 64 MiB, so a flood of logins must not run in parallel.
	return &Checker{username: sha256.Sum256([]byte(username)), hash: hash, slots: make(chan struct{}, 2)}
}

// Check takes the same time whether the username or the password is wrong.
func (c *Checker) Check(username, password string) bool {
	c.slots <- struct{}{}
	defer func() { <-c.slots }()
	got := sha256.Sum256([]byte(username))
	userOK := subtle.ConstantTimeCompare(got[:], c.username[:]) == 1
	passOK := c.hash.Matches(password)
	return userOK && passOK
}
