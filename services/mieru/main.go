package main

import (
	"context"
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

	apicommon "github.com/enfein/mieru/v3/apis/common"
	"github.com/enfein/mieru/v3/apis/constant"
	"github.com/enfein/mieru/v3/apis/model"
	"github.com/enfein/mieru/v3/apis/server"
	"github.com/enfein/mieru/v3/pkg/appctl/appctlpb"
	"google.golang.org/protobuf/proto"
)

type config struct {
	Listen       string     `json:"listen"`
	Port         int        `json:"port"`
	StatsAddress string     `json:"statsAddress"`
	StatsSecret  string     `json:"statsSecret"`
	MTU          int        `json:"mtu"`
	Users        []userSpec `json:"users"`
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
		return config{}, errors.New("invalid mieru port")
	}
	if _, err := netip.ParseAddr(cfg.Listen); err != nil {
		return config{}, fmt.Errorf("invalid listen IP: %w", err)
	}
	if _, err := netip.ParseAddrPort(cfg.StatsAddress); err != nil {
		return config{}, fmt.Errorf("invalid statsAddress: %w", err)
	}
	if len(cfg.Users) == 0 {
		return config{}, errors.New("mieru users list must not be empty")
	}
	if cfg.MTU <= 0 {
		cfg.MTU = 1400
	}
	return cfg, nil
}

func buildMieruServerConfig(cfg config) *server.ServerConfig {
	pbUsers := make([]*appctlpb.User, 0, len(cfg.Users))
	for _, u := range cfg.Users {
		pbUsers = append(pbUsers, &appctlpb.User{
			Name:     proto.String(u.Username),
			Password: proto.String(u.Password),
		})
	}
	tcpProto := appctlpb.TransportProtocol_TCP
	udpProto := appctlpb.TransportProtocol_UDP
	listenIP := cfg.Listen
	if listenIP == "0.0.0.0" || listenIP == "::" {
		listenIP = ""
	}
	return &server.ServerConfig{
		Config: &appctlpb.ServerConfig{
			PortBindings: []*appctlpb.PortBinding{
				{Port: proto.Int32(int32(cfg.Port)), Protocol: &tcpProto},
				{Port: proto.Int32(int32(cfg.Port)), Protocol: &udpProto},
			},
			Users:           pbUsers,
			Mtu:             proto.Int32(int32(cfg.MTU)),
			ListenIPAddress: proto.String(listenIP),
		},
	}
}

