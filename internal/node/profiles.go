package node

import (
	"crypto/ecdh"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"fmt"
	"net/netip"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/google/uuid"
)

const ShadowsocksMethod = "2022-blake3-aes-128-gcm"

const (
	DefaultWSPath          = "/panel"
	DefaultGRPCService     = "panel-grpc"
	DefaultHTTPUpgradePath = "/panel-hu"
	DefaultXHTTPPath       = "/panel-xhttp"
	DefaultWireGuardMTU    = 1408
	DefaultHysteriaMbps    = 100
)

// Profiles enables the extra public nodes alongside the original VLESS Reality
// listener. Each entry is a separate client-selectable profile.
type Profiles struct {
	// Existing 12 extra ports (base+1..base+12) — frozen for compatibility.
	Hysteria2, TUIC, ShadowTLS, Shadowsocks, Trojan, VMessWS, VLESSWSTLS int
	H2Reality, GRPCReality, AnyTLS, NaiveHTTP2, NaiveHTTP3               int

	// New 15 protocol ports (base+13..base+27).
	WireGuard           int // N01: base+13 (UDP)
	VLESSTLS            int // N04: base+14 (TCP)
	TrojanWSTLS         int // N05: base+15 (TCP)
	TrojanGRPCTLS       int // N06: base+16 (TCP)
	VLESSHTTPUpgradeTLS int // N07: base+17 (TCP)
	Hysteria            int // N09: base+18 (UDP)
	HTTPSProxy          int // N10: base+19 (TCP)
	SnellV5             int // N02: base+20 (TCP)
	SnellV6             int // N03: base+21 (TCP)
	OpenVPN             int // N08: base+22 (TCP+UDP)
	VLESSXHTTP          int // N11: base+23 (TCP)
	Mieru               int // N12: base+24 (TCP+UDP)
	Juicity             int // N13: base+25 (UDP)
	TrustTunnel         int // N14: base+26 (TCP+UDP)
	MASQUE              int // N15: base+27 (TCP+UDP)

	TLSName, TLSCertificatePath, TLSKeyPath, TLSCertificatePEM, TLSPin string
	SSBaseKey, ShadowSSBaseKey, WSPath, GRPCService                    string
	HTTPUpgradePath, XHTTPPath                                         string
	SnellV5PSK, SnellV6PSK                                             string
	WireGuardPrivateKey, WireGuardPublicKey                            string
	ShadowTLSServerName                                                string

	// Dedicated OpenVPN PKI materials (kept separate from node-tls/certificate.pem).
	OpenVPNCACertPath, OpenVPNCACertPEM         string
	OpenVPNServerCertPath, OpenVPNServerKeyPath string
	OpenVPNTLSCryptKeyPath, OpenVPNTLSCryptKey  string

	// EnabledServices tracks which auxiliary services are active and should be
	// advertised in client subscriptions. sing-box is always active.
	EnabledServices map[ServiceID]bool
}

// NewProfiles assigns the additional ports in manifest order.
func NewProfiles(basePort int) Profiles {
	return Profiles{
		Hysteria2: basePort + 1, TUIC: basePort + 2, ShadowTLS: basePort + 3,
		Shadowsocks: basePort + 4, Trojan: basePort + 5, VMessWS: basePort + 6,
		VLESSWSTLS: basePort + 7, H2Reality: basePort + 8, GRPCReality: basePort + 9,
		AnyTLS: basePort + 10, NaiveHTTP2: basePort + 11, NaiveHTTP3: basePort + 12,
		WireGuard:           basePort + 13,
		VLESSTLS:            basePort + 14,
		TrojanWSTLS:         basePort + 15,
		TrojanGRPCTLS:       basePort + 16,
		VLESSHTTPUpgradeTLS: basePort + 17,
		Hysteria:            basePort + 18,
		HTTPSProxy:          basePort + 19,
		SnellV5:             basePort + 20,
		SnellV6:             basePort + 21,
		OpenVPN:             basePort + 22,
		VLESSXHTTP:          basePort + 23,
		Mieru:               basePort + 24,
		Juicity:             basePort + 25,
		TrustTunnel:         basePort + 26,
		MASQUE:              basePort + 27,
		WSPath:              DefaultWSPath,
		GRPCService:         DefaultGRPCService,
		HTTPUpgradePath:     DefaultHTTPUpgradePath,
		XHTTPPath:           DefaultXHTTPPath,
	}
}

