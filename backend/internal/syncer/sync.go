package syncer

import (
	"context"
	"crypto/sha1" // #nosec G505 -- Immich identifies files by SHA-1; this is not for security
	"encoding/hex"
	"errors"
	"io"
	"os"
	"strconv"
	"time"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/accounts"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/cloud"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/immich"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/media"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/store"
)

// Incoming is a file received in full but not yet queued.
type Incoming struct {
	SHA1 string
	Size int64
	path string
}

// Discard deletes a received file that will not be used.
func (in Incoming) Discard() { _ = os.Remove(in.path) }

// Receive writes a stream to disk and hashes it.
func (e *Engine) Receive(r io.Reader) (in Incoming, err error) {
	f, err := os.CreateTemp(e.IncomingDir(), "in-*")
	if err != nil {
		return in, err
	}
	in.path = f.Name()
	defer func() {
		if err != nil {
			_ = f.Close()
			in.Discard()
		}
	}()
	h := sha1.New() // #nosec G401 -- see the import
	if in.Size, err = io.Copy(io.MultiWriter(f, h), r); err != nil {
		return in, err
	}
	if err = f.Sync(); err != nil {
		return in, err
	}
	in.SHA1 = hex.EncodeToString(h.Sum(nil))
	return in, f.Close()
}

// Queue accepts a received file for delivery to both sides of each pair. It
// returns the item for each pair, in the same order.
func (e *Engine) Queue(ctx context.Context, in Incoming, name string, taken time.Time, linkIDs []int64) ([]store.Item, error) {
	e.files.Lock()
	defer e.files.Unlock()
	if err := os.Rename(in.path, e.filePath(in.SHA1)); err != nil {
		return nil, err
	}
	now := time.Now()
	items := make([]store.Item, 0, len(linkIDs))
	for _, id := range linkIDs {
		link, err := e.store.Link(ctx, id)
		if err != nil {
			return nil, err
		}
		added, err := e.store.AddItem(ctx, store.Item{
			LinkID: id, SHA1: in.SHA1, Name: name, MIME: media.Type(name), Size: in.Size, TakenAt: taken, Source: "share", CreatedAt: now,
			Immich: store.Delivery{State: store.Pending}, Google: store.Delivery{State: link.GoogleState()},
		})
		if err != nil {
			return nil, err
		}
		if !added {
			if err := e.store.Requeue(ctx, id, in.SHA1, now); err != nil {
				return nil, err
			}
		}
		it, err := e.store.ItemByFile(ctx, id, in.SHA1)
		if err != nil {
			return nil, err
		}
		items = append(items, it)
	}
	e.poke()
	return items, nil
}

// Sync asks for a comparison of a pair soon. It reports false when the queue
// of requests is full.
func (e *Engine) Sync(linkID int64) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.syncing[linkID] {
		return true
	}
	select {
	case e.syncs <- linkID:
		e.syncing[linkID] = true
		return true
	default:
		return false
	}
}

// Syncing reports whether a pair is being compared or waits for it.
func (e *Engine) Syncing(linkID int64) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.syncing[linkID]
}

func (e *Engine) runSyncs(ctx context.Context) {
	for {
		select {
		case <-ctx.Done():
			return
		case id := <-e.syncs:
			if err := e.syncLink(ctx, id); err != nil && ctx.Err() == nil && !errors.Is(err, store.ErrNotFound) {
				e.log.Warn("sync failed", "pair", id, "err", err)
			}
			e.mu.Lock()
			delete(e.syncing, id)
			e.mu.Unlock()
		}
	}
}

// Interval returns the time between scheduled syncs.
func (e *Engine) Interval(ctx context.Context) (time.Duration, error) {
	v, err := e.store.Setting(ctx, "sync.minutes")
	if err != nil || v == "" {
		return DefaultInterval, err
	}
	m, err := strconv.Atoi(v)
	return time.Duration(m) * time.Minute, err
}

