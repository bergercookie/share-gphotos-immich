// Package syncer delivers photos to both services and keeps pairs level.
package syncer

import (
	"context"
	"errors"
	"log/slog"
	"math/rand/v2"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/accounts"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/cloud"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/gphotos"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/immich"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/media"
	"github.com/bergercookie/share-gphotos-immich/backend/internal/store"
)

const (
	maxAttempts   = 12
	maxDelay      = 6 * time.Hour
	maxPause      = time.Hour
	googleBatch   = 20
	googleBatchSz = 1 << 30
	idle          = time.Hour
	// DefaultInterval is how often pairs are compared unless changed in settings.
	DefaultInterval = 15 * time.Minute
)

type side struct {
	wake chan struct{}

	mu       sync.Mutex
	failures int
	until    time.Time
}

// Engine runs the background work.
type Engine struct {
	store    *store.Store
	accounts *accounts.Accounts
	dir      string
	log      *slog.Logger
	retry    time.Duration
	sides    map[string]*side
	syncs    chan int64

	files sync.Mutex // guards adding and removing files in dir

	mu      sync.Mutex
	syncing map[int64]bool
}

// New prepares an engine that keeps files under dir. Retry is the first delay
// after a failure.
func New(st *store.Store, acc *accounts.Accounts, dir string, log *slog.Logger, retry time.Duration) (*Engine, error) {
	e := &Engine{
		store: st, accounts: acc, dir: dir, log: log, retry: retry,
		sides:   map[string]*side{store.Immich: {wake: make(chan struct{}, 1)}, store.Google: {wake: make(chan struct{}, 1)}},
		syncs:   make(chan int64, 256),
		syncing: map[int64]bool{},
	}
	for _, d := range []string{e.IncomingDir(), e.fileDir()} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			return nil, err
		}
	}
	return e, nil
}

// IncomingDir is where partial uploads are written.
func (e *Engine) IncomingDir() string { return filepath.Join(e.dir, "incoming") }

func (e *Engine) fileDir() string          { return filepath.Join(e.dir, "files") }
func (e *Engine) filePath(h string) string { return filepath.Join(e.fileDir(), h) }

// Wake makes both sides look for work now, ignoring any pause.
func (e *Engine) Wake() {
	for _, s := range e.sides {
		s.mu.Lock()
		s.failures, s.until = 0, time.Time{}
		s.mu.Unlock()
		s.poke()
	}
}

func (s *side) poke() {
	select {
	case s.wake <- struct{}{}:
	default:
	}
}

func (e *Engine) poke() {
	for _, s := range e.sides {
		s.poke()
	}
}

// Run works until ctx ends.
func (e *Engine) Run(ctx context.Context) {
	e.sweep(ctx)
	var wg sync.WaitGroup
	for name := range e.sides {
		wg.Go(func() { e.runSide(ctx, name) })
	}
	wg.Go(func() { e.runSyncs(ctx) })
	wg.Go(func() { e.runSchedule(ctx) })
	wg.Wait()
}

func (e *Engine) runSide(ctx context.Context, name string) {
	s := e.sides[name]
	for ctx.Err() == nil {
		wait, err := e.step(ctx, name)
		if err != nil && ctx.Err() == nil {
			e.log.Error("delivery loop", "side", name, "err", err)
			wait = max(wait, e.retry)
		}
		if wait <= 0 {
			continue
		}
		t := time.NewTimer(wait)
		select {
		case <-ctx.Done():
		case <-s.wake:
		case <-t.C:
		}
		t.Stop()
	}
}

// step does one unit of work and returns how long to wait before the next.
func (e *Engine) step(ctx context.Context, name string) (time.Duration, error) {
	if broken, err := e.accounts.Broken(ctx, name); err != nil || broken {
		return idle, err
	}
	s := e.sides[name]
	s.mu.Lock()
	pause := time.Until(s.until)
	s.mu.Unlock()
	if pause > 0 {
		return pause, nil
	}

	var err error
	var im *immich.Client
	var gp *gphotos.Client
	limit := 1
	if name == store.Immich {
		im, err = e.accounts.Immich(ctx)
	} else {
		gp, err = e.accounts.Google(ctx)
		limit = googleBatch
	}
	if errors.Is(err, accounts.ErrNotConnected) {
		return idle, nil
	}
	if err != nil {
		return idle, err
	}

	items, err := e.store.Due(ctx, name, time.Now(), limit)
	if err != nil {
		return e.retry, err
	}
	if len(items) == 0 {
		at, err := e.store.NextDue(ctx, name)
		if err != nil || at.IsZero() {
			return idle, err
		}
		return min(max(time.Until(at), time.Millisecond), idle), nil
	}
	link, err := e.store.Link(ctx, items[0].LinkID)
	if errors.Is(err, store.ErrNotFound) {
		return 0, nil // the pair was removed just now
	}
	if err != nil {
		return e.retry, err
	}
	if im != nil {
		return 0, e.settle(ctx, name, items[0], e.toImmich(ctx, im, link, &items[0]))
	}
	return 0, e.toGoogle(ctx, gp, link, items)
}

