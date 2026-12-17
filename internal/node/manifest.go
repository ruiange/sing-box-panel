package node

// ServiceID identifies a managed proxy/tunnel backend service.
type ServiceID string

const (
	ServiceSingBox     ServiceID = "sing-box"
	ServiceOpenVPN     ServiceID = "openvpn"
	ServiceXray        ServiceID = "xray"
	ServiceMieru       ServiceID = "mieru"
	ServiceJuicity     ServiceID = "juicity"
	ServiceTrustTunnel ServiceID = "trusttunnel"
	ServiceMASQUE      ServiceID = "masque"
)

// AllAuxiliaryServices lists the managed auxiliary services in deterministic port order.
var AllAuxiliaryServices = []ServiceID{
	ServiceXray,
	ServiceOpenVPN,
	ServiceMieru,
	ServiceJuicity,
	ServiceTrustTunnel,
	ServiceMASQUE,
}

// ProtocolPortSpan is the maximum port offset from basePort across all 28 nodes (base+0..base+27).
const ProtocolPortSpan = 27

// AuxiliaryStatsPortSpan is the number of consecutive loopback ports reserved after StatsAddress port
// for auxiliary service stats/health endpoints (statsPort+1..statsPort+6).
const AuxiliaryStatsPortSpan = 6

// ProtocolSpec is the single source of truth for each of the 28 panel nodes.
type ProtocolSpec struct {
	Code             string    `json:"code"`
	Key              string    `json:"key"`
	Name             string    `json:"name"`
	Service          ServiceID `json:"service"`
	PortOffset       int       `json:"portOffset"`
	TCP              bool      `json:"tcp"`
	UDP              bool      `json:"udp"`
	AccountingSource string    `json:"accountingSource"`
	Destinations     bool      `json:"destinations"`
	SingBox          bool      `json:"singBox"`
	Clash            bool      `json:"clash"`
	V2Ray            bool      `json:"v2ray"`
	Shadowrocket     bool      `json:"shadowrocket"`
	DownloadFormats  []string  `json:"downloadFormats,omitempty"`
}

