package main

import (
	"bufio"
	"context"
	"crypto/tls"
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
	"syscall"
	"time"

	"github.com/daeuniverse/outbound/ciphers"
	"github.com/daeuniverse/outbound/pkg/fastrand"
	"github.com/daeuniverse/outbound/pool"
	"github.com/daeuniverse/outbound/protocol/juicity"
	"github.com/daeuniverse/outbound/protocol/shadowsocks"
	"github.com/daeuniverse/outbound/protocol/tuic"
	"github.com/daeuniverse/outbound/protocol/tuic/common"
	"github.com/daeuniverse/quic-go"
	"github.com/google/uuid"
)

type config struct {
	Listen            string     `json:"listen"`
	Port              int        `json:"port"`
	StatsAddress      string     `json:"statsAddress"`
	StatsSecret       string     `json:"statsSecret"`
	TLSName           string     `json:"tlsName"`
	CertificatePath   string     `json:"certificatePath"`
	KeyPath           string     `json:"keyPath"`
	CongestionControl string     `json:"congestionControl"`
	Users             []userSpec `json:"users"`
}

type userSpec struct {
	DeviceID string `json:"deviceId"`
	UUID     string `json:"uuid"`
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
		return config{}, errors.New("invalid juicity port")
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
		return config{}, errors.New("juicity users list must not be empty")
	}
	for _, u := range cfg.Users {
		if _, err := uuid.Parse(u.UUID); err != nil {
			return config{}, fmt.Errorf("invalid user UUID %q: %w", u.UUID, err)
		}
	}
	if cfg.CongestionControl == "" {
		cfg.CongestionControl = "bbr"
	}
	return cfg, nil
}

type underlayAuthEntry struct {
	auth      juicity.UnderlayAuth
	deviceID  string
	expiresAt time.Time
}

type udpUnderlaySession struct {
	udpConn   *net.UDPConn
	masterKey []byte
	deviceID  string
	lastUsed  time.Time
}

type juicityServer struct {
	cfg          config
	tlsConfig    *tls.Config
	users        map[uuid.UUID]string
	uuidToDevice map[uuid.UUID]string
	hub          *statsHub

	inFlightMu sync.Mutex
	inFlight   map[string]underlayAuthEntry

	underlayMu sync.Mutex
	underlays  map[netip.AddrPort]*udpUnderlaySession
}

func newJuicityServer(cfg config, hub *statsHub) (*juicityServer, error) {
	cert, err := tls.LoadX509KeyPair(cfg.CertificatePath, cfg.KeyPath)
	if err != nil {
		return nil, err
	}
	users := make(map[uuid.UUID]string, len(cfg.Users))
	uuidToDevice := make(map[uuid.UUID]string, len(cfg.Users))
	for _, u := range cfg.Users {
		id, err := uuid.Parse(u.UUID)
		if err != nil {
			return nil, err
		}
		users[id] = u.Password
		if u.DeviceID != "" {
			uuidToDevice[id] = u.DeviceID
		}
	}
	return &juicityServer{
		cfg: cfg,
		tlsConfig: &tls.Config{
			NextProtos:   []string{"h3"},
			MinVersion:   tls.VersionTLS13,
			Certificates: []tls.Certificate{cert},
		},
		users:        users,
		uuidToDevice: uuidToDevice,
		hub:          hub,
		inFlight:     make(map[string]underlayAuthEntry),
		underlays:    make(map[netip.AddrPort]*udpUnderlaySession),
	}, nil
}

func (s *juicityServer) storeInFlight(iv []byte, auth juicity.UnderlayAuth, deviceID string) {
	now := time.Now()
	s.inFlightMu.Lock()
	defer s.inFlightMu.Unlock()
	for k, v := range s.inFlight {
		if now.After(v.expiresAt) {
			delete(s.inFlight, k)
		}
	}
	s.inFlight[string(iv)] = underlayAuthEntry{
		auth:      auth,
		deviceID:  deviceID,
		expiresAt: now.Add(15 * time.Second),
	}
}

