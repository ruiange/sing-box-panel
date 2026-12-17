package main

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/netip"
	"os"
	"os/signal"
	"strconv"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/sagernet/gvisor/pkg/buffer"
	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/gvisor/pkg/tcpip/network/ipv4"
	"github.com/sagernet/gvisor/pkg/tcpip/network/ipv6"
	"github.com/sagernet/gvisor/pkg/tcpip/stack"
	"github.com/sagernet/gvisor/pkg/tcpip/transport/tcp"
	"github.com/sagernet/gvisor/pkg/tcpip/transport/udp"
	ovpn "github.com/sagernet/sing-openvpn"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/buf"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
)

type config struct {
	Listen          string     `json:"listen"`
	Port            int        `json:"port"`
	StatsAddress    string     `json:"statsAddress"`
	StatsSecret     string     `json:"statsSecret"`
	CACertPath      string     `json:"caCertPath"`
	ServerCertPath  string     `json:"serverCertPath"`
	ServerKeyPath   string     `json:"serverKeyPath"`
	TLSCryptKeyPath string     `json:"tlsCryptKeyPath"`
	UDPSubnetV4     string     `json:"udpSubnetV4"`
	UDPSubnetV6     string     `json:"udpSubnetV6"`
	TCPSubnetV4     string     `json:"tcpSubnetV4"`
	TCPSubnetV6     string     `json:"tcpSubnetV6"`
	Users           []userSpec `json:"users"`
}

type userSpec struct {
	DeviceID string `json:"deviceId"`
	Username string `json:"username"`
	Password string `json:"password"`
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
		return config{}, errors.New("invalid openvpn port")
	}
	if _, err := netip.ParseAddr(cfg.Listen); err != nil {
		return config{}, fmt.Errorf("invalid listen IP: %w", err)
	}
	if _, err := netip.ParseAddrPort(cfg.StatsAddress); err != nil {
		return config{}, fmt.Errorf("invalid statsAddress: %w", err)
	}
	for _, p := range []string{cfg.CACertPath, cfg.ServerCertPath, cfg.ServerKeyPath, cfg.TLSCryptKeyPath} {
		if p == "" {
			return config{}, errors.New("missing OpenVPN TLS/key material path")
		}
		if _, err := os.Stat(p); err != nil {
			return config{}, fmt.Errorf("material %q unavailable: %w", p, err)
		}
	}
	if len(cfg.Users) == 0 {
		return config{}, errors.New("openvpn users list must not be empty")
	}
	for _, subnet := range []string{cfg.UDPSubnetV4, cfg.UDPSubnetV6, cfg.TCPSubnetV4, cfg.TCPSubnetV6} {
		if _, err := netip.ParsePrefix(subnet); err != nil {
			return config{}, fmt.Errorf("invalid subnet %q: %w", subnet, err)
		}
	}
	return cfg, nil
}

type transportInstance struct {
	protocol     string
	server       *ovpn.Server
	ipStack      *stack.Stack
	endpoint     *memLinkEndpoint
	udpForwarder *tun.UDPForwarder
	hub          *statsHub
	userToDevice map[string]string
}