var protocolManifest = []ProtocolSpec{
	// E01-E13: Existing 13 nodes (ports base+0..base+12 frozen for backward compatibility).
	{Code: "E01", Key: "vless-reality", Name: "VLESS Reality", Service: ServiceSingBox, PortOffset: 0, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "E02", Key: "hysteria2", Name: "Hysteria2", Service: ServiceSingBox, PortOffset: 1, UDP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "E03", Key: "tuic", Name: "TUIC", Service: ServiceSingBox, PortOffset: 2, UDP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "E04", Key: "shadowtls", Name: "ShadowTLS", Service: ServiceSingBox, PortOffset: 3, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "E05", Key: "shadowsocks", Name: "Shadowsocks", Service: ServiceSingBox, PortOffset: 4, TCP: true, UDP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "E06", Key: "trojan", Name: "Trojan", Service: ServiceSingBox, PortOffset: 5, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "E07", Key: "vmess-ws", Name: "VMess WS", Service: ServiceSingBox, PortOffset: 6, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "E08", Key: "vless-ws-tls", Name: "VLESS WS TLS", Service: ServiceSingBox, PortOffset: 7, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "E09", Key: "h2-reality", Name: "H2 Reality", Service: ServiceSingBox, PortOffset: 8, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "E10", Key: "grpc-reality", Name: "gRPC Reality", Service: ServiceSingBox, PortOffset: 9, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "E11", Key: "anytls", Name: "AnyTLS", Service: ServiceSingBox, PortOffset: 10, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "E12", Key: "naive-h2", Name: "Naive HTTP2", Service: ServiceSingBox, PortOffset: 11, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: false, V2Ray: true, Shadowrocket: true},
	{Code: "E13", Key: "naive-h3", Name: "Naive HTTP3", Service: ServiceSingBox, PortOffset: 12, UDP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: false, V2Ray: true, Shadowrocket: true},

	// N01-N15: 15 new nodes (ports base+13..base+27).
	{Code: "N01", Key: "wireguard", Name: "WireGuard", Service: ServiceSingBox, PortOffset: 13, UDP: true, AccountingSource: "v2ray_api_outbound", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true, DownloadFormats: []string{"wireguard"}},
	{Code: "N04", Key: "vless-tls", Name: "VLESS TCP TLS", Service: ServiceSingBox, PortOffset: 14, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "N05", Key: "trojan-ws-tls", Name: "Trojan WS TLS", Service: ServiceSingBox, PortOffset: 15, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "N06", Key: "trojan-grpc-tls", Name: "Trojan gRPC TLS", Service: ServiceSingBox, PortOffset: 16, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "N07", Key: "vless-httpupgrade-tls", Name: "VLESS HTTPUpgrade TLS", Service: ServiceSingBox, PortOffset: 17, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "N09", Key: "hysteria", Name: "Hysteria 1", Service: ServiceSingBox, PortOffset: 18, UDP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "N10", Key: "https-proxy", Name: "HTTPS Proxy", Service: ServiceSingBox, PortOffset: 19, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "N02", Key: "snell-v5", Name: "Snell v5", Service: ServiceSingBox, PortOffset: 20, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: false, V2Ray: true, Shadowrocket: true},
	{Code: "N03", Key: "snell-v6", Name: "Snell v6", Service: ServiceSingBox, PortOffset: 21, TCP: true, AccountingSource: "v2ray_api", Destinations: true, SingBox: true, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "N08", Key: "openvpn", Name: "OpenVPN", Service: ServiceOpenVPN, PortOffset: 22, TCP: true, UDP: true, AccountingSource: "loopback_http", Destinations: true, SingBox: true, Clash: false, V2Ray: false, Shadowrocket: false, DownloadFormats: []string{"openvpn-udp", "openvpn-tcp"}},
	{Code: "N11", Key: "vless-xhttp", Name: "VLESS XHTTP", Service: ServiceXray, PortOffset: 23, TCP: true, AccountingSource: "v2ray_api", Destinations: false, SingBox: false, Clash: true, V2Ray: true, Shadowrocket: true},
	{Code: "N12", Key: "mieru", Name: "Mieru", Service: ServiceMieru, PortOffset: 24, TCP: true, UDP: true, AccountingSource: "loopback_http", Destinations: true, SingBox: false, Clash: true, V2Ray: false, Shadowrocket: false},
	{Code: "N13", Key: "juicity", Name: "Juicity", Service: ServiceJuicity, PortOffset: 25, UDP: true, AccountingSource: "loopback_http", Destinations: true, SingBox: false, Clash: false, V2Ray: true, Shadowrocket: true},
	{Code: "N14", Key: "trusttunnel", Name: "TrustTunnel", Service: ServiceTrustTunnel, PortOffset: 26, TCP: true, UDP: true, AccountingSource: "trusttunnel_metrics", Destinations: false, SingBox: false, Clash: true, V2Ray: false, Shadowrocket: false, DownloadFormats: []string{"trusttunnel", "trusttunnel-uri"}},
	{Code: "N15", Key: "masque", Name: "MASQUE", Service: ServiceMASQUE, PortOffset: 27, TCP: true, UDP: true, AccountingSource: "loopback_http", Destinations: true, SingBox: false, Clash: false, V2Ray: false, Shadowrocket: false, DownloadFormats: []string{"masque"}},
}

// ProtocolManifest returns a copy of the complete 28-node protocol manifest.
func ProtocolManifest() []ProtocolSpec {
	out := make([]ProtocolSpec, len(protocolManifest))
	for i, spec := range protocolManifest {
		if len(spec.DownloadFormats) > 0 {
			spec.DownloadFormats = append([]string(nil), spec.DownloadFormats...)
		}
		out[i] = spec
	}
	return out
}

// AuxiliaryStatsOffset returns the deterministic loopback stats port offset (1..6) for an auxiliary service.
func AuxiliaryStatsOffset(id ServiceID) int {
	switch id {
	case ServiceXray:
		return 1
	case ServiceOpenVPN:
		return 2
	case ServiceMieru:
		return 3
	case ServiceJuicity:
		return 4
	case ServiceTrustTunnel:
		return 5
	case ServiceMASQUE:
		return 6
	default:
		return 0
	}
}