func handleSession(ctx context.Context, conn net.Conn, req *model.Request, userToDevice map[string]string, hub *statsHub) {
	defer conn.Close()
	uCtx, ok := conn.(apicommon.UserContext)
	if !ok {
		return
	}
	deviceID := userToDevice[uCtx.UserName()]
	if deviceID == "" {
		reply := &model.Response{Reply: constant.Socks5ReplyNotAllowedByRuleSet}
		_ = reply.WriteToSocks5(conn)
		return
	}

	switch req.Command {
	case constant.Socks5ConnectCmd:
		host := req.DstAddr.FQDN
		if host == "" && len(req.DstAddr.IP) > 0 {
			host = req.DstAddr.IP.String()
		}
		target, err := resolvePublicAddr(ctx, host, uint16(req.DstAddr.Port))
		if err != nil {
			reply := &model.Response{Reply: constant.Socks5ReplyNotAllowedByRuleSet}
			_ = reply.WriteToSocks5(conn)
			return
		}
		dialCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
		remote, err := (&net.Dialer{Timeout: 10 * time.Second}).DialContext(dialCtx, "tcp", target.String())
		cancel()
		if err != nil {
			reply := &model.Response{Reply: constant.Socks5ReplyHostUnreachable}
			_ = reply.WriteToSocks5(conn)
			return
		}
		defer remote.Close()
		reply := &model.Response{
			Reply: constant.Socks5ReplySuccess,
			BindAddr: model.AddrSpec{
				IP:   net.IPv4zero,
				Port: 0,
			},
		}
		if err := reply.WriteToSocks5(conn); err != nil {
			return
		}
		hub.recordDestination(deviceID, net.JoinHostPort(host, strconv.Itoa(req.DstAddr.Port)))

		var wg sync.WaitGroup
		wg.Add(2)
		go func() {
			defer wg.Done()
			copyCounted(remote, conn, func(n int64) { hub.addBytes(deviceID, n, 0) })
			if tc, ok := remote.(*net.TCPConn); ok {
				_ = tc.CloseWrite()
			}
		}()
		go func() {
			defer wg.Done()
			copyCounted(conn, remote, func(n int64) { hub.addBytes(deviceID, 0, n) })
		}()
		wg.Wait()

	case constant.Socks5UDPAssociateCmd:
		udpConn, err := net.ListenPacket("udp", "")
		if err != nil {
			reply := &model.Response{Reply: constant.Socks5ReplyServerFailure}
			_ = reply.WriteToSocks5(conn)
			return
		}
		defer udpConn.Close()
		reply := &model.Response{
			Reply: constant.Socks5ReplySuccess,
			BindAddr: model.AddrSpec{
				IP:   net.IPv4zero,
				Port: 0,
			},
		}
		if err := reply.WriteToSocks5(conn); err != nil {
			return
		}
		pktTunnel := apicommon.NewPacketOverStreamTunnel(conn)
		done := make(chan struct{})
		go func() {
			defer close(done)
			buf := make([]byte, 65535)
			for {
				_ = udpConn.SetReadDeadline(time.Now().Add(2 * time.Minute))
				n, from, err := udpConn.ReadFrom(buf)
				if err != nil {
					return
				}
				udpAddr, ok := from.(*net.UDPAddr)
				if !ok {
					continue
				}
				dst := model.NetAddrSpec{
					AddrSpec: model.AddrSpec{IP: udpAddr.IP, Port: udpAddr.Port},
					Net:      "udp",
				}
				if _, err := pktTunnel.WriteTo(buf[:n], dst); err != nil {
					return
				}
				hub.addBytes(deviceID, 0, int64(n))
			}
		}()

		readBuf := make([]byte, 65535)
		for {
			n, addr, err := pktTunnel.ReadFrom(readBuf)
			if err != nil {
				break
			}
			var spec model.AddrSpec
			switch a := addr.(type) {
			case model.NetAddrSpec:
				spec = a.AddrSpec
			case *model.NetAddrSpec:
				spec = a.AddrSpec
			default:
				host, portStr, splitErr := net.SplitHostPort(addr.String())
				if splitErr != nil {
					continue
				}
				p, _ := strconv.Atoi(portStr)
				spec = model.AddrSpec{FQDN: host, Port: p}
			}
			host := spec.FQDN
			if host == "" && len(spec.IP) > 0 {
				host = spec.IP.String()
			}
			target, resolveErr := resolvePublicAddr(ctx, host, uint16(spec.Port))
			if resolveErr != nil {
				continue
			}
			hub.recordDestination(deviceID, net.JoinHostPort(host, strconv.Itoa(spec.Port)))
			written, wErr := udpConn.WriteTo(readBuf[:n], net.UDPAddrFromAddrPort(target))
			if wErr != nil {
				break
			}
			hub.addBytes(deviceID, int64(written), 0)
		}
		_ = udpConn.Close()
		<-done

	default:
		reply := &model.Response{Reply: constant.Socks5ReplyCommandNotSupported}
		_ = reply.WriteToSocks5(conn)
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
		log.Fatal("usage: sing-box-panel-mieru <check|run> -c <config.json>")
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
	srv := server.NewServer()
	if err := srv.Store(buildMieruServerConfig(cfg)); err != nil {
		log.Fatalf("invalid mieru server config: %v", err)
	}
	if mode == "check" {
		return
	}
	if mode != "run" {
		log.Fatalf("unsupported mode %q", mode)
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	userToDevice := make(map[string]string, len(cfg.Users))
	for _, u := range cfg.Users {
		if u.DeviceID != "" {
			userToDevice[u.Username] = u.DeviceID
		}
	}
	hub := newStatsHub("mieru", cfg.StatsSecret)
	if err := srv.Start(); err != nil {
		log.Fatalf("mieru start failed: %v", err)
	}
	defer srv.Stop()

	httpSrv, _, err := hub.startServer(cfg.StatsAddress)
	if err != nil {
		log.Fatalf("mieru stats server failed: %v", err)
	}
	defer func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		_ = httpSrv.Shutdown(shutdownCtx)
	}()

	go func() {
		<-ctx.Done()
		_ = srv.Stop()
	}()

	for {
		conn, req, err := srv.Accept()
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			continue
		}
		go handleSession(ctx, conn, req, userToDevice, hub)
	}
}
