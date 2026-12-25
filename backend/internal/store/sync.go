package store

import (
	"context"
	"database/sql"
	"errors"
	"time"
)

// The two sides every photo is delivered to.
const (
	Immich = "immich"
	Google = "google"
)

// Delivery states.
const (
	Pending = "pending"
	Done    = "done"
	Failed  = "failed"
	Skipped = "skipped"
	// Manual means the owner has to add the photo in the Google Photos app.
	Manual = "manual"
)

// How photos reach the Google Photos album of a pair.
const (
	// Auto albums were created by Twofold, so the server can add to them.
	Auto = "auto"
	// Handoff albums existed before. Google lets no app add to those, so the
	// phone opens Google Photos and the owner picks the album.
	Handoff = "handoff"
)

// Link pairs an Immich album with a Google Photos album.
type Link struct {
	ID         int64
	ImmichID   string
	ImmichName string
	GoogleMode string
	GoogleID   string
	GoogleName string
	GoogleURL  string
	CoverID    string
	AutoSync   bool
	Backfill   bool
	CreatedAt  time.Time
	SyncedAt   time.Time
	SyncError  string

	Total, Pending, Failed, Manual int
}

// GoogleState is the first state of a new photo on the Google side.
func (l Link) GoogleState() string {
	if l.GoogleMode == Handoff {
		return Manual
	}
	return Pending
}

const linkQuery = `
SELECT l.id, l.immich_id, l.immich_name, l.google_mode, l.google_id, l.google_name, l.google_url, l.cover_id,
	l.auto_sync, l.backfill, l.created_at, l.synced_at, l.sync_error,
	(SELECT COUNT(*) FROM items i WHERE i.link_id = l.id),
	(SELECT COUNT(DISTINCT i.id) FROM items i JOIN deliveries d ON d.item_id = i.id WHERE i.link_id = l.id AND d.state = 'pending'),
	(SELECT COUNT(DISTINCT i.id) FROM items i JOIN deliveries d ON d.item_id = i.id WHERE i.link_id = l.id AND d.state = 'failed'),
	(SELECT COUNT(*) FROM items i JOIN deliveries d ON d.item_id = i.id WHERE i.link_id = l.id AND d.state = 'manual')
FROM links l`

func scanLink(row interface{ Scan(...any) error }) (Link, error) {
	var l Link
	var created, synced int64
	err := row.Scan(&l.ID, &l.ImmichID, &l.ImmichName, &l.GoogleMode, &l.GoogleID, &l.GoogleName, &l.GoogleURL, &l.CoverID,
		&l.AutoSync, &l.Backfill, &created, &synced, &l.SyncError, &l.Total, &l.Pending, &l.Failed, &l.Manual)
	l.CreatedAt, l.SyncedAt = fromUnix(created), fromUnix(synced)
	if errors.Is(err, sql.ErrNoRows) {
		err = ErrNotFound
	}
	return l, err
}

// Links returns all pairs, oldest first.
func (s *Store) Links(ctx context.Context) ([]Link, error) {
	rows, err := s.db.QueryContext(ctx, linkQuery+" ORDER BY l.id")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Link
	for rows.Next() {
		l, err := scanLink(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, l)
	}
	return out, rows.Err()
}

// Link returns one pair.
func (s *Store) Link(ctx context.Context, id int64) (Link, error) {
	return scanLink(s.db.QueryRowContext(ctx, linkQuery+" WHERE l.id = ?", id))
}

// AddLink stores a new pair and returns its ID.
func (s *Store) AddLink(ctx context.Context, l Link) (int64, error) {
	_, err := s.exec(ctx, `INSERT INTO links (immich_id, immich_name, google_mode, google_id, google_name, google_url, cover_id, auto_sync, backfill, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`, l.ImmichID, l.ImmichName, l.GoogleMode, l.GoogleID, l.GoogleName, l.GoogleURL, l.CoverID, l.AutoSync, l.Backfill, unix(l.CreatedAt))
	if err != nil {
		return 0, err
	}
	var id int64
	err = s.db.QueryRowContext(ctx, "SELECT id FROM links WHERE immich_id = ? AND google_id = ?", l.ImmichID, l.GoogleID).Scan(&id)
	return id, err
}

