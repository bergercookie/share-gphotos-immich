// Package store keeps Twofold's state in SQLite.
package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/url"
	"strings"
	"time"

	_ "modernc.org/sqlite" // database driver
)

// ErrNotFound is returned when a row does not exist.
var ErrNotFound = errors.New("not found")

// ErrExists is returned when a row would duplicate another.
var ErrExists = errors.New("already exists")

// Store is the database.
type Store struct{ db *sql.DB }

var migrations = []string{`
CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE secrets (name TEXT PRIMARY KEY, sealed BLOB NOT NULL);
CREATE TABLE sessions (
	id TEXT PRIMARY KEY, client TEXT NOT NULL,
	created_at INTEGER NOT NULL, seen_at INTEGER NOT NULL, expires_at INTEGER NOT NULL
);
CREATE TABLE links (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	immich_id TEXT NOT NULL, immich_name TEXT NOT NULL,
	google_mode TEXT NOT NULL,
	google_id TEXT NOT NULL, google_name TEXT NOT NULL, google_url TEXT NOT NULL,
	cover_id TEXT NOT NULL DEFAULT '',
	auto_sync INTEGER NOT NULL DEFAULT 1,
	backfill INTEGER NOT NULL DEFAULT 1,
	created_at INTEGER NOT NULL, synced_at INTEGER NOT NULL DEFAULT 0,
	sync_error TEXT NOT NULL DEFAULT '',
	UNIQUE (immich_id, google_id)
);
CREATE TABLE items (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	link_id INTEGER NOT NULL REFERENCES links(id) ON DELETE CASCADE,
	sha1 TEXT NOT NULL, name TEXT NOT NULL, mime TEXT NOT NULL,
	size INTEGER NOT NULL, taken_at INTEGER NOT NULL,
	source TEXT NOT NULL,
	immich_asset TEXT NOT NULL DEFAULT '', google_media TEXT NOT NULL DEFAULT '',
	created_at INTEGER NOT NULL,
	UNIQUE (link_id, sha1)
);
CREATE INDEX items_sha1 ON items (sha1);
CREATE TABLE deliveries (
	item_id INTEGER NOT NULL REFERENCES items(id) ON DELETE CASCADE,
	side TEXT NOT NULL,
	state TEXT NOT NULL,
	attempts INTEGER NOT NULL DEFAULT 0,
	next_at INTEGER NOT NULL DEFAULT 0,
	error TEXT NOT NULL DEFAULT '',
	updated_at INTEGER NOT NULL,
	PRIMARY KEY (item_id, side)
);
CREATE INDEX deliveries_queue ON deliveries (side, state, next_at);
`}

// Open opens the database, creating or upgrading it as needed.
func Open(ctx context.Context, path string) (*Store, error) {
	q := url.Values{"_pragma": {"busy_timeout(10000)", "journal_mode(WAL)", "foreign_keys(1)", "synchronous(NORMAL)"}, "_txlock": {"immediate"}}
	db, err := sql.Open("sqlite", (&url.URL{Scheme: "file", Opaque: url.PathEscape(path), RawQuery: q.Encode()}).String())
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(4)
	s := &Store{db}
	if err := s.migrate(ctx); err != nil {
		_ = db.Close()
		return nil, fmt.Errorf("prepare database: %w", err)
	}
	return s, nil
}

// Close closes the database.
func (s *Store) Close() error { return s.db.Close() }

func (s *Store) migrate(ctx context.Context) error {
	var version int
	if err := s.db.QueryRowContext(ctx, "PRAGMA user_version").Scan(&version); err != nil {
		return err
	}
	if version > len(migrations) {
		return errors.New("the database was written by a newer version of Twofold")
	}
	for ; version < len(migrations); version++ {
		err := s.tx(ctx, func(tx *sql.Tx) error {
			if _, err := tx.ExecContext(ctx, migrations[version]); err != nil {
				return err
			}
			_, err := tx.ExecContext(ctx, fmt.Sprintf("PRAGMA user_version = %d", version+1))
			return err
		})
		if err != nil {
			return err
		}
	}
	return nil
}