// ServiceEnabled reports whether a backend service is enabled for this profile set.
func (p *Profiles) ServiceEnabled(id ServiceID) bool {
	if p == nil {
		return id == ServiceSingBox
	}
	if id == ServiceSingBox {
		return true
	}
	return p.EnabledServices[id]
}

// DeriveSharedSecret derives a deterministic 43-char URL-safe secret from a root key.
func DeriveSharedSecret(secret, label string) string {
	mac := hmac.New(sha256.New, []byte(secret))
	_, _ = mac.Write([]byte("sing-box-panel/shared-secret/v1/" + label))
	return base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
}

// DeriveX25519KeyPair derives a deterministic RFC 7748 X25519 key pair encoded in standard Base64.
func DeriveX25519KeyPair(secret, label string) (privateKeyB64, publicKeyB64 string, err error) {
	mac := hmac.New(sha256.New, []byte(secret))
	_, _ = mac.Write([]byte("sing-box-panel/x25519/v1/" + label))
	seed := mac.Sum(nil)
	seed[0] &= 248
	seed[31] &= 127
	seed[31] |= 64
	priv, err := ecdh.X25519().NewPrivateKey(seed)
	if err != nil {
		return "", "", err
	}
	return base64.StdEncoding.EncodeToString(priv.Bytes()),
		base64.StdEncoding.EncodeToString(priv.PublicKey().Bytes()), nil
}

// DeriveTunnelAddresses returns deterministic, collision-free IPv4 and IPv6 tunnel
// addresses for a device slot on the given 16-bit IPv4 base (e.g. 10.66) and IPv6 /64 prefix.
func DeriveTunnelAddresses(ipv4SecondOctet uint8, ipv6Prefix [8]byte, slot int, fallbackID string) (ipv4, ipv6 string) {
	effectiveSlot := slot
	if effectiveSlot <= 0 {
		// Deterministic fallback for synthetic tests without a SQLite tunnel_slot.
		// Placed in 40000..64999 so it never overlaps real sequential DB slots.
		sum := sha256.Sum256([]byte("sing-box-panel/tunnel-slot/" + fallbackID))
		effectiveSlot = 40000 + int(binary.BigEndian.Uint16(sum[:2])%25000)
	}
	// Reserve .0.1 for server gateway; map slot >= 1 across .0.2..254, .1.1..254, ...
	index := effectiveSlot + 1
	octet3 := byte(index / 254)
	octet4 := byte((index % 254) + 1)
	if octet3 == 0 && octet4 == 1 {
		octet4 = 2
	}
	v4 := netip.AddrFrom4([4]byte{10, ipv4SecondOctet, octet3, octet4})

	var raw6 [16]byte
	copy(raw6[:8], ipv6Prefix[:])
	binary.BigEndian.PutUint64(raw6[8:], uint64(effectiveSlot+1))
	v6 := netip.AddrFrom16(raw6)
	return v4.String(), v6.String()
}

var (
	wireGuardIPv6Prefix = [8]byte{0xfd, 0x66, 0x71, 0x64, 0x64, 0x00, 0x00, 0x00} // fd66:7164:6400::/64
	masqueIPv6Prefix    = [8]byte{0xfd, 0x69, 0x71, 0x64, 0x64, 0x00, 0x00, 0x00} // fd69:7164:6400::/64
)

// WireGuardServerIPv4 and WireGuardServerIPv6 define the WireGuard server interface addresses.
const (
	WireGuardServerIPv4 = "10.66.0.1/16"
	WireGuardServerIPv6 = "fd66:7164:6400::1/64"
)

var (
	profilePathPattern = regexp.MustCompile(`^/[a-zA-Z0-9_/-]+$`)
	grpcServicePattern = regexp.MustCompile(`^[a-zA-Z0-9_-]+$`)
)