// SetAutoSync turns scheduled syncing of a pair on or off.
func (s *Store) SetAutoSync(ctx context.Context, id int64, on bool) error {
	n, err := s.exec(ctx, "UPDATE links SET auto_sync = ? WHERE id = ?", on, id)
	if err == nil && n == 0 {
		return ErrNotFound
	}
	return err
}

// DeleteLink forgets a pair. It touches no photo in either service.
func (s *Store) DeleteLink(ctx context.Context, id int64) error {
	n, err := s.exec(ctx, "DELETE FROM links WHERE id = ?", id)
	if err == nil && n == 0 {
		return ErrNotFound
	}
	return err
}

// LinkSynced records the outcome of a sync. An empty problem means success.
func (s *Store) LinkSynced(ctx context.Context, id int64, immichName, coverID, problem string, now time.Time) error {
	if problem != "" {
		_, err := s.exec(ctx, "UPDATE links SET sync_error = ? WHERE id = ?", problem, id)
		return err
	}
	_, err := s.exec(ctx, "UPDATE links SET sync_error = '', immich_name = ?, cover_id = ?, synced_at = ? WHERE id = ?", immichName, coverID, unix(now), id)
	return err
}

// Delivery is the state of one item on one side.
type Delivery struct {
	State    string
	Attempts int
	NextAt   time.Time
	Error    string
}

// Item is one photo or video in one pair.
type Item struct {
	ID          int64
	LinkID      int64
	SHA1        string
	Name        string
	MIME        string
	Size        int64
	TakenAt     time.Time
	Source      string
	ImmichAsset string
	GoogleMedia string
	CreatedAt   time.Time
	Immich      Delivery
	Google      Delivery
}

// AddItem stores an item with its first delivery states. It reports false
// without changing anything if the pair already has the same file.
func (s *Store) AddItem(ctx context.Context, it Item) (added bool, err error) {
	err = s.tx(ctx, func(tx *sql.Tx) error {
		r, err := tx.ExecContext(ctx, `INSERT INTO items (link_id, sha1, name, mime, size, taken_at, source, immich_asset, created_at)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT (link_id, sha1) DO NOTHING`,
			it.LinkID, it.SHA1, it.Name, it.MIME, it.Size, unix(it.TakenAt), it.Source, it.ImmichAsset, unix(it.CreatedAt))
		if err != nil {
			return err
		}
		if n, err := r.RowsAffected(); err != nil || n == 0 {
			return err
		}
		id, err := r.LastInsertId()
		if err != nil {
			return err
		}
		for side, d := range map[string]Delivery{Immich: it.Immich, Google: it.Google} {
			if _, err := tx.ExecContext(ctx, "INSERT INTO deliveries (item_id, side, state, error, updated_at) VALUES (?, ?, ?, ?, ?)",
				id, side, d.State, d.Error, unix(it.CreatedAt)); err != nil {
				return err
			}
		}
		added = true
		return nil
	})
	return added, err
}

const itemQuery = `
SELECT i.id, i.link_id, i.sha1, i.name, i.mime, i.size, i.taken_at, i.source, i.immich_asset, i.google_media, i.created_at,
	a.state, a.attempts, a.next_at, a.error, g.state, g.attempts, g.next_at, g.error
FROM items i
JOIN deliveries a ON a.item_id = i.id AND a.side = 'immich'
JOIN deliveries g ON g.item_id = i.id AND g.side = 'google'`

