package panel

import (
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/ruiange/sing-box-panel/internal/node"
	"github.com/ruiange/sing-box-panel/internal/store"
)

func TestMultiProtocolSubscriptionFormats(t *testing.T) {
	profiles := node.NewProfiles(8443)
	profiles.TLSName = "panel-node.invalid"
	profiles.TLSCertificatePEM = string(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: []byte("test TLS leaf")}))
	profiles.TLSPin = base64.StdEncoding.EncodeToString(make([]byte, 32))
	profiles.SSBaseKey = "abcdefghijklmnopqrstuv=="
	profiles.ShadowSSBaseKey = "abcdefghijklmnopqrstuv=="
	profiles.SnellV5PSK = node.DeriveSharedSecret("test-secret", "snell-v5-psk")
	profiles.SnellV6PSK = node.DeriveSharedSecret("test-secret", "snell-v6-psk")
	wgPriv, wgPub, err := node.DeriveX25519KeyPair("test-secret", "wireguard-server")
	if err != nil {
		t.Fatal(err)
	}
	profiles.WireGuardPrivateKey = wgPriv
	profiles.WireGuardPublicKey = wgPub
	endpoint := Endpoint{Host: "2001:db8::1", Port: 8443, ServerName: "example.com", PublicKey: base64.RawURLEncoding.EncodeToString([]byte("test-reality-public-key-32-bytes")), ShortID: "0123456789abcdef", Profiles: &profiles}
	device := store.Device{ID: "device-a", UUID: "840b0ebd-4ea7-4e1e-90d3-b40e45510fb2", Name: "测试 设备 #1", TunnelSlot: 1}

	shadow := endpoint.shadowrocketLinks(device)
	if len(shadow) != 22 {
		t.Fatalf("Shadowrocket count = %d, want 22", len(shadow))
	}
	for i, tc := range []struct{ scheme, title string }{
		{"hysteria2", protocolHy2}, {"vless", ""}, {"tuic", protocolTUIC}, {"anytls", protocolAnyTLS}, {"trojan", protocolTrojan},
		{"vless", protocolH2}, {"vless", protocolGRPC}, {"vless", protocolVLESS},
		{"vless", protocolVLESSTLS}, {"vless", protocolVLESSHTTPUpgrade}, {"trojan", protocolTrojanWS}, {"trojan", protocolTrojanGRPC},
		{"ss", protocolShadow}, {"ss", protocolSS}, {"vmess", protocolVMess}, {"hysteria", protocolHysteria},
		{"snell", protocolSnellV6}, {"snell", protocolSnellV5}, {"http2", protocolNaive2}, {"http3", protocolNaive3}, {"https", protocolHTTPSProxy},
		{"wg", protocolWireGuard},
	} {
		if !strings.HasPrefix(shadow[i], tc.scheme+"://") {
			t.Errorf("unexpected Shadowrocket scheme at %d", i)
		}
		if tc.title != "" && !strings.Contains(shadow[i], url.PathEscape(tc.title)) {
			t.Errorf("missing display name %s at %d", tc.title, i)
		}
		switch tc.title {
		case "":
			if shadow[i] != endpoint.withSubscriptionNumbers("shadowrocket").shareURL(device) {
				t.Error("Shadowrocket changed the original VLESS Reality link")
			}
		case protocolHy2:
			hy2, err := url.Parse(shadow[i])
			if err != nil || len(strings.Split(hy2.Query().Get("hpkp"), ":")) != 32 {
				t.Error("Hysteria2 missing its certificate fingerprint")
			}
		case protocolH2, protocolGRPC:
			if !strings.Contains(shadow[i], "sid="+endpoint.ShortID) {
				t.Errorf("%s lost the Reality short ID", tc.title)
			}
		}
	}
	single := endpoint
	single.Profiles = nil
	if links := single.shadowrocketLinks(device); len(links) != 1 || links[0] != single.withSubscriptionNumbers("shadowrocket").shareURL(device) {
		t.Error("single-protocol Shadowrocket must only contain the original VLESS Reality link")
	}

	v2ray := endpoint.v2rayLinks(device)
	if len(v2ray) != 24 {
		t.Fatalf("v2rayN count = %d, want 22 nodes plus 2 ShadowTLS helpers", len(v2ray))
	}
	var chain clientConfig
	for _, link := range v2ray {
		const prefix = "v2rayn://proxychain/"
		if !strings.HasPrefix(link, prefix) {
			continue
		}
		raw, err := base64.RawURLEncoding.DecodeString(strings.TrimPrefix(link, prefix))
		if err != nil {
			t.Fatal(err)
		}
		if err := json.Unmarshal(raw, &chain); err != nil {
			t.Fatal(err)
		}
	}
	if chain == nil || chain["ProtoExtraObj"].(map[string]any)["ChildItems"] != "shadowtls-transport,shadowtls-shadowsocks" {
		t.Fatal("v2rayN ShadowTLS chain does not name both outbounds")
	}

	clash := endpoint.clashConfig(device)["proxies"].([]clientConfig)
	if len(clash) != 19 {
		t.Fatalf("Mihomo count = %d, want 19 (no Naive or Snell v5 support)", len(clash))
	}
	if binary := os.Getenv("TEST_MIHOMO_BINARY"); binary != "" {
		dir := t.TempDir()
		config := filepath.Join(dir, "config.json")
		raw, err := json.Marshal(endpoint.clashConfig(device))
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(config, raw, 0600); err != nil {
			t.Fatal(err)
		}
		if output, err := exec.Command(binary, "-d", dir, "-f", config, "-t").CombinedOutput(); err != nil {
			t.Fatalf("mihomo rejected the subscription: %v (%s)", err, output)
		}
	}
	sbDoc := endpoint.singBoxConfig(device)
	singBox := sbDoc["outbounds"].([]clientConfig)
	sbEndpoints := sbDoc["endpoints"].([]clientConfig)
	if len(singBox) != 23 || len(sbEndpoints) != 1 || len(singBox[len(singBox)-1]["outbounds"].([]string)) != 22 {
		t.Fatalf("sing-box did not expose exactly 22 selectable nodes (outbounds=%d endpoints=%d)", len(singBox), len(sbEndpoints))
	}
	wgConf := endpoint.wireGuardConfig(device)
	if !strings.Contains(wgConf, "PublicKey = "+profiles.WireGuardPublicKey) || !strings.Contains(wgConf, "Endpoint = [2001:db8::1]:8456") {
		t.Fatalf("unexpected WireGuard config: %s", wgConf)
	}
}