func (e *Engine) toImmich(ctx context.Context, c *immich.Client, link store.Link, it *store.Item) error {
	known, err := e.store.AssetForFile(ctx, it.SHA1)
	if err != nil {
		return err
	}
	if known != "" {
		err := c.AddToAlbum(ctx, link.ImmichID, known)
		if err == nil {
			it.ImmichAsset = known
			return nil
		}
		if k := cloud.KindOf(err); k != cloud.Permanent && k != cloud.Missing {
			return err
		}
		// Immich no longer has that asset, so upload the file again.
	}
	f, size, err := e.open(ctx, *it)
	if err != nil {
		return err
	}
	defer f.Close()
	id, err := c.Upload(ctx, immich.Upload{Name: it.Name, MIME: it.MIME, SHA1: it.SHA1, Size: size, Taken: it.TakenAt, Body: f})
	if err != nil {
		return err
	}
	it.ImmichAsset = id
	return c.AddToAlbum(ctx, link.ImmichID, id)
}

func (e *Engine) toGoogle(ctx context.Context, c *gphotos.Client, link store.Link, items []store.Item) error {
	var ready []store.Item
	var uploads []gphotos.NewItem
	var total int64
	for _, it := range items {
		if total > googleBatchSz {
			break
		}
		token, size, err := e.sendBytes(ctx, c, it)
		if err != nil {
			if err2 := e.settle(ctx, store.Google, it, err); err2 != nil {
				return err2
			}
			if k := cloud.KindOf(err); k == cloud.Auth || k == cloud.Throttled {
				break
			}
			continue
		}
		total += size
		ready = append(ready, it)
		uploads = append(uploads, gphotos.NewItem{Token: token, Name: it.Name})
	}
	if len(ready) == 0 {
		return nil
	}
	created, err := c.BatchCreate(ctx, link.GoogleID, uploads)
	if len(ready) > 1 && err != nil && cloud.KindOf(err) == cloud.Permanent {
		// One bad file may have sunk the batch: find out which.
		for i, it := range ready {
			one, err := c.BatchCreate(ctx, link.GoogleID, uploads[i:i+1])
			if err == nil {
				err = one[0].Err
				it.GoogleMedia = one[0].ID
			}
			if err := e.settle(ctx, store.Google, it, err); err != nil {
				return err
			}
		}
		return nil
	}
	for i, it := range ready {
		itemErr := err
		if err == nil {
			itemErr = created[i].Err
			it.GoogleMedia = created[i].ID
		}
		if err := e.settle(ctx, store.Google, it, itemErr); err != nil {
			return err
		}
	}
	return nil
}

func (e *Engine) sendBytes(ctx context.Context, c *gphotos.Client, it store.Item) (string, int64, error) {
	if p := media.GoogleProblem(it.Name, it.Size); p != "" {
		return "", 0, &cloud.Error{Kind: cloud.Permanent, Message: p}
	}
	f, size, err := e.open(ctx, it)
	if err != nil {
		return "", 0, err
	}
	defer f.Close()
	if p := media.GoogleProblem(it.Name, size); p != "" {
		return "", 0, &cloud.Error{Kind: cloud.Permanent, Message: p}
	}
	token, err := c.UploadBytes(ctx, it.MIME, size, f)
	return token, size, err
}

// settle records the outcome of one delivery attempt.
func (e *Engine) settle(ctx context.Context, name string, it store.Item, err error) error {
	if ctx.Err() != nil {
		return ctx.Err() // shutting down says nothing about the photo
	}
	s := e.sides[name]
	d, now := it.Immich, time.Now()
	remote := it.ImmichAsset
	if name == store.Google {
		d, remote = it.Google, it.GoogleMedia
	}
	if err == nil {
		s.mu.Lock()
		s.failures = 0
		s.mu.Unlock()
		if err := e.store.Delivered(ctx, it.ID, name, remote, now); err != nil {
			return err
		}
		e.sides[store.Google].poke() // an Immich copy can unblock the other side
		return e.release(ctx, it.SHA1)
	}

	e.log.Warn("delivery failed", "side", name, "item", it.ID, "attempt", d.Attempts+1, "err", err)
	switch cloud.KindOf(err) {
	case cloud.Auth:
		return e.accounts.MarkBroken(ctx, name, cloud.Message(err))
	case cloud.Throttled:
		var ce *cloud.Error
		errors.As(err, &ce)
		e.pause(s, 1, ce.RetryAfter)
		return nil
	case cloud.Permanent, cloud.Missing:
		d = store.Delivery{State: store.Failed, Attempts: d.Attempts + 1, Error: cloud.Message(err)}
	default:
		// When several photos in a row fail, the service is probably down.
		e.pause(s, 3, e.retry)
		d.Attempts++
		d.Error = cloud.Message(err)
		d.NextAt = now.Add(jitter(min(e.retry<<min(d.Attempts-1, 20), maxDelay)))
		if d.Attempts >= maxAttempts {
			d.State, d.NextAt = store.Failed, time.Time{}
		}
	}
	return e.store.SetDelivery(ctx, it.ID, name, d, now)
}

