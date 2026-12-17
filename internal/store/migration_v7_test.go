package store

import (
	"context"
	"database/sql"
	"path/filepath"
	"testing"
	"time"
)

func TestMigrateV6ToV7PreservesHistoryAndIsolatesServices(t *testing.T) {
	ctx := context.Background()
	dbPath := filepath.Join(t.TempDir(), "panel.db")

	// Create a realistic v6 database as produced by v0.1.16.
	rawDB, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	startedAt := time.Date(2026, 6, 1, 10, 0, 0, 0, time.UTC)
	collectedAt := time.Date(2026, 6, 1, 10, 5, 0, 0, time.UTC)
	_, err = rawDB.ExecContext(ctx, `
		CREATE TABLE devices (
			id TEXT PRIMARY KEY NOT NULL,
			name TEXT NOT NULL,
			enabled INTEGER NOT NULL CHECK (enabled IN (0, 1)),
			uuid TEXT NOT NULL UNIQUE,
			subscription_token TEXT NOT NULL UNIQUE,
			created_at TEXT NOT NULL
		) STRICT;
		CREATE TABLE traffic_cursor (
			device_id TEXT PRIMARY KEY NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
			upload INTEGER NOT NULL CHECK (upload >= 0),
			download INTEGER NOT NULL CHECK (download >= 0)
		) STRICT;
		CREATE TABLE traffic_daily (
			device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
			day TEXT NOT NULL,
			upload INTEGER NOT NULL CHECK (upload >= 0),
			download INTEGER NOT NULL CHECK (download >= 0),
			PRIMARY KEY (device_id, day)
		) STRICT;
		CREATE INDEX traffic_daily_by_day ON traffic_daily(day);
		CREATE TABLE collector_state (
			id INTEGER PRIMARY KEY CHECK (id = 1),
			started_at TEXT,
			collected_at TEXT
		) STRICT;
		CREATE TABLE traffic_observed_hours (
			hour_start INTEGER PRIMARY KEY
		) STRICT;
		CREATE TABLE traffic_hourly (
			device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
			hour_start INTEGER NOT NULL REFERENCES traffic_observed_hours(hour_start),
			upload INTEGER NOT NULL CHECK (upload >= 0),
			download INTEGER NOT NULL CHECK (download >= 0),
			PRIMARY KEY (device_id, hour_start)
		) STRICT;
		CREATE INDEX traffic_hourly_by_hour ON traffic_hourly(hour_start);
		CREATE TABLE traffic_hourly_state (
			id INTEGER PRIMARY KEY CHECK (id = 1),
			since TEXT
		) STRICT;
		CREATE TABLE device_activity (
			device_id TEXT PRIMARY KEY NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
			last_active_at TEXT NOT NULL
		) STRICT;
		CREATE TABLE device_destinations (
			device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
			connection_id TEXT NOT NULL,
			address TEXT NOT NULL,
			last_seen_at TEXT NOT NULL,
			PRIMARY KEY (device_id, connection_id)
		) STRICT;
		CREATE INDEX device_destinations_by_recency ON device_destinations(device_id, last_seen_at DESC, connection_id DESC);
		CREATE TABLE site_settings (
			id INTEGER PRIMARY KEY CHECK (id = 1),
			title TEXT NOT NULL
		) STRICT;

		INSERT INTO site_settings(id, title) VALUES (1, '自定义标题');
		INSERT INTO devices(id, name, enabled, uuid, subscription_token, created_at) VALUES
			('dev-b', 'MacBook', 1, '22222222-2222-4222-8222-222222222222', 'tok-b', '2026-06-01T09:00:00.000000000Z'),
			('dev-a', 'iPhone', 1, '11111111-1111-4111-8111-111111111111', 'tok-a', '2026-06-01T08:00:00.000000000Z');
		INSERT INTO traffic_daily(device_id, day, upload, download) VALUES ('dev-a', '2026-06-01', 1000, 2000);
		INSERT INTO traffic_cursor(device_id, upload, download) VALUES ('dev-a', 1000, 2000);
		INSERT INTO collector_state(id, started_at, collected_at) VALUES (1, ?, ?);
		INSERT INTO traffic_hourly_state(id, since) VALUES (1, ?);
		PRAGMA user_version = 6;
	`, startedAt.Format(time.RFC3339Nano), collectedAt.Format(time.RFC3339Nano), collectedAt.Format(time.RFC3339Nano))
	if err != nil {
		t.Fatal(err)
	}
	if err := rawDB.Close(); err != nil {
		t.Fatal(err)
	}

	// Open with current Store (migrates v6 -> v7).
	s, err := Open(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()

	// Verify site title preserved.
	title, err := s.SiteTitle(ctx)
	if err != nil || title != "自定义标题" {
		t.Fatalf("site title = %q, %v; want 自定义标题", title, err)
	}

	// Verify deterministic tunnel_slot backfill in (created_at, id) order.
	devices, err := s.ListDevices(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if len(devices) != 2 || devices[0].ID != "dev-a" || devices[0].TunnelSlot != 1 || devices[1].ID != "dev-b" || devices[1].TunnelSlot != 2 {
		t.Fatalf("unexpected migrated devices/slots: %+v", devices)
	}

	// New device receives next unique tunnel_slot = 3.
	if err := s.CreateDevice(ctx, Device{
		ID: "dev-c", Name: "iPad", Enabled: true,
		UUID: "33333333-3333-4333-8333-333333333333", SubscriptionToken: "tok-c",
		CreatedAt: time.Date(2026, 6, 1, 10, 10, 0, 0, time.UTC),
	}); err != nil {
		t.Fatal(err)
	}
	devC, err := s.GetDevice(ctx, "dev-c")
	if err != nil || devC.TunnelSlot != 3 {
		t.Fatalf("new device tunnel_slot = %d, err = %v; want 3", devC.TunnelSlot, err)
	}

	// Multi-service recording: sing-box continues from migrated cursor (1000/2000 -> 1500/2800 => delta +500/+800),
	// while xray starts fresh (+300/+400).
	zone := time.UTC
	t1 := collectedAt.Add(time.Minute)
	xrayStart := time.Date(2026, 6, 1, 10, 4, 0, 0, time.UTC)
	if err := s.RecordMultiServiceTrafficWithActivity(ctx, []ServiceTrafficSnapshot{
		{ServiceID: "sing-box", StartedAt: startedAt, CollectedAt: t1, Counters: map[string]Counters{"dev-a": {Upload: 1500, Download: 2800}}},
		{ServiceID: "xray", StartedAt: xrayStart, CollectedAt: t1, Counters: map[string]Counters{"dev-a": {Upload: 300, Download: 400}}},
	}, zone, nil); err != nil {
		t.Fatal(err)
	}

	// Now xray restarts (new generation, counters reset to 100/200), while sing-box keeps running (1500/2800 -> 1700/3100 => delta +200/+300).
	// Neither service should double-count or lose the other service's baseline!
	t2 := t1.Add(time.Minute)
	xrayRestart := t1.Add(30 * time.Second)
	if err := s.RecordMultiServiceTrafficWithActivity(ctx, []ServiceTrafficSnapshot{
		{ServiceID: "sing-box", StartedAt: startedAt, CollectedAt: t2, Counters: map[string]Counters{"dev-a": {Upload: 1700, Download: 3100}}},
		{ServiceID: "xray", StartedAt: xrayRestart, CollectedAt: t2, Counters: map[string]Counters{"dev-a": {Upload: 100, Download: 200}}},
	}, zone, nil); err != nil {
		t.Fatal(err)
	}

	traffic, err := s.DeviceTraffic(ctx, t2, 1, zone, "dev-a")
	if err != nil {
		t.Fatal(err)
	}
	// Expected upload: 1000 (pre-migration) + 500 (sb t1) + 300 (xray t1) + 200 (sb t2) + 100 (xray t2 after restart) = 2100
	// Expected download: 2000 + 800 + 400 + 300 + 200 = 3700
	if traffic.Totals.All.Upload != 2100 || traffic.Totals.All.Download != 3700 {
		t.Fatalf("totals = %+v; want Upload=2100 Download=3700", traffic.Totals.All)
	}
}