func TestSubscriptionUsesActiveHTTPSDomainForIPNode(t *testing.T) {
	const (
		ipHost = "198.51.100.4"
		domain = "panel.example.com"
	)
	db, err := store.Open(filepath.Join(t.TempDir(), "panel.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	token, err := randomToken()
	if err != nil {
		t.Fatal(err)
	}
	device := store.Device{
		ID:                "device-domain",
		Name:              "测试设备",
		Enabled:           true,
		UUID:              "840b0ebd-4ea7-4e1e-90d3-b40e45510fb2",
		SubscriptionToken: token,
		CreatedAt:         time.Now().UTC(),
	}
	if err := db.CreateDevice(t.Context(), device); err != nil {
		t.Fatal(err)
	}

	profiles := node.NewProfiles(8443)
	profiles.TLSName = "panel-node.invalid"
	profiles.TLSCertificatePEM = string(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: []byte("test TLS leaf")}))
	profiles.TLSPin = base64.StdEncoding.EncodeToString(make([]byte, 32))
	profiles.SSBaseKey = "abcdefghijklmnopqrstuv=="
	profiles.ShadowSSBaseKey = "abcdefghijklmnopqrstuv=="
	profiles.SnellV5PSK = node.DeriveSharedSecret("test-secret", "snell-v5-psk")
	profiles.SnellV6PSK = node.DeriveSharedSecret("test-secret", "snell-v6-psk")
	profiles.WireGuardPrivateKey, profiles.WireGuardPublicKey, _ = node.DeriveX25519KeyPair("test-secret", "wireguard-server")

	service := NewService(db, &liveTestNode{}, Config{
		PublicURL: "http://" + ipHost + ":9443",
		Password:  "test-password",
		Endpoint: Endpoint{
			Host:       ipHost,
			Port:       8443,
			ServerName: "www.example.com",
			PublicKey:  base64.RawURLEncoding.EncodeToString([]byte("test-reality-public-key-32-bytes")),
			ShortID:    "0123456789abcdef",
			Profiles:   &profiles,
		},
	}, slog.New(slog.NewTextHandler(io.Discard, nil)))
	service.access = &domainAccess{}
	service.access.active.Store(&domainSite{mode: "auto", domain: domain})
	handler := service.Handler()

	fetch := func(format string) string {
		t.Helper()
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "https://"+domain+"/sub/"+token+"/"+format, nil))
		if w.Code != http.StatusOK {
			t.Fatalf("/sub/{token}/%s returned HTTP %d", format, w.Code)
		}
		return w.Body.String()
	}

	// sing-box: every outbound with a server field and every WireGuard peer must use the configured domain.
	var sbDoc struct {
		Outbounds []map[string]any `json:"outbounds"`
		Endpoints []map[string]any `json:"endpoints"`
	}
	if err := json.Unmarshal([]byte(fetch("sing-box")), &sbDoc); err != nil {
		t.Fatal(err)
	}
	serverCount := 0
	for _, outbound := range sbDoc.Outbounds {
		if server, ok := outbound["server"].(string); ok {
			serverCount++
			if server != domain {
				t.Errorf("sing-box outbound %v server = %q, want %q", outbound["tag"], server, domain)
			}
		}
	}
	if serverCount != 21 {
		t.Fatalf("sing-box outbound server count = %d, want 21", serverCount)
	}
	if len(sbDoc.Endpoints) != 1 {
		t.Fatalf("sing-box endpoint count = %d, want 1", len(sbDoc.Endpoints))
	}
	wgPeers := sbDoc.Endpoints[0]["peers"].([]any)
	if wgPeers[0].(map[string]any)["address"] != domain {
		t.Errorf("sing-box wireguard peer address = %v, want %q", wgPeers[0].(map[string]any)["address"], domain)
	}
	if service.cfg.Endpoint.Host != ipHost {
		t.Fatalf("base Endpoint.Host was mutated to %q", service.cfg.Endpoint.Host)
	}

	// clash: every proxy must use the configured domain.
	var clashDoc struct {
		Proxies []map[string]any `json:"proxies"`
	}
	if err := json.Unmarshal([]byte(fetch("clash")), &clashDoc); err != nil {
		t.Fatal(err)
	}
	for _, proxy := range clashDoc.Proxies {
		if proxy["server"] != domain {
			t.Errorf("clash proxy %v server = %v, want %q", proxy["name"], proxy["server"], domain)
		}
	}

	// v2ray and shadowrocket: decoded payloads must reference the domain, not the fallback IP.
	for _, format := range []string{"v2ray", "shadowrocket"} {
		decoded, err := base64.StdEncoding.DecodeString(fetch(format))
		if err != nil {
			t.Fatalf("%s base64 decode: %v", format, err)
		}
		text := string(decoded)
		if !strings.Contains(text, domain) || strings.Contains(text, ipHost) {
			t.Errorf("%s subscription did not replace IP %q with domain %q", format, ipHost, domain)
		}
	}

	// Existing Shadowrocket subscriptions may still use the base or v2ray URL.
	shadow := fetch("shadowrocket")
	for _, suffix := range []string{"", "/v2ray"} {
		req := httptest.NewRequest(http.MethodGet, "https://"+domain+"/sub/"+token+suffix, nil)
		req.Header.Set("User-Agent", "Shadowrocket")
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, req)
		if w.Code != http.StatusOK || w.Body.String() != shadow {
			t.Errorf("legacy Shadowrocket URL with suffix %q returned a different subscription", suffix)
		}
	}

	// Disabling HTTPS reverts subscription nodes back to the IP host.
	service.access.active.Store(nil)
	var reverted struct {
		Outbounds []map[string]any `json:"outbounds"`
	}
	if err := json.Unmarshal([]byte(fetch("sing-box")), &reverted); err != nil {
		t.Fatal(err)
	}
	for _, outbound := range reverted.Outbounds {
		if server, ok := outbound["server"].(string); ok && server != ipHost {
			t.Errorf("reverted sing-box outbound %v server = %q, want %q", outbound["tag"], server, ipHost)
		}
	}

	// An explicit non-IP PANEL_NODE_HOST is preserved even when web HTTPS domain is active.
	service.cfg.Endpoint.Host = "node.example.com"
	service.access.active.Store(&domainSite{mode: "auto", domain: domain})
	if got := service.subscriptionEndpoint().Host; got != "node.example.com" {
		t.Fatalf("explicit domain PANEL_NODE_HOST was overridden to %q", got)
	}
}

func TestSingleProtocolSingBoxConfigIncludesDNSForDomainHost(t *testing.T) {
	device := store.Device{ID: "device-a", UUID: "840b0ebd-4ea7-4e1e-90d3-b40e45510fb2", Name: "设备"}
	base := Endpoint{
		Port:       8443,
		ServerName: "www.example.com",
		PublicKey:  base64.RawURLEncoding.EncodeToString([]byte("test-reality-public-key-32-bytes")),
		ShortID:    "0123456789abcdef",
	}

	domainEndpoint := base
	domainEndpoint.Host = "panel.example.com"
	domainConfig := domainEndpoint.singBoxConfig(device)
	if domainConfig["dns"] == nil {
		t.Fatal("single-protocol domain sing-box config missing dns resolver")
	}
	route := domainConfig["route"].(clientConfig)
	if route["default_domain_resolver"] != "system" {
		t.Fatalf("single-protocol domain default_domain_resolver = %v, want system", route["default_domain_resolver"])
	}

	ipEndpoint := base
	ipEndpoint.Host = "198.51.100.4"
	ipConfig := ipEndpoint.singBoxConfig(device)
	if ipConfig["dns"] != nil {
		t.Fatal("single-protocol IP sing-box config unexpectedly added dns")
	}
}
