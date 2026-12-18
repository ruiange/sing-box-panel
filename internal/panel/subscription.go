package panel

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"github.com/go-chi/chi/v5"
	"github.com/ruiange/sing-box-panel/internal/node"
	"github.com/ruiange/sing-box-panel/internal/store"
)

const realityFlow = "xtls-rprx-vision"

type Endpoint struct {
	Host, ServerName, PublicKey, ShortID string
	Port                                 int
	Profiles                             *node.Profiles
	subscriptionNumbers                  map[string]int
}

type subscriptionDownload struct {
	Format   string `json:"format"`
	Label    string `json:"label"`
	Filename string `json:"filename,omitempty"`
	URL      string `json:"url"`
	IPv6URL  string `json:"ipv6Url,omitempty"`
}

type subscriptionLinks struct {
	URL       string                 `json:"url"`
	IPv6URL   string                 `json:"ipv6Url,omitempty"`
	Downloads []subscriptionDownload `json:"downloads,omitempty"`
}

func (s *Service) subscriptionLinks(token string) subscriptionLinks {
	path := "/sub/" + token
	primary := s.publicURL()
	links := subscriptionLinks{URL: primary + path}
	ipv6 := s.cfg.subscriptionIPv6Origin(ipv6RouteSource)
	if ipv6 != "" && ipv6 != primary {
		links.IPv6URL = ipv6 + path
	}
	if p := s.cfg.Endpoint.Profiles; p != nil {
		addDownload := func(format, label, filename string) {
			d := subscriptionDownload{
				Format:   format,
				Label:    label,
				Filename: filename,
				URL:      primary + path + "/" + format,
			}
			if links.IPv6URL != "" {
				d.IPv6URL = links.IPv6URL + "/" + format
			}
			links.Downloads = append(links.Downloads, d)
		}
		if p.WireGuard > 0 && p.WireGuardPublicKey != "" {
			addDownload("wireguard", "WireGuard 配置文件", "wireguard.conf")
		}
		if p.ServiceEnabled(node.ServiceOpenVPN) && p.OpenVPNCACertPEM != "" {
			addDownload("openvpn-udp", "OpenVPN (UDP) 配置", "openvpn-udp.ovpn")
			addDownload("openvpn-tcp", "OpenVPN (TCP) 配置", "openvpn-tcp.ovpn")
		}
		if p.ServiceEnabled(node.ServiceTrustTunnel) {
			addDownload("trusttunnel", "TrustTunnel (HTTP/2) 配置", "trusttunnel.toml")
			addDownload("trusttunnel-h3", "TrustTunnel (HTTP/3) 配置", "trusttunnel-h3.toml")
			addDownload("trusttunnel-uri", "TrustTunnel 深链 (tt://)", "")
		}
		if p.ServiceEnabled(node.ServiceMASQUE) {
			addDownload("masque", "MASQUE (CONNECT-IP / CONNECT-UDP) 配置", "masque.json")
		}
	}
	return links
}

func (cfg Config) subscriptionIPv6Origin(routeSource func() string) string {
	if !cfg.DirectHTTP {
		return ""
	}
	host, port, err := net.SplitHostPort(cfg.Listen)
	if err != nil {
		return ""
	}
	if host == "" || host == "::" {
		// Reuse the configured direct address when it is already IPv6.
		public, err := url.Parse(cfg.PublicURL)
		if err == nil && public.Scheme == "http" && public.Port() == port && strings.Contains(public.Hostname(), ":") {
			host = public.Hostname()
		} else {
			host = routeSource()
		}
	}
	ip, err := PublicIP(host)
	if err != nil || !strings.Contains(ip, ":") {
		return ""
	}
	return "http://" + net.JoinHostPort(ip, port)
}

func ipv6RouteSource() string {
	// Use the same route target as dsb. A UDP connect without a write only selects a local address.
	conn, err := net.DialUDP("udp6", nil, &net.UDPAddr{IP: net.ParseIP("2606:4700:4700::1111"), Port: 443})
	if err != nil {
		return ""
	}
	defer conn.Close()
	return conn.LocalAddr().(*net.UDPAddr).IP.String()
}