func (p *Profiles) fillDefaults(realityKey string) error {
	if p.WSPath == "" {
		p.WSPath = DefaultWSPath
	}
	if p.GRPCService == "" {
		p.GRPCService = DefaultGRPCService
	}
	if p.HTTPUpgradePath == "" {
		p.HTTPUpgradePath = DefaultHTTPUpgradePath
	}
	if p.XHTTPPath == "" {
		p.XHTTPPath = DefaultXHTTPPath
	}
	if p.SnellV5PSK == "" && realityKey != "" {
		p.SnellV5PSK = DeriveSharedSecret(realityKey, "snell-v5-psk")
	}
	if p.SnellV6PSK == "" && realityKey != "" {
		p.SnellV6PSK = DeriveSharedSecret(realityKey, "snell-v6-psk")
	}
	if p.WireGuardPrivateKey == "" && realityKey != "" {
		priv, pub, err := DeriveX25519KeyPair(realityKey, "wireguard-server")
		if err != nil {
			return err
		}
		p.WireGuardPrivateKey = priv
		p.WireGuardPublicKey = pub
	} else if p.WireGuardPrivateKey != "" && p.WireGuardPublicKey == "" {
		raw, err := base64.StdEncoding.Strict().DecodeString(p.WireGuardPrivateKey)
		if err == nil && len(raw) == 32 {
			if priv, keyErr := ecdh.X25519().NewPrivateKey(raw); keyErr == nil {
				p.WireGuardPublicKey = base64.StdEncoding.EncodeToString(priv.PublicKey().Bytes())
			}
		}
	}
	return nil
}

func (p *Profiles) validate(basePort, statsPort int, realityKey string) error {
	if err := p.fillDefaults(realityKey); err != nil {
		return fmt.Errorf("初始化多协议默认密钥失败: %w", err)
	}
	seen := map[int]bool{basePort: true, statsPort: true}
	for _, port := range p.activePorts() {
		if !validPort(port) || seen[port] {
			return fmt.Errorf("多协议入站端口无效或冲突: %d", port)
		}
		seen[port] = true
	}
	if !validHost(p.TLSName) || !filepath.IsAbs(p.TLSCertificatePath) || !filepath.IsAbs(p.TLSKeyPath) {
		return fmt.Errorf("多协议 TLS 服务名称或证书绝对路径无效")
	}
	for _, key := range []string{p.SSBaseKey, p.ShadowSSBaseKey} {
		decoded, err := base64.StdEncoding.Strict().DecodeString(key)
		if err != nil || len(decoded) != 16 {
			return fmt.Errorf("多协议 Shadowsocks 服务端密钥须为标准 Base64 编码的 16 字节密钥")
		}
	}
	for _, psk := range []string{p.SnellV5PSK, p.SnellV6PSK} {
		if len(psk) < 12 || len(psk) > 255 {
			return fmt.Errorf("多协议 Snell PSK 长度须介于 12 至 255 字节")
		}
	}
	if p.SnellV5PSK == p.SnellV6PSK {
		return fmt.Errorf("Snell v5 与 Snell v6 的 PSK 不能相同")
	}
	if p.WireGuard > 0 {
		rawPriv, err := base64.StdEncoding.Strict().DecodeString(p.WireGuardPrivateKey)
		if err != nil || len(rawPriv) != 32 {
			return fmt.Errorf("WireGuard 服务端私钥须为标准 Base64 编码的 32 字节密钥")
		}
		rawPub, err := base64.StdEncoding.Strict().DecodeString(p.WireGuardPublicKey)
		if err != nil || len(rawPub) != 32 {
			return fmt.Errorf("WireGuard 服务端公钥须为标准 Base64 编码的 32 字节密钥")
		}
	}
	if !profilePathPattern.MatchString(p.WSPath) || !grpcServicePattern.MatchString(p.GRPCService) ||
		!profilePathPattern.MatchString(p.HTTPUpgradePath) || !profilePathPattern.MatchString(p.XHTTPPath) {
		return fmt.Errorf("多协议传输路径或 gRPC 服务名称无效")
	}
	if p.HTTPUpgradePath == p.WSPath || p.XHTTPPath == p.WSPath || p.XHTTPPath == p.HTTPUpgradePath {
		return fmt.Errorf("WebSocket、HTTPUpgrade 与 XHTTP 传输路径必须互不相同")
	}
	if p.ShadowTLSServerName != "" && !validHost(p.ShadowTLSServerName) {
		return fmt.Errorf("ShadowTLS 握手服务器名称无效")
	}
	return nil
}

