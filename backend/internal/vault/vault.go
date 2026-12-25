// Package vault encrypts the credentials that Twofold keeps for other services.
package vault

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

// Vault seals small secrets with AES-256-GCM.
type Vault struct{ aead cipher.AEAD }

// Open loads the master key, creating it on first start.
func Open(path string) (*Vault, error) {
	raw, err := os.ReadFile(path) // #nosec G304 -- path comes from the operator's configuration
	if errors.Is(err, fs.ErrNotExist) {
		return create(path)
	}
	if err != nil {
		return nil, fmt.Errorf("read master key: %w", err)
	}
	key, err := base64.StdEncoding.DecodeString(strings.TrimSpace(string(raw)))
	if err != nil || len(key) != 32 {
		return nil, fmt.Errorf("master key %s is damaged", path)
	}
	return New(key)
}

func create(path string) (*Vault, error) {
	key := make([]byte, 32)
	if _, err := rand.Read(key); err != nil {
		return nil, err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return nil, fmt.Errorf("create key directory: %w", err)
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600) // #nosec G304 -- operator's configuration
	if err != nil {
		return nil, fmt.Errorf("create master key: %w", err)
	}
	if _, err := f.WriteString(base64.StdEncoding.EncodeToString(key) + "\n"); err != nil {
		_ = f.Close()
		return nil, fmt.Errorf("write master key: %w", err)
	}
	if err := f.Close(); err != nil {
		return nil, fmt.Errorf("write master key: %w", err)
	}
	return New(key)
}

// New builds a Vault from a 32 byte key.
func New(key []byte) (*Vault, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	aead, err := cipher.NewGCMWithRandomNonce(block)
	if err != nil {
		return nil, err
	}
	return &Vault{aead}, nil
}

// Seal encrypts plaintext. The name is authenticated, so one stored secret
// cannot be swapped for another.
func (v *Vault) Seal(name string, plaintext []byte) []byte {
	return v.aead.Seal(nil, nil, plaintext, []byte(name)) // #nosec G407 -- this AEAD draws a random nonce itself
}

// Unseal decrypts what Seal returned for the same name.
func (v *Vault) Unseal(name string, sealed []byte) ([]byte, error) {
	out, err := v.aead.Open(nil, nil, sealed, []byte(name))
	if err != nil {
		return nil, errors.New("a stored credential cannot be decrypted: was the master key replaced?")
	}
	return out, nil
}
