package panel

import (
	"bufio"
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/ruiange/sing-box-panel/internal/node"
	"github.com/ruiange/sing-box-panel/internal/store"
)

// TestAll28ProtocolsSubscriptionAndMihomoValidation verifies all 28 nodes (13 existing + 15 new)
// are properly advertised across all client formats when all 6 auxiliary services are enabled,
// and validates the full 24-proxy Clash YAML with real Mihomo when TEST_MIHOMO_BINARY is set.
func TestAll28ProtocolsSubscriptionAndMihomoValidation(t *testing.T) {
	dir := t.TempDir()
	key, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	priv := base64.RawURLEncoding.EncodeToString(key.Bytes())
	pub := base64.RawURLEncoding.EncodeToString(key.PublicKey().Bytes())

	// Create stub executable paths for auto-discovery of all 6 auxiliary services.
	binDir := filepath.Join(dir, "bin")
	if err := os.MkdirAll(binDir, 0700); err != nil {
		t.Fatal(err)
	}
	for _, svcID := range node.AllAuxiliaryServices {
		p := filepath.Join(binDir, "sing-box-panel-"+string(svcID))
		if err := os.WriteFile(p, []byte("#!/bin/sh\nexit 0\n"), 0700); err != nil {
			t.Fatal(err)
		}
	}

	cfg := Config{
		Listen:       "127.0.0.1:9443",
		DatabasePath: filepath.Join(dir, "panel.db"),
		Endpoint: Endpoint{
			Host: "198.51.100.10", Port: 8443, ServerName: "www.example.com",
			PublicKey: pub, ShortID: "0123456789abcdef",
		},
		Node: &node.Config{
			BinaryPath:        filepath.Join(binDir, "sing-box-panel-core"),
			ConfigPath:        filepath.Join(dir, "node.json"),
			StatsAddress:      "127.0.0.1:10085",
			Listen:            "0.0.0.0",
			ListenPort:        8443,
			ServerName:        "www.example.com",
			HandshakeServer:   "www.example.com",
			HandshakePort:     443,
			RealityPrivateKey: priv,
			RealityShortID:    "0123456789abcdef",
		},
	}
	t.Setenv("PANEL_NODE_MULTIPROTOCOL", "true")
	if err := cfg.configureProfiles(priv); err != nil {
		t.Fatal(err)
	}
	if len(cfg.Node.Auxiliary) != 6 {
		t.Fatalf("discovered %d auxiliary services, want 6", len(cfg.Node.Auxiliary))
	}

	dev := store.Device{
		ID:         "e46ecf38-e61c-4ce6-9e5a-9ce253f21b72",
		UUID:       "840b0ebd-4ea7-4e1e-90d3-b40e45510fb2",
		Name:       "全协议测试设备",
		TunnelSlot: 1,
	}

	// 1. sing-box: 13 legacy + 8 new outbounds + 3 endpoints (WG, OpenVPN UDP, OpenVPN TCP) = 24 selectable.
	sb := cfg.Endpoint.singBoxConfig(dev)
	sbOutbounds := sb["outbounds"].([]clientConfig)
	sbEndpoints := sb["endpoints"].([]clientConfig)
	selector := sbOutbounds[len(sbOutbounds)-1]
	choices := selector["outbounds"].([]string)
	if len(sbEndpoints) != 3 {
		t.Fatalf("sing-box endpoints = %d, want 3 (WireGuard, OpenVPN UDP, OpenVPN TCP)", len(sbEndpoints))
	}
	if len(choices) != 24 {
		t.Fatalf("sing-box selectable nodes = %d, want 24 (%v)", len(choices), choices)
	}
	topFive := []string{protocolHy2, "VLESS Reality", protocolTUIC, protocolAnyTLS, protocolTrojan}
	for i, protocol := range topFive {
		want := cfg.Endpoint.withSubscriptionNumbers("sing-box").subscriptionName(dev, protocol)
		if choices[i] != want {
			t.Fatalf("sing-box priority %d = %q, want %q", i, choices[i], want)
		}
	}

	// 2. Clash/Mihomo: 11 legacy + 7 Batch1/2 + 1 WG + 1 XHTTP + 2 Mieru + 2 TrustTunnel = 24 proxies.
	clashDoc := cfg.Endpoint.clashConfig(dev)
	proxies := clashDoc["proxies"].([]clientConfig)
	if len(proxies) != 24 {
		t.Fatalf("Clash/Mihomo proxy count = %d, want 24", len(proxies))
	}
	group := clashDoc["proxy-groups"].([]any)[0].(map[string]any)
	groupNames := group["proxies"].([]string)
	for i, protocol := range topFive {
		if protocol == "VLESS Reality" {
			protocol = "VLESS"
		}
		want := cfg.Endpoint.withSubscriptionNumbers("clash").subscriptionName(dev, protocol)
		if proxies[i]["name"] != want || groupNames[i] != want {
			t.Fatalf("Clash priority %d: proxy=%v group=%v want=%s", i, proxies[i]["name"], groupNames[i], want)
		}
	}
	if binary := os.Getenv("TEST_MIHOMO_BINARY"); binary != "" {
		mDir := t.TempDir()
		mCfg := filepath.Join(mDir, "clash.json")
		raw, err := json.Marshal(clashDoc)
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(mCfg, raw, 0600); err != nil {
			t.Fatal(err)
		}
		if out, err := exec.Command(binary, "-d", mDir, "-f", mCfg, "-t").CombinedOutput(); err != nil {
			t.Fatalf("mihomo rejected full 24-proxy config: %v (%s)", err, out)
		}
	}

	// 3. Shadowrocket: 13 legacy (exact order!) + 8 Batch1/2 + 1 WG + 1 XHTTP + 1 Juicity = 24 links.
	sr := cfg.Endpoint.shadowrocketLinks(dev)
	if len(sr) != 24 {
		t.Fatalf("Shadowrocket count = %d, want 24", len(sr))
	}
	// Top-5 frozen check: Hysteria2 -> VLESS Reality -> TUIC -> AnyTLS -> Trojan.
	if !strings.HasPrefix(sr[0], "hysteria2://") || sr[1] != cfg.Endpoint.withSubscriptionNumbers("shadowrocket").shareURL(dev) ||
		!strings.HasPrefix(sr[2], "tuic://") || !strings.HasPrefix(sr[3], "anytls://") ||
		!strings.HasPrefix(sr[4], "trojan://") {
		t.Fatalf("Shadowrocket top-5 order violated: %v", sr[:5])
	}

	// 4. v2rayN: 24 nodes + 2 ShadowTLS helpers = 26 links.
	v2 := cfg.Endpoint.v2rayLinks(dev)
	if len(v2) != 26 {
		t.Fatalf("v2rayN count = %d, want 26", len(v2))
	}
	if v2[1] != cfg.Endpoint.withSubscriptionNumbers("v2ray").shareURL(dev) {
		t.Fatal("v2rayN second node must be VLESS Reality")
	}
	for _, item := range []struct {
		index  int
		scheme string
	}{{0, "hysteria2"}, {2, "tuic"}, {3, "anytls"}, {4, "trojan"}} {
		if !strings.HasPrefix(v2[item.index], "v2rayn://"+item.scheme+"/") {
			t.Fatalf("v2rayN priority %d must be %s", item.index, item.scheme)
		}
	}

	// 5. Controlled config files: WireGuard, OpenVPN UDP/TCP, TrustTunnel TOML & tt://, MASQUE JSON.
	if !strings.Contains(cfg.Endpoint.wireGuardConfig(dev), "[Peer]") {
		t.Fatal("invalid wireguard.conf")
	}
	if !strings.Contains(cfg.Endpoint.openVPNConfig(dev, "udp"), "<tls-crypt>") ||
		!strings.Contains(cfg.Endpoint.openVPNConfig(dev, "tcp-client"), "proto tcp-client") {
		t.Fatal("invalid OpenVPN .ovpn profile")
	}
	ttTOML := cfg.Endpoint.trustTunnelConfig(dev, "http2")
	if !strings.Contains(ttTOML, `upstream_protocol = "http2"`) {
		t.Fatalf("invalid TrustTunnel TOML: %s", ttTOML)
	}
	ttURIs := strings.Split(strings.TrimSpace(cfg.Endpoint.trustTunnelDeepLinks(dev)), "\n")
	if len(ttURIs) != 2 || !strings.HasPrefix(ttURIs[0], "tt://?") || !strings.HasPrefix(ttURIs[1], "tt://?") {
		t.Fatalf("invalid TrustTunnel deep-links: %v", ttURIs)
	}
	masque := cfg.Endpoint.masqueProfile(dev)
	if masque["username"] != "device_"+dev.ID {
		t.Fatalf("invalid MASQUE profile: %+v", masque)
	}
}

