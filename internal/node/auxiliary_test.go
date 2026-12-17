package node

import (
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ruiange/sing-box-panel/internal/node/v2raywire"
	"google.golang.org/grpc"
)

type fakeStatsServiceServer struct {
	startedAt atomic.Int64 // unix seconds
}

func (s *fakeStatsServiceServer) register(srv *grpc.Server) {
	srv.RegisterService(&grpc.ServiceDesc{
		ServiceName: "v2ray.core.app.stats.command.StatsService",
		HandlerType: (*any)(nil),
		Methods: []grpc.MethodDesc{
			{
				MethodName: "GetSysStats",
				Handler: func(_ any, ctx context.Context, dec func(any) error, _ grpc.UnaryServerInterceptor) (any, error) {
					var req v2raywire.SysStatsRequest
					if err := dec(&req); err != nil {
						return nil, err
					}
					uptime := max(int64(0), time.Now().Unix()-s.startedAt.Load())
					return &v2raywire.SysStatsResponse{Uptime: uint32(uptime)}, nil
				},
			},
			{
				MethodName: "QueryStats",
				Handler: func(_ any, ctx context.Context, dec func(any) error, _ grpc.UnaryServerInterceptor) (any, error) {
					var req v2raywire.QueryStatsRequest
					if err := dec(&req); err != nil {
						return nil, err
					}
					return &v2raywire.QueryStatsResponse{}, nil
				},
			},
		},
	}, s)
}

func startFakeGRPCStats(t *testing.T) (string, *fakeStatsServiceServer) {
	t.Helper()
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	srv := grpc.NewServer()
	handler := &fakeStatsServiceServer{}
	handler.startedAt.Store(time.Now().Add(-5 * time.Second).Unix())
	handler.register(srv)
	go func() { _ = srv.Serve(ln) }()
	t.Cleanup(func() {
		srv.Stop()
		_ = ln.Close()
	})
	return ln.Addr().String(), handler
}

func startFakeLoopbackAuxHTTP(t *testing.T, expectedSecret string) (string, *atomic.Int64) {
	t.Helper()
	var startedNano atomic.Int64
	startedNano.Store(time.Now().Add(-5 * time.Second).UnixNano())
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer "+expectedSecret {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		ts := time.Unix(0, startedNano.Load()).UTC()
		switch r.URL.Path {
		case "/health":
			_ = json.NewEncoder(w).Encode(loopbackHealthPayload{StartedAt: ts, Status: "ok"})
		case "/stats":
			_ = json.NewEncoder(w).Encode(loopbackStatsPayload{StartedAt: ts, ReadAt: time.Now().UTC(), Counters: map[string]Counters{}})
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)
	return strings.TrimPrefix(srv.URL, "http://"), &startedNano
}

func testMultiProtocolProfiles(base int, dir string) *Profiles {
	p := NewProfiles(base)
	p.SSBaseKey = base64.StdEncoding.EncodeToString(make([]byte, 16))
	p.ShadowSSBaseKey = base64.StdEncoding.EncodeToString(make([]byte, 16))
	p.SnellV5PSK = "snell-v5-test-psk"
	p.SnellV6PSK = "snell-v6-test-psk"
	p.WireGuardPrivateKey = base64.StdEncoding.EncodeToString(make([]byte, 32))
	p.WireGuardPublicKey = base64.StdEncoding.EncodeToString(make([]byte, 32))
	p.TLSName = "panel-node.invalid"
	p.TLSCertificatePath = filepath.Join(dir, "cert.pem")
	p.TLSKeyPath = filepath.Join(dir, "key.pem")
	p.OpenVPNCACertPath = filepath.Join(dir, "ca.pem")
	p.OpenVPNServerCertPath = filepath.Join(dir, "ovpn-cert.pem")
	p.OpenVPNServerKeyPath = filepath.Join(dir, "ovpn-key.pem")
	p.OpenVPNTLSCryptKeyPath = filepath.Join(dir, "tls-crypt.key")
	return &p
}

