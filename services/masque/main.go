package main

import (
	"bufio"
	"context"
	"crypto/subtle"
	"crypto/tls"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/quic-go/quic-go"
	"github.com/quic-go/quic-go/http3"
	"github.com/sagernet/gvisor/pkg/buffer"
	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/gvisor/pkg/tcpip/network/ipv4"
	"github.com/sagernet/gvisor/pkg/tcpip/network/ipv6"
	"github.com/sagernet/gvisor/pkg/tcpip/stack"
	"github.com/sagernet/gvisor/pkg/tcpip/transport/tcp"
	"github.com/sagernet/gvisor/pkg/tcpip/transport/udp"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/buf"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"golang.org/x/net/http2"
)

const (
	capsuleTypeDatagram           uint64 = 0x00
	capsuleTypeAddressAssign      uint64 = 0x01
	capsuleTypeAddressRequest     uint64 = 0x02
	capsuleTypeRouteAdvertisement uint64 = 0x03
)

type config struct {
	Listen          string     `json:"listen"`
	Port            int        `json:"port"`
	StatsAddress    string     `json:"statsAddress"`
	StatsSecret     string     `json:"statsSecret"`
	TLSName         string     `json:"tlsName"`
	CertificatePath string     `json:"certificatePath"`
	KeyPath         string     `json:"keyPath"`
	MTU             int        `json:"mtu"`
	ServerIPv4      string     `json:"serverIPv4"`
	ServerIPv6      string     `json:"serverIPv6"`
	Users           []userSpec `json:"users"`
}

type userSpec struct {
	DeviceID string `json:"deviceId"`
	Username string `json:"username"`
	Password string `json:"password"`
	IPv4     string `json:"ipv4"`
	IPv6     string `json:"ipv6"`
}

func loadConfig(path string) (config, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return config{}, err
	}
	var cfg config
	if err := json.Unmarshal(raw, &cfg); err != nil {
		return config{}, err
	}
	if cfg.Port <= 0 || cfg.Port > 65535 {
		return config{}, errors.New("invalid masque port")
	}
	if _, err := netip.ParseAddr(cfg.Listen); err != nil {
		return config{}, fmt.Errorf("invalid listen IP: %w", err)
	}
	if _, err := netip.ParseAddrPort(cfg.StatsAddress); err != nil {
		return config{}, fmt.Errorf("invalid statsAddress: %w", err)
	}
	if _, err := tls.LoadX509KeyPair(cfg.CertificatePath, cfg.KeyPath); err != nil {
		return config{}, fmt.Errorf("invalid TLS certificate/key: %w", err)
	}
	if len(cfg.Users) == 0 {
		return config{}, errors.New("masque users list must not be empty")
	}
	if _, err := netip.ParsePrefix(cfg.ServerIPv4); err != nil {
		return config{}, fmt.Errorf("invalid serverIPv4: %w", err)
	}
	if _, err := netip.ParsePrefix(cfg.ServerIPv6); err != nil {
		return config{}, fmt.Errorf("invalid serverIPv6: %w", err)
	}
	for _, u := range cfg.Users {
		if _, err := netip.ParseAddr(u.IPv4); err != nil {
			return config{}, fmt.Errorf("invalid user ipv4 %q: %w", u.IPv4, err)
		}
		if _, err := netip.ParseAddr(u.IPv6); err != nil {
			return config{}, fmt.Errorf("invalid user ipv6 %q: %w", u.IPv6, err)
		}
	}
	if cfg.MTU <= 0 {
		cfg.MTU = 1350
	}
	return cfg, nil
}

// QUIC variable-length integer encoding/decoding (RFC 9000 §16).
func appendVarint(dst []byte, v uint64) []byte {
	switch {
	case v <= 0x3F:
		return append(dst, byte(v))
	case v <= 0x3FFF:
		var b [2]byte
		binary.BigEndian.PutUint16(b[:], uint16(v)|0x4000)
		return append(dst, b[:]...)
	case v <= 0x3FFFFFFF:
		var b [4]byte
		binary.BigEndian.PutUint32(b[:], uint32(v)|0x80000000)
		return append(dst, b[:]...)
	default:
		var b [8]byte
		binary.BigEndian.PutUint64(b[:], v|0xC000000000000000)
		return append(dst, b[:]...)
	}
}

