package store

import (
	"context"
	"errors"
	"path/filepath"
	"testing"
	"time"
)

func open(t *testing.T) *Store {
	t.Helper()
	s, err := Open(context.Background(), filepath.Join(t.TempDir(), "a b?.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = s.Close() })
	return s
}

func TestSessions(t *testing.T) {
	ctx, s, now := context.Background(), open(t), time.Now()
	if err := s.AddSession(ctx, "a", "web", now, now.Add(time.Hour)); err != nil {
		t.Fatal(err)
	}
	_ = s.AddSession(ctx, "b", "app", now, now.Add(time.Hour))
	if ok, _ := s.TouchSession(ctx, "a", now, time.Hour); !ok {
		t.Fatal("valid session refused")
	}
	if ok, _ := s.TouchSession(ctx, "nope", now, time.Hour); ok {
		t.Fatal("unknown session accepted")
	}
	if ok, _ := s.TouchSession(ctx, "a", now.Add(61*time.Minute), time.Hour); ok {
		t.Fatal("expired session accepted")
	}
	_ = s.DropSession(ctx, "a")
	if ok, _ := s.TouchSession(ctx, "b", now, time.Hour); !ok {
		t.Fatal("dropping one session ended another")
	}
	_ = s.DropSession(ctx, "")
	if ok, _ := s.TouchSession(ctx, "b", now, time.Hour); ok {
		t.Fatal("session survived logging out everywhere")
	}
}

func TestQueue(t *testing.T) {
	ctx, s, now := context.Background(), open(t), time.Now()
	link := Link{ImmichID: "i", GoogleMode: Auto, GoogleID: "g", ImmichName: "A", GoogleName: "B", CreatedAt: now, AutoSync: true}
	id, err := s.AddLink(ctx, link)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.AddLink(ctx, link); !errors.Is(err, ErrExists) {
		t.Fatalf("duplicate pair: %v", err)
	}
	it := Item{LinkID: id, SHA1: "s", Name: "a.jpg", MIME: "image/jpeg", Source: "share", CreatedAt: now, Immich: Delivery{State: Pending}, Google: Delivery{State: Pending}}
	if ok, err := s.AddItem(ctx, it); !ok || err != nil {
		t.Fatal(ok, err)
	}
	if ok, err := s.AddItem(ctx, it); ok || err != nil {
		t.Fatal("same file was queued twice")
	}
	due, err := s.Due(ctx, Immich, now, 10)
	if err != nil || len(due) != 1 {
		t.Fatal(due, err)
	}
	if err := s.Delivered(ctx, due[0].ID, Immich, "asset", now); err != nil {
		t.Fatal(err)
	}
	later := now.Add(time.Minute)
	_ = s.SetDelivery(ctx, due[0].ID, Google, Delivery{State: Pending, Attempts: 1, NextAt: later, Error: "x"}, now)
	if due, _ := s.Due(ctx, Google, now, 10); len(due) != 0 {
		t.Fatal("postponed delivery is due")
	}
	if at, _ := s.NextDue(ctx, Google); at.UnixMilli() != later.UnixMilli() {
		t.Fatal("wrong next time", at)
	}
	if need, _ := s.FileNeeded(ctx, "s"); !need {
		t.Fatal("file dropped too early")
	}
	_ = s.SetDelivery(ctx, due[0].ID, Google, Delivery{State: Failed, Error: "x"}, now)
	l, _ := s.Link(ctx, id)
	if l.Total != 1 || l.Failed != 1 || l.Pending != 0 {
		t.Fatalf("%+v", l)
	}
	_ = s.Retry(ctx, 0, now)
	if due, _ := s.Due(ctx, Google, now, 10); len(due) != 1 {
		t.Fatal("retry did not queue the item")
	}
	if a, _ := s.AssetForFile(ctx, "s"); a != "asset" {
		t.Fatal(a)
	}
	if err := s.DeleteLink(ctx, id); err != nil {
		t.Fatal(err)
	}
	if c, _ := s.QueueCounts(ctx); c.Pending != 0 {
		t.Fatal("deliveries outlived their pair")
	}
}

func TestHandoff(t *testing.T) {
	ctx, s, now := context.Background(), open(t), time.Now()
	id, err := s.AddLink(ctx, Link{ImmichID: "i", GoogleMode: Handoff, GoogleID: "h", CreatedAt: now})
	if err != nil {
		t.Fatal(err)
	}
	link, _ := s.Link(ctx, id)
	_, _ = s.AddItem(ctx, Item{LinkID: id, SHA1: "s", CreatedAt: now, Immich: Delivery{State: Done}, Google: Delivery{State: link.GoogleState()}})
	if due, _ := s.Due(ctx, Google, now, 9); len(due) != 0 {
		t.Fatal("the server would try to deliver a hand-off")
	}
	w, _ := s.Waiting(ctx, id, 9)
	if len(w) != 1 {
		t.Fatal(w)
	}
	if err := s.HandedOver(ctx, id+1, []int64{w[0].ID}, now); err != nil {
		t.Fatal(err)
	}
	if c, _ := s.QueueCounts(ctx); c.Manual != 1 {
		t.Fatal("confirmed through the wrong pair")
	}
	_ = s.HandedOver(ctx, id, []int64{w[0].ID}, now)
	if c, _ := s.QueueCounts(ctx); c.Manual != 0 {
		t.Fatal("still waiting after confirmation")
	}
	_ = s.Requeue(ctx, id, "s", now)
	it, _ := s.Item(ctx, w[0].ID)
	if it.Google.State != Manual || it.Immich.State != Pending {
		t.Fatalf("%+v", it)
	}
}
