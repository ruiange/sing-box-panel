package main

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/netip"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/google/uuid"
)

type deviceCounter struct {
	upload   atomic.Int64
	download atomic.Int64
}

type observedEvent struct {
	Seq          uint64    `json:"-"`
	ConnectionID string    `json:"connectionId"`
	DeviceID     string    `json:"deviceId"`
	Address      string    `json:"address"`
	SeenAt       time.Time `json:"seenAt"`
}

type statsHub struct {
	service   string
	startedAt time.Time
	secret    string

	mu       sync.RWMutex
	counters map[string]*deviceCounter

	eventMu sync.Mutex
	seq     uint64
	events  []observedEvent
}

func newStatsHub(service, secret string) *statsHub {
	return &statsHub{
		service:   service,
		startedAt: time.Now().UTC(),
		secret:    secret,
		counters:  make(map[string]*deviceCounter),
	}
}

func (h *statsHub) addBytes(deviceID string, upload, download int64) {
	if deviceID == "" || (upload <= 0 && download <= 0) {
		return
	}
	h.mu.RLock()
	c, ok := h.counters[deviceID]
	h.mu.RUnlock()
	if !ok {
		h.mu.Lock()
		c, ok = h.counters[deviceID]
		if !ok {
			c = &deviceCounter{}
			h.counters[deviceID] = c
		}
		h.mu.Unlock()
	}
	if upload > 0 {
		c.upload.Add(upload)
	}
	if download > 0 {
		c.download.Add(download)
	}
}

func (h *statsHub) recordDestination(deviceID, address string) {
	if deviceID == "" || address == "" {
		return
	}
	h.eventMu.Lock()
	defer h.eventMu.Unlock()
	h.seq++
	h.events = append(h.events, observedEvent{
		Seq:          h.seq,
		ConnectionID: uuid.NewString(),
		DeviceID:     deviceID,
		Address:      address,
		SeenAt:       time.Now().UTC(),
	})
	const maxEvents = 4096
	if len(h.events) > maxEvents {
		h.events = h.events[len(h.events)-maxEvents:]
	}
}

func (h *statsHub) authorized(r *http.Request) bool {
	if h.secret == "" {
		return true
	}
	got := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
	return len(got) == len(h.secret) && subtle.ConstantTimeCompare([]byte(got), []byte(h.secret)) == 1
}

func (h *statsHub) startServer(addr string) (*http.Server, net.Listener, error) {
	ap, err := netip.ParseAddrPort(addr)
	if err != nil || !ap.Addr().IsLoopback() || ap.Port() == 0 {
		return nil, nil, errors.New("statsAddress must be a loopback host:port")
	}
	ln, err := net.Listen("tcp", ap.String())
	if err != nil {
		return nil, nil, err
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		if !h.authorized(r) {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"service":   h.service,
			"status":    "ok",
			"startedAt": h.startedAt,
			"uptime":    int64(time.Since(h.startedAt).Seconds()),
		})
	})
	mux.HandleFunc("/stats", func(w http.ResponseWriter, r *http.Request) {
		if !h.authorized(r) {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		h.mu.RLock()
		out := make(map[string]map[string]int64, len(h.counters))
		for id, c := range h.counters {
			out[id] = map[string]int64{
				"upload":   c.upload.Load(),
				"download": c.download.Load(),
			}
		}
		h.mu.RUnlock()
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"startedAt": h.startedAt,
			"readAt":    time.Now().UTC(),
			"counters":  out,
		})
	})
	mux.HandleFunc("/destinations", func(w http.ResponseWriter, r *http.Request) {
		if !h.authorized(r) {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		since, _ := strconv.ParseUint(r.URL.Query().Get("since"), 10, 64)
		h.eventMu.Lock()
		latestSeq := h.seq
		result := make([]observedEvent, 0)
		for _, ev := range h.events {
			if ev.Seq > since {
				result = append(result, ev)
			}
		}
		h.eventMu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"seq":    latestSeq,
			"events": result,
		})
	})
	srv := &http.Server{Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	go func() { _ = srv.Serve(ln) }()
	return srv, ln, nil
}

var blockedPrefixes = []netip.Prefix{
	netip.MustParsePrefix("0.0.0.0/8"),
	netip.MustParsePrefix("10.0.0.0/8"),
	netip.MustParsePrefix("100.64.0.0/10"),
	netip.MustParsePrefix("127.0.0.0/8"),
	netip.MustParsePrefix("169.254.0.0/16"),
	netip.MustParsePrefix("172.16.0.0/12"),
	netip.MustParsePrefix("192.0.0.0/24"),
	netip.MustParsePrefix("192.0.2.0/24"),
	netip.MustParsePrefix("192.168.0.0/16"),
	netip.MustParsePrefix("198.18.0.0/15"),
	netip.MustParsePrefix("198.51.100.0/24"),
	netip.MustParsePrefix("203.0.113.0/24"),
	netip.MustParsePrefix("224.0.0.0/4"),
	netip.MustParsePrefix("240.0.0.0/4"),
	netip.MustParsePrefix("::/128"),
	netip.MustParsePrefix("::1/128"),
	netip.MustParsePrefix("fc00::/7"),
	netip.MustParsePrefix("fe80::/10"),
	netip.MustParsePrefix("ff00::/8"),
}

func isBlockedIP(addr netip.Addr) bool {
	if !addr.IsValid() {
		return true
	}
	addr = addr.Unmap()
	if addr.IsLoopback() || addr.IsPrivate() || addr.IsLinkLocalUnicast() || addr.IsLinkLocalMulticast() || addr.IsMulticast() || addr.IsUnspecified() {
		return true
	}
	for _, p := range blockedPrefixes {
		if p.Contains(addr) {
			return true
		}
	}
	return false
}

func resolvePublicAddr(ctx context.Context, host string, port uint16) (netip.AddrPort, error) {
	if ip, err := netip.ParseAddr(host); err == nil {
		if isBlockedIP(ip) {
			return netip.AddrPort{}, errors.New("destination IP is private or reserved")
		}
		return netip.AddrPortFrom(ip.Unmap(), port), nil
	}
	ips, err := net.DefaultResolver.LookupNetIP(ctx, "ip", host)
	if err != nil || len(ips) == 0 {
		if err == nil {
			err = errors.New("no DNS records")
		}
		return netip.AddrPort{}, err
	}
	for _, ip := range ips {
		if isBlockedIP(ip) {
			return netip.AddrPort{}, errors.New("resolved destination IP is private or reserved")
		}
	}
	return netip.AddrPortFrom(ips[0].Unmap(), port), nil
}