func TestRenderAuxiliaryBundlesZeroAndMultiDevice(t *testing.T) {
	dir := t.TempDir()
	key, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	priv := base64.RawURLEncoding.EncodeToString(key.Bytes())
	cfg := Config{
		BinaryPath:        "/bin/true",
		ConfigPath:        filepath.Join(dir, "node.json"),
		StatsAddress:      "127.0.0.1:10085",
		Listen:            "127.0.0.1",
		ListenPort:        8443,
		ServerName:        "www.example.com",
		HandshakeServer:   "www.example.com",
		HandshakePort:     443,
		RealityPrivateKey: priv,
		RealityShortID:    "13a187b4",
		Profiles:          testMultiProtocolProfiles(8443, dir),
	}

	devices := []Device{
		{ID: "e46ecf38-e61c-4ce6-9e5a-9ce253f21b72", UUID: "840b0ebd-4ea7-4e1e-90d3-b40e45510fb2", TunnelSlot: 2},
		{ID: "a1b2c3d4-e5f6-4789-8abc-def012345678", UUID: "99999999-4444-4444-8444-111111111111", TunnelSlot: 1},
	}

	for _, id := range AllAuxiliaryServices {
		svc := AuxiliaryService{
			ID:           id,
			BinaryPath:   "/bin/true",
			ConfigPath:   filepath.Join(dir, string(id)),
			StatsAddress: "127.0.0.1:10086",
		}
		for label, devs := range map[string][]Device{"zero": nil, "two": devices} {
			bundle, err := renderAuxiliaryBundle(cfg, svc, devs)
			if err != nil {
				t.Fatalf("renderAuxiliaryBundle(%s, %s) failed: %v", id, label, err)
			}
			if id == ServiceTrustTunnel {
				if !bundle.isDir {
					t.Fatalf("trusttunnel bundle should be directory")
				}
				for _, f := range []string{"vpn.toml", "hosts.toml", "credentials.toml", "rules.toml"} {
					if len(bundle.files[f]) == 0 {
						t.Fatalf("trusttunnel (%s) missing %s", label, f)
					}
				}
				if !strings.Contains(string(bundle.files["vpn.toml"]), "allow_private_network_connections = false") {
					t.Fatalf("trusttunnel missing private network block")
				}
				if !strings.Contains(string(bundle.files["vpn.toml"]), "[listen_protocols.http1]") {
					t.Fatalf("trusttunnel missing [listen_protocols.http1]")
				}
			} else {
				var parsed map[string]any
				if err := json.Unmarshal(bundle.files[""], &parsed); err != nil {
					t.Fatalf("invalid JSON for %s (%s): %v", id, label, err)
				}
				if id == ServiceXray && !strings.Contains(string(bundle.files[""]), `"127.0.0.0/8"`) {
					t.Fatalf("xray missing private IP block rules")
				}
			}
		}
	}
}