func readVarint(r io.ByteReader) (uint64, error) {
	first, err := r.ReadByte()
	if err != nil {
		return 0, err
	}
	length := 1 << (first >> 6)
	val := uint64(first & 0x3F)
	for i := 1; i < length; i++ {
		b, err := r.ReadByte()
		if err != nil {
			return 0, err
		}
		val = (val << 8) | uint64(b)
	}
	return val, nil
}

func parseVarintBytes(b []byte) (uint64, int, error) {
	if len(b) == 0 {
		return 0, 0, io.ErrUnexpectedEOF
	}
	length := 1 << (b[0] >> 6)
	if len(b) < length {
		return 0, 0, io.ErrUnexpectedEOF
	}
	val := uint64(b[0] & 0x3F)
	for i := 1; i < length; i++ {
		val = (val << 8) | uint64(b[i])
	}
	return val, length, nil
}

func readCapsule(r *bufio.Reader) (uint64, []byte, error) {
	typ, err := readVarint(r)
	if err != nil {
		return 0, nil, err
	}
	length, err := readVarint(r)
	if err != nil {
		return 0, nil, err
	}
	if length > 65536 {
		return 0, nil, errors.New("capsule too large")
	}
	payload := make([]byte, length)
	if _, err := io.ReadFull(r, payload); err != nil {
		return 0, nil, err
	}
	return typ, payload, nil
}

func writeCapsule(w io.Writer, flusher http.Flusher, mu *sync.Mutex, typ uint64, payload []byte) error {
	frame := make([]byte, 0, 16+len(payload))
	frame = appendVarint(frame, typ)
	frame = appendVarint(frame, uint64(len(payload)))
	frame = append(frame, payload...)
	mu.Lock()
	defer mu.Unlock()
	if _, err := w.Write(frame); err != nil {
		return err
	}
	if flusher != nil {
		flusher.Flush()
	}
	return nil
}

func buildAddressAssignPayload(reqID uint64, v4, v6 netip.Addr) []byte {
	var out []byte
	if v4.Is4() {
		out = appendVarint(out, reqID)
		out = append(out, 4)
		a4 := v4.As4()
		out = append(out, a4[:]...)
		out = append(out, 32)
	}
	if v6.Is6() {
		out = appendVarint(out, reqID)
		out = append(out, 6)
		a6 := v6.As16()
		out = append(out, a6[:]...)
		out = append(out, 128)
	}
	return out
}

func buildRouteAdvertisementPayload() []byte {
	var out []byte
	// IPv4 default route: 0.0.0.0 - 255.255.255.255, ip_proto=0 (any)
	out = append(out, 4, 0, 0, 0, 0, 255, 255, 255, 255, 0)
	// IPv6 default route: :: - ffff:...:ffff, ip_proto=0 (any)
	out = append(out, 6)
	out = append(out, make([]byte, 16)...)
	for range 16 {
		out = append(out, 0xff)
	}
	out = append(out, 0)
	return out
}

type ipSession struct {
	deviceID string
	v4, v6   netip.Addr
	sendFn   func([]byte) error
}

type masqueServer struct {
	cfg          config
	hub          *statsHub
	usersByName  map[string]userSpec
	ipToDevice   map[netip.Addr]string
	ipStack      *stack.Stack
	endpoint     *masqueLinkEndpoint
	udpForwarder *tun.UDPForwarder

	sessMu   sync.RWMutex
	sessions map[netip.Addr]*ipSession
}