// singBoxPorts returns all extra ports hosted by the primary sing-box process.
func (p *Profiles) singBoxPorts() []int {
	ports := []int{
		p.Hysteria2, p.TUIC, p.ShadowTLS, p.Shadowsocks, p.Trojan, p.VMessWS,
		p.VLESSWSTLS, p.H2Reality, p.GRPCReality, p.AnyTLS, p.NaiveHTTP2, p.NaiveHTTP3,
		p.VLESSTLS, p.TrojanWSTLS, p.TrojanGRPCTLS, p.VLESSHTTPUpgradeTLS,
		p.Hysteria, p.HTTPSProxy, p.SnellV5, p.SnellV6,
	}
	if p.WireGuard > 0 {
		ports = append(ports, p.WireGuard)
	}
	return ports
}

// activePorts returns all extra ports that will actually be bound by enabled services.
func (p *Profiles) activePorts() []int {
	ports := p.singBoxPorts()
	if p.ServiceEnabled(ServiceOpenVPN) {
		ports = append(ports, p.OpenVPN)
	}
	if p.ServiceEnabled(ServiceXray) {
		ports = append(ports, p.VLESSXHTTP)
	}
	if p.ServiceEnabled(ServiceMieru) {
		ports = append(ports, p.Mieru)
	}
	if p.ServiceEnabled(ServiceJuicity) {
		ports = append(ports, p.Juicity)
	}
	if p.ServiceEnabled(ServiceTrustTunnel) {
		ports = append(ports, p.TrustTunnel)
	}
	if p.ServiceEnabled(ServiceMASQUE) {
		ports = append(ports, p.MASQUE)
	}
	return ports
}

func (p *Profiles) ports() []int {
	return p.activePorts()
}

// Credentials remain stable across restarts and when a device is disabled and
// re-enabled. A protocol only receives the secret needed for its own handshake.
type Credentials struct {
	UUID, VMessUUID, Username, Hysteria2, TUIC, ShadowTLS, ShadowSS, Shadowsocks, Trojan, AnyTLS, Naive string
	SnellV5, SnellV6, Hysteria, HTTPProxy                                                               string
	OpenVPN, Mieru, Juicity, TrustTunnel, MASQUE                                                        string
	WireGuardPrivateKey, WireGuardPublicKey, WireGuardPSK                                               string
	WireGuardIPv4, WireGuardIPv6                                                                        string
	MASQUEIPv4, MASQUEIPv6                                                                              string
}

func (d Device) Credentials() Credentials {
	key := strings.ToLower(d.UUID)
	derive := func(label string) []byte {
		return credentialMAC(key, label)
	}
	password := func(label string) string {
		return base64.RawURLEncoding.EncodeToString(derive(label))
	}
	ssKey := func(label string) string {
		return base64.StdEncoding.EncodeToString(derive(label)[:16])
	}
	vmess := uuid.UUID(derive("vmess")[:16])
	vmess[6] = vmess[6]&0x0f | 0x40
	vmess[8] = vmess[8]&0x3f | 0x80

	wgPriv, wgPub, _ := DeriveX25519KeyPair(key, "wireguard-device")
	wgPSK := base64.StdEncoding.EncodeToString(derive("wireguard-psk")[:32])
	wgIPv4, wgIPv6 := DeriveTunnelAddresses(66, wireGuardIPv6Prefix, d.TunnelSlot, d.ID)
	masqueIPv4, masqueIPv6 := DeriveTunnelAddresses(69, masqueIPv6Prefix, d.TunnelSlot, d.ID)

	return Credentials{
		UUID: key, VMessUUID: vmess.String(), Username: counterUserPrefix + d.ID,
		Hysteria2: password("hysteria2"), TUIC: password("tuic"),
		ShadowTLS: password("shadowtls"), ShadowSS: ssKey("shadow-ss"),
		Shadowsocks: ssKey("shadowsocks"), Trojan: password("trojan"),
		AnyTLS: password("anytls"), Naive: password("naive"),
		SnellV5: password("snell-v5"), SnellV6: password("snell-v6"),
		Hysteria: password("hysteria1"), HTTPProxy: password("https-proxy"),
		OpenVPN: password("openvpn"), Mieru: password("mieru"),
		Juicity: password("juicity"), TrustTunnel: password("trusttunnel"),
		MASQUE:              password("masque"),
		WireGuardPrivateKey: wgPriv, WireGuardPublicKey: wgPub, WireGuardPSK: wgPSK,
		WireGuardIPv4: wgIPv4, WireGuardIPv6: wgIPv6,
		MASQUEIPv4: masqueIPv4, MASQUEIPv6: masqueIPv6,
	}
}