func startTransport(ctx context.Context, cfg config, protocol, subnetV4, subnetV6 string, hub *statsHub) (*transportInstance, error) {
	v4Prefix := netip.MustParsePrefix(subnetV4)
	v6Prefix := netip.MustParsePrefix(subnetV6)

	passwordByUser := make(map[string]string, len(cfg.Users))
	userToDevice := make(map[string]string, len(cfg.Users))
	for _, u := range cfg.Users {
		passwordByUser[u.Username] = u.Password
		if u.DeviceID != "" {
			userToDevice[u.Username] = u.DeviceID
		}
	}

	authFn := func(_ context.Context, username, password string) error {
		expected, ok := passwordByUser[username]
		if !ok || len(expected) != len(password) || subtle.ConstantTimeCompare([]byte(expected), []byte(password)) != 1 {
			return errors.New("invalid username or password")
		}
		return nil
	}

	const mtu = 1400
	const headroom = 128
	serverOpts := ovpn.ServerOptions{
		Context: ctx,
		Mode:    ovpn.ModeTLS,
		Transport: ovpn.ServerTransportOptions{
			Protocol:      protocol,
			ListenAddress: net.JoinHostPort(cfg.Listen, strconv.Itoa(cfg.Port)),
		},
		TLS: ovpn.ServerTLSOptions{
			CertificateAuthority:    ovpn.Material{Path: cfg.CACertPath},
			Certificate:             ovpn.Material{Path: cfg.ServerCertPath},
			Key:                     ovpn.Material{Path: cfg.ServerKeyPath},
			VerifyClientCertificate: "none",
			Crypt:                   ovpn.Material{Path: cfg.TLSCryptKeyPath},
		},
		Authentication: ovpn.ServerAuthenticationOptions{
			Authenticator: authFn,
			DuplicateCN:   true,
		},
		Tunnel: ovpn.ServerTunnelOptions{
			AddressPools: []netip.Prefix{v4Prefix, v6Prefix},
			Topology:     "subnet",
			LocalAddress: []netip.Prefix{
				netip.PrefixFrom(v4Prefix.Addr(), 32),
				netip.PrefixFrom(v6Prefix.Addr(), 128),
			},
		},
		DataChannel: ovpn.ServerDataChannelOptions{
			MTU:            mtu,
			PacketHeadroom: headroom,
		},
		Push: ovpn.ServerPushOptions{
			RedirectGateway:      true,
			RedirectGatewayFlags: []string{"def1"},
			DNS:                  []netip.Addr{netip.MustParseAddr("1.1.1.1"), netip.MustParseAddr("8.8.8.8")},
		},
	}

	srv, err := ovpn.NewServer(serverOpts)
	if err != nil {
		return nil, fmt.Errorf("create openvpn %s server: %w", protocol, err)
	}

	inst := &transportInstance{
		protocol:     protocol,
		server:       srv,
		hub:          hub,
		userToDevice: userToDevice,
	}
	ep := &memLinkEndpoint{
		headroom: headroom,
		writeFn: func(packetBuffers []*buf.Buffer) error {
			_, err := srv.WriteDataPacketBuffersByDestination(packetBuffers)
			return err
		},
	}
	ep.mtu.Store(mtu)
	ipStack, err := tun.NewGVisorStackWithOptions(ep, stack.NICOptions{}, true)
	if err != nil {
		return nil, fmt.Errorf("create gvisor stack for %s: %w", protocol, err)
	}
	for _, prefix := range []netip.Prefix{v4Prefix, v6Prefix} {
		proto := ipv4.ProtocolNumber
		if prefix.Addr().Is6() {
			proto = ipv6.ProtocolNumber
		}
		gErr := ipStack.AddProtocolAddress(tun.DefaultNIC, tcpip.ProtocolAddress{
			Protocol: proto,
			AddressWithPrefix: tcpip.AddressWithPrefix{
				Address:   tun.AddressFromAddr(prefix.Addr()),
				PrefixLen: prefix.Bits(),
			},
		}, stack.AddressProperties{})
		if gErr != nil {
			ipStack.Close()
			return nil, fmt.Errorf("add address %s: %s", prefix, gErr.String())
		}
	}
	ipStack.SetTransportProtocolHandler(tcp.ProtocolNumber, tun.NewTCPForwarder(ctx, ipStack, inst).HandlePacket)
	udpFwd := tun.NewUDPForwarder(ctx, ipStack, inst, tun.UDPNatOptions{
		Timeout: 5 * time.Minute,
		Shared:  true,
	})
	ipStack.SetTransportProtocolHandler(udp.ProtocolNumber, udpFwd.HandlePacket)
	if err := udpFwd.Start(); err != nil {
		ipStack.Close()
		return nil, err
	}
	inst.ipStack = ipStack
	inst.endpoint = ep
	inst.udpForwarder = udpFwd

	if err := srv.Start(); err != nil {
		udpFwd.Close()
		ipStack.Close()
		return nil, fmt.Errorf("start openvpn %s server: %w", protocol, err)
	}

	go inst.readLoop(ctx)
	return inst, nil
}

func (t *transportInstance) Close() {
	_ = t.server.Close()
	if t.udpForwarder != nil {
		t.udpForwarder.Close()
	}
	if t.ipStack != nil {
		t.ipStack.Close()
		for _, ep := range t.ipStack.CleanupEndpoints() {
			ep.Abort()
		}
		t.ipStack.Wait()
	}
}