func (s *juicityServer) evictInFlight(iv []byte) (underlayAuthEntry, bool) {
	s.inFlightMu.Lock()
	defer s.inFlightMu.Unlock()
	entry, ok := s.inFlight[string(iv)]
	if ok {
		delete(s.inFlight, string(iv))
		if time.Now().After(entry.expiresAt) {
			return underlayAuthEntry{}, false
		}
	}
	return entry, ok
}

func (s *juicityServer) serve(ctx context.Context) error {
	addr := net.JoinHostPort(s.cfg.Listen, strconv.Itoa(s.cfg.Port))
	pktConn, err := net.ListenPacket("udp", addr)
	if err != nil {
		return err
	}
	defer pktConn.Close()

	transport := &quic.Transport{Conn: pktConn}
	defer transport.Close()

	ln, err := transport.Listen(s.tlsConfig, &quic.Config{
		InitialStreamReceiveWindow:     common.InitialStreamReceiveWindow,
		MaxStreamReceiveWindow:         common.MaxStreamReceiveWindow,
		InitialConnectionReceiveWindow: common.InitialConnectionReceiveWindow,
		MaxConnectionReceiveWindow:     common.MaxConnectionReceiveWindow,
		MaxIncomingStreams:             100,
		MaxIncomingUniStreams:          100,
		KeepAlivePeriod:                10 * time.Second,
		EnableDatagrams:                false,
	})
	if err != nil {
		return err
	}
	defer ln.Close()

	go func() {
		<-ctx.Done()
		_ = ln.Close()
		_ = transport.Close()
	}()

	// Non-QUIC encrypted UDP underlay reader.
	go func() {
		buf := make([]byte, 65535)
		for {
			n, remoteAddr, err := transport.ReadNonQUICPacket(ctx, buf)
			if err != nil {
				return
			}
			pkt := make([]byte, n)
			copy(pkt, buf[:n])
			if udpAddr, ok := remoteAddr.(*net.UDPAddr); ok {
				go s.handleNonQuicPacket(ctx, transport, pkt, udpAddr)
			}
		}
	}()

	for {
		conn, err := ln.Accept(ctx)
		if err != nil {
			if ctx.Err() != nil {
				return nil
			}
			return err
		}
		go s.handleConn(ctx, conn)
	}
}