func newMasqueServer(ctx context.Context, cfg config, hub *statsHub) (*masqueServer, error) {
	usersByName := make(map[string]userSpec, len(cfg.Users))
	ipToDevice := make(map[netip.Addr]string, len(cfg.Users)*2)
	for _, u := range cfg.Users {
		usersByName[u.Username] = u
		if u.DeviceID != "" {
			if a4, err := netip.ParseAddr(u.IPv4); err == nil {
				ipToDevice[a4.Unmap()] = u.DeviceID
			}
			if a6, err := netip.ParseAddr(u.IPv6); err == nil {
				ipToDevice[a6.Unmap()] = u.DeviceID
			}
		}
	}
	s := &masqueServer{
		cfg:         cfg,
		hub:         hub,
		usersByName: usersByName,
		ipToDevice:  ipToDevice,
		sessions:    make(map[netip.Addr]*ipSession),
	}
	ep := &masqueLinkEndpoint{
		writePacket: s.deliverReturnPacket,
	}
	ep.mtu.Store(uint32(cfg.MTU))

	ipStack, err := tun.NewGVisorStackWithOptions(ep, stack.NICOptions{}, true)
	if err != nil {
		return nil, fmt.Errorf("create gvisor stack: %w", err)
	}
	v4Prefix := netip.MustParsePrefix(cfg.ServerIPv4)
	v6Prefix := netip.MustParsePrefix(cfg.ServerIPv6)
	for _, prefix := range []netip.Prefix{v4Prefix, v6Prefix} {
		proto := ipv4.ProtocolNumber
		if prefix.Addr().Is6() {
			proto = ipv6.ProtocolNumber
		}
		if gErr := ipStack.AddProtocolAddress(tun.DefaultNIC, tcpip.ProtocolAddress{
			Protocol: proto,
			AddressWithPrefix: tcpip.AddressWithPrefix{
				Address:   tun.AddressFromAddr(prefix.Addr()),
				PrefixLen: prefix.Bits(),
			},
		}, stack.AddressProperties{}); gErr != nil {
			ipStack.Close()
			return nil, fmt.Errorf("add stack address %s: %s", prefix, gErr.String())
		}
	}
	ipStack.SetTransportProtocolHandler(tcp.ProtocolNumber, tun.NewTCPForwarder(ctx, ipStack, s).HandlePacket)
	udpFwd := tun.NewUDPForwarder(ctx, ipStack, s, tun.UDPNatOptions{
		Timeout: 5 * time.Minute,
		Shared:  true,
	})
	ipStack.SetTransportProtocolHandler(udp.ProtocolNumber, udpFwd.HandlePacket)
	if err := udpFwd.Start(); err != nil {
		ipStack.Close()
		return nil, err
	}
	s.ipStack = ipStack
	s.endpoint = ep
	s.udpForwarder = udpFwd
	return s, nil
}

func (s *masqueServer) Close() {
	if s.udpForwarder != nil {
		s.udpForwarder.Close()
	}
	if s.ipStack != nil {
		s.ipStack.Close()
		for _, ep := range s.ipStack.CleanupEndpoints() {
			ep.Abort()
		}
		s.ipStack.Wait()
	}
}

func (s *masqueServer) deliverReturnPacket(raw []byte) {
	dst, ok := extractDestIP(raw)
	if !ok {
		return
	}
	s.sessMu.RLock()
	sess := s.sessions[dst]
	s.sessMu.RUnlock()
	if sess != nil {
		_ = sess.sendFn(raw)
	}
}

func extractSourceIP(pkt []byte) (netip.Addr, bool) {
	if len(pkt) < 20 {
		return netip.Addr{}, false
	}
	switch pkt[0] >> 4 {
	case 4:
		var a [4]byte
		copy(a[:], pkt[12:16])
		return netip.AddrFrom4(a), true
	case 6:
		if len(pkt) < 40 {
			return netip.Addr{}, false
		}
		var a [16]byte
		copy(a[:], pkt[8:24])
		return netip.AddrFrom16(a), true
	default:
		return netip.Addr{}, false
	}
}

func extractDestIP(pkt []byte) (netip.Addr, bool) {
	if len(pkt) < 20 {
		return netip.Addr{}, false
	}
	switch pkt[0] >> 4 {
	case 4:
		var a [4]byte
		copy(a[:], pkt[16:20])
		return netip.AddrFrom4(a), true
	case 6:
		if len(pkt) < 40 {
			return netip.Addr{}, false
		}
		var a [16]byte
		copy(a[:], pkt[24:40])
		return netip.AddrFrom16(a), true
	default:
		return netip.Addr{}, false
	}
}