func credentialMAC(key, label string) []byte {
	h := hmac.New(sha256.New, []byte(key))
	_, _ = h.Write([]byte("sing-box-panel/credential/" + label))
	return h.Sum(nil)
}

func renderProfiles(c Config, devices []Device) []map[string]any {
	p := *c.Profiles
	credentials := make([]Credentials, 0, len(devices))
	for _, device := range devices {
		credentials = append(credentials, device.Credentials())
	}
	passwordUsers := func(password func(Credentials) string) []map[string]string {
		users := make([]map[string]string, 0, len(credentials))
		for _, credential := range credentials {
			users = append(users, map[string]string{"name": credential.Username, "password": password(credential)})
		}
		return users
	}
	vlessUsers := make([]map[string]string, 0, len(credentials))
	vmessUsers := make([]map[string]any, 0, len(credentials))
	tuicUsers := make([]map[string]string, 0, len(credentials))
	naiveUsers := make([]map[string]string, 0, len(credentials))
	httpProxyUsers := make([]map[string]string, 0, len(credentials))
	hysteriaUsers := make([]map[string]string, 0, len(credentials))
	snellV5Users := make([]map[string]string, 0, len(credentials))
	snellV6Users := make([]map[string]string, 0, len(credentials))
	for _, credential := range credentials {
		vlessUsers = append(vlessUsers, map[string]string{"name": credential.Username, "uuid": credential.UUID})
		vmessUsers = append(vmessUsers, map[string]any{"name": credential.Username, "uuid": credential.VMessUUID, "alterId": 0})
		tuicUsers = append(tuicUsers, map[string]string{"name": credential.Username, "uuid": credential.UUID, "password": credential.TUIC})
		naiveUsers = append(naiveUsers, map[string]string{"username": credential.Username, "password": credential.Naive})
		httpProxyUsers = append(httpProxyUsers, map[string]string{"username": credential.Username, "password": credential.HTTPProxy})
		hysteriaUsers = append(hysteriaUsers, map[string]string{"name": credential.Username, "auth_str": credential.Hysteria})
		snellV5Users = append(snellV5Users, map[string]string{"name": credential.Username, "userkey": credential.SnellV5})
		snellV6Users = append(snellV6Users, map[string]string{"name": credential.Username, "userkey": credential.SnellV6})
	}

	shadowTLSUsers := passwordUsers(func(credential Credentials) string { return credential.ShadowTLS })
	shadowSSUsers := passwordUsers(func(credential Credentials) string { return credential.ShadowSS })
	ssUsers := passwordUsers(func(credential Credentials) string { return credential.Shadowsocks })
	trojanUsers := passwordUsers(func(credential Credentials) string { return credential.Trojan })
	if len(credentials) == 0 {
		// Naive and ShadowTLS v3 require a user. Shadowsocks and Snell fall back
		// to single-user PSK mode on an empty user list, and HTTP inbound turns
		// into an unauthenticated open proxy when users is empty. Inject unused
		// secrets derived from the server key that are never issued to any device
		// or included in the stats allowlist.
		const unused = "panel-no-active-device"
		shadowTLSUsers = append(shadowTLSUsers, map[string]string{"name": unused, "password": base64.RawURLEncoding.EncodeToString(credentialMAC(c.RealityPrivateKey, "empty-shadowtls"))})
		shadowSSUsers = append(shadowSSUsers, map[string]string{"name": unused, "password": base64.StdEncoding.EncodeToString(credentialMAC(c.RealityPrivateKey, "empty-shadow-ss")[:16])})
		ssUsers = append(ssUsers, map[string]string{"name": unused, "password": base64.StdEncoding.EncodeToString(credentialMAC(c.RealityPrivateKey, "empty-ss")[:16])})
		naiveUsers = append(naiveUsers, map[string]string{"username": unused, "password": base64.RawURLEncoding.EncodeToString(credentialMAC(c.RealityPrivateKey, "empty-naive"))})
		httpProxyUsers = append(httpProxyUsers, map[string]string{"username": unused, "password": base64.RawURLEncoding.EncodeToString(credentialMAC(c.RealityPrivateKey, "empty-https-proxy"))})
		hysteriaUsers = append(hysteriaUsers, map[string]string{"name": unused, "auth_str": base64.RawURLEncoding.EncodeToString(credentialMAC(c.RealityPrivateKey, "empty-hysteria1"))})
		snellV5Users = append(snellV5Users, map[string]string{"name": unused, "userkey": base64.RawURLEncoding.EncodeToString(credentialMAC(c.RealityPrivateKey, "empty-snell-v5"))})
		snellV6Users = append(snellV6Users, map[string]string{"name": unused, "userkey": base64.RawURLEncoding.EncodeToString(credentialMAC(c.RealityPrivateKey, "empty-snell-v6"))})
	}

	inbound := func(protocol, tag string, port int, users any) map[string]any {
		return map[string]any{
			"type": protocol, "tag": "panel-" + tag, "listen": c.Listen,
			"listen_port": port, "users": users,
		}
	}
	tls := func(alpn ...string) map[string]any {
		options := map[string]any{
			"enabled": true, "server_name": p.TLSName,
			"certificate_path": p.TLSCertificatePath, "key_path": p.TLSKeyPath,
		}
		if len(alpn) != 0 {
			options["alpn"] = alpn
		}
		return options
	}
	handshake := map[string]any{"server": c.HandshakeServer, "server_port": c.HandshakePort}
	shadowHandshake := handshake
	if p.ShadowTLSServerName != "" {
		shadowHandshake = map[string]any{"server": p.ShadowTLSServerName, "server_port": 443}
	}
	reality := func() map[string]any {
		return map[string]any{
			"enabled": true, "server_name": c.ServerName, "alpn": []string{"h2"},
			"reality": map[string]any{"enabled": true, "handshake": handshake, "private_key": c.RealityPrivateKey, "short_id": []string{c.RealityShortID}},
		}
	}
	ws := map[string]any{"type": "ws", "path": p.WSPath}

	// Existing E02-E13 inbounds.
	hysteria2 := inbound("hysteria2", "hysteria2", p.Hysteria2, passwordUsers(func(credential Credentials) string { return credential.Hysteria2 }))
	hysteria2["tls"] = tls("h3")
	tuic := inbound("tuic", "tuic", p.TUIC, tuicUsers)
	tuic["congestion_control"], tuic["tls"] = "bbr", tls("h3")
	shadowTLS := inbound("shadowtls", "shadowtls", p.ShadowTLS, shadowTLSUsers)
	shadowTLS["version"], shadowTLS["strict_mode"], shadowTLS["handshake"], shadowTLS["detour"] = 3, true, shadowHandshake, "panel-shadowss"
	shadowSS := inbound("shadowsocks", "shadowss", 0, shadowSSUsers)
	shadowSS["network"], shadowSS["listen"], shadowSS["method"], shadowSS["password"] = "tcp", "127.0.0.1", ShadowsocksMethod, p.ShadowSSBaseKey
	ss := inbound("shadowsocks", "ss", p.Shadowsocks, ssUsers)
	ss["method"], ss["password"] = ShadowsocksMethod, p.SSBaseKey
	trojan := inbound("trojan", "trojan", p.Trojan, trojanUsers)
	trojan["tls"] = tls()
	vmess := inbound("vmess", "vmess-ws", p.VMessWS, vmessUsers)
	vmess["transport"] = ws
	vlessWS := inbound("vless", "vless-ws-tls", p.VLESSWSTLS, vlessUsers)
	vlessWS["transport"], vlessWS["tls"] = ws, tls("http/1.1")
	h2 := inbound("vless", "h2-reality", p.H2Reality, vlessUsers)
	h2["transport"], h2["tls"] = map[string]any{"type": "http", "path": p.WSPath, "host": []string{c.ServerName}}, reality()
	grpc := inbound("vless", "grpc-reality", p.GRPCReality, vlessUsers)
	grpc["transport"], grpc["tls"] = map[string]any{"type": "grpc", "service_name": p.GRPCService}, reality()
	anyTLS := inbound("anytls", "anytls", p.AnyTLS, passwordUsers(func(credential Credentials) string { return credential.AnyTLS }))
	anyTLS["tls"] = tls()
	naiveHTTP2 := inbound("naive", "naive-h2", p.NaiveHTTP2, naiveUsers)
	naiveHTTP2["network"], naiveHTTP2["tls"] = "tcp", tls("h2")
	naiveHTTP3 := inbound("naive", "naive-h3", p.NaiveHTTP3, naiveUsers)
	naiveHTTP3["network"], naiveHTTP3["tls"] = "udp", tls("h3")

	// Batch 1 & Batch 2 new sing-box inbounds (N04, N05, N06, N07, N09, N10, N02, N03).
	vlessTLS := inbound("vless", "vless-tls", p.VLESSTLS, vlessUsers)
	vlessTLS["tls"] = tls()

	trojanWS := inbound("trojan", "trojan-ws-tls", p.TrojanWSTLS, trojanUsers)
	trojanWS["transport"], trojanWS["tls"] = ws, tls("http/1.1")

	trojanGRPC := inbound("trojan", "trojan-grpc-tls", p.TrojanGRPCTLS, trojanUsers)
	trojanGRPC["transport"], trojanGRPC["tls"] = map[string]any{"type": "grpc", "service_name": p.GRPCService}, tls("h2")

	vlessHTTPUpgrade := inbound("vless", "vless-httpupgrade-tls", p.VLESSHTTPUpgradeTLS, vlessUsers)
	vlessHTTPUpgrade["transport"] = map[string]any{"type": "httpupgrade", "path": p.HTTPUpgradePath, "host": p.TLSName}
	vlessHTTPUpgrade["tls"] = tls("http/1.1")

	hysteria1 := inbound("hysteria", "hysteria", p.Hysteria, hysteriaUsers)
	hysteria1["up_mbps"], hysteria1["down_mbps"] = DefaultHysteriaMbps, DefaultHysteriaMbps
	hysteria1["tls"] = tls("hysteria")

	httpsProxy := inbound("http", "https-proxy", p.HTTPSProxy, httpProxyUsers)
	httpsProxy["tls"] = tls()

	snellV5 := inbound("snell", "snell-v5", p.SnellV5, snellV5Users)
	snellV5["version"], snellV5["psk"], snellV5["obfs_mode"] = 5, p.SnellV5PSK, "none"

	snellV6 := inbound("snell", "snell-v6", p.SnellV6, snellV6Users)
	snellV6["version"], snellV6["psk"], snellV6["mode"] = 6, p.SnellV6PSK, "default"

	return []map[string]any{
		hysteria2, tuic, shadowTLS, shadowSS, ss, trojan, vmess, vlessWS, h2, grpc, anyTLS, naiveHTTP2, naiveHTTP3,
		vlessTLS, trojanWS, trojanGRPC, vlessHTTPUpgrade, hysteria1, httpsProxy, snellV5, snellV6,
	}
}