// pause holds a side back, longer each time, once it failed `after` times.
func (e *Engine) pause(s *side, after int, base time.Duration) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.failures++
	if n := s.failures - after; n >= 0 {
		s.until = time.Now().Add(jitter(min(base<<min(n, 10), maxPause)))
	}
}

func jitter(d time.Duration) time.Duration {
	return d + time.Duration(rand.Int64N(int64(d)/5+1)) // #nosec G404 -- spreads retries, not a secret
}

// open returns the local copy of a file, fetching it from Immich if needed.
func (e *Engine) open(ctx context.Context, it store.Item) (*os.File, int64, error) {
	f, err := os.Open(e.filePath(it.SHA1))
	if errors.Is(err, os.ErrNotExist) {
		if err := e.fetch(ctx, it); err != nil {
			return nil, 0, err
		}
		f, err = os.Open(e.filePath(it.SHA1))
	}
	if err != nil {
		return nil, 0, err
	}
	st, err := f.Stat()
	if err != nil {
		_ = f.Close()
		return nil, 0, err
	}
	return f, st.Size(), nil
}

func (e *Engine) fetch(ctx context.Context, it store.Item) error {
	asset, err := e.store.AssetForFile(ctx, it.SHA1)
	if err != nil {
		return err
	}
	if asset == "" {
		return &cloud.Error{Kind: cloud.Permanent, Message: "The file is no longer on the server: share it again"}
	}
	c, err := e.accounts.Immich(ctx)
	if err != nil {
		return &cloud.Error{Kind: cloud.Transient, Message: "Waiting for Immich to be connected", Cause: err}
	}
	body, err := c.Original(ctx, asset)
	switch k := cloud.KindOf(err); {
	case err == nil:
	case k == cloud.Auth:
		if err := e.accounts.MarkBroken(ctx, store.Immich, cloud.Message(err)); err != nil {
			return err
		}
		return &cloud.Error{Kind: cloud.Transient, Message: "Waiting for Immich to be connected", Cause: err}
	case k == cloud.Permanent || k == cloud.Missing:
		return &cloud.Error{Kind: cloud.Permanent, Message: "The photo is no longer in Immich", Cause: err}
	default:
		return &cloud.Error{Kind: cloud.Transient, Message: "Immich could not provide the original file", Cause: err}
	}
	defer body.Close()
	in, err := e.Receive(body)
	if err != nil {
		return &cloud.Error{Kind: cloud.Transient, Message: "Immich could not provide the original file", Cause: err}
	}
	if in.SHA1 != it.SHA1 {
		_ = os.Remove(in.path)
		return &cloud.Error{Kind: cloud.Permanent, Message: "The file in Immich does not match its checksum"}
	}
	e.files.Lock()
	defer e.files.Unlock()
	return os.Rename(in.path, e.filePath(in.SHA1))
}

// release deletes the local copy of a file once nothing needs it.
func (e *Engine) release(ctx context.Context, sha1 string) error {
	e.files.Lock()
	defer e.files.Unlock()
	needed, err := e.store.FileNeeded(ctx, sha1)
	if err != nil || needed {
		return err
	}
	if err := os.Remove(e.filePath(sha1)); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return nil
}

// Tidy deletes local files that nothing needs any more.
func (e *Engine) Tidy(ctx context.Context) {
	entries, err := os.ReadDir(e.fileDir())
	if err != nil {
		e.log.Error("tidy files", "err", err)
		return
	}
	for _, f := range entries {
		if err := e.release(ctx, f.Name()); err != nil && ctx.Err() == nil {
			e.log.Error("tidy files", "err", err)
		}
	}
}

// sweep removes leftovers of uploads that a restart cut off.
func (e *Engine) sweep(ctx context.Context) {
	entries, _ := os.ReadDir(e.IncomingDir())
	for _, f := range entries {
		_ = os.Remove(filepath.Join(e.IncomingDir(), f.Name()))
	}
	e.Tidy(ctx)
}