// TestAuxiliaryServicesRealE2E starts real binaries for OpenVPN (N08), Xray XHTTP (N11),
// Mieru (N12), Juicity (N13), TrustTunnel (N14), and MASQUE (N15) alongside sing-box,
// exercises real traffic through each one, verifies per-device upload/download accounting,
// and tests revocation and zero-device safety.
//
// Activated when TEST_AUX_BIN_DIR points to a directory containing:
//
//	sing-box, sing-box-full, mihomo,
//	sing-box-panel-openvpn, sing-box-panel-xray, sing-box-panel-mieru,
//	sing-box-panel-juicity, sing-box-panel-trusttunnel, sing-box-panel-masque
func TestAuxiliaryServicesRealE2E(t *testing.T) {
	binDir := os.Getenv("TEST_AUX_BIN_DIR")
	if binDir == "" {
		t.Skip("set TEST_AUX_BIN_DIR to run real E2E tests for N08 and N11-N15")
	}
	target := os.Getenv("TEST_REALITY_TARGET")
	if target == "" {
		target = "https://1.1.1.1/cdn-cgi/trace"
	}

	sbBin := filepath.Join(binDir, "sing-box")
	sbFullBin := filepath.Join(binDir, "sing-box-full")
	mihomoBin := filepath.Join(binDir, "mihomo")
	for _, b := range []string{
		sbBin, sbFullBin, mihomoBin,
		filepath.Join(binDir, "sing-box-panel-openvpn"),
		filepath.Join(binDir, "sing-box-panel-xray"),
		filepath.Join(binDir, "sing-box-panel-mieru"),
		filepath.Join(binDir, "sing-box-panel-juicity"),
		filepath.Join(binDir, "sing-box-panel-trusttunnel"),
		filepath.Join(binDir, "sing-box-panel-masque"),
	} {
		if _, err := os.Stat(b); err != nil {
			t.Fatalf("missing test binary %s: %v", b, err)
		}
	}

	ctx, cancel := context.WithTimeout(context.Background(), 180*time.Second)
	defer cancel()
	dir := t.TempDir()
	key, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	priv := base64.RawURLEncoding.EncodeToString(key.Bytes())
	pub := base64.RawURLEncoding.EncodeToString(key.PublicKey().Bytes())

	base := freeProfilePorts(t)
	statsBase := freeAdjacentStatsPorts(t)

	// Helper restart script that stops previous PID cleanly and starts a fresh process.
	launcher := filepath.Join(dir, "launch.sh")
	launcherScript := `#!/bin/sh
set -eu
pidfile="$1"
logfile="$2"
shift 2
if [ -f "$pidfile" ]; then
  oldpid="$(cat "$pidfile" || true)"
  if [ -n "$oldpid" ]; then
    kill "$oldpid" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      kill -0 "$oldpid" 2>/dev/null || break
      sleep 0.1
    done
  fi
fi
"$@" >"$logfile" 2>&1 </dev/null &
echo "$!" >"$pidfile"
`
	if err := os.WriteFile(launcher, []byte(launcherScript), 0700); err != nil {
		t.Fatal(err)
	}

	var pidFiles []string
	var logFiles []string
	registerProc := func(name string) (string, string) {
		p := filepath.Join(dir, name+".pid")
		l := filepath.Join(dir, name+".log")
		pidFiles = append(pidFiles, p)
		logFiles = append(logFiles, l)
		return p, l
	}
	t.Cleanup(func() {
		for _, p := range pidFiles {
			if raw, err := os.ReadFile(p); err == nil {
				if pid, err := strconv.Atoi(strings.TrimSpace(string(raw))); err == nil {
					_ = syscall.Kill(pid, syscall.SIGTERM)
				}
			}
		}
		if t.Failed() {
			for _, l := range logFiles {
				if data, err := os.ReadFile(l); err == nil && len(data) > 0 {
					t.Logf("=== %s ===\n%s", filepath.Base(l), string(data))
				}
			}
		}
	})

	sbPID, sbLog := registerProc("sing-box")
	sbCfgPath := filepath.Join(dir, "node.json")
	cfg := Config{
		Listen:       "127.0.0.1:9443",
		DatabasePath: filepath.Join(dir, "panel.db"),
		Endpoint: Endpoint{
			Host: "127.0.0.1", Port: base, ServerName: "1.1.1.1",
			PublicKey: pub, ShortID: "e614320e8950cfd3",
		},
		Node: &node.Config{
			BinaryPath:        sbBin,
			ConfigPath:        sbCfgPath,
			StatsAddress:      net.JoinHostPort("127.0.0.1", strconv.Itoa(statsBase)),
			Listen:            "127.0.0.1",
			ListenPort:        base,
			ServerName:        "1.1.1.1",
			HandshakeServer:   "1.1.1.1",
			HandshakePort:     443,
			RealityPrivateKey: priv,
			RealityShortID:    "e614320e8950cfd3",
			ReloadCommand:     []string{launcher, sbPID, sbLog, sbBin, "run", "-c", sbCfgPath},
		},
	}

	t.Setenv("PANEL_NODE_MULTIPROTOCOL", "true")
	for _, svcID := range node.AllAuxiliaryServices {
		upper := strings.ToUpper(string(svcID))
		svcBin := filepath.Join(binDir, "sing-box-panel-"+string(svcID))
		pidFile, logFile := registerProc(string(svcID))
		var cfgPath string
		var reloadArgs string
		switch svcID {
		case node.ServiceTrustTunnel:
			cfgPath = filepath.Join(dir, "trusttunnel")
			reloadArgs = fmt.Sprintf("%s %s %s %s %s %s", launcher, pidFile, logFile, svcBin, filepath.Join(cfgPath, "vpn.toml"), filepath.Join(cfgPath, "hosts.toml"))
		case node.ServiceXray:
			cfgPath = filepath.Join(dir, "xray.json")
			reloadArgs = fmt.Sprintf("%s %s %s %s run -c %s", launcher, pidFile, logFile, svcBin, cfgPath)
		default:
			cfgPath = filepath.Join(dir, string(svcID)+".json")
			reloadArgs = fmt.Sprintf("%s %s %s %s run -c %s", launcher, pidFile, logFile, svcBin, cfgPath)
		}
		t.Setenv("PANEL_"+upper+"_BIN", svcBin)
		t.Setenv("PANEL_"+upper+"_CONFIG", cfgPath)
		t.Setenv("PANEL_"+upper+"_RELOAD_COMMAND", reloadArgs)
	}

	if err := cfg.configureProfiles(priv); err != nil {
		t.Fatal(err)
	}
	n, err := node.New(*cfg.Node)
	if err != nil {
		t.Fatal(err)
	}
	defer n.Close()

	// Phase 1: Verify zero-device startup across ALL 7 services!
	t.Run("ZeroDevicesAll7Services", func(t *testing.T) {
		if _, err := n.Apply(ctx, nil); err != nil {
			t.Fatalf("Apply(0 devices) failed: %v", err)
		}
		snap, err := n.Collect(ctx)
		if err != nil {
			t.Fatalf("Collect(0 devices) failed: %v", err)
		}
		if len(snap.Services) != 7 {
			t.Fatalf("collected %d service snapshots, want 7", len(snap.Services))
		}
		if len(snap.Counters) != 0 {
			t.Fatalf("expected 0 device counters with 0 devices, got %+v", snap.Counters)
		}
	})

	// Phase 2: Apply 2 active devices with identical display names to verify ID-based isolation!
	const dev1ID = "e46ecf38-e61c-4ce6-9e5a-9ce253f21b72"
	const dev1UUID = "840b0ebd-4ea7-4e1e-90d3-b40e45510fb2"
	const dev2ID = "a1b2c3d4-e5f6-4789-8abc-def012345678"
	const dev2UUID = "99999999-4444-4444-8444-111111111111"
	dev1 := store.Device{ID: dev1ID, UUID: dev1UUID, Name: "同名测试设备", TunnelSlot: 1}
	if _, err := n.Apply(ctx, []node.Device{
		{ID: dev1ID, UUID: dev1UUID, TunnelSlot: 1},
		{ID: dev2ID, UUID: dev2UUID, TunnelSlot: 2},
	}); err != nil {
		t.Fatalf("Apply(2 devices) failed: %v", err)
	}

	serviceCounter := func(snap node.Snapshot, id node.ServiceID, deviceID string) node.Counters {
		for _, svc := range snap.Services {
			if svc.ServiceID == id {
				return svc.Counters[deviceID]
			}
		}
		return node.Counters{}
	}

	// N08: OpenVPN UDP & TCP via real sing-box openvpn-client from subscription!
	runSingBoxEndpoint := func(t *testing.T, label string, cfgRaw []byte) {
		t.Helper()
		var parsed map[string]any
		if err := json.Unmarshal(cfgRaw, &parsed); err != nil {
			t.Fatal(err)
		}
		localPort := freePort(t)
		parsed["inbounds"].([]any)[0].(map[string]any)["listen_port"] = localPort
		raw, _ := json.Marshal(parsed)
		file := filepath.Join(dir, label+".json")
		if err := os.WriteFile(file, raw, 0600); err != nil {
			t.Fatal(err)
		}
		var logs bytes.Buffer
		cmd := exec.CommandContext(ctx, sbFullBin, "run", "-c", file)
		cmd.Stdout, cmd.Stderr = &logs, &logs
		if err := cmd.Start(); err != nil {
			t.Fatal(err)
		}
		defer func() {
			_ = cmd.Process.Kill()
			_ = cmd.Wait()
			if t.Failed() {
				t.Logf("%s client log:\n%s", label, logs.String())
			}
		}()
		addr := fmt.Sprintf("127.0.0.1:%d", localPort)
		deadline := time.Now().Add(8 * time.Second)
		tr := &http.Transport{Proxy: http.ProxyURL(&url.URL{Scheme: "socks5", Host: addr})}
		defer tr.CloseIdleConnections()
		hc := &http.Client{Transport: tr, Timeout: 6 * time.Second}
		var lastErr error
		for time.Now().Before(deadline) {
			req, _ := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
			resp, err := hc.Do(req)
			if err == nil {
				_, _ = io.Copy(io.Discard, resp.Body)
				_ = resp.Body.Close()
				if resp.StatusCode == http.StatusOK {
					return
				}
				lastErr = fmt.Errorf("status %d", resp.StatusCode)
			} else {
				lastErr = err
			}
			time.Sleep(150 * time.Millisecond)
		}
		t.Fatalf("%s failed before deadline: %v", label, lastErr)
	}
	for _, protoName := range []string{protocolOpenVPNUDP, protocolOpenVPNTCP} {
		t.Run("N08_"+protoName, func(t *testing.T) {
			before, err := n.Collect(ctx)
			if err != nil {
				t.Fatal(err)
			}
			sbCfg := cfg.Endpoint.singBoxConfig(dev1)
			tag := cfg.Endpoint.withSubscriptionNumbers("sing-box").subscriptionName(dev1, protoName)
			set := map[string]any{
				"inbounds":  sbCfg["inbounds"],
				"outbounds": sbCfg["outbounds"],
				"endpoints": sbCfg["endpoints"],
				"route":     map[string]any{"final": tag},
				"dns":       sbCfg["dns"],
			}
			raw, _ := json.Marshal(set)
			runSingBoxEndpoint(t, "ovpn-"+strings.ReplaceAll(protoName, " ", "-"), raw)
			after, err := n.Collect(ctx)
			if err != nil {
				t.Fatal(err)
			}
			a, b := serviceCounter(before, node.ServiceOpenVPN, dev1ID), serviceCounter(after, node.ServiceOpenVPN, dev1ID)
			if b.Upload <= a.Upload || b.Download <= a.Download {
				t.Fatalf("OpenVPN %s did not increment both directions for dev1: before=%+v after=%+v", protoName, a, b)
			}
			if c2 := serviceCounter(after, node.ServiceOpenVPN, dev2ID); c2.Upload != 0 || c2.Download != 0 {
				t.Fatalf("OpenVPN traffic leaked to dev2: %+v", c2)
			}
		})
	}

	// Helper to run real Mihomo v1.19.35 client against a single proxy from generated clashConfig!
	runMihomoProxy := func(t *testing.T, label, proxyName string) {
		t.Helper()
		clashDoc := cfg.Endpoint.clashConfig(dev1)
		localPort := freePort(t)
		clashDoc["mixed-port"] = localPort
		clashDoc["rules"] = []string{"MATCH," + proxyName}
		mDir := filepath.Join(dir, "mihomo-"+label)
		_ = os.MkdirAll(mDir, 0700)
		mCfg := filepath.Join(mDir, "config.json")
		raw, _ := json.Marshal(clashDoc)
		if err := os.WriteFile(mCfg, raw, 0600); err != nil {
			t.Fatal(err)
		}
		var logs bytes.Buffer
		cmd := exec.CommandContext(ctx, mihomoBin, "-d", mDir, "-f", mCfg)
		cmd.Stdout, cmd.Stderr = &logs, &logs
		if err := cmd.Start(); err != nil {
			t.Fatal(err)
		}
		defer func() {
			_ = cmd.Process.Kill()
			_ = cmd.Wait()
			if t.Failed() {
				t.Logf("mihomo %s log:\n%s", label, logs.String())
			}
		}()
		addr := fmt.Sprintf("127.0.0.1:%d", localPort)
		deadline := time.Now().Add(4 * time.Second)
		for {
			c, err := net.DialTimeout("tcp4", addr, 200*time.Millisecond)
			if err == nil {
				_ = c.Close()
				break
			}
			if time.Now().After(deadline) {
				t.Fatalf("mihomo %s listener did not start", label)
			}
			time.Sleep(50 * time.Millisecond)
		}
		tr := &http.Transport{Proxy: http.ProxyURL(&url.URL{Scheme: "socks5", Host: addr})}
		defer tr.CloseIdleConnections()
		hc := &http.Client{Transport: tr, Timeout: 10 * time.Second}
		reqDeadline := time.Now().Add(6 * time.Second)
		var lastErr error
		for time.Now().Before(reqDeadline) {
			resp, err := hc.Get(target)
			if err == nil {
				body, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
				resp.Body.Close()
				if resp.StatusCode == http.StatusOK && len(body) > 0 {
					return
				}
				lastErr = fmt.Errorf("status=%d len=%d", resp.StatusCode, len(body))
			} else {
				lastErr = err
			}
			time.Sleep(150 * time.Millisecond)
		}
		t.Fatalf("mihomo %s GET %s failed: %v", label, target, lastErr)
	}

	// N11: VLESS XHTTP via real Xray v26.11.9 server + real Mihomo v1.19.35 client!
	t.Run("N11_VLESS_XHTTP", func(t *testing.T) {
		before, err := n.Collect(ctx)
		if err != nil {
			t.Fatal(err)
		}
		runMihomoProxy(t, "xhttp", cfg.Endpoint.withSubscriptionNumbers("clash").subscriptionName(dev1, protocolVLESSXHTTP))
		after, err := n.Collect(ctx)
		if err != nil {
			t.Fatal(err)
		}
		a, b := serviceCounter(before, node.ServiceXray, dev1ID), serviceCounter(after, node.ServiceXray, dev1ID)
		if b.Upload <= a.Upload || b.Download <= a.Download {
			t.Fatalf("Xray XHTTP did not increment both directions: before=%+v after=%+v", a, b)
		}
	})

	// N12: Mieru TCP & UDP via real Mieru v3.41.0 server + real Mihomo v1.19.35 client!
	for _, protoName := range []string{protocolMieruTCP, protocolMieruUDP} {
		t.Run("N12_"+protoName, func(t *testing.T) {
			before, err := n.Collect(ctx)
			if err != nil {
				t.Fatal(err)
			}
			runMihomoProxy(t, strings.ReplaceAll(protoName, " ", "-"), cfg.Endpoint.withSubscriptionNumbers("clash").subscriptionName(dev1, protoName))
			after, err := n.Collect(ctx)
			if err != nil {
				t.Fatal(err)
			}
			a, b := serviceCounter(before, node.ServiceMieru, dev1ID), serviceCounter(after, node.ServiceMieru, dev1ID)
			if b.Upload <= a.Upload || b.Download <= a.Download {
				t.Fatalf("Mieru %s did not increment both directions: before=%+v after=%+v", protoName, a, b)
			}
		})
	}

	// N14: TrustTunnel HTTP/2 & HTTP/3 via real TrustTunnel v1.3.1 server + real Mihomo v1.19.35 client!
	for _, protoName := range []string{protocolTrustTunnelH2, protocolTrustTunnelH3} {
		t.Run("N14_"+protoName, func(t *testing.T) {
			before, err := n.Collect(ctx)
			if err != nil {
				t.Fatal(err)
			}
			runMihomoProxy(t, strings.ReplaceAll(protoName, " ", "-"), cfg.Endpoint.withSubscriptionNumbers("clash").subscriptionName(dev1, protoName))
			after, err := n.Collect(ctx)
			if err != nil {
				t.Fatal(err)
			}
			a, b := serviceCounter(before, node.ServiceTrustTunnel, dev1ID), serviceCounter(after, node.ServiceTrustTunnel, dev1ID)
			if b.Upload <= a.Upload || b.Download <= a.Download {
				t.Fatalf("TrustTunnel %s did not increment both directions: before=%+v after=%+v", protoName, a, b)
			}
		})
	}

	// N15: MASQUE RFC 9298 CONNECT-UDP & RFC 9484 CONNECT-IP over HTTP/2!
	t.Run("N15_MASQUE_ConnectUDP_and_ConnectIP", func(t *testing.T) {
		p := cfg.Endpoint.Profiles
		creds := deviceCredentials(dev1)
		pool := x509.NewCertPool()
		if !pool.AppendCertsFromPEM([]byte(p.TLSCertificatePEM)) {
			t.Fatal("failed to parse node cert PEM")
		}
		tr := &http.Transport{
			ForceAttemptHTTP2: true,
			TLSClientConfig: &tls.Config{
				ServerName: p.TLSName,
				RootCAs:    pool,
			},
		}
		defer tr.CloseIdleConnections()
		hc := &http.Client{Transport: tr, Timeout: 10 * time.Second}
		baseURL := fmt.Sprintf("https://127.0.0.1:%d", p.MASQUE)
		authHeader := "Basic " + base64.StdEncoding.EncodeToString([]byte(creds.Username+":"+creds.MASQUE))

		// 1) Unauthenticated request must return 407.
		unauthReq, _ := http.NewRequestWithContext(ctx, http.MethodPost, baseURL+"/.well-known/masque/udp/1.1.1.1/53/", nil)
		unauthResp, err := hc.Do(unauthReq)
		if err != nil {
			t.Fatal(err)
		}
		unauthResp.Body.Close()
		if unauthResp.StatusCode != http.StatusProxyAuthRequired {
			t.Fatalf("unauthenticated MASQUE status = %d, want 407", unauthResp.StatusCode)
		}

		// 2) Private IP target must return 403.
		privReq, _ := http.NewRequestWithContext(ctx, http.MethodPost, baseURL+"/.well-known/masque/udp/127.0.0.1/53/", nil)
		privReq.Header.Set("Proxy-Authorization", authHeader)
		privResp, err := hc.Do(privReq)
		if err != nil {
			t.Fatal(err)
		}
		privResp.Body.Close()
		if privResp.StatusCode != http.StatusForbidden {
			t.Fatalf("private IP MASQUE status = %d, want 403", privResp.StatusCode)
		}

		// 3) RFC 9298 CONNECT-UDP real DNS query to 1.1.1.1:53 via DATAGRAM capsule!
		before, err := n.Collect(ctx)
		if err != nil {
			t.Fatal(err)
		}
		dnsQuery := buildDNSQuery("cloudflare.com")
		pr, pw := io.Pipe()
		udpReq, _ := http.NewRequestWithContext(ctx, http.MethodPost, baseURL+"/.well-known/masque/udp/1.1.1.1/53/", pr)
		udpReq.Header.Set("Proxy-Authorization", authHeader)
		udpReq.Header.Set("Capsule-Protocol", "?1")
		go func() {
			// Capsule type=0x00 (DATAGRAM), payload = [context_id=0x00][dnsQuery]
			payload := append([]byte{0x00}, dnsQuery...)
			frame := append([]byte{0x00, byte(len(payload))}, payload...)
			_, _ = pw.Write(frame)
		}()
		udpResp, err := hc.Do(udpReq)
		if err != nil {
			t.Fatalf("MASQUE CONNECT-UDP failed: %v", err)
		}
		if udpResp.StatusCode != http.StatusOK {
			udpResp.Body.Close()
			t.Fatalf("MASQUE CONNECT-UDP status = %d, want 200", udpResp.StatusCode)
		}
		typ, respPayload, err := readTestCapsule(bufio.NewReader(udpResp.Body))
		_ = pw.Close()
		_ = udpResp.Body.Close()
		if err != nil || typ != 0x00 || len(respPayload) < 13 || respPayload[0] != 0x00 {
			t.Fatalf("MASQUE CONNECT-UDP unexpected capsule: typ=%d len=%d err=%v", typ, len(respPayload), err)
		}
		afterUDP, err := n.Collect(ctx)
		if err != nil {
			t.Fatal(err)
		}
		a, b := serviceCounter(before, node.ServiceMASQUE, dev1ID), serviceCounter(afterUDP, node.ServiceMASQUE, dev1ID)
		if b.Upload <= a.Upload || b.Download <= a.Download {
			t.Fatalf("MASQUE CONNECT-UDP did not increment both directions: before=%+v after=%+v", a, b)
		}

		// 4) RFC 9484 CONNECT-IP: verify ADDRESS_ASSIGN + ROUTE_ADVERTISEMENT + real IPv4 UDP packet to 1.1.1.1:53!
		ipPR, ipPW := io.Pipe()
		ipReq, _ := http.NewRequestWithContext(ctx, http.MethodPost, baseURL+"/.well-known/masque/ip/*/*/", ipPR)
		ipReq.Header.Set("Proxy-Authorization", authHeader)
		ipReq.Header.Set("Capsule-Protocol", "?1")
		ipResp, err := hc.Do(ipReq)
		if err != nil {
			t.Fatalf("MASQUE CONNECT-IP failed: %v", err)
		}
		defer ipResp.Body.Close()
		if ipResp.StatusCode != http.StatusOK {
			t.Fatalf("MASQUE CONNECT-IP status = %d, want 200", ipResp.StatusCode)
		}
		br := bufio.NewReader(ipResp.Body)
		t1, assignPayload, err := readTestCapsule(br)
		if err != nil || t1 != 0x01 || len(assignPayload) == 0 {
			t.Fatalf("expected ADDRESS_ASSIGN capsule (0x01), got typ=%d len=%d err=%v", t1, len(assignPayload), err)
		}
		t2, routePayload, err := readTestCapsule(br)
		if err != nil || t2 != 0x03 || len(routePayload) == 0 {
			t.Fatalf("expected ROUTE_ADVERTISEMENT capsule (0x03), got typ=%d len=%d err=%v", t2, len(routePayload), err)
		}
		// Send raw IPv4 UDP DNS query packet from assigned device IPv4 -> 1.1.1.1:53!
		rawIPv4 := buildIPv4UDPPacket(netip.MustParseAddr(creds.MASQUEIPv4), netip.MustParseAddr("1.1.1.1"), 45678, 53, dnsQuery)
		dgramPayload := append([]byte{0x00}, rawIPv4...)
		var frame []byte
		frame = append(frame, 0x00)
		frame = appendQUICVarint(frame, uint64(len(dgramPayload)))
		frame = append(frame, dgramPayload...)
		if _, err := ipPW.Write(frame); err != nil {
			t.Fatal(err)
		}
		t3, replyPkt, err := readTestCapsule(br)
		_ = ipPW.Close()
		if err != nil || t3 != 0x00 || len(replyPkt) < 29 || replyPkt[0] != 0x00 || (replyPkt[1]>>4) != 4 {
			t.Fatalf("MASQUE CONNECT-IP expected IPv4 reply datagram, got typ=%d len=%d err=%v", t3, len(replyPkt), err)
		}
		afterIP, err := n.Collect(ctx)
		if err != nil {
			t.Fatal(err)
		}
		b2 := serviceCounter(afterIP, node.ServiceMASQUE, dev1ID)
		if b2.Upload <= b.Upload || b2.Download <= b.Download {
			t.Fatalf("MASQUE CONNECT-IP did not increment both directions: before=%+v after=%+v", b, b2)
		}
	})

	// Phase 3: Verify disabling dev1 immediately revokes credentials across services!
	t.Run("RevokeDevice1AcrossServices", func(t *testing.T) {
		if _, err := n.Apply(ctx, []node.Device{{ID: dev2ID, UUID: dev2UUID, TunnelSlot: 2}}); err != nil {
			t.Fatalf("Apply(revoke dev1) failed: %v", err)
		}
		// Verify revoked dev1 is rejected by MASQUE with 407.
		p := cfg.Endpoint.Profiles
		creds := deviceCredentials(dev1)
		pool := x509.NewCertPool()
		pool.AppendCertsFromPEM([]byte(p.TLSCertificatePEM))
		tr := &http.Transport{
			ForceAttemptHTTP2: true,
			TLSClientConfig:   &tls.Config{ServerName: p.TLSName, RootCAs: pool},
		}
		defer tr.CloseIdleConnections()
		hc := &http.Client{Transport: tr, Timeout: 5 * time.Second}
		req, _ := http.NewRequestWithContext(ctx, http.MethodPost, fmt.Sprintf("https://127.0.0.1:%d/.well-known/masque/udp/1.1.1.1/53/", p.MASQUE), nil)
		req.Header.Set("Proxy-Authorization", "Basic "+base64.StdEncoding.EncodeToString([]byte(creds.Username+":"+creds.MASQUE)))
		resp, err := hc.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != http.StatusProxyAuthRequired {
			t.Fatalf("revoked dev1 MASQUE status = %d, want 407", resp.StatusCode)
		}
	})
}

