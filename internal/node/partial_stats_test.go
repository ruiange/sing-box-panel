package node

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestCollectKeepsHealthyServicesWhenAnotherFails(t *testing.T) {
	address, _ := startFakeGRPCStats(t)
	conn, err := newStatsConnection(address)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	auxAddress, _ := startFakeLoopbackAuxHTTP(t, "secret")
	broken := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
	}))
	defer broken.Close()
	n := &Node{conn: conn, aux: []*auxiliaryRuntime{
		{cfg: AuxiliaryService{ID: ServiceMieru, StatsAddress: strings.TrimPrefix(broken.URL, "http://")}, httpClient: broken.Client()},
		{cfg: AuxiliaryService{ID: ServiceJuicity, StatsAddress: auxAddress}, httpClient: http.DefaultClient, secret: "secret"},
	}}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	snap, err := n.Collect(ctx)
	if err == nil || !strings.Contains(err.Error(), string(ServiceMieru)) {
		t.Fatalf("expected failed service in error, got %v", err)
	}
	if len(snap.Services) != 2 || snap.Services[0].ServiceID != ServiceSingBox || snap.Services[1].ServiceID != ServiceJuicity {
		t.Fatalf("healthy snapshots missing: %+v", snap.Services)
	}
	// The primary can fail independently as well.
	if err := conn.Close(); err != nil {
		t.Fatal(err)
	}
	snap, err = n.Collect(ctx)
	if err == nil || !strings.Contains(err.Error(), string(ServiceSingBox)) || len(snap.Services) != 1 || snap.Services[0].ServiceID != ServiceJuicity {
		t.Fatalf("expected healthy auxiliary snapshot with primary failure, got %+v, %v", snap, err)
	}
}