func (s *masqueServer) authenticate(r *http.Request) (userSpec, int) {
	headerVal := r.Header.Get("Proxy-Authorization")
	if headerVal == "" {
		headerVal = r.Header.Get("Authorization")
	}
	encoded, ok := strings.CutPrefix(headerVal, "Basic ")
	if !ok {
		return userSpec{}, http.StatusProxyAuthRequired
	}
	decoded, err := base64.StdEncoding.DecodeString(strings.TrimSpace(encoded))
	if err != nil {
		return userSpec{}, http.StatusProxyAuthRequired
	}
	username, password, ok := strings.Cut(string(decoded), ":")
	if !ok {
		return userSpec{}, http.StatusProxyAuthRequired
	}
	user, exists := s.usersByName[username]
	if !exists || len(user.Password) != len(password) || subtle.ConstantTimeCompare([]byte(user.Password), []byte(password)) != 1 {
		return userSpec{}, http.StatusProxyAuthRequired
	}
	if user.DeviceID == "" {
		return userSpec{}, http.StatusForbidden
	}
	return user, http.StatusOK
}

func (s *masqueServer) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	user, status := s.authenticate(r)
	if status != http.StatusOK {
		if status == http.StatusProxyAuthRequired {
			w.Header().Set("Proxy-Authenticate", `Basic realm="masque"`)
		}
		http.Error(w, http.StatusText(status), status)
		return
	}

	proto := strings.ToLower(r.Header.Get(":protocol"))
	if proto == "" {
		proto = strings.ToLower(r.Proto)
	}
	// Go's http3 / http2 sets r.Proto for extended CONNECT ("connect-udp" / "connect-ip")
	// or we inspect the well-known MASQUE path prefix.
	switch {
	case strings.HasPrefix(r.URL.Path, "/.well-known/masque/udp/"):
		s.handleConnectUDP(w, r, user)
	case strings.HasPrefix(r.URL.Path, "/.well-known/masque/ip/"):
		s.handleConnectIP(w, r, user)
	case proto == "connect-udp":
		s.handleConnectUDP(w, r, user)
	case proto == "connect-ip":
		s.handleConnectIP(w, r, user)
	default:
		http.Error(w, "unsupported MASQUE path or protocol", http.StatusNotFound)
	}
}

func parseConnectUDPTarget(rawPath string) (string, uint16, error) {
	trimmed := strings.TrimPrefix(rawPath, "/.well-known/masque/udp/")
	trimmed = strings.TrimSuffix(trimmed, "/")
	parts := strings.Split(trimmed, "/")
	if len(parts) != 2 {
		return "", 0, errors.New("invalid connect-udp URI template")
	}
	host, err := url.PathUnescape(parts[0])
	if err != nil || host == "" {
		return "", 0, errors.New("invalid target host")
	}
	portStr, err := url.PathUnescape(parts[1])
	if err != nil {
		return "", 0, errors.New("invalid target port")
	}
	portNum, err := strconv.Atoi(portStr)
	if err != nil || portNum <= 0 || portNum > 65535 {
		return "", 0, errors.New("port out of range")
	}
	return host, uint16(portNum), nil
}