func (t *transportInstance) readLoop(ctx context.Context) {
	for {
		packets, err := t.server.ReadDataPackets(ctx)
		if err != nil {
			return
		}
		protos := make([]tcpip.NetworkProtocolNumber, 0, len(packets))
		pbs := make([]*stack.PacketBuffer, 0, len(packets))
		for _, pkt := range packets {
			if pkt.Buffer == nil {
				continue
			}
			raw := pkt.Buffer.Bytes()
			switch header.IPVersion(raw) {
			case header.IPv4Version:
				protos = append(protos, header.IPv4ProtocolNumber)
			case header.IPv6Version:
				protos = append(protos, header.IPv6ProtocolNumber)
			default:
				pkt.Buffer.Release()
				continue
			}
			pbs = append(pbs, stack.NewPacketBuffer(stack.PacketBufferOptions{
				Payload: buffer.MakeWithData(raw),
			}))
			pkt.Buffer.Release()
		}
		t.endpoint.deliver(protos, pbs)
		for _, pb := range pbs {
			pb.DecRef()
		}
	}
}

func (t *transportInstance) deviceForSource(addr netip.Addr) string {
	username := t.server.AuthenticatedUsername(addr)
	if username == "" {
		return ""
	}
	return t.userToDevice[username]
}

// tun.Handler implementation:
func (t *transportInstance) JudgeFlow(_ uint8, source, destination netip.AddrPort, _ []byte) tun.FlowVerdict {
	if isBlockedIP(destination.Addr()) {
		return tun.FlowVerdict{Action: tun.ActionReject}
	}
	if t.deviceForSource(source.Addr()) == "" {
		return tun.FlowVerdict{Action: tun.ActionReject}
	}
	return tun.FlowVerdict{Action: tun.ActionAccept}
}

func (t *transportInstance) NewDNSPacket(_ []byte, _ M.Socksaddr, _ M.Socksaddr, _ N.PacketWriter) {}

func (t *transportInstance) NewConnectionEx(ctx context.Context, conn net.Conn, source M.Socksaddr, destination M.Socksaddr, onClose N.CloseHandlerFunc) {
	defer func() {
		_ = conn.Close()
		if onClose != nil {
			onClose(nil)
		}
	}()
	deviceID := t.deviceForSource(source.Addr)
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
	t.hub.recordDestination(deviceID, destination.String())

	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		copyCounted(remote, conn, func(n int64) { t.hub.addBytes(deviceID, n, 0) })
		if tc, ok := remote.(*net.TCPConn); ok {
			_ = tc.CloseWrite()
		}
	}()
	go func() {
		defer wg.Done()
		copyCounted(conn, remote, func(n int64) { t.hub.addBytes(deviceID, 0, n) })
	}()
	wg.Wait()
}