// SetInterval changes the time between scheduled syncs.
func (e *Engine) SetInterval(ctx context.Context, d time.Duration) error {
	return e.store.Put(ctx, map[string]string{"sync.minutes": strconv.Itoa(int(d / time.Minute))}, nil)
}

func (e *Engine) runSchedule(ctx context.Context) {
	last := time.Time{}
	tick := time.NewTicker(time.Minute)
	defer tick.Stop()
	for {
		every, err := e.Interval(ctx)
		if err != nil {
			every = DefaultInterval
		}
		if time.Since(last) >= every {
			last = time.Now()
			links, err := e.store.Links(ctx)
			if err != nil && ctx.Err() == nil {
				e.log.Error("scheduled sync", "err", err)
			}
			for _, l := range links {
				if l.AutoSync {
					e.Sync(l.ID)
				}
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
		}
	}
}

// syncLink finds photos that reached the Immich album some other way and
// queues them for Google Photos. The opposite direction is impossible: Google
// does not show an app photos that it did not upload itself.
func (e *Engine) syncLink(ctx context.Context, id int64) error {
	link, err := e.store.Link(ctx, id)
	if err != nil {
		return err
	}
	album, err := e.scan(ctx, link)
	if errors.Is(err, accounts.ErrNotConnected) {
		return nil
	}
	if err != nil {
		if cloud.KindOf(err) == cloud.Auth {
			if err := e.accounts.MarkBroken(ctx, store.Immich, cloud.Message(err)); err != nil {
				return err
			}
		}
		return errors.Join(err, e.store.LinkSynced(ctx, id, "", "", cloud.Message(err), time.Now()))
	}
	cover := ""
	if album.CoverID != nil {
		cover = *album.CoverID
	}
	e.sides[store.Google].poke()
	return e.store.LinkSynced(ctx, id, album.Name, cover, "", time.Now())
}

func (e *Engine) scan(ctx context.Context, link store.Link) (immich.Album, error) {
	c, err := e.accounts.Immich(ctx)
	if err != nil {
		return immich.Album{}, err
	}
	if broken, err := e.accounts.Broken(ctx, store.Immich); err != nil || broken {
		return immich.Album{}, errors.Join(err, accounts.ErrNotConnected)
	}
	if err := e.accounts.RefreshImmichVersion(ctx, c); err != nil {
		return immich.Album{}, err
	}
	album, err := c.Album(ctx, link.ImmichID)
	if k := cloud.KindOf(err); err != nil && (k == cloud.Missing || k == cloud.Permanent) {
		return album, &cloud.Error{Kind: cloud.Permanent, Message: "The Immich album no longer exists", Cause: err}
	}
	if err != nil {
		return album, err
	}
	google := link.GoogleState()
	if link.SyncedAt.IsZero() && !link.Backfill {
		google = store.Skipped
	}
	return album, c.AlbumAssets(ctx, link.ImmichID, func(assets []immich.Asset) error {
		for _, a := range assets {
			h := a.SHA1()
			if h == "" || a.Trashed || (a.Type != "IMAGE" && a.Type != "VIDEO") {
				continue
			}
			name := media.CleanName(a.Name)
			if _, err := e.store.AddItem(ctx, store.Item{
				LinkID: link.ID, SHA1: h, Name: name, MIME: media.Type(name), TakenAt: a.Taken, Source: "immich", ImmichAsset: a.ID, CreatedAt: time.Now(),
				Immich: store.Delivery{State: store.Done}, Google: store.Delivery{State: google},
			}); err != nil {
				return err
			}
		}
		return nil
	})
}

// OpenItem returns the original file of an item. The local copy is deleted
// right away if nothing else needs it; the open handle stays readable.
func (e *Engine) OpenItem(ctx context.Context, it store.Item) (*os.File, int64, error) {
	f, size, err := e.open(ctx, it)
	if err != nil {
		return nil, 0, err
	}
	return f, size, e.release(ctx, it.SHA1)
}
