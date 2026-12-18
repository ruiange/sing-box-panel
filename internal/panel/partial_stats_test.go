package panel

import (
	"context"
	"errors"
	"path/filepath"
	"testing"
	"time"

	"github.com/ruiange/sing-box-panel/internal/node"
	"github.com/ruiange/sing-box-panel/internal/store"
)

type partialTestNode struct {
	snapshot node.Snapshot
	err      error
}

func (n *partialTestNode) Collect(context.Context) (node.Snapshot, error)   { return n.snapshot, n.err }
func (*partialTestNode) Apply(context.Context, []node.Device) (bool, error) { return false, nil }

func TestPartialCollectionPersistsHealthyTrafficAndBlocksChanges(t *testing.T) {
	ctx := context.Background()
	db, err := store.Open(filepath.Join(t.TempDir(), "panel.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	now := time.Now().UTC()
	if err := db.CreateDevice(ctx, store.Device{ID: liveTestDevice, UUID: liveTestDevice, Name: "device", Enabled: true, SubscriptionToken: "test-token", CreatedAt: now}); err != nil {
		t.Fatal(err)
	}
	outage := errors.New("auxiliary unavailable")
	managed := &partialTestNode{err: outage, snapshot: node.Snapshot{
		ReadAt: now, Services: []node.ServiceSnapshot{{
			ServiceID: node.ServiceSingBox, StartedAt: now.Add(-time.Hour), ReadAt: now,
			Counters: map[string]node.Counters{liveTestDevice: {Upload: 100}},
		}},
	}}
	service := NewService(db, managed, Config{PollInterval: 15 * time.Second, Zone: time.UTC}, nil)
	if err := service.sampleLocked(ctx, false); !errors.Is(err, outage) {
		t.Fatalf("expected outage, got %v", err)
	}
	if service.status != "error" {
		t.Fatalf("expected error status, got %s", service.status)
	}
	if err := service.changeDevice(ctx, store.Device{}, store.Device{ID: "new"}, true); !errors.Is(err, outage) {
		t.Fatalf("device creation should remain blocked during outage: %v", err)
	}
	managed.snapshot.Services[0].ReadAt = now.Add(2 * time.Second)
	managed.snapshot.ReadAt = now.Add(2 * time.Second)
	managed.snapshot.Services[0].Counters[liveTestDevice] = node.Counters{Upload: 150}
	managed.err = nil
	if err := service.sampleLocked(ctx, true); err != nil {
		t.Fatal(err)
	}
	traffic, err := db.Traffic(ctx, now.Add(2*time.Second), 1, time.UTC)
	if err != nil {
		t.Fatal(err)
	}
	if traffic.Totals.All.Upload != 150 {
		t.Fatalf("expected 150 bytes without double counting, got %+v", traffic.Totals.All)
	}
}