func (t *transportInstance) NewPacketConnectionEx(ctx context.Context, conn N.PacketConn, source M.Socksaddr, destination M.Socksaddr, onClose N.CloseHandlerFunc) {
	defer func() {
		_ = conn.Close()
		if onClose != nil {
			onClose(nil)
		}
	}()
	deviceID := t.deviceForSource(source.Addr)
	if deviceID == "" {
		return
	}
	udpConn, err := net.ListenPacket("udp", "")
	if err != nil {
		return
	}
	defer udpConn.Close()
	if destination.IsValid() && !isBlockedIP(destination.Addr) {
		t.hub.recordDestination(deviceID, destination.String())
	}

	done := make(chan struct{})
	go func() {
		defer close(done)
		readBuf := make([]byte, 65535)
		for {
			_ = udpConn.SetReadDeadline(time.Now().Add(2 * time.Minute))
			n, from, err := udpConn.ReadFrom(readBuf)
			if err != nil {
				return
			}
			src := M.SocksaddrFromNet(from)
			if src.Addr.IsValid() {
				src.Addr = src.Addr.Unmap()
			}
			b := buf.NewSize(n)
			_, _ = b.Write(readBuf[:n])
			if err := conn.WritePacket(b, src); err != nil {
				b.Release()
				return
			}
			t.hub.addBytes(deviceID, 0, int64(n))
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
		t.hub.addBytes(deviceID, int64(n), 0)
	}
	_ = udpConn.Close()
	<-done
}

func copyCounted(dst io.Writer, src io.Reader, onBytes func(int64)) {
	buffer := make([]byte, 32*1024)
	for {
		n, rErr := src.Read(buffer)
		if n > 0 {
			written, wErr := dst.Write(buffer[:n])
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

type memLinkEndpoint struct {
	mtu        atomic.Uint32
	headroom   int
	writeFn    func([]*buf.Buffer) error
	dispMu     sync.RWMutex
	dispatcher stack.NetworkDispatcher
}

func (e *memLinkEndpoint) MTU() uint32                                       { return e.mtu.Load() }
func (e *memLinkEndpoint) SetMTU(m uint32)                                   { e.mtu.Store(m) }
func (e *memLinkEndpoint) MaxHeaderLength() uint16                           { return 0 }
func (e *memLinkEndpoint) LinkAddress() tcpip.LinkAddress                    { return "" }
func (e *memLinkEndpoint) SetLinkAddress(tcpip.LinkAddress)                  {}
func (e *memLinkEndpoint) Capabilities() stack.LinkEndpointCapabilities      { return stack.CapabilityRXChecksumOffload }
func (e *memLinkEndpoint) ARPHardwareType() header.ARPHardwareType           { return header.ARPHardwareNone }
func (e *memLinkEndpoint) AddHeader(*stack.PacketBuffer)                     {}
func (e *memLinkEndpoint) ParseHeader(*stack.PacketBuffer) bool              { return true }
func (e *memLinkEndpoint) Wait()                                             {}
func (e *memLinkEndpoint) Close()                                            {}
func (e *memLinkEndpoint) SetOnCloseAction(func())                           {}
func (e *memLinkEndpoint) Attach(d stack.NetworkDispatcher)                  { e.dispMu.Lock(); e.dispatcher = d; e.dispMu.Unlock() }
func (e *memLinkEndpoint) IsAttached() bool                                  { e.dispMu.RLock(); defer e.dispMu.RUnlock(); return e.dispatcher != nil }
func (e *memLinkEndpoint) deliver(protos []tcpip.NetworkProtocolNumber, pbs []*stack.PacketBuffer) {
	e.dispMu.RLock()
	d := e.dispatcher
	e.dispMu.RUnlock()
	if d == nil {
		return
	}
	for i, pb := range pbs {
		d.DeliverNetworkPacket(protos[i], pb)
	}
}
func (e *memLinkEndpoint) WritePackets(list stack.PacketBufferList) (int, tcpip.Error) {
	out := make([]*buf.Buffer, 0, list.Len())
	for _, pb := range list.AsSlice() {
		slices := pb.AsSlices()
		size := 0
		for _, s := range slices {
			size += len(s)
		}
		b := buf.NewSize(e.headroom + size + 64)
		b.Resize(e.headroom, 0)
		for _, s := range slices {
			_, _ = b.Write(s)
		}
		out = append(out, b)
	}
	if err := e.writeFn(out); err != nil {
		buf.ReleaseMulti(out)
		return 0, &tcpip.ErrClosedForSend{}
	}
	return list.Len(), nil
}

func main() {
	if len(os.Args) < 2 {
		log.Fatal("usage: sing-box-panel-openvpn <check|run> -c <config.json>")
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

	hub := newStatsHub("openvpn", cfg.StatsSecret)
	udpInst, err := startTransport(ctx, cfg, "udp", cfg.UDPSubnetV4, cfg.UDPSubnetV6, hub)
	if err != nil {
		log.Fatalf("openvpn udp start failed: %v", err)
	}
	defer udpInst.Close()
	tcpInst, err := startTransport(ctx, cfg, "tcp", cfg.TCPSubnetV4, cfg.TCPSubnetV6, hub)
	if err != nil {
		log.Fatalf("openvpn tcp start failed: %v", err)
	}
	defer tcpInst.Close()

	httpSrv, _, err := hub.startServer(cfg.StatsAddress)
	if err != nil {
		log.Fatalf("openvpn stats server failed: %v", err)
	}
	defer func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		_ = httpSrv.Shutdown(shutdownCtx)
	}()

	<-ctx.Done()
}