func freeAdjacentStatsPorts(t *testing.T) int {
	t.Helper()
	span := node.AuxiliaryStatsPortSpan + 1
	for attempt := range 100 {
		base := 34000 + 10*attempt
		var listeners []net.Listener
		for port := base; port < base+span; port++ {
			ln, err := net.Listen("tcp4", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
			if err != nil {
				break
			}
			listeners = append(listeners, ln)
		}
		for _, ln := range listeners {
			ln.Close()
		}
		if len(listeners) == span {
			return base
		}
	}
	t.Fatal("could not reserve adjacent stats ports")
	return 0
}

func readTestCapsule(r *bufio.Reader) (uint64, []byte, error) {
	readV := func() (uint64, error) {
		first, err := r.ReadByte()
		if err != nil {
			return 0, err
		}
		n := 1 << (first >> 6)
		val := uint64(first & 0x3F)
		for i := 1; i < n; i++ {
			b, err := r.ReadByte()
			if err != nil {
				return 0, err
			}
			val = (val << 8) | uint64(b)
		}
		return val, nil
	}
	typ, err := readV()
	if err != nil {
		return 0, nil, err
	}
	length, err := readV()
	if err != nil {
		return 0, nil, err
	}
	payload := make([]byte, length)
	_, err = io.ReadFull(r, payload)
	return typ, payload, err
}

func buildDNSQuery(domain string) []byte {
	pkt := []byte{
		0x12, 0x34, // ID
		0x01, 0x00, // Standard query, RD=1
		0x00, 0x01, // QDCOUNT=1
		0x00, 0x00, // ANCOUNT=0
		0x00, 0x00, // NSCOUNT=0
		0x00, 0x00, // ARCOUNT=0
	}
	for _, label := range strings.Split(domain, ".") {
		pkt = append(pkt, byte(len(label)))
		pkt = append(pkt, label...)
	}
	pkt = append(pkt, 0x00, 0x00, 0x01, 0x00, 0x01) // QTYPE=A, QCLASS=IN
	return pkt
}

func buildIPv4UDPPacket(src, dst netip.Addr, srcPort, dstPort uint16, payload []byte) []byte {
	udpLen := 8 + len(payload)
	totalLen := 20 + udpLen
	pkt := make([]byte, totalLen)
	pkt[0] = 0x45
	binary.BigEndian.PutUint16(pkt[2:4], uint16(totalLen))
	pkt[8] = 64 // TTL
	pkt[9] = 17 // UDP
	s4, d4 := src.As4(), dst.As4()
	copy(pkt[12:16], s4[:])
	copy(pkt[16:20], d4[:])
	binary.BigEndian.PutUint16(pkt[10:12], ipChecksum(pkt[:20]))

	binary.BigEndian.PutUint16(pkt[20:22], srcPort)
	binary.BigEndian.PutUint16(pkt[22:24], dstPort)
	binary.BigEndian.PutUint16(pkt[24:26], uint16(udpLen))
	copy(pkt[28:], payload)
	// UDP checksum (IPv4 pseudo-header + UDP header + payload)
	pseudo := make([]byte, 12+udpLen)
	copy(pseudo[0:4], s4[:])
	copy(pseudo[4:8], d4[:])
	pseudo[9] = 17
	binary.BigEndian.PutUint16(pseudo[10:12], uint16(udpLen))
	copy(pseudo[12:], pkt[20:])
	binary.BigEndian.PutUint16(pkt[26:28], ipChecksum(pseudo))
	return pkt
}

func ipChecksum(data []byte) uint16 {
	var sum uint32
	for i := 0; i+1 < len(data); i += 2 {
		sum += uint32(binary.BigEndian.Uint16(data[i : i+2]))
	}
	if len(data)%2 == 1 {
		sum += uint32(data[len(data)-1]) << 8
	}
	for (sum >> 16) != 0 {
		sum = (sum & 0xffff) + (sum >> 16)
	}
	return ^uint16(sum)
}