func (s *masqueServer) handleConnectUDP(w http.ResponseWriter, r *http.Request, user userSpec) {
	host, port, err := parseConnectUDPTarget(r.URL.Path)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	target, err := resolvePublicAddr(r.Context(), host, port)
	if err != nil {
		http.Error(w, "destination blocked", http.StatusForbidden)
		return
	}
	udpConn, err := net.DialUDP("udp", nil, net.UDPAddrFromAddrPort(target))
	if err != nil {
		http.Error(w, "upstream UDP dial failed", http.StatusBadGateway)
		return
	}
	defer udpConn.Close()

	s.hub.recordDestination(user.DeviceID, net.JoinHostPort(host, strconv.Itoa(int(port))))

	w.Header().Set("Capsule-Protocol", "?1")
	w.WriteHeader(http.StatusOK)
	flusher, _ := w.(http.Flusher)
	if flusher != nil {
		flusher.Flush()
	}

	var writeMu sync.Mutex
	var h3Stream *http3.Stream
	if streamer, ok := w.(http3.HTTPStreamer); ok {
		h3Stream = streamer.HTTPStream()
	}

	ctx, cancel := context.WithCancel(r.Context())
	defer cancel()

	// Upstream UDP -> client (HTTP/3 Datagram preferred if H3, otherwise Capsule).
	go func() {
		defer cancel()
		rb := make([]byte, 65535)
		for {
			_ = udpConn.SetReadDeadline(time.Now().Add(2 * time.Minute))
			n, err := udpConn.Read(rb)
			if err != nil {
				return
			}
			payload := make([]byte, 1+n)
			payload[0] = 0x00 // Context ID 0
			copy(payload[1:], rb[:n])
			var sendErr error
			if h3Stream != nil {
				sendErr = h3Stream.SendDatagram(payload)
				if sendErr != nil {
					sendErr = writeCapsule(w, flusher, &writeMu, capsuleTypeDatagram, payload)
				}
			} else {
				sendErr = writeCapsule(w, flusher, &writeMu, capsuleTypeDatagram, payload)
			}
			if sendErr != nil {
				return
			}
			s.hub.addBytes(user.DeviceID, 0, int64(n))
		}
	}()

	// HTTP/3 Datagram reader (client -> upstream UDP).
	if h3Stream != nil {
		go func() {
			for {
				dgram, err := h3Stream.ReceiveDatagram(ctx)
				if err != nil {
					return
				}
				ctxID, consumed, err := parseVarintBytes(dgram)
				if err != nil || ctxID != 0 {
					continue
				}
				data := dgram[consumed:]
				if n, wErr := udpConn.Write(data); wErr == nil {
					s.hub.addBytes(user.DeviceID, int64(n), 0)
				}
			}
		}()
	}

	// Capsule stream reader (client -> upstream UDP, works on both HTTP/2 and HTTP/3).
	br := bufio.NewReader(r.Body)
	for {
		typ, payload, err := readCapsule(br)
		if err != nil {
			break
		}
		if typ == capsuleTypeDatagram {
			ctxID, consumed, err := parseVarintBytes(payload)
			if err == nil && ctxID == 0 {
				if n, wErr := udpConn.Write(payload[consumed:]); wErr == nil {
					s.hub.addBytes(user.DeviceID, int64(n), 0)
				}
			}
		}
	}
}