func (s *Service) subscription(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store, private")
	w.Header().Set("X-Robots-Tag", "noindex, nofollow")
	token := chi.URLParam(r, "token")
	if len(token) != 43 || s.node == nil {
		http.NotFound(w, r)
		return
	}
	if _, err := base64.RawURLEncoding.DecodeString(token); err != nil {
		http.NotFound(w, r)
		return
	}
	s.mu.Lock()
	device, err := s.store.GetDeviceBySubscriptionToken(r.Context(), token)
	s.mu.Unlock()
	if errors.Is(err, store.ErrNotFound) || (err == nil && !device.Enabled) {
		http.NotFound(w, r)
		return
	}
	if err != nil {
		s.log.Error("读取订阅失败", "error", err)
		http.Error(w, "订阅暂不可用", http.StatusServiceUnavailable)
		return
	}
	format := chi.URLParam(r, "format")
	// Older panel versions labelled the v2ray subscription for both clients.
	if (format == "" || format == "v2ray") && strings.Contains(strings.ToLower(r.UserAgent()), "shadowrocket") {
		format = "shadowrocket"
	}
	endpoint := s.subscriptionEndpoint()
	switch format {
	case "", "v2ray", "shadowrocket":
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		var links []string
		if format == "shadowrocket" {
			links = endpoint.shadowrocketLinks(device)
		} else {
			links = endpoint.v2rayLinks(device)
		}
		_, _ = w.Write([]byte(base64.StdEncoding.EncodeToString([]byte(strings.Join(links, "\n") + "\n"))))
	case "clash":
		w.Header().Set("Content-Type", "application/yaml; charset=utf-8")
		// JSON is valid YAML 1.2. Encoding it here escapes user-defined node names.
		writeSubscriptionJSON(w, endpoint.clashConfig(device))
	case "sing-box":
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		writeSubscriptionJSON(w, endpoint.singBoxConfig(device))
	case "wireguard":
		if endpoint.Profiles == nil || endpoint.Profiles.WireGuard <= 0 || endpoint.Profiles.WireGuardPublicKey == "" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		w.Header().Set("Content-Disposition", `attachment; filename="wireguard.conf"`)
		_, _ = w.Write([]byte(endpoint.wireGuardConfig(device)))
	case "openvpn-udp", "openvpn-tcp":
		if endpoint.Profiles == nil || !endpoint.Profiles.ServiceEnabled(node.ServiceOpenVPN) || endpoint.Profiles.OpenVPNCACertPEM == "" {
			http.NotFound(w, r)
			return
		}
		proto := "udp"
		filename := "openvpn-udp.ovpn"
		if format == "openvpn-tcp" {
			proto = "tcp-client"
			filename = "openvpn-tcp.ovpn"
		}
		w.Header().Set("Content-Type", "application/x-openvpn-profile; charset=utf-8")
		w.Header().Set("Content-Disposition", `attachment; filename="`+filename+`"`)
		_, _ = w.Write([]byte(endpoint.openVPNConfig(device, proto)))
	case "trusttunnel", "trusttunnel-h3":
		if endpoint.Profiles == nil || !endpoint.Profiles.ServiceEnabled(node.ServiceTrustTunnel) {
			http.NotFound(w, r)
			return
		}
		proto := "http2"
		filename := "trusttunnel.toml"
		if format == "trusttunnel-h3" {
			proto = "http3"
			filename = "trusttunnel-h3.toml"
		}
		w.Header().Set("Content-Type", "application/toml; charset=utf-8")
		w.Header().Set("Content-Disposition", `attachment; filename="`+filename+`"`)
		_, _ = w.Write([]byte(endpoint.trustTunnelConfig(device, proto)))
	case "trusttunnel-uri":
		if endpoint.Profiles == nil || !endpoint.Profiles.ServiceEnabled(node.ServiceTrustTunnel) {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		_, _ = w.Write([]byte(endpoint.trustTunnelDeepLinks(device)))
	case "masque":
		if endpoint.Profiles == nil || !endpoint.Profiles.ServiceEnabled(node.ServiceMASQUE) {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.Header().Set("Content-Disposition", `attachment; filename="masque.json"`)
		writeSubscriptionJSON(w, endpoint.masqueProfile(device))
	default:
		http.NotFound(w, r)
	}
}

func writeSubscriptionJSON(w http.ResponseWriter, data any) {
	encoder := json.NewEncoder(w)
	encoder.SetIndent("", "  ")
	_ = encoder.Encode(data)
}

func (e Endpoint) shareURL(device store.Device) string {
	params := url.Values{
		"encryption": {"none"}, "type": {"tcp"}, "security": {"reality"}, "flow": {realityFlow},
		"sni": {e.ServerName}, "pbk": {e.PublicKey}, "sid": {e.ShortID}, "fp": {"chrome"},
	}
	fragment := device.Name
	if e.subscriptionNumbers != nil {
		fragment = e.subscriptionName(device, "VLESS Reality")
	}
	return (&url.URL{
		Scheme: "vless", User: url.User(device.UUID), Host: net.JoinHostPort(e.Host, strconv.Itoa(e.Port)),
		RawQuery: params.Encode(), Fragment: fragment,
	}).String()
}

func (e Endpoint) clashConfig(device store.Device) map[string]any {
	e = e.withSubscriptionNumbers("clash")
	const group = "Sing-Box Panel"
	name := e.subscriptionName(device, "VLESS")
	proxy := map[string]any{
		"type": "vless", "name": name, "server": e.Host, "port": e.Port, "uuid": device.UUID,
		"network": "tcp", "tls": true, "udp": true, "flow": realityFlow, "servername": e.ServerName,
		"client-fingerprint": "chrome", "reality-opts": map[string]any{"public-key": e.PublicKey, "short-id": e.ShortID},
	}
	proxies := []clientConfig{proxy}
	if e.Profiles != nil {
		extra := e.clashAdditional(device)
		proxies = append(proxies, extra...)
	}
	orderSubscriptionConfigs(proxies, "name", device)
	names := make([]string, 0, len(proxies))
	for _, proxy := range proxies {
		names = append(names, proxy["name"].(string))
	}
	return map[string]any{
		"mixed-port": 7890, "allow-lan": false, "mode": "rule", "log-level": "info",
		"proxies":      proxies,
		"proxy-groups": []any{map[string]any{"name": group, "type": "select", "proxies": names}},
		"rules":        []string{"MATCH," + group},
	}
}

const (
	protocolHy2              = "Hysteria2"
	protocolTUIC             = "TUIC"
	protocolShadow           = "ShadowTLS"
	protocolSS               = "Shadowsocks"
	protocolTrojan           = "Trojan"
	protocolVMess            = "VMess WS"
	protocolVLESS            = "VLESS WS TLS"
	protocolH2               = "H2 Reality"
	protocolGRPC             = "gRPC Reality"
	protocolAnyTLS           = "AnyTLS"
	protocolNaive2           = "Naive HTTP2"
	protocolNaive3           = "Naive HTTP3"
	protocolWireGuard        = "WireGuard"
	protocolVLESSTLS         = "VLESS TCP TLS"
	protocolTrojanWS         = "Trojan WS TLS"
	protocolTrojanGRPC       = "Trojan gRPC TLS"
	protocolVLESSHTTPUpgrade = "VLESS HTTPUpgrade TLS"
	protocolHysteria         = "Hysteria 1"
	protocolHTTPSProxy       = "HTTPS Proxy"
	protocolSnellV5          = "Snell v5"
	protocolSnellV6          = "Snell v6"
	protocolOpenVPNUDP       = "OpenVPN UDP"
	protocolOpenVPNTCP       = "OpenVPN TCP"
	protocolVLESSXHTTP       = "VLESS XHTTP"
	protocolMieruTCP         = "Mieru TCP"
	protocolMieruUDP         = "Mieru UDP"
	protocolJuicity          = "Juicity"
	protocolTrustTunnelH2    = "TrustTunnel H2"
	protocolTrustTunnelH3    = "TrustTunnel H3"
)

type clientConfig = map[string]any

func deviceCredentials(device store.Device) node.Credentials {
	return (node.Device{ID: device.ID, UUID: device.UUID, TunnelSlot: device.TunnelSlot}).Credentials()
}

func clientName(device store.Device, protocol string) string {
	return strings.TrimSpace(device.Name) + " · " + protocol
}

// Shadowrocket HPKP and Mihomo fingerprint use the SHA256 leaf digest in
// OpenSSL fingerprint format. Sing-box uses the separate SPKI pin.
func (e Endpoint) leafFingerprint() string {
	block, _ := pem.Decode([]byte(e.Profiles.TLSCertificatePEM))
	if block == nil {
		return ""
	}
	sum := sha256.Sum256(block.Bytes)
	return strings.ToUpper(strings.ReplaceAll(strings.TrimSpace(fmt.Sprintf("% X", sum)), " ", ":"))
}

func (e Endpoint) leafCertSHA256Base64() string {
	block, _ := pem.Decode([]byte(e.Profiles.TLSCertificatePEM))
	if block == nil {
		return ""
	}
	sum := sha256.Sum256(block.Bytes)
	return base64.StdEncoding.EncodeToString(sum[:])
}

func (e Endpoint) shadowTLSServerName() string {
	if name := e.Profiles.ShadowTLSServerName; name != "" {
		return name
	}
	return e.ServerName
}

func (e Endpoint) address(port int) string {
	return net.JoinHostPort(e.Host, strconv.Itoa(port))
}

func userURL(scheme string, user *url.Userinfo, host string, params url.Values, fragment string) string {
	return (&url.URL{Scheme: scheme, User: user, Host: host, RawQuery: params.Encode(), Fragment: fragment}).String()
}

// Some Shadowrocket share schemes encode the whole authority as one base64
// value. Using url.URL.Host would alter slashes in that value.
func shadowrocketURL(scheme, authority string, params url.Values, fragment string) string {
	result := scheme + "://" + base64.StdEncoding.EncodeToString([]byte(authority))
	if query := params.Encode(); query != "" {
		result += "?" + strings.ReplaceAll(query, "+", "%20")
	}
	if fragment != "" {
		result += (&url.URL{Fragment: fragment}).String()
	}
	return result
}

func (e Endpoint) shadowrocketLinks(device store.Device) []string {
	e = e.withSubscriptionNumbers("shadowrocket")
	vision := e.shareURL(device)
	p := e.Profiles
	if p == nil {
		return []string{vision}
	}
	creds := deviceCredentials(device)
	pin := e.leafFingerprint()
	pinned := func() url.Values { return url.Values{"peer": {p.TLSName}, "hpkp": {pin}} }
	reality := func(protocol, obfs, path string, port int) string {
		return shadowrocketURL("vless", "auto:"+creds.UUID+"@"+e.address(port), url.Values{
			"remarks": {e.subscriptionName(device, protocol)}, "path": {path}, "obfs": {obfs}, "tls": {"1"},
			"peer": {e.ServerName}, "alpn": {"h2"}, "pbk": {e.PublicKey}, "sid": {e.ShortID}, "fp": {"chrome"},
		}, "")
	}
	hy2 := pinned()
	hy2.Set("obfs", "none")
	tuic := pinned()
	tuic.Set("alpn", "h3")
	tuic.Set("congestion_control", "bbr")
	tuic.Set("udp_relay_mode", "native")
	shadowPlugin, _ := json.Marshal(map[string]string{"version": "3", "host": e.shadowTLSServerName(), "password": creds.ShadowTLS})
	wsTLS := pinned()
	wsTLS.Set("tls", "1")
	wsTLS.Set("obfs", "websocket")
	wsTLS.Set("obfsParam", p.TLSName)
	wsTLS.Set("path", p.WSPath)
	wsTLS.Set("remarks", e.subscriptionName(device, protocolVLESS))
	anyTLS := pinned()
	anyTLS.Set("udp", "1")
	naive2, naive3 := pinned(), pinned()
	naive2.Set("alpn", "h2,http/1.1")
	naive2.Set("padding", "1")
	naive2.Set("uot", "2")
	naive3.Set("alpn", "h3")
	naive3.Set("padding", "1")
	vlessTLS := pinned()
	vlessTLS.Set("tls", "1")
	vlessTLS.Set("remarks", e.subscriptionName(device, protocolVLESSTLS))
	trojanWS := pinned()
	trojanWS.Set("obfs", "websocket")
	trojanWS.Set("path", p.WSPath)
	trojanWS.Set("obfsParam", p.TLSName)
	trojanGRPC := pinned()
	trojanGRPC.Set("obfs", "grpc")
	trojanGRPC.Set("path", p.GRPCService)
	trojanGRPC.Set("obfsParam", p.TLSName)
	vlessHU := pinned()
	vlessHU.Set("tls", "1")
	vlessHU.Set("obfs", "httpupgrade")
	vlessHU.Set("path", p.HTTPUpgradePath)
	vlessHU.Set("obfsParam", p.TLSName)
	vlessHU.Set("remarks", e.subscriptionName(device, protocolVLESSHTTPUpgrade))
	hy1 := pinned()
	hy1.Set("auth", creds.Hysteria)
	hy1.Set("upmbps", strconv.Itoa(node.DefaultHysteriaMbps))
	hy1.Set("downmbps", strconv.Itoa(node.DefaultHysteriaMbps))
	hy1.Set("alpn", "hysteria")
	hy1.Set("protocol", "udp")
	snell5 := url.Values{"psk": {p.SnellV5PSK}, "version": {"5"}, "userkey": {creds.SnellV5}, "obfs": {"none"}}
	snell6 := url.Values{"psk": {p.SnellV6PSK}, "version": {"6"}, "userkey": {creds.SnellV6}, "mode": {"default"}}
	// Protocol names parallel the links below and determine display priority.
	protocols := []string{
		protocolHy2, "VLESS Reality", protocolTUIC, protocolAnyTLS, protocolTrojan,
		protocolShadow, protocolSS, protocolVMess, protocolVLESS, protocolH2, protocolGRPC,
		protocolNaive2, protocolNaive3, protocolVLESSTLS, protocolTrojanWS, protocolTrojanGRPC,
		protocolVLESSHTTPUpgrade, protocolHysteria, protocolHTTPSProxy, protocolSnellV5, protocolSnellV6,
	}
	links := []string{
		userURL("hysteria2", url.User(creds.Hysteria2), e.address(p.Hysteria2), hy2, e.subscriptionName(device, protocolHy2)),
		vision,
		// Shadowrocket uses password:uuid for TUIC.
		userURL("tuic", url.UserPassword(creds.TUIC, creds.UUID), e.address(p.TUIC), tuic, e.subscriptionName(device, protocolTUIC)),
		userURL("anytls", url.User(creds.AnyTLS), e.address(p.AnyTLS), anyTLS, e.subscriptionName(device, protocolAnyTLS)),
		userURL("trojan", url.User(creds.Trojan), e.address(p.Trojan), pinned(), e.subscriptionName(device, protocolTrojan)),
		shadowrocketURL("ss", node.ShadowsocksMethod+":"+p.ShadowSSBaseKey+":"+creds.ShadowSS+"@"+e.address(p.ShadowTLS), url.Values{
			"shadow-tls": {base64.StdEncoding.EncodeToString(shadowPlugin)}, "uot": {"2"},
		}, e.subscriptionName(device, protocolShadow)),
		shadowrocketURL("ss", node.ShadowsocksMethod+":"+p.SSBaseKey+":"+creds.Shadowsocks+"@"+e.address(p.Shadowsocks), nil, e.subscriptionName(device, protocolSS)),
		shadowrocketURL("vmess", "aes-128-gcm:"+creds.VMessUUID+"@"+e.address(p.VMessWS), url.Values{
			"remarks": {e.subscriptionName(device, protocolVMess)}, "obfs": {"websocket"}, "path": {p.WSPath}, "obfsParam": {e.Host}, "alterId": {"0"},
		}, ""),
		shadowrocketURL("vless", "auto:"+creds.UUID+"@"+e.address(p.VLESSWSTLS), wsTLS, ""),
		reality(protocolH2, "h2", p.WSPath, p.H2Reality),
		reality(protocolGRPC, "grpc", p.GRPCService, p.GRPCReality),
		shadowrocketURL("http2", creds.Username+":"+creds.Naive+"@"+e.address(p.NaiveHTTP2), naive2, e.subscriptionName(device, protocolNaive2)),
		shadowrocketURL("http3", creds.Username+":"+creds.Naive+"@"+e.address(p.NaiveHTTP3), naive3, e.subscriptionName(device, protocolNaive3)),
		// Appended new protocols (Batch 1 & Batch 2).
		shadowrocketURL("vless", "auto:"+creds.UUID+"@"+e.address(p.VLESSTLS), vlessTLS, ""),
		userURL("trojan", url.User(creds.Trojan), e.address(p.TrojanWSTLS), trojanWS, e.subscriptionName(device, protocolTrojanWS)),
		userURL("trojan", url.User(creds.Trojan), e.address(p.TrojanGRPCTLS), trojanGRPC, e.subscriptionName(device, protocolTrojanGRPC)),
		shadowrocketURL("vless", "auto:"+creds.UUID+"@"+e.address(p.VLESSHTTPUpgradeTLS), vlessHU, ""),
		userURL("hysteria", nil, e.address(p.Hysteria), hy1, e.subscriptionName(device, protocolHysteria)),
		shadowrocketURL("https", creds.Username+":"+creds.HTTPProxy+"@"+e.address(p.HTTPSProxy), pinned(), e.subscriptionName(device, protocolHTTPSProxy)),
		userURL("snell", nil, e.address(p.SnellV5), snell5, e.subscriptionName(device, protocolSnellV5)),
		userURL("snell", nil, e.address(p.SnellV6), snell6, e.subscriptionName(device, protocolSnellV6)),
	}
	if p.WireGuard > 0 && p.WireGuardPublicKey != "" {
		wg := url.Values{
			"publicKey":    {p.WireGuardPublicKey},
			"privateKey":   {creds.WireGuardPrivateKey},
			"presharedKey": {creds.WireGuardPSK},
			"ip":           {creds.WireGuardIPv4 + "," + creds.WireGuardIPv6},
			"mtu":          {strconv.Itoa(node.DefaultWireGuardMTU)},
			"udp":          {"1"},
		}
		links = append(links, userURL("wg", nil, e.address(p.WireGuard), wg, e.subscriptionName(device, protocolWireGuard)))
		protocols = append(protocols, protocolWireGuard)
	}
	if p.ServiceEnabled(node.ServiceXray) {
		xhttp := pinned()
		xhttp.Set("tls", "1")
		xhttp.Set("obfs", "xhttp")
		xhttp.Set("path", p.XHTTPPath)
		xhttp.Set("obfsParam", p.TLSName)
		xhttp.Set("mode", "auto")
		xhttp.Set("remarks", e.subscriptionName(device, protocolVLESSXHTTP))
		links = append(links, shadowrocketURL("vless", "auto:"+creds.UUID+"@"+e.address(p.VLESSXHTTP), xhttp, ""))
		protocols = append(protocols, protocolVLESSXHTTP)
	}
	if p.ServiceEnabled(node.ServiceJuicity) {
		juicityParams := url.Values{
			"sni":                     {p.TLSName},
			"hpkp":                    {pin},
			"congestion_control":      {"bbr"},
			"pinned_certchain_sha256": {e.leafCertSHA256Base64()},
		}
		links = append(links, userURL("juicity", url.UserPassword(creds.UUID, creds.Juicity), e.address(p.Juicity), juicityParams, e.subscriptionName(device, protocolJuicity)))
		protocols = append(protocols, protocolJuicity)
	}
	return orderSubscriptionLinks(links, protocols)
}

func v2rayCustomLink(scheme string, data clientConfig) string {
	data["ConfigVersion"] = 4
	encoded, _ := json.Marshal(data)
	return "v2rayn://" + scheme + "/" + base64.RawURLEncoding.EncodeToString(encoded)
}

func (e Endpoint) v2rayLinks(device store.Device) []string {
	e = e.withSubscriptionNumbers("v2ray")
	links := []string{e.shareURL(device)}
	p := e.Profiles
	if p == nil {
		return links
	}
	protocols := []string{
		"VLESS Reality", protocolHy2, protocolTUIC,
		protocolShadow, protocolShadow, protocolShadow, protocolSS, protocolTrojan,
		protocolVMess, protocolVLESS, protocolH2, protocolGRPC, protocolAnyTLS,
		protocolNaive2, protocolNaive3, protocolVLESSTLS, protocolTrojanWS, protocolTrojanGRPC,
		protocolVLESSHTTPUpgrade, protocolHysteria, protocolHTTPSProxy, protocolSnellV5, protocolSnellV6,
	}
	creds := deviceCredentials(device)
	certificate := strings.TrimSpace(p.TLSCertificatePEM)
	profile := func(configType, port int, name, password string) clientConfig {
		return clientConfig{
			"ConfigType": configType, "CoreType": 24, "Remarks": e.subscriptionName(device, name), "Address": e.Host,
			"Port": port, "Password": password, "StreamSecurity": "tls", "AllowInsecure": "false", "Sni": p.TLSName, "Cert": certificate,
		}
	}
	grpcURL := userURL("vless", url.User(creds.UUID), e.address(p.GRPCReality), url.Values{
		"encryption": {"none"}, "type": {"grpc"}, "serviceName": {p.GRPCService}, "mode": {"gun"}, "security": {"reality"},
		"sni": {e.ServerName}, "pbk": {e.PublicKey}, "sid": {e.ShortID}, "fp": {"chrome"}, "alpn": {"h2"},
	}, e.subscriptionName(device, protocolGRPC))
	vmess, _ := json.Marshal(clientConfig{
		"v": "2", "ps": e.subscriptionName(device, protocolVMess), "add": e.Host, "port": strconv.Itoa(p.VMessWS),
		"id": creds.VMessUUID, "aid": "0", "scy": "aes-128-gcm", "net": "ws", "type": "none", "host": e.Host, "path": p.WSPath,
	})
	tuic := profile(8, p.TUIC, protocolTUIC, creds.TUIC)
	tuic["Username"], tuic["Alpn"] = creds.UUID, "h3"
	tuic["ProtoExtraObj"] = clientConfig{"CongestionControl": "bbr"}
	trojan := profile(6, p.Trojan, protocolTrojan, creds.Trojan)
	trojan["Network"] = "raw"
	vlessWS := profile(5, p.VLESSWSTLS, protocolVLESS, creds.UUID)
	vlessWS["Network"] = "ws"
	vlessWS["TransportExtraObj"] = clientConfig{"Path": p.WSPath, "Host": p.TLSName}
	naive2, naive3 := profile(12, p.NaiveHTTP2, protocolNaive2, creds.Naive), profile(12, p.NaiveHTTP3, protocolNaive3, creds.Naive)
	naive2["Username"], naive3["Username"] = creds.Username, creds.Username
	naive3["ProtoExtraObj"] = clientConfig{"NaiveQuic": true, "CongestionControl": "bbr"}

	// v2rayN imports two custom outbounds and a native chain that references them.
	shadowOuterTag, shadowInnerTag := "shadowtls-transport", "shadowtls-shadowsocks"
	shadowOuter, shadowInner := e.singBoxShadow(creds, shadowOuterTag, shadowInnerTag)
	delete(shadowInner, "detour")
	shadowOut := v2rayCustomLink("shadowtls", clientConfig{"ConfigType": 13, "CoreType": 24, "IndexId": shadowOuterTag,
		"Remarks": e.subscriptionName(device, "ShadowTLS transport"), "CustomOutboundObj": shadowOuter})
	shadowSS := v2rayCustomLink("shadowsocks", clientConfig{"ConfigType": 13, "CoreType": 24, "IndexId": shadowInnerTag,
		"Remarks": e.subscriptionName(device, "ShadowTLS Shadowsocks"), "CustomOutboundObj": shadowInner})
	shadowChain := v2rayCustomLink("proxychain", clientConfig{"ConfigType": 102, "CoreType": 24,
		"Remarks": e.subscriptionName(device, protocolShadow), "ProtoExtraObj": clientConfig{"ChildItems": shadowOuterTag + "," + shadowInnerTag}})
	h2 := v2rayCustomLink("vless", clientConfig{"ConfigType": 13, "CoreType": 24, "Remarks": e.subscriptionName(device, protocolH2),
		"CustomOutboundObj": e.singBoxH2(creds, "h2-reality")})
	vlessTLS := profile(5, p.VLESSTLS, protocolVLESSTLS, creds.UUID)
	vlessTLS["Network"] = "raw"
	trojanWS := profile(6, p.TrojanWSTLS, protocolTrojanWS, creds.Trojan)
	trojanWS["Network"] = "ws"
	trojanWS["TransportExtraObj"] = clientConfig{"Path": p.WSPath, "Host": p.TLSName}
	trojanGRPC := profile(6, p.TrojanGRPCTLS, protocolTrojanGRPC, creds.Trojan)
	trojanGRPC["Network"] = "grpc"
	trojanGRPC["TransportExtraObj"] = clientConfig{"Path": p.GRPCService}
	vlessHU := profile(5, p.VLESSHTTPUpgradeTLS, protocolVLESSHTTPUpgrade, creds.UUID)
	vlessHU["Network"] = "httpupgrade"
	vlessHU["TransportExtraObj"] = clientConfig{"Path": p.HTTPUpgradePath, "Host": p.TLSName}
	hy1 := v2rayCustomLink("hysteria", clientConfig{"ConfigType": 13, "CoreType": 24, "Remarks": e.subscriptionName(device, protocolHysteria),
		"CustomOutboundObj": e.singBoxHysteria1(creds, "hysteria")})
	httpsProxy := v2rayCustomLink("http", clientConfig{"ConfigType": 13, "CoreType": 24, "Remarks": e.subscriptionName(device, protocolHTTPSProxy),
		"CustomOutboundObj": e.singBoxHTTPSProxy(creds, "https-proxy")})
	snell5 := v2rayCustomLink("snell", clientConfig{"ConfigType": 13, "CoreType": 24, "Remarks": e.subscriptionName(device, protocolSnellV5),
		"CustomOutboundObj": e.singBoxSnellV5(creds, "snell-v5")})
	snell6 := v2rayCustomLink("snell", clientConfig{"ConfigType": 13, "CoreType": 24, "Remarks": e.subscriptionName(device, protocolSnellV6),
		"CustomOutboundObj": e.singBoxSnellV6(creds, "snell-v6")})
	links = append(links,
		v2rayCustomLink("hysteria2", profile(7, p.Hysteria2, protocolHy2, creds.Hysteria2)), v2rayCustomLink("tuic", tuic),
		shadowOut, shadowSS, shadowChain,
		userURL("ss", url.UserPassword(node.ShadowsocksMethod, p.SSBaseKey+":"+creds.Shadowsocks), e.address(p.Shadowsocks), nil, e.subscriptionName(device, protocolSS)),
		v2rayCustomLink("trojan", trojan), "vmess://"+base64.StdEncoding.EncodeToString(vmess), v2rayCustomLink("vless", vlessWS),
		h2, grpcURL, v2rayCustomLink("anytls", profile(11, p.AnyTLS, protocolAnyTLS, creds.AnyTLS)),
		v2rayCustomLink("naive", naive2), v2rayCustomLink("naive", naive3),
		v2rayCustomLink("vless", vlessTLS), v2rayCustomLink("trojan", trojanWS), v2rayCustomLink("trojan", trojanGRPC),
		v2rayCustomLink("vless", vlessHU), hy1, httpsProxy, snell5, snell6,
	)
	if p.WireGuard > 0 && p.WireGuardPublicKey != "" {
		wgParams := url.Values{
			"publickey":    {p.WireGuardPublicKey},
			"presharedkey": {creds.WireGuardPSK},
			"address":      {creds.WireGuardIPv4 + "/32," + creds.WireGuardIPv6 + "/128"},
			"mtu":          {strconv.Itoa(node.DefaultWireGuardMTU)},
		}
		links = append(links, userURL("wireguard", url.User(creds.WireGuardPrivateKey), e.address(p.WireGuard), wgParams, e.subscriptionName(device, protocolWireGuard)))
		protocols = append(protocols, protocolWireGuard)
	}
	if p.ServiceEnabled(node.ServiceXray) {
		xhttp := profile(5, p.VLESSXHTTP, protocolVLESSXHTTP, creds.UUID)
		xhttp["CoreType"] = 2 // Xray-core
		xhttp["Network"] = "xhttp"
		xhttp["TransportExtraObj"] = clientConfig{"Path": p.XHTTPPath, "Host": p.TLSName, "Mode": "auto"}
		links = append(links, v2rayCustomLink("vless", xhttp))
		protocols = append(protocols, protocolVLESSXHTTP)
	}
	if p.ServiceEnabled(node.ServiceJuicity) {
		juicityParams := url.Values{
			"congestion_control":      {"bbr"},
			"sni":                     {p.TLSName},
			"pinned_certchain_sha256": {e.leafCertSHA256Base64()},
			"allow_insecure":          {"0"},
		}
		links = append(links, userURL("juicity", url.UserPassword(creds.UUID, creds.Juicity), e.address(p.Juicity), juicityParams, e.subscriptionName(device, protocolJuicity)))
		protocols = append(protocols, protocolJuicity)
	}
	return orderSubscriptionLinks(links, protocols)
}

func boxOutbound(protocol, tag, host string, port int, options clientConfig) clientConfig {
	options["type"], options["tag"] = protocol, tag
	if host != "" {
		options["server"], options["server_port"] = host, port
	}
	return options
}

func (e Endpoint) singBoxRealityTLS() clientConfig {
	return clientConfig{
		"enabled": true, "server_name": e.ServerName,
		"utls":    clientConfig{"enabled": true, "fingerprint": "chrome"},
		"reality": clientConfig{"enabled": true, "public_key": e.PublicKey, "short_id": e.ShortID},
	}
}

func (e Endpoint) singBoxPinnedTLS(alpn ...string) clientConfig {
	tls := clientConfig{
		"enabled": true, "server_name": e.Profiles.TLSName,
		"certificate_public_key_sha256": []string{e.Profiles.TLSPin},
	}
	if len(alpn) != 0 {
		tls["alpn"] = alpn
	}
	return tls
}

func (e Endpoint) singBoxShadow(c node.Credentials, outerTag, innerTag string) (clientConfig, clientConfig) {
	p := e.Profiles
	outer := boxOutbound("shadowtls", outerTag, e.Host, p.ShadowTLS, clientConfig{
		"version": 3, "password": c.ShadowTLS,
		"tls": clientConfig{"enabled": true, "server_name": e.shadowTLSServerName()},
	})
	inner := boxOutbound("shadowsocks", innerTag, "", 0, clientConfig{
		"method": node.ShadowsocksMethod, "password": p.ShadowSSBaseKey + ":" + c.ShadowSS, "detour": outerTag, "udp_over_tcp": true,
	})
	return outer, inner
}

func (e Endpoint) singBoxH2(c node.Credentials, tag string) clientConfig {
	tls := e.singBoxRealityTLS()
	tls["alpn"] = []string{"h2"}
	return boxOutbound("vless", tag, e.Host, e.Profiles.H2Reality, clientConfig{
		"uuid": c.UUID, "tls": tls, "transport": clientConfig{"type": "http", "path": e.Profiles.WSPath, "host": []string{e.ServerName}},
	})
}

func (e Endpoint) singBoxHysteria1(c node.Credentials, tag string) clientConfig {
	return boxOutbound("hysteria", tag, e.Host, e.Profiles.Hysteria, clientConfig{
		"auth_str": c.Hysteria, "up_mbps": node.DefaultHysteriaMbps, "down_mbps": node.DefaultHysteriaMbps,
		"tls": e.singBoxPinnedTLS("hysteria"),
	})
}

func (e Endpoint) singBoxHTTPSProxy(c node.Credentials, tag string) clientConfig {
	return boxOutbound("http", tag, e.Host, e.Profiles.HTTPSProxy, clientConfig{
		"username": c.Username, "password": c.HTTPProxy, "tls": e.singBoxPinnedTLS(),
	})
}

func (e Endpoint) singBoxSnellV5(c node.Credentials, tag string) clientConfig {
	return boxOutbound("snell", tag, e.Host, e.Profiles.SnellV5, clientConfig{
		"version": 4, "psk": e.Profiles.SnellV5PSK, "userkey": c.SnellV5, "obfs_mode": "none",
	})
}

func (e Endpoint) singBoxSnellV6(c node.Credentials, tag string) clientConfig {
	return boxOutbound("snell", tag, e.Host, e.Profiles.SnellV6, clientConfig{
		"version": 6, "psk": e.Profiles.SnellV6PSK, "userkey": c.SnellV6, "mode": "default",
	})
}

func (e Endpoint) singBoxConfig(device store.Device) map[string]any {
	e = e.withSubscriptionNumbers("sing-box")
	p := e.Profiles
	realityTag := e.subscriptionName(device, "VLESS Reality")
	reality := boxOutbound("vless", realityTag, e.Host, e.Port, clientConfig{
		"uuid": device.UUID, "flow": realityFlow, "tls": e.singBoxRealityTLS(),
	})
	outbounds := []clientConfig{reality}
	var endpoints []clientConfig
	final := "proxy"
	if p == nil {
		final = realityTag
	}
	if p != nil {
		c := deviceCredentials(device)
		name := func(protocol string) string { return e.subscriptionName(device, protocol) }
		outer, inner := e.singBoxShadow(c, "shadowtls-transport", name(protocolShadow))
		ws := clientConfig{"type": "ws", "path": p.WSPath}
		grpcTLS := e.singBoxRealityTLS()
		grpcTLS["alpn"] = []string{"h2"}
		naive := func(port int, protocol string, quic bool) clientConfig {
			options := clientConfig{
				"username": c.Username, "password": c.Naive, "quic": quic,
				"tls": clientConfig{"enabled": true, "server_name": p.TLSName, "certificate": []string{p.TLSCertificatePEM}},
			}
			if quic {
				options["quic_congestion_control"] = "bbr"
			} else {
				options["udp_over_tcp"] = true
			}
			return boxOutbound("naive", name(protocol), e.Host, port, options)
		}
		outbounds = append(outbounds,
			boxOutbound("hysteria2", name(protocolHy2), e.Host, p.Hysteria2, clientConfig{"password": c.Hysteria2, "tls": e.singBoxPinnedTLS("h3")}),
			boxOutbound("tuic", name(protocolTUIC), e.Host, p.TUIC, clientConfig{
				"uuid": c.UUID, "password": c.TUIC, "congestion_control": "bbr", "udp_relay_mode": "native", "tls": e.singBoxPinnedTLS("h3"),
			}),
			inner,
			boxOutbound("shadowsocks", name(protocolSS), e.Host, p.Shadowsocks, clientConfig{"method": node.ShadowsocksMethod, "password": p.SSBaseKey + ":" + c.Shadowsocks}),
			boxOutbound("trojan", name(protocolTrojan), e.Host, p.Trojan, clientConfig{"password": c.Trojan, "tls": e.singBoxPinnedTLS()}),
			boxOutbound("vmess", name(protocolVMess), e.Host, p.VMessWS, clientConfig{"uuid": c.VMessUUID, "security": "aes-128-gcm", "transport": ws}),
			boxOutbound("vless", name(protocolVLESS), e.Host, p.VLESSWSTLS, clientConfig{"uuid": c.UUID, "tls": e.singBoxPinnedTLS("http/1.1"), "transport": ws}),
			e.singBoxH2(c, name(protocolH2)),
			boxOutbound("vless", name(protocolGRPC), e.Host, p.GRPCReality, clientConfig{
				"uuid": c.UUID, "tls": grpcTLS, "transport": clientConfig{"type": "grpc", "service_name": p.GRPCService},
			}),
			boxOutbound("anytls", name(protocolAnyTLS), e.Host, p.AnyTLS, clientConfig{"password": c.AnyTLS, "tls": e.singBoxPinnedTLS()}),
			naive(p.NaiveHTTP2, protocolNaive2, false), naive(p.NaiveHTTP3, protocolNaive3, true),
			boxOutbound("vless", name(protocolVLESSTLS), e.Host, p.VLESSTLS, clientConfig{"uuid": c.UUID, "tls": e.singBoxPinnedTLS()}),
			boxOutbound("trojan", name(protocolTrojanWS), e.Host, p.TrojanWSTLS, clientConfig{
				"password": c.Trojan, "tls": e.singBoxPinnedTLS("http/1.1"),
				"transport": clientConfig{"type": "ws", "path": p.WSPath, "headers": map[string]string{"Host": p.TLSName}},
			}),
			boxOutbound("trojan", name(protocolTrojanGRPC), e.Host, p.TrojanGRPCTLS, clientConfig{
				"password": c.Trojan, "tls": e.singBoxPinnedTLS("h2"),
				"transport": clientConfig{"type": "grpc", "service_name": p.GRPCService},
			}),
			boxOutbound("vless", name(protocolVLESSHTTPUpgrade), e.Host, p.VLESSHTTPUpgradeTLS, clientConfig{
				"uuid": c.UUID, "tls": e.singBoxPinnedTLS("http/1.1"),
				"transport": clientConfig{"type": "httpupgrade", "path": p.HTTPUpgradePath, "host": p.TLSName},
			}),
			e.singBoxHysteria1(c, name(protocolHysteria)),
			e.singBoxHTTPSProxy(c, name(protocolHTTPSProxy)),
			e.singBoxSnellV5(c, name(protocolSnellV5)),
			e.singBoxSnellV6(c, name(protocolSnellV6)),
		)
		orderSubscriptionConfigs(outbounds, "tag", device)
		choices := make([]string, 0, len(outbounds)+4)
		for _, outbound := range outbounds {
			choices = append(choices, outbound["tag"].(string))
		}
		if p.WireGuard > 0 && p.WireGuardPublicKey != "" {
			wgTag := name(protocolWireGuard)
			endpoints = append(endpoints, clientConfig{
				"type":        "wireguard",
				"tag":         wgTag,
				"address":     []string{c.WireGuardIPv4 + "/32", c.WireGuardIPv6 + "/128"},
				"private_key": c.WireGuardPrivateKey,
				"mtu":         node.DefaultWireGuardMTU,
				"peers": []clientConfig{{
					"address":                       e.Host,
					"port":                          p.WireGuard,
					"public_key":                    p.WireGuardPublicKey,
					"pre_shared_key":                c.WireGuardPSK,
					"allowed_ips":                   []string{"0.0.0.0/0", "::/0"},
					"persistent_keepalive_interval": 25,
				}},
			})
			choices = append(choices, wgTag)
		}
		if p.ServiceEnabled(node.ServiceOpenVPN) && p.OpenVPNCACertPEM != "" && p.OpenVPNTLSCryptKey != "" {
			ovpnEndpoint := func(protocol, network string) clientConfig {
				return clientConfig{
					"type":        "openvpn-client",
					"tag":         name(protocol),
					"server":      e.Host,
					"server_port": p.OpenVPN,
					"network":     network,
					"username":    c.Username,
					"password":    c.OpenVPN,
					"tls": clientConfig{
						"server_name":            p.TLSName,
						"certificate":            []string{p.OpenVPNCACertPEM},
						"remote_certificate_tls": "server",
						"control_wrap": clientConfig{
							"type": "tls_crypt",
							"key":  []string{p.OpenVPNTLSCryptKey},
						},
					},
				}
			}
			udpTag, tcpTag := name(protocolOpenVPNUDP), name(protocolOpenVPNTCP)
			endpoints = append(endpoints, ovpnEndpoint(protocolOpenVPNUDP, "udp"), ovpnEndpoint(protocolOpenVPNTCP, "tcp"))
			choices = append(choices, udpTag, tcpTag)
		}
		orderSubscriptionNames(choices, device)
		outbounds = append(outbounds, outer, clientConfig{"type": "selector", "tag": final, "outbounds": choices, "default": realityTag})
	}
	result := clientConfig{
		"inbounds":  []any{map[string]any{"type": "mixed", "tag": "local", "listen": "127.0.0.1", "listen_port": 7890}},
		"outbounds": outbounds,
		"route":     clientConfig{"final": final},
	}
	if len(endpoints) > 0 {
		result["endpoints"] = endpoints
	}
	if p != nil || net.ParseIP(e.Host) == nil {
		result["dns"] = clientConfig{"servers": []clientConfig{{"type": "local", "tag": "system"}}, "final": "system"}
		result["route"].(clientConfig)["default_domain_resolver"] = "system"
	}
	return result
}

func (e Endpoint) clashAdditional(device store.Device) []clientConfig {
	p := e.Profiles
	c := deviceCredentials(device)
	leafPin := e.leafFingerprint()
	entry := func(protocol, title string, port int, fields clientConfig) clientConfig {
		fields["name"], fields["type"], fields["server"], fields["port"] = e.subscriptionName(device, title), protocol, e.Host, port
		fields["udp"] = true
		return fields
	}
	reality := func(title, network, transportKey string, transport clientConfig, port int) clientConfig {
		return entry("vless", title, port, clientConfig{
			"uuid": c.UUID, "tls": true, "servername": e.ServerName, "client-fingerprint": "chrome",
			"network": network, "alpn": []string{"h2"}, transportKey: transport,
			"reality-opts": clientConfig{"public-key": e.PublicKey, "short-id": e.ShortID},
		})
	}
	ws := func(host string) clientConfig {
		return clientConfig{"path": p.WSPath, "headers": map[string]string{"Host": host}}
	}
	proxies := []clientConfig{
		entry("hysteria2", protocolHy2, p.Hysteria2, clientConfig{"password": c.Hysteria2, "sni": p.TLSName, "fingerprint": leafPin}),
		entry("tuic", protocolTUIC, p.TUIC, clientConfig{
			"uuid": c.UUID, "password": c.TUIC, "sni": p.TLSName, "fingerprint": leafPin,
			"alpn": []string{"h3"}, "congestion-controller": "bbr", "udp-relay-mode": "native",
		}),
		entry("ss", protocolShadow, p.ShadowTLS, clientConfig{
			"cipher": node.ShadowsocksMethod, "password": p.ShadowSSBaseKey + ":" + c.ShadowSS,
			"plugin": "shadow-tls", "client-fingerprint": "chrome", "udp-over-tcp": true, "udp-over-tcp-version": 2,
			"plugin-opts": clientConfig{"host": e.shadowTLSServerName(), "password": c.ShadowTLS, "version": 3},
		}),
		entry("ss", protocolSS, p.Shadowsocks, clientConfig{"cipher": node.ShadowsocksMethod, "password": p.SSBaseKey + ":" + c.Shadowsocks}),
		entry("trojan", protocolTrojan, p.Trojan, clientConfig{"password": c.Trojan, "sni": p.TLSName, "fingerprint": leafPin}),
		entry("vmess", protocolVMess, p.VMessWS, clientConfig{
			"uuid": c.VMessUUID, "alterId": 0, "cipher": "aes-128-gcm", "network": "ws", "ws-opts": ws(e.Host),
		}),
		entry("vless", protocolVLESS, p.VLESSWSTLS, clientConfig{
			"uuid": c.UUID, "network": "ws", "tls": true, "servername": p.TLSName, "fingerprint": leafPin, "ws-opts": ws(p.TLSName),
		}),
		reality(protocolH2, "h2", "h2-opts", clientConfig{"path": p.WSPath, "host": []string{e.ServerName}}, p.H2Reality),
		reality(protocolGRPC, "grpc", "grpc-opts", clientConfig{"grpc-service-name": p.GRPCService}, p.GRPCReality),
		entry("anytls", protocolAnyTLS, p.AnyTLS, clientConfig{"password": c.AnyTLS, "sni": p.TLSName, "fingerprint": leafPin}),
		entry("vless", protocolVLESSTLS, p.VLESSTLS, clientConfig{
			"uuid": c.UUID, "network": "tcp", "tls": true, "servername": p.TLSName, "fingerprint": leafPin,
		}),
		entry("trojan", protocolTrojanWS, p.TrojanWSTLS, clientConfig{
			"password": c.Trojan, "sni": p.TLSName, "fingerprint": leafPin, "network": "ws", "ws-opts": ws(p.TLSName),
		}),
		entry("trojan", protocolTrojanGRPC, p.TrojanGRPCTLS, clientConfig{
			"password": c.Trojan, "sni": p.TLSName, "fingerprint": leafPin, "network": "grpc",
			"grpc-opts": clientConfig{"grpc-service-name": p.GRPCService},
		}),
		entry("vless", protocolVLESSHTTPUpgrade, p.VLESSHTTPUpgradeTLS, clientConfig{
			"uuid": c.UUID, "network": "ws", "tls": true, "servername": p.TLSName, "fingerprint": leafPin,
			"ws-opts": clientConfig{"path": p.HTTPUpgradePath, "headers": map[string]string{"Host": p.TLSName}, "v2ray-http-upgrade": true},
		}),
		entry("hysteria", protocolHysteria, p.Hysteria, clientConfig{
			"auth-str": c.Hysteria, "up": strconv.Itoa(node.DefaultHysteriaMbps) + " Mbps", "down": strconv.Itoa(node.DefaultHysteriaMbps) + " Mbps",
			"sni": p.TLSName, "fingerprint": leafPin, "alpn": []string{"hysteria"}, "protocol": "udp",
		}),
		func() clientConfig {
			hp := entry("http", protocolHTTPSProxy, p.HTTPSProxy, clientConfig{
				"username": c.Username, "password": c.HTTPProxy, "tls": true, "sni": p.TLSName, "fingerprint": leafPin,
			})
			delete(hp, "udp")
			return hp
		}(),
		// Mihomo v1.19 rejects userkey on Snell v4/v5; export Snell v6 only.
		entry("snell", protocolSnellV6, p.SnellV6, clientConfig{
			"psk": p.SnellV6PSK, "version": 6, "userkey": c.SnellV6, "mode": "default",
		}),
	}
	if p.WireGuard > 0 && p.WireGuardPublicKey != "" {
		proxies = append(proxies, entry("wireguard", protocolWireGuard, p.WireGuard, clientConfig{
			"ip":                 c.WireGuardIPv4,
			"ipv6":               c.WireGuardIPv6,
			"private-key":        c.WireGuardPrivateKey,
			"public-key":         p.WireGuardPublicKey,
			"pre-shared-key":     c.WireGuardPSK,
			"mtu":                node.DefaultWireGuardMTU,
			"remote-dns-resolve": true,
			"dns":                []string{"1.1.1.1", "8.8.8.8"},
		}))
	}
	if p.ServiceEnabled(node.ServiceXray) {
		proxies = append(proxies, entry("vless", protocolVLESSXHTTP, p.VLESSXHTTP, clientConfig{
			"uuid": c.UUID, "network": "xhttp", "tls": true, "servername": p.TLSName, "fingerprint": leafPin,
			"xhttp-opts": clientConfig{"path": p.XHTTPPath, "host": p.TLSName, "mode": "auto"},
		}))
	}
	if p.ServiceEnabled(node.ServiceMieru) {
		proxies = append(proxies,
			entry("mieru", protocolMieruTCP, p.Mieru, clientConfig{
				"transport": "TCP", "username": c.Username, "password": c.Mieru, "multiplexing": "MULTIPLEXING_LOW",
			}),
			entry("mieru", protocolMieruUDP, p.Mieru, clientConfig{
				"transport": "UDP", "username": c.Username, "password": c.Mieru, "multiplexing": "MULTIPLEXING_LOW",
			}),
		)
	}
	if p.ServiceEnabled(node.ServiceTrustTunnel) {
		proxies = append(proxies,
			entry("trusttunnel", protocolTrustTunnelH2, p.TrustTunnel, clientConfig{
				"username": c.Username, "password": c.TrustTunnel, "sni": p.TLSName, "fingerprint": leafPin,
			}),
			entry("trusttunnel", protocolTrustTunnelH3, p.TrustTunnel, clientConfig{
				"username": c.Username, "password": c.TrustTunnel, "sni": p.TLSName, "fingerprint": leafPin,
				"quic": true, "quic-congestion-controller": "bbr",
			}),
		)
	}
	return proxies
}

func (e Endpoint) openVPNConfig(device store.Device, proto string) string {
	p := e.Profiles
	c := deviceCredentials(device)
	return fmt.Sprintf(`client
dev tun
proto %s
remote %s %d
resolv-retry infinite
nobind
persist-key
persist-tun
remote-cert-tls server
verify-x509-name %s name
auth-user-pass
data-ciphers AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305
cipher AES-256-GCM
verb 3
# Credentials for this device (use with OpenVPN client auth prompt):
# username: %s
# password: %s

<ca>
%s
</ca>
<tls-crypt>
%s
</tls-crypt>
`, proto, e.Host, p.OpenVPN, p.TLSName, c.Username, c.OpenVPN, strings.TrimSpace(p.OpenVPNCACertPEM), strings.TrimSpace(p.OpenVPNTLSCryptKey))
}

func (e Endpoint) trustTunnelConfig(device store.Device, proto string) string {
	p := e.Profiles
	c := deviceCredentials(device)
	title := protocolTrustTunnelH2
	if proto == "http3" {
		title = protocolTrustTunnelH3
	}
	return renderTrustTunnelClientTOML(trustTunnelDeepLinkConfig{
		Hostname:         p.TLSName,
		Addresses:        []string{e.address(p.TrustTunnel)},
		Username:         c.Username,
		Password:         c.TrustTunnel,
		CertificatePEM:   strings.TrimSpace(p.TLSCertificatePEM),
		UpstreamProtocol: proto,
		Name:             e.subscriptionName(device, title),
	})
}

func (e Endpoint) trustTunnelDeepLinks(device store.Device) string {
	p := e.Profiles
	c := deviceCredentials(device)
	base := trustTunnelDeepLinkConfig{
		Hostname:       p.TLSName,
		Addresses:      []string{e.address(p.TrustTunnel)},
		Username:       c.Username,
		Password:       c.TrustTunnel,
		CertificatePEM: strings.TrimSpace(p.TLSCertificatePEM),
	}
	h2 := base
	h2.UpstreamProtocol = "http2"
	h2.Name = e.subscriptionName(device, protocolTrustTunnelH2)
	h3 := base
	h3.UpstreamProtocol = "http3"
	h3.Name = e.subscriptionName(device, protocolTrustTunnelH3)
	return encodeTrustTunnelDeepLink(h2) + "\n" + encodeTrustTunnelDeepLink(h3) + "\n"
}

func (e Endpoint) masqueProfile(device store.Device) clientConfig {
	p := e.Profiles
	c := deviceCredentials(device)
	authority := e.address(p.MASQUE)
	return clientConfig{
		"name":                  e.subscriptionName(device, "MASQUE"),
		"server":                e.Host,
		"port":                  p.MASQUE,
		"serverName":            p.TLSName,
		"certificate":           strings.TrimSpace(p.TLSCertificatePEM),
		"certificateSPKISha256": p.TLSPin,
		"certificateLeafSha256": e.leafFingerprint(),
		"username":              c.Username,
		"password":              c.MASQUE,
		"modes": clientConfig{
			"connectUDP": clientConfig{
				"rfc":         "RFC 9298",
				"transports":  []string{"http3", "http2"},
				"uriTemplate": "https://" + authority + "/.well-known/masque/udp/{target_host}/{target_port}/",
			},
			"connectIP": clientConfig{
				"rfc":         "RFC 9484",
				"transports":  []string{"http3", "http2"},
				"uriTemplate": "https://" + authority + "/.well-known/masque/ip/*/*/",
				"ipv4":        c.MASQUEIPv4 + "/32",
				"ipv6":        c.MASQUEIPv6 + "/128",
				"mtu":         1350,
			},
		},
		"singBoxV115Endpoint": clientConfig{
			"type":        "masque-client",
			"tag":         e.subscriptionName(device, "MASQUE"),
			"server":      e.Host,
			"server_port": p.MASQUE,
			"username":    c.Username,
			"password":    c.MASQUE,
			"mtu":         1350,
			"tls": clientConfig{
				"enabled":                       true,
				"server_name":                   p.TLSName,
				"certificate_public_key_sha256": []string{p.TLSPin},
			},
		},
	}
}

func (e Endpoint) wireGuardConfig(device store.Device) string {
	p := e.Profiles
	c := deviceCredentials(device)
	return fmt.Sprintf("[Interface]\nPrivateKey = %s\nAddress = %s/32, %s/128\nDNS = 1.1.1.1, 8.8.8.8\nMTU = %d\n\n[Peer]\nPublicKey = %s\nPresharedKey = %s\nEndpoint = %s\nAllowedIPs = 0.0.0.0/0, ::/0\nPersistentKeepalive = 25\n",
		c.WireGuardPrivateKey, c.WireGuardIPv4, c.WireGuardIPv6, node.DefaultWireGuardMTU,
		p.WireGuardPublicKey, c.WireGuardPSK, e.address(p.WireGuard),
	)
}