func (s *juicityServer) handleNonQuicPacket(ctx context.Context, transport *quic.Transport, data []byte, ulAddr *net.UDPAddr) {
	if len(data) < juicity.CipherConf.SaltLen {
		return
	}
	key := ulAddr.AddrPort()
	s.underlayMu.Lock()
	sess := s.underlays[key]
	if sess != nil {
		sess.lastUsed = time.Now()
	}
	s.underlayMu.Unlock()

	if sess == nil {
		iv := data[:juicity.CipherConf.SaltLen]
		entry, ok := s.evictInFlight(iv)
		if !ok || entry.deviceID == "" {
			return
		}
		target, err := resolvePublicAddr(ctx, entry.auth.Metadata.Hostname, entry.auth.Metadata.Port)
		if err != nil {
			return
		}
		udpConn, err := net.DialUDP("udp", nil, net.UDPAddrFromAddrPort(target))
		if err != nil {
			return
		}
		s.hub.recordDestination(entry.deviceID, net.JoinHostPort(entry.auth.Metadata.Hostname, strconv.Itoa(int(entry.auth.Metadata.Port))))
		sess = &udpUnderlaySession{
			udpConn:   udpConn,
			masterKey: append([]byte(nil), entry.auth.Psk...),
			deviceID:  entry.deviceID,
			lastUsed:  time.Now(),
		}
		s.underlayMu.Lock()
		s.underlays[key] = sess
		s.underlayMu.Unlock()

		go func() {
			defer func() {
				_ = udpConn.Close()
				s.underlayMu.Lock()
				if s.underlays[key] == sess {
					delete(s.underlays, key)
				}
				s.underlayMu.Unlock()
			}()
			rb := make([]byte, 65535)
			for {
				_ = udpConn.SetReadDeadline(time.Now().Add(2 * time.Minute))
				n, err := udpConn.Read(rb)
				if err != nil {
					return
				}
				salt := pool.Get(juicity.CipherConf.SaltLen)
				_, _ = fastrand.Read(salt)
				salt[0] = 0
				salt[1] = 0
				enc, encErr := shadowsocks.EncryptUDPFromPool(&shadowsocks.Key{
					CipherConf: juicity.CipherConf,
					MasterKey:  sess.masterKey,
				}, rb[:n], salt, ciphers.JuicityReusedInfo)
				salt.Put()
				if encErr != nil {
					return
				}
				_, wErr := transport.WriteTo(enc, ulAddr)
				enc.Put()
				if wErr != nil {
					return
				}
				s.hub.addBytes(sess.deviceID, 0, int64(n))
			}
		}()

		if n, err := sess.udpConn.Write(data); err == nil {
			s.hub.addBytes(sess.deviceID, int64(n), 0)
		}
		return
	}

	decrypted, err := shadowsocks.DecryptUDPFromPool(&shadowsocks.Key{
		CipherConf: juicity.CipherConf,
		MasterKey:  sess.masterKey,
	}, data, ciphers.JuicityReusedInfo)
	if err != nil {
		return
	}
	defer decrypted.Put()
	if n, err := sess.udpConn.Write(decrypted); err == nil {
		s.hub.addBytes(sess.deviceID, int64(n), 0)
	}
}

func (s *juicityServer) handleConn(parentCtx context.Context, conn quic.Connection) {
	common.SetCongestionController(conn, s.cfg.CongestionControl, 10)
	ctx, cancel := context.WithCancel(parentCtx)
	defer cancel()
	authCtx, authDone := context.WithTimeout(ctx, 10*time.Second)
	defer authDone()

	var (
		authMu     sync.Mutex
		authDevice string
	)

	go func() {
		deviceID, uniStream, err := s.handleConnAuth(authCtx, conn)
		if err != nil {
			cancel()
			_ = conn.CloseWithError(tuic.AuthenticationFailed, "")
			return
		}
		authMu.Lock()
		authDevice = deviceID
		authMu.Unlock()
		authDone()
		for {
			select {
			case <-ctx.Done():
				return
			default:
			}
			var auth juicity.UnderlayAuth
			if _, err := auth.Unpack(uniStream); err != nil {
				return
			}
			s.storeInFlight(auth.IV, auth, deviceID)
		}
	}()

	for {
		stream, err := conn.AcceptStream(ctx)
		if err != nil {
			return
		}
		go func(stream quic.Stream) {
			s.handleStream(ctx, authCtx, &authMu, &authDevice, stream)
		}(stream)
	}
}

func (s *juicityServer) handleConnAuth(authCtx context.Context, conn quic.Connection) (string, quic.ReceiveStream, error) {
	uniStream, err := conn.AcceptUniStream(authCtx)
	if err != nil {
		return "", nil, err
	}
	r := bufio.NewReader(uniStream)
	v, err := r.Peek(1)
	if err != nil {
		return "", nil, err
	}
	if v[0] != juicity.Version0 {
		return "", nil, errors.New("unexpected juicity version")
	}
	head, err := tuic.ReadCommandHead(r)
	if err != nil {
		return "", nil, err
	}
	if head.TYPE != tuic.AuthenticateType {
		return "", nil, errors.New("unexpected juicity command")
	}
	auth, err := tuic.ReadAuthenticateWithHead(head, r)
	if err != nil {
		return "", nil, err
	}
	password, ok := s.users[auth.UUID]
	if !ok {
		return "", nil, errors.New("unknown user")
	}
	token, err := tuic.GenToken(conn.ConnectionState(), auth.UUID, password)
	if err != nil || token != auth.TOKEN {
		return "", nil, errors.New("authentication failed")
	}
	return s.uuidToDevice[auth.UUID], uniStream, nil
}

