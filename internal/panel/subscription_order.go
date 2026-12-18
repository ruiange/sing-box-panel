package panel

import (
	"sort"
	"strings"

	"github.com/ruiange/sing-box-panel/internal/store"
)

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
	priority := func(name string) int { return subscriptionPriority(strings.TrimPrefix(name, prefix)) }
	sort.SliceStable(names, func(i, j int) bool { return priority(names[i]) < priority(names[j]) })
}

func orderSubscriptionConfigs(configs []clientConfig, key string, device store.Device) {
	prefix := strings.TrimSpace(device.Name) + " · "
	priority := func(config clientConfig) int {
		name, _ := config[key].(string)
		return subscriptionPriority(strings.TrimPrefix(name, prefix))
	}
	sort.SliceStable(configs, func(i, j int) bool { return priority(configs[i]) < priority(configs[j]) })
}