func (s *masqueServer) handleConnectIP(w http.ResponseWriter, r *http.Request, user userSpec) {
	v4 := netip.MustParseAddr(user.IPv4).Unmap()
	v6 := netip.MustParseAddr(user.IPv6).Unmap()

	w.Header().Set("Capsule-Protocol", "?1")
	w.WriteHeader(http.StatusOK)
	flusher, _ := w.(http.Flusher)
	if flusher != nil {
		flusher.Flush()
	}

	var writeMu sync.Mutex
	var h3Stream *http3.Stream
	if streamer, ok := w.(http3.HTTPStreamer); ok {
		h3Stream = streamer.HTTPStream()
	}

	// Advertise assigned IPv4/IPv6 addresses and default routes per RFC 9484.
	_ = writeCapsule(w, flusher, &writeMu, capsuleTypeAddressAssign, buildAddressAssignPayload(0, v4, v6))
	_ = writeCapsule(w, flusher, &writeMu, capsuleTypeRouteAdvertisement, buildRouteAdvertisementPayload())

	sess := &ipSession{
		deviceID: user.DeviceID,
		v4:       v4,
		v6:       v6,
		sendFn: func(ipPacket []byte) error {
			payload := make([]byte, 1+len(ipPacket))
			payload[0] = 0x00 // Context ID 0
			copy(payload[1:], ipPacket)
			if h3Stream != nil {
				if err := h3Stream.SendDatagram(payload); err == nil {
					return nil
				}
			}
			return writeCapsule(w, flusher, &writeMu, capsuleTypeDatagram, payload)
		},
	}

	s.sessMu.Lock()
	s.sessions[v4] = sess
	s.sessions[v6] = sess
	s.sessMu.Unlock()
	defer func() {
		s.sessMu.Lock()
		if s.sessions[v4] == sess {
			delete(s.sessions, v4)
		}
		if s.sessions[v6] == sess {
			delete(s.sessions, v6)
		}
		s.sessMu.Unlock()
	}()

	injectPacket := func(ipPacket []byte) {
		src, ok := extractSourceIP(ipPacket)
		if !ok || (src != v4 && src != v6) {
			return
		}
		var proto tcpip.NetworkProtocolNumber
		switch header.IPVersion(ipPacket) {
		case header.IPv4Version:
			proto = header.IPv4ProtocolNumber
		case header.IPv6Version:
			proto = header.IPv6ProtocolNumber
		default:
			return
		}
		pb := stack.NewPacketBuffer(stack.PacketBufferOptions{
			Payload: buffer.MakeWithData(ipPacket),
		})
		s.endpoint.deliver(proto, pb)
		pb.DecRef()
	}

	ctx, cancel := context.WithCancel(r.Context())
	defer cancel()

	if h3Stream != nil {
		go func() {
			for {
				dgram, err := h3Stream.ReceiveDatagram(ctx)
				if err != nil {
					return
				}
				ctxID, consumed, err := parseVarintBytes(dgram)
				if err == nil && ctxID == 0 {
					injectPacket(dgram[consumed:])
				}
			}
		}()
	}

	br := bufio.NewReader(r.Body)
	for {
		typ, payload, err := readCapsule(br)
		if err != nil {
			break
		}
		switch typ {
		case capsuleTypeDatagram:
			ctxID, consumed, err := parseVarintBytes(payload)
			if err == nil && ctxID == 0 {
				injectPacket(payload[consumed:])
			}
		case capsuleTypeAddressRequest:
			reqID, _, err := parseVarintBytes(payload)
			if err == nil {
				_ = writeCapsule(w, flusher, &writeMu, capsuleTypeAddressAssign, buildAddressAssignPayload(reqID, v4, v6))
			}
		}
	}
}

// tun.Handler implementation for CONNECT-IP traffic coming out of gVisor:
func (s *masqueServer) JudgeFlow(_ uint8, source, destination netip.AddrPort, _ []byte) tun.FlowVerdict {
	if isBlockedIP(destination.Addr()) {
		return tun.FlowVerdict{Action: tun.ActionReject}
	}
	if s.ipToDevice[source.Addr().Unmap()] == "" {
		return tun.FlowVerdict{Action: tun.ActionReject}
	}
	return tun.FlowVerdict{Action: tun.ActionAccept}
}

func (s *masqueServer) NewDNSPacket(_ []byte, _ M.Socksaddr, _ M.Socksaddr, _ N.PacketWriter) {}

func (s *masqueServer) NewConnectionEx(ctx context.Context, conn net.Conn, source, destination M.Socksaddr, onClose N.CloseHandlerFunc) {
	defer func() {
		_ = conn.Close()
		if onClose != nil {
			onClose(nil)
		}
	}()
	deviceID := s.ipToDevice[source.Addr.Unmap()]
	if deviceID == "" {
		return
	}
	target, err := resolvePublicAddr(ctx, destination.AddrString(), destination.Port)
	if err != nil {
		return
	}
	remote, err := (&net.Dialer{Timeout: 10 * time.Second}).DialContext(ctx, "tcp", target.String())
	if err != nil {
		return
	}
	defer remote.Close()
	s.hub.recordDestination(deviceID, destination.String())

	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		copyCounted(remote, conn, func(n int64) { s.hub.addBytes(deviceID, n, 0) })
		if tc, ok := remote.(*net.TCPConn); ok {
			_ = tc.CloseWrite()
		}
	}()
	go func() {
		defer wg.Done()
		copyCounted(conn, remote, func(n int64) { s.hub.addBytes(deviceID, 0, n) })
	}()
	wg.Wait()
}