func (s *juicityServer) handleStream(ctx, authCtx context.Context, authMu *sync.Mutex, authDevice *string, stream quic.Stream) {
	lConn := juicity.NewConn(stream, nil, nil)
	defer lConn.Close()
	if _, err := lConn.Read(nil); err != nil {
		return
	}
	<-authCtx.Done()
	if ctx.Err() != nil {
		return
	}
	authMu.Lock()
	deviceID := *authDevice
	authMu.Unlock()
	if deviceID == "" {
		return
	}

	mdata := lConn.Metadata
	switch mdata.Network {
	case "tcp":
		target, err := resolvePublicAddr(ctx, mdata.Hostname, mdata.Port)
		if err != nil {
			return
		}
		dialCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
		remote, err := (&net.Dialer{Timeout: 10 * time.Second}).DialContext(dialCtx, "tcp", target.String())
		cancel()
		if err != nil {
			return
		}
		defer remote.Close()
		s.hub.recordDestination(deviceID, net.JoinHostPort(mdata.Hostname, strconv.Itoa(int(mdata.Port))))

		var wg sync.WaitGroup
		wg.Add(2)
		go func() {
			defer wg.Done()
			copyCounted(remote, lConn, func(n int64) { s.hub.addBytes(deviceID, n, 0) })
			if tc, ok := remote.(*net.TCPConn); ok {
				_ = tc.CloseWrite()
			}
		}()
		go func() {
			defer wg.Done()
			copyCounted(lConn, remote, func(n int64) { s.hub.addBytes(deviceID, 0, n) })
		}()
		wg.Wait()

	case "udp":
		pktConn := &juicity.PacketConn{Conn: lConn}
		udpConn, err := net.ListenPacket("udp", "")
		if err != nil {
			return
		}
		defer udpConn.Close()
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
				if _, err := pktConn.WriteTo(rb[:n], from.String()); err != nil {
					return
				}
				s.hub.addBytes(deviceID, 0, int64(n))
			}
		}()
		buf := make([]byte, 65535)
		for {
			_ = pktConn.SetReadDeadline(time.Now().Add(2 * time.Minute))
			n, addr, err := pktConn.ReadFrom(buf)
			if err != nil {
				break
			}
			host, portStr, splitErr := net.SplitHostPort(addr.String())
			if splitErr != nil {
				continue
			}
			portNum, _ := strconv.Atoi(portStr)
			target, resolveErr := resolvePublicAddr(ctx, host, uint16(portNum))
			if resolveErr != nil {
				continue
			}
			s.hub.recordDestination(deviceID, addr.String())
			written, wErr := udpConn.WriteTo(buf[:n], net.UDPAddrFromAddrPort(target))
			if wErr != nil {
				break
			}
			s.hub.addBytes(deviceID, int64(written), 0)
		}
		_ = udpConn.Close()
		<-done
	}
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

func main() {
	if len(os.Args) < 2 {
		log.Fatal("usage: sing-box-panel-juicity <check|run> -c <config.json>")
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

	hub := newStatsHub("juicity", cfg.StatsSecret)
	srv, err := newJuicityServer(cfg, hub)
	if err != nil {
		log.Fatalf("juicity init failed: %v", err)
	}
	httpSrv, _, err := hub.startServer(cfg.StatsAddress)
	if err != nil {
		log.Fatalf("juicity stats server failed: %v", err)
	}
	defer func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		_ = httpSrv.Shutdown(shutdownCtx)
	}()

	if err := srv.serve(ctx); err != nil {
		log.Fatalf("juicity serve failed: %v", err)
	}
}