func renderWireGuard(c Config, devices []Device) (endpoint map[string]any, outbounds []map[string]any, rules []map[string]any, statOutbounds []string) {
	p := *c.Profiles
	peers := make([]map[string]any, 0, len(devices))
	outbounds = make([]map[string]any, 0, len(devices))
	rules = make([]map[string]any, 0, len(devices)+1)
	statOutbounds = make([]string, 0, len(devices))
	for _, device := range devices {
		creds := device.Credentials()
		allowedIPs := []string{creds.WireGuardIPv4 + "/32", creds.WireGuardIPv6 + "/128"}
		peers = append(peers, map[string]any{
			"public_key":     creds.WireGuardPublicKey,
			"pre_shared_key": creds.WireGuardPSK,
			"allowed_ips":    allowedIPs,
		})
		outboundTag := counterWGOutboundPrefix + device.ID
		outbounds = append(outbounds, map[string]any{"type": "direct", "tag": outboundTag})
		rules = append(rules, map[string]any{
			"inbound":        []string{wireGuardEndpointTag},
			"source_ip_cidr": allowedIPs,
			"outbound":       outboundTag,
		})
		statOutbounds = append(statOutbounds, outboundTag)
	}
	// Reject any WireGuard packet whose source IP does not match an active device.
	rules = append(rules, map[string]any{
		"inbound": []string{wireGuardEndpointTag},
		"action":  "reject",
	})
	endpoint = map[string]any{
		"type":        "wireguard",
		"tag":         wireGuardEndpointTag,
		"address":     []string{WireGuardServerIPv4, WireGuardServerIPv6},
		"private_key": p.WireGuardPrivateKey,
		"listen_port": p.WireGuard,
		"mtu":         DefaultWireGuardMTU,
		"peers":       peers,
	}
	return endpoint, outbounds, rules, statOutbounds
}