func (s *Store) items(ctx context.Context, where string, args ...any) ([]Item, error) {
	rows, err := s.db.QueryContext(ctx, itemQuery+" "+where, args...) // #nosec G202 -- callers pass constant clauses
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Item
	for rows.Next() {
		var it Item
		var taken, created, an, gn int64
		if err := rows.Scan(&it.ID, &it.LinkID, &it.SHA1, &it.Name, &it.MIME, &it.Size, &taken, &it.Source, &it.ImmichAsset, &it.GoogleMedia, &created,
			&it.Immich.State, &it.Immich.Attempts, &an, &it.Immich.Error, &it.Google.State, &it.Google.Attempts, &gn, &it.Google.Error); err != nil {
			return nil, err
		}
		it.TakenAt, it.CreatedAt = time.UnixMilli(taken).UTC(), fromUnix(created)
		it.Immich.NextAt, it.Google.NextAt = fromUnix(an), fromUnix(gn)
		out = append(out, it)
	}
	return out, rows.Err()
}

// Item returns one item.
func (s *Store) Item(ctx context.Context, id int64) (Item, error) {
	out, err := s.items(ctx, "WHERE i.id = ?", id)
	if err == nil && len(out) == 0 {
		return Item{}, ErrNotFound
	}
	if err != nil {
		return Item{}, err
	}
	return out[0], nil
}

// ItemByFile returns the item for a file in a pair.
func (s *Store) ItemByFile(ctx context.Context, linkID int64, sha1 string) (Item, error) {
	out, err := s.items(ctx, "WHERE i.link_id = ? AND i.sha1 = ?", linkID, sha1)
	if err == nil && len(out) == 0 {
		return Item{}, ErrNotFound
	}
	if err != nil {
		return Item{}, err
	}
	return out[0], nil
}

// Activity returns items newest first, starting below the given ID. State may
// be "pending", "failed" or empty for all.
func (s *Store) Activity(ctx context.Context, before int64, state string, limit int) ([]Item, error) {
	return s.items(ctx, `WHERE (?1 = 0 OR i.id < ?1) AND (?2 = '' OR a.state = ?2 OR g.state = ?2)
		ORDER BY i.id DESC LIMIT ?3`, before, state, limit)
}

// Due returns pending items for a side that may be tried now. All of them
// belong to the same pair.
func (s *Store) Due(ctx context.Context, side string, now time.Time, limit int) ([]Item, error) {
	return s.items(ctx, `JOIN deliveries d ON d.item_id = i.id AND d.side = ?1
		WHERE d.state = 'pending' AND d.next_at <= ?2 AND i.link_id = (
			SELECT i2.link_id FROM deliveries d2 JOIN items i2 ON i2.id = d2.item_id
			WHERE d2.side = ?1 AND d2.state = 'pending' AND d2.next_at <= ?2
			ORDER BY i2.source = 'share' DESC, d2.item_id LIMIT 1)
		ORDER BY i.source = 'share' DESC, i.id LIMIT ?3`, side, unix(now), limit)
}

// NextDue returns when the next postponed delivery for a side may be tried.
func (s *Store) NextDue(ctx context.Context, side string) (time.Time, error) {
	var ms sql.NullInt64
	err := s.db.QueryRowContext(ctx, "SELECT MIN(next_at) FROM deliveries WHERE side = ? AND state = 'pending'", side).Scan(&ms)
	return fromUnix(max(ms.Int64, 0)), err
}

// Delivered marks an item as stored on a side under the given remote ID.
func (s *Store) Delivered(ctx context.Context, itemID int64, side, remoteID string, now time.Time) error {
	column := "immich_asset"
	if side == Google {
		column = "google_media"
	}
	return s.tx(ctx, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, "UPDATE items SET "+column+" = ? WHERE id = ?", remoteID, itemID); err != nil { // #nosec G202 -- one of two constants
			return err
		}
		_, err := tx.ExecContext(ctx, "UPDATE deliveries SET state = 'done', error = '', updated_at = ? WHERE item_id = ? AND side = ?", unix(now), itemID, side)
		return err
	})
}

// SetDelivery records a failed attempt.
func (s *Store) SetDelivery(ctx context.Context, itemID int64, side string, d Delivery, now time.Time) error {
	_, err := s.exec(ctx, "UPDATE deliveries SET state = ?, attempts = ?, next_at = ?, error = ?, updated_at = ? WHERE item_id = ? AND side = ?",
		d.State, d.Attempts, unix(d.NextAt), d.Error, unix(now), itemID, side)
	return err
}

