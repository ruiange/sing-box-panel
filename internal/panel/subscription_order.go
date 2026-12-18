package panel

import (
	"fmt"
	"sort"
	"strings"

	"github.com/ruiange/sing-box-panel/internal/node"
	"github.com/ruiange/sing-box-panel/internal/store"
)

// Number the selectable nodes in each format after applying its compatibility
// rules. The same protocol can have a different number in another format.
func (e Endpoint) withSubscriptionNumbers(format string) Endpoint {
	protocols := []string{"VLESS Reality"}
	p := e.Profiles
	if p != nil {
		protocols = append(protocols, protocolHy2, protocolTUIC, protocolShadow, protocolSS,
			protocolTrojan, protocolVMess, protocolVLESS, protocolH2, protocolGRPC, protocolAnyTLS,
			protocolVLESSTLS, protocolTrojanWS, protocolTrojanGRPC, protocolVLESSHTTPUpgrade,
			protocolHysteria, protocolHTTPSProxy, protocolSnellV6)
		if format != "clash" {
			protocols = append(protocols, protocolSnellV5, protocolNaive2, protocolNaive3)
		}
		if p.WireGuard > 0 && p.WireGuardPublicKey != "" {
			protocols = append(protocols, protocolWireGuard)
		}
		if format != "sing-box" {
			if p.ServiceEnabled(node.ServiceXray) {
				protocols = append(protocols, protocolVLESSXHTTP)
			}
			if format == "clash" {
				if p.ServiceEnabled(node.ServiceMieru) {
					protocols = append(protocols, protocolMieruTCP, protocolMieruUDP)
				}
				if p.ServiceEnabled(node.ServiceTrustTunnel) {
					protocols = append(protocols, protocolTrustTunnelH2, protocolTrustTunnelH3)
				}
			} else if p.ServiceEnabled(node.ServiceJuicity) {
				protocols = append(protocols, protocolJuicity)
			}
		} else if p.ServiceEnabled(node.ServiceOpenVPN) && p.OpenVPNCACertPEM != "" && p.OpenVPNTLSCryptKey != "" {
			protocols = append(protocols, protocolOpenVPNUDP, protocolOpenVPNTCP)
		}
	}
	sort.SliceStable(protocols, func(i, j int) bool { return subscriptionPriority(protocols[i]) < subscriptionPriority(protocols[j]) })
	e.subscriptionNumbers = make(map[string]int, len(protocols)+3)
	for i, protocol := range protocols {
		e.subscriptionNumbers[protocol] = i + 1
	}
	e.subscriptionNumbers["VLESS"] = e.subscriptionNumbers["VLESS Reality"]
	e.subscriptionNumbers["ShadowTLS transport"] = e.subscriptionNumbers[protocolShadow]
	e.subscriptionNumbers["ShadowTLS Shadowsocks"] = e.subscriptionNumbers[protocolShadow]
	return e
}

func (e Endpoint) subscriptionName(device store.Device, protocol string) string {
	name := clientName(device, protocol)
	if number := e.subscriptionNumbers[protocol]; number > 0 {
		return fmt.Sprintf("%02d · %s", number, name)
	}
	return name
}

func withoutSubscriptionNumber(name string) string {
	if len(name) >= 5 && name[0] >= '0' && name[0] <= '9' && name[1] >= '0' && name[1] <= '9' && strings.HasPrefix(name[2:], " · ") {
		return strings.TrimPrefix(name[2:], " · ")
	}
	return name
}

// Subscription display priority is independent of listener port allocation.
// The same priorities apply to each format's supported protocols.
var subscriptionProtocolOrder = []string{
	protocolHy2, "VLESS Reality", protocolTUIC, protocolAnyTLS, protocolTrojan,
	protocolH2, protocolGRPC, protocolVLESSXHTTP, protocolVLESS, protocolVLESSTLS,
	protocolVLESSHTTPUpgrade, protocolTrojanWS, protocolTrojanGRPC,
	protocolShadow, protocolSS, protocolVMess, protocolHysteria,
	protocolSnellV6, protocolSnellV5, protocolNaive2, protocolNaive3, protocolHTTPSProxy,
	protocolWireGuard, protocolMieruTCP, protocolMieruUDP, protocolJuicity,
	protocolTrustTunnelH2, protocolTrustTunnelH3, protocolOpenVPNUDP, protocolOpenVPNTCP,
}

func subscriptionPriority(protocol string) int {
	if protocol == "VLESS" {
		protocol = "VLESS Reality"
	}
	for i, name := range subscriptionProtocolOrder {
		if name == protocol {
			return i
		}
	}
	return len(subscriptionProtocolOrder)
}

// ShadowTLS helper links share a priority and retain their original order.
func orderSubscriptionLinks(links, protocols []string) []string {
	if len(links) != len(protocols) {
		panic("订阅链接与协议数量不一致")
	}
	type entry struct {
		link     string
		priority int
	}
	entries := make([]entry, len(links))
	for i, link := range links {
		entries[i] = entry{link, subscriptionPriority(protocols[i])}
	}
	sort.SliceStable(entries, func(i, j int) bool { return entries[i].priority < entries[j].priority })
	for i, item := range entries {
		links[i] = item.link
	}
	return links
}

func orderSubscriptionNames(names []string, device store.Device) {
	prefix := strings.TrimSpace(device.Name) + " · "
	priority := func(name string) int {
		return subscriptionPriority(strings.TrimPrefix(withoutSubscriptionNumber(name), prefix))
	}
	sort.SliceStable(names, func(i, j int) bool { return priority(names[i]) < priority(names[j]) })
}

func orderSubscriptionConfigs(configs []clientConfig, key string, device store.Device) {
	prefix := strings.TrimSpace(device.Name) + " · "
	priority := func(config clientConfig) int {
		name, _ := config[key].(string)
		return subscriptionPriority(strings.TrimPrefix(withoutSubscriptionNumber(name), prefix))
	}
	sort.SliceStable(configs, func(i, j int) bool { return priority(configs[i]) < priority(configs[j]) })
}