func (s *Store) tx(ctx context.Context, fn func(*sql.Tx) error) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	if err := fn(tx); err != nil {
		_ = tx.Rollback()
		return err
	}
	return tx.Commit()
}

func (s *Store) exec(ctx context.Context, query string, args ...any) (int64, error) {
	r, err := s.db.ExecContext(ctx, query, args...)
	if err != nil {
		if strings.Contains(err.Error(), "UNIQUE constraint failed") {
			return 0, ErrExists
		}
		return 0, err
	}
	return r.RowsAffected()
}

func unix(t time.Time) int64 {
	if t.IsZero() {
		return 0
	}
	return t.UnixMilli()
}

func fromUnix(ms int64) time.Time {
	if ms == 0 {
		return time.Time{}
	}
	return time.UnixMilli(ms).UTC()
}

// Setting returns a stored setting, or "" if it was never set.
func (s *Store) Setting(ctx context.Context, key string) (string, error) {
	var v string
	err := s.db.QueryRowContext(ctx, "SELECT value FROM settings WHERE key = ?", key).Scan(&v)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return v, err
}

// Secret returns a sealed secret, or nil if there is none.
func (s *Store) Secret(ctx context.Context, name string) ([]byte, error) {
	var v []byte
	err := s.db.QueryRowContext(ctx, "SELECT sealed FROM secrets WHERE name = ?", name).Scan(&v)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	return v, err
}

// Put stores settings and sealed secrets together. A nil or empty value
// removes the entry.
func (s *Store) Put(ctx context.Context, settings map[string]string, secrets map[string][]byte) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		for k, v := range settings {
			q, args := "INSERT INTO settings VALUES (?, ?) ON CONFLICT DO UPDATE SET value = excluded.value", []any{k, v}
			if v == "" {
				q, args = "DELETE FROM settings WHERE key = ?", []any{k}
			}
			if _, err := tx.ExecContext(ctx, q, args...); err != nil {
				return err
			}
		}
		for k, v := range secrets {
			q, args := "INSERT INTO secrets VALUES (?, ?) ON CONFLICT DO UPDATE SET sealed = excluded.sealed", []any{k, v}
			if len(v) == 0 {
				q, args = "DELETE FROM secrets WHERE name = ?", []any{k}
			}
			if _, err := tx.ExecContext(ctx, q, args...); err != nil {
				return err
			}
		}
		return nil
	})
}

// AddSession records a login.
func (s *Store) AddSession(ctx context.Context, id, client string, now, expires time.Time) error {
	if _, err := s.exec(ctx, "DELETE FROM sessions WHERE expires_at < ?", unix(now)); err != nil {
		return err
	}
	_, err := s.exec(ctx, "INSERT INTO sessions VALUES (?, ?, ?, ?, ?)", id, client, unix(now), unix(now), unix(expires))
	return err
}

// TouchSession checks a session and, once an hour, extends it by ttl.
func (s *Store) TouchSession(ctx context.Context, id string, now time.Time, ttl time.Duration) (bool, error) {
	var seen, expires int64
	err := s.db.QueryRowContext(ctx, "SELECT seen_at, expires_at FROM sessions WHERE id = ?", id).Scan(&seen, &expires)
	if errors.Is(err, sql.ErrNoRows) {
		return false, nil
	}
	if err != nil || expires < unix(now) {
		return false, err
	}
	if unix(now)-seen > time.Hour.Milliseconds() {
		_, err = s.exec(ctx, "UPDATE sessions SET seen_at = ?, expires_at = ? WHERE id = ?", unix(now), unix(now.Add(ttl)), id)
	}
	return err == nil, err
}

// DropSession ends one session, or all of them when id is empty.
func (s *Store) DropSession(ctx context.Context, id string) error {
	_, err := s.exec(ctx, "DELETE FROM sessions WHERE id = ?1 OR ?1 = ''", id)
	return err
}