func TestAuxiliaryPreFlightFailurePreservesAllConfigs(t *testing.T) {
	dir := t.TempDir()
	key, _ := ecdh.X25519().GenerateKey(rand.Reader)
	priv := base64.RawURLEncoding.EncodeToString(key.Bytes())

	primaryStats, _ := startFakeGRPCStats(t)
	mieruStats, _ := startFakeLoopbackAuxHTTP(t, auxiliaryStatsSecret(priv, ServiceMieru))
	juicityStats, _ := startFakeLoopbackAuxHTTP(t, auxiliaryStatsSecret(priv, ServiceJuicity))

	primaryCfgPath := filepath.Join(dir, "node.json")
	mieruCfgPath := filepath.Join(dir, "mieru.json")
	juicityCfgPath := filepath.Join(dir, "juicity.json")
	origPrimary := []byte(`{"sentinel":"primary-orig"}`)
	origMieru := []byte(`{"sentinel":"mieru-orig"}`)
	origJuicity := []byte(`{"sentinel":"juicity-orig"}`)
	_ = os.WriteFile(primaryCfgPath, origPrimary, 0600)
	_ = os.WriteFile(mieruCfgPath, origMieru, 0600)
	_ = os.WriteFile(juicityCfgPath, origJuicity, 0600)

	// Fake binary that succeeds check; second aux uses /usr/bin/false to fail pre-flight check.
	okCheck := filepath.Join(dir, "ok-check.sh")
	_ = os.WriteFile(okCheck, []byte("#!/bin/sh\nexit 0\n"), 0700)
	failCheck := filepath.Join(dir, "fail-check.sh")
	_ = os.WriteFile(failCheck, []byte("#!/bin/sh\nexit 1\n"), 0700)

	n, err := New(Config{
		BinaryPath:        okCheck,
		ConfigPath:        primaryCfgPath,
		StatsAddress:      primaryStats,
		Listen:            "127.0.0.1",
		ListenPort:        18443,
		ServerName:        "www.example.com",
		HandshakeServer:   "www.example.com",
		HandshakePort:     443,
		RealityPrivateKey: priv,
		RealityShortID:    "13a187b4",
		ReloadCommand:     []string{failCheck}, // must NEVER be invoked!
		Profiles:          testMultiProtocolProfiles(18443, dir),
		Auxiliary: []AuxiliaryService{
			{
				ID:            ServiceMieru,
				BinaryPath:    okCheck,
				ConfigPath:    mieruCfgPath,
				StatsAddress:  mieruStats,
				ReloadCommand: []string{failCheck},
			},
			{
				ID:            ServiceJuicity,
				BinaryPath:    failCheck,
				ConfigPath:    juicityCfgPath,
				StatsAddress:  juicityStats,
				ReloadCommand: []string{failCheck},
			},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer n.Close()

	reloaded, err := n.Apply(context.Background(), []Device{
		{ID: "e46ecf38-e61c-4ce6-9e5a-9ce253f21b72", UUID: "840b0ebd-4ea7-4e1e-90d3-b40e45510fb2", TunnelSlot: 1},
	})
	if err == nil || reloaded {
		t.Fatalf("expected pre-flight failure with reloaded=false, got reloaded=%v err=%v", reloaded, err)
	}
	for path, want := range map[string][]byte{
		primaryCfgPath: origPrimary,
		mieruCfgPath:   origMieru,
		juicityCfgPath: origJuicity,
	} {
		got, err := os.ReadFile(path)
		if err != nil || !bytes.Equal(got, want) {
			t.Fatalf("config %s mutated on pre-flight failure: got %q want %q", filepath.Base(path), got, want)
		}
	}
}

func TestAuxiliaryReloadFailureRollsBackPrimaryAndPreviousServices(t *testing.T) {
	dir := t.TempDir()
	key, _ := ecdh.X25519().GenerateKey(rand.Reader)
	priv := base64.RawURLEncoding.EncodeToString(key.Bytes())

	primaryStatsAddr, primaryHandler := startFakeGRPCStats(t)
	mieruStatsAddr, mieruStarted := startFakeLoopbackAuxHTTP(t, auxiliaryStatsSecret(priv, ServiceMieru))
	juicityStatsAddr, _ := startFakeLoopbackAuxHTTP(t, auxiliaryStatsSecret(priv, ServiceJuicity))

	// Use a control HTTP endpoint so reload scripts can bump the fake service start time!
	var primaryReloads, mieruReloads atomic.Int32
	ctl := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/bump-primary":
			primaryReloads.Add(1)
			primaryHandler.startedAt.Store(time.Now().Unix())
		case "/bump-mieru":
			mieruReloads.Add(1)
			mieruStarted.Store(time.Now().UnixNano())
		}
		w.WriteHeader(http.StatusOK)
	}))
	t.Cleanup(ctl.Close)

	okCheck := filepath.Join(dir, "ok-check.sh")
	_ = os.WriteFile(okCheck, []byte("#!/bin/sh\nexit 0\n"), 0700)
	failReload := filepath.Join(dir, "fail-reload.sh")
	_ = os.WriteFile(failReload, []byte("#!/bin/sh\nexit 1\n"), 0700)

	// Simple reload helper using curl or a tiny Go/sh trigger via /bin/sh + python3/curl.
	// Better yet, use a dedicated reload script that hits ctl.URL using python3 or curl?
	// Let's make it dependency-free by letting the reload script touch a marker file watched by a goroutine!
	primaryTrigger := filepath.Join(dir, "trigger-primary")
	mieruTrigger := filepath.Join(dir, "trigger-mieru")
	doneWatch := make(chan struct{})
	go func() {
		ticker := time.NewTicker(20 * time.Millisecond)
		defer ticker.Stop()
		for {
			select {
			case <-doneWatch:
				return
			case <-ticker.C:
				if _, err := os.Stat(primaryTrigger); err == nil {
					_ = os.Remove(primaryTrigger)
					primaryReloads.Add(1)
					primaryHandler.startedAt.Store(time.Now().Unix())
				}
				if _, err := os.Stat(mieruTrigger); err == nil {
					_ = os.Remove(mieruTrigger)
					mieruReloads.Add(1)
					mieruStarted.Store(time.Now().UnixNano())
				}
			}
		}
	}()
	t.Cleanup(func() { close(doneWatch) })

	primaryReloadScript := filepath.Join(dir, "reload-primary.sh")
	_ = os.WriteFile(primaryReloadScript, []byte("#!/bin/sh\ntouch "+primaryTrigger+"\n"), 0700)
	mieruReloadScript := filepath.Join(dir, "reload-mieru.sh")
	_ = os.WriteFile(mieruReloadScript, []byte("#!/bin/sh\ntouch "+mieruTrigger+"\n"), 0700)

	primaryCfgPath := filepath.Join(dir, "node.json")
	mieruCfgPath := filepath.Join(dir, "mieru.json")
	juicityCfgPath := filepath.Join(dir, "juicity.json")
	origPrimary := []byte(`{"sentinel":"primary-orig"}`)
	origMieru := []byte(`{"sentinel":"mieru-orig"}`)
	origJuicity := []byte(`{"sentinel":"juicity-orig"}`)
	_ = os.WriteFile(primaryCfgPath, origPrimary, 0600)
	_ = os.WriteFile(mieruCfgPath, origMieru, 0600)
	_ = os.WriteFile(juicityCfgPath, origJuicity, 0600)

	n, err := New(Config{
		BinaryPath:        okCheck,
		ConfigPath:        primaryCfgPath,
		StatsAddress:      primaryStatsAddr,
		Listen:            "127.0.0.1",
		ListenPort:        19443,
		ServerName:        "www.example.com",
		HandshakeServer:   "www.example.com",
		HandshakePort:     443,
		RealityPrivateKey: priv,
		RealityShortID:    "13a187b4",
		ReloadCommand:     []string{primaryReloadScript},
		Profiles:          testMultiProtocolProfiles(19443, dir),
		Auxiliary: []AuxiliaryService{
			{
				ID:            ServiceMieru,
				BinaryPath:    okCheck,
				ConfigPath:    mieruCfgPath,
				StatsAddress:  mieruStatsAddr,
				ReloadCommand: []string{mieruReloadScript},
			},
			{
				ID:            ServiceJuicity,
				BinaryPath:    okCheck,
				ConfigPath:    juicityCfgPath,
				StatsAddress:  juicityStatsAddr,
				ReloadCommand: []string{failReload}, // FAILS reload -> must roll back primary + mieru + juicity!
			},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer n.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	reloaded, err := n.Apply(ctx, []Device{
		{ID: "e46ecf38-e61c-4ce6-9e5a-9ce253f21b72", UUID: "840b0ebd-4ea7-4e1e-90d3-b40e45510fb2", TunnelSlot: 1},
	})
	if err == nil {
		t.Fatalf("expected reload failure from juicity")
	}
	if !reloaded {
		t.Fatalf("expected reloaded=true because primary/mieru reloaded and rolled back")
	}
	if primaryReloads.Load() != 2 {
		t.Fatalf("primary reloads = %d, want 2 (apply + rollback)", primaryReloads.Load())
	}
	if mieruReloads.Load() != 2 {
		t.Fatalf("mieru reloads = %d, want 2 (apply + rollback)", mieruReloads.Load())
	}
	for path, want := range map[string][]byte{
		primaryCfgPath: origPrimary,
		mieruCfgPath:   origMieru,
		juicityCfgPath: origJuicity,
	} {
		got, err := os.ReadFile(path)
		if err != nil || !bytes.Equal(got, want) {
			t.Fatalf("config %s not restored on rollback: got %q want %q", filepath.Base(path), got, want)
		}
	}
}