func (s *masqueServer) NewPacketConnectionEx(ctx context.Context, conn N.PacketConn, source, destination M.Socksaddr, onClose N.CloseHandlerFunc) {
	defer func() {
		_ = conn.Close()
		if onClose != nil {
			onClose(nil)
		}
	}()
	deviceID := s.ipToDevice[source.Addr.Unmap()]
	if deviceID == "" {
		return
	}
	udpConn, err := net.ListenPacket("udp", "")
	if err != nil {
		return
	}
	defer udpConn.Close()
	if destination.IsValid() && !isBlockedIP(destination.Addr) {
		s.hub.recordDestination(deviceID, destination.String())
	}

	done := make(chan struct{})
	go func() {
		defer close(done)
		rb := make([]byte, 65535)
		for {
			_ = udpConn.SetReadDeadline(time.Now().Add(2 * time.Minute))
			n, from, err := udpConn.ReadFrom(rb)
			if err != nil {
				return
			}
			src := M.SocksaddrFromNet(from)
			if src.Addr.IsValid() {
				src.Addr = src.Addr.Unmap()
			}
			b := buf.NewSize(n)
			_, _ = b.Write(rb[:n])
			if err := conn.WritePacket(b, src); err != nil {
				b.Release()
				return
			}
			s.hub.addBytes(deviceID, 0, int64(n))
		}
	}()

	for {
		b := buf.NewSize(65535)
		dst, err := conn.ReadPacket(b)
		if err != nil {
			b.Release()
			break
		}
		target, resolveErr := resolvePublicAddr(ctx, dst.AddrString(), dst.Port)
		if resolveErr != nil {
			b.Release()
			continue
		}
		n, wErr := udpConn.WriteTo(b.Bytes(), net.UDPAddrFromAddrPort(target))
		b.Release()
		if wErr != nil {
			break
		}
		s.hub.addBytes(deviceID, int64(n), 0)
	}
	_ = udpConn.Close()
	<-done
}

func copyCounted(dst io.Writer, src io.Reader, onBytes func(int64)) {
	b := make([]byte, 32*1024)
	for {
		n, rErr := src.Read(b)
		if n > 0 {
			written, wErr := dst.Write(b[:n])
			if written > 0 {
				onBytes(int64(written))
			}
			if wErr != nil {
				return
			}
		}
		if rErr != nil {
			return
		}
	}
}

type masqueLinkEndpoint struct {
	mtu         atomic.Uint32
	writePacket func([]byte)
	dispMu      sync.RWMutex
	dispatcher  stack.NetworkDispatcher
}

func (e *masqueLinkEndpoint) MTU() uint32                                  { return e.mtu.Load() }
func (e *masqueLinkEndpoint) SetMTU(m uint32)                              { e.mtu.Store(m) }
func (e *masqueLinkEndpoint) MaxHeaderLength() uint16                      { return 0 }
func (e *masqueLinkEndpoint) LinkAddress() tcpip.LinkAddress               { return "" }
func (e *masqueLinkEndpoint) SetLinkAddress(tcpip.LinkAddress)             {}
func (e *masqueLinkEndpoint) Capabilities() stack.LinkEndpointCapabilities { return stack.CapabilityRXChecksumOffload }
func (e *masqueLinkEndpoint) ARPHardwareType() header.ARPHardwareType      { return header.ARPHardwareNone }
func (e *masqueLinkEndpoint) AddHeader(*stack.PacketBuffer)                {}
func (e *masqueLinkEndpoint) ParseHeader(*stack.PacketBuffer) bool         { return true }
func (e *masqueLinkEndpoint) Wait()                                        {}
func (e *masqueLinkEndpoint) Close()                                       {}
func (e *masqueLinkEndpoint) SetOnCloseAction(func())                      {}
func (e *masqueLinkEndpoint) Attach(d stack.NetworkDispatcher)             { e.dispMu.Lock(); e.dispatcher = d; e.dispMu.Unlock() }
func (e *masqueLinkEndpoint) IsAttached() bool                             { e.dispMu.RLock(); defer e.dispMu.RUnlock(); return e.dispatcher != nil }
func (e *masqueLinkEndpoint) deliver(proto tcpip.NetworkProtocolNumber, pb *stack.PacketBuffer) {
	e.dispMu.RLock()
	d := e.dispatcher
	e.dispMu.RUnlock()
	if d != nil {
		d.DeliverNetworkPacket(proto, pb)
	}
}
func (e *masqueLinkEndpoint) WritePackets(list stack.PacketBufferList) (int, tcpip.Error) {
	for _, pb := range list.AsSlice() {
		slices := pb.AsSlices()
		size := 0
		for _, s := range slices {
			size += len(s)
		}
		pkt := make([]byte, 0, size)
		for _, s := range slices {
			pkt = append(pkt, s...)
		}
		e.writePacket(pkt)
	}
	return list.Len(), nil
}