// Retry queues failed and postponed deliveries again, for one item or, with
// itemID 0, for all.
func (s *Store) Retry(ctx context.Context, itemID int64, now time.Time) error {
	_, err := s.exec(ctx, `UPDATE deliveries SET state = 'pending', attempts = 0, next_at = 0, error = '', updated_at = ?2
		WHERE (?1 = 0 OR item_id = ?1) AND (state = 'failed' OR state = 'pending' AND next_at > 0)`, itemID, unix(now))
	return err
}

// Requeue delivers a file to both sides of a pair again. Both services
// recognise files they already hold, so this only restores what is missing.
func (s *Store) Requeue(ctx context.Context, linkID int64, sha1 string, now time.Time) error {
	_, err := s.exec(ctx, `UPDATE deliveries SET attempts = 0, next_at = 0, error = '', updated_at = ?1,
		state = CASE WHEN side = 'google' AND (SELECT google_mode FROM links WHERE id = ?2) = 'handoff' THEN 'manual' ELSE 'pending' END
		WHERE item_id = (SELECT id FROM items WHERE link_id = ?2 AND sha1 = ?3)`, unix(now), linkID, sha1)
	return err
}

// Waiting returns photos of a pair that the owner still has to add in the
// Google Photos app, oldest first.
func (s *Store) Waiting(ctx context.Context, linkID int64, limit int) ([]Item, error) {
	return s.items(ctx, "WHERE i.link_id = ? AND g.state = 'manual' ORDER BY i.id LIMIT ?", linkID, limit)
}

// HandedOver records that the owner added photos in the Google Photos app.
func (s *Store) HandedOver(ctx context.Context, linkID int64, itemIDs []int64, now time.Time) error {
	return s.tx(ctx, func(tx *sql.Tx) error {
		for _, id := range itemIDs {
			if _, err := tx.ExecContext(ctx, `UPDATE deliveries SET state = 'done', updated_at = ?
				WHERE item_id = (SELECT id FROM items WHERE id = ? AND link_id = ?) AND side = 'google' AND state = 'manual'`, unix(now), id, linkID); err != nil {
				return err
			}
		}
		return nil
	})
}

// Dismiss gives up on the failed deliveries of an item.
func (s *Store) Dismiss(ctx context.Context, itemID int64, now time.Time) error {
	_, err := s.exec(ctx, "UPDATE deliveries SET state = 'skipped', updated_at = ? WHERE item_id = ? AND state = 'failed'", unix(now), itemID)
	return err
}

// AssetForFile returns the Immich asset holding a file, if any item knows it.
func (s *Store) AssetForFile(ctx context.Context, sha1 string) (string, error) {
	var id string
	err := s.db.QueryRowContext(ctx, "SELECT immich_asset FROM items WHERE sha1 = ? AND immich_asset != '' LIMIT 1", sha1).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return id, err
}

// FileNeeded reports whether an unfinished delivery still needs a local file.
func (s *Store) FileNeeded(ctx context.Context, sha1 string) (bool, error) {
	var n int
	err := s.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM items i JOIN deliveries d ON d.item_id = i.id
		WHERE i.sha1 = ? AND d.state IN ('pending', 'failed')`, sha1).Scan(&n)
	return n > 0, err
}

// Counts summarises the queue across all pairs.
type Counts struct{ Pending, Failed, Manual int }

// QueueCounts counts items that are waiting or failed.
func (s *Store) QueueCounts(ctx context.Context) (Counts, error) {
	var c Counts
	err := s.db.QueryRowContext(ctx, `SELECT
		COUNT(DISTINCT CASE WHEN state = 'pending' THEN item_id END),
		COUNT(DISTINCT CASE WHEN state = 'failed' THEN item_id END),
		COUNT(DISTINCT CASE WHEN state = 'manual' THEN item_id END) FROM deliveries`).Scan(&c.Pending, &c.Failed, &c.Manual)
	return c, err
}