func main() {
	if len(os.Args) < 2 {
		log.Fatal("usage: sing-box-panel-masque <check|run> -c <config.json>")
	}
	mode := os.Args[1]
	fs := flag.NewFlagSet(mode, flag.ExitOnError)
	cfgPath := fs.String("c", "", "config file path")
	_ = fs.Parse(os.Args[2:])
	if *cfgPath == "" {
		log.Fatal("missing -c <config.json>")
	}
	cfg, err := loadConfig(*cfgPath)
	if err != nil {
		log.Fatalf("invalid config: %v", err)
	}
	if mode == "check" {
		return
	}
	if mode != "run" {
		log.Fatalf("unsupported mode %q", mode)
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	cert, err := tls.LoadX509KeyPair(cfg.CertificatePath, cfg.KeyPath)
	if err != nil {
		log.Fatalf("load TLS cert: %v", err)
	}
	hub := newStatsHub("masque", cfg.StatsSecret)
	srv, err := newMasqueServer(ctx, cfg, hub)
	if err != nil {
		log.Fatalf("masque init failed: %v", err)
	}
	defer srv.Close()

	listenAddr := net.JoinHostPort(cfg.Listen, strconv.Itoa(cfg.Port))
	// HTTP/3 (UDP + QUIC Datagrams)
	h3Server := &http3.Server{
		Addr:    listenAddr,
		Handler: srv,
		TLSConfig: &tls.Config{
			Certificates: []tls.Certificate{cert},
			NextProtos:   []string{http3.NextProtoH3},
			MinVersion:   tls.VersionTLS13,
		},
		EnableDatagrams: true,
		QUICConfig: &quic.Config{
			EnableDatagrams: true,
			KeepAlivePeriod: 15 * time.Second,
		},
	}
	udpConn, err := net.ListenPacket("udp", listenAddr)
	if err != nil {
		log.Fatalf("masque UDP listen failed: %v", err)
	}
	defer udpConn.Close()

	// HTTP/2 (TCP + Extended CONNECT)
	tcpLn, err := tls.Listen("tcp", listenAddr, &tls.Config{
		Certificates: []tls.Certificate{cert},
		NextProtos:   []string{"h2", "http/1.1"},
		MinVersion:   tls.VersionTLS12,
	})
	if err != nil {
		log.Fatalf("masque TCP listen failed: %v", err)
	}
	defer tcpLn.Close()
	h2Server := &http.Server{
		Handler:           srv,
		ReadHeaderTimeout: 10 * time.Second,
	}
	if err := http2.ConfigureServer(h2Server, &http2.Server{}); err != nil {
		log.Fatalf("masque HTTP/2 config failed: %v", err)
	}

	statsSrv, _, err := hub.startServer(cfg.StatsAddress)
	if err != nil {
		log.Fatalf("masque stats server failed: %v", err)
	}
	defer func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		_ = statsSrv.Shutdown(shutdownCtx)
	}()

	errCh := make(chan error, 2)
	go func() { errCh <- h3Server.Serve(udpConn) }()
	go func() { errCh <- h2Server.Serve(tcpLn) }()

	select {
	case <-ctx.Done():
	case err := <-errCh:
		if err != nil && ctx.Err() == nil {
			log.Printf("masque server stopped: %v", err)
		}
	}
	_ = h3Server.Close()
	_ = h2Server.Close()
}
