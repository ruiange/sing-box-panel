package node

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"github.com/ruiange/sing-box-panel/internal/node/v2raywire"
	"google.golang.org/grpc"
)

// AuxiliaryService configures an external or companion protocol daemon managed
// alongside the primary sing-box process.
type AuxiliaryService struct {
	ID            ServiceID
	BinaryPath    string
	ConfigPath    string
	StatsAddress  string
	ReloadCommand []string
}

type auxiliaryRuntime struct {
	cfg        AuxiliaryService
	grpcConn   *grpc.ClientConn
	httpClient *http.Client
	secret     string
	// TrustTunnel doesn't expose process_start_time_seconds on non-Linux hosts;
	// fallbackStartNano tracks the observed start time of the current instance.
	fallbackStartNano atomic.Int64
}

func auxiliaryStatsSecret(realityKey string, id ServiceID) string {
	return base64.RawURLEncoding.EncodeToString(credentialMAC(realityKey, "aux-stats-v1/"+string(id)))
}

func defaultAuxiliaryReloadCommand(id ServiceID) []string {
	return []string{"/usr/bin/systemctl", "restart", "sing-box-panel-" + string(id) + ".service"}
}

func (c *Config) prepareAuxiliary(primaryStatsPort int) error {
	if len(c.Auxiliary) == 0 {
		return nil
	}
	if c.Profiles == nil {
		return errors.New("辅助协议服务只能在多协议模式下启用")
	}
	if c.Profiles.EnabledServices == nil {
		c.Profiles.EnabledServices = make(map[ServiceID]bool, len(c.Auxiliary))
	}
	seenID := make(map[ServiceID]bool, len(c.Auxiliary))
	seenPorts := map[int]bool{c.ListenPort: true, primaryStatsPort: true}
	for _, port := range c.Profiles.singBoxPorts() {
		seenPorts[port] = true
	}

	prepared := make([]AuxiliaryService, 0, len(c.Auxiliary))
	for _, svc := range c.Auxiliary {
		if svc.ID == "" || svc.ID == ServiceSingBox || AuxiliaryStatsOffset(svc.ID) == 0 {
			return fmt.Errorf("未知的辅助协议服务标识: %q", svc.ID)
		}
		if seenID[svc.ID] {
			return fmt.Errorf("重复配置辅助协议服务: %s", svc.ID)
		}
		seenID[svc.ID] = true
		if !filepath.IsAbs(svc.BinaryPath) || !filepath.IsAbs(svc.ConfigPath) {
			return fmt.Errorf("辅助协议服务 %s 的可执行文件和配置路径须使用绝对路径", svc.ID)
		}
		statsAddr, err := netip.ParseAddrPort(svc.StatsAddress)
		if err != nil || !statsAddr.Addr().IsLoopback() || statsAddr.Port() == 0 || statsAddr.Addr().Zone() != "" {
			return fmt.Errorf("辅助协议服务 %s 的统计地址须为本机回环地址与有效端口", svc.ID)
		}
		svc.StatsAddress = statsAddr.String()
		if seenPorts[int(statsAddr.Port())] {
			return fmt.Errorf("辅助协议服务 %s 的统计端口 %d 冲突", svc.ID, statsAddr.Port())
		}
		seenPorts[int(statsAddr.Port())] = true

		if len(svc.ReloadCommand) == 0 {
			svc.ReloadCommand = defaultAuxiliaryReloadCommand(svc.ID)
		}
		if !filepath.IsAbs(svc.ReloadCommand[0]) {
			return fmt.Errorf("辅助协议服务 %s 的重载命令须使用绝对路径", svc.ID)
		}
		svc.ReloadCommand = slices.Clone(svc.ReloadCommand)
		c.Profiles.EnabledServices[svc.ID] = true
		prepared = append(prepared, svc)
	}
	c.Auxiliary = prepared
	return nil
}

func (n *Node) initAuxiliary() error {
	if len(n.cfg.Auxiliary) == 0 {
		return nil
	}
	runtimes := make([]*auxiliaryRuntime, 0, len(n.cfg.Auxiliary))
	for _, svc := range n.cfg.Auxiliary {
		rt := &auxiliaryRuntime{
			cfg:    svc,
			secret: auxiliaryStatsSecret(n.cfg.RealityPrivateKey, svc.ID),
			httpClient: &http.Client{
				Transport: &http.Transport{
					Proxy: nil,
					DialContext: (&net.Dialer{
						Timeout: 2 * time.Second,
					}).DialContext,
				},
			},
		}
		if svc.ID == ServiceXray {
			conn, err := newStatsConnection(svc.StatsAddress)
			if err != nil {
				for _, prev := range runtimes {
					prev.close()
				}
				return err
			}
			rt.grpcConn = conn
		}
		runtimes = append(runtimes, rt)
	}
	n.aux = runtimes
	return nil
}

func (r *auxiliaryRuntime) close() error {
	if r.grpcConn != nil {
		return r.grpcConn.Close()
	}
	return nil
}

// renderedFiles maps relative or single-file keys to rendered file contents.
// Single-file services use key ""; directory-based services (TrustTunnel) use file basenames.
type renderedBundle struct {
	isDir bool
	files map[string][]byte
}

func renderAuxiliaryBundle(c Config, svc AuxiliaryService, devices []Device) (renderedBundle, error) {
	devices = slices.Clone(devices)
	slices.SortFunc(devices, func(a, b Device) int { return strings.Compare(a.ID, b.ID) })
	p := *c.Profiles
	secret := auxiliaryStatsSecret(c.RealityPrivateKey, svc.ID)
	const unused = "panel-no-active-device"

	switch svc.ID {
	case ServiceXray:
		clients := make([]map[string]any, 0, len(devices))
		for _, dev := range devices {
			creds := dev.Credentials()
			clients = append(clients, map[string]any{
				"id":    creds.UUID,
				"email": creds.Username,
			})
		}
		doc := map[string]any{
			"log":   map[string]any{"loglevel": "warning"},
			"stats": map[string]any{},
			"api": map[string]any{
				"tag":      "api",
				"listen":   svc.StatsAddress,
				"services": []string{"StatsService"},
			},
			"policy": map[string]any{
				"levels": map[string]any{
					"0": map[string]any{
						"statsUserUplink":   true,
						"statsUserDownlink": true,
					},
				},
			},
			"inbounds": []map[string]any{{
				"tag":      "panel-vless-xhttp",
				"listen":   c.Listen,
				"port":     p.VLESSXHTTP,
				"protocol": "vless",
				"settings": map[string]any{
					"clients":    clients,
					"decryption": "none",
				},
				"streamSettings": map[string]any{
					"network": "xhttp",
					"xhttpSettings": map[string]any{
						"path": p.XHTTPPath,
						"host": p.TLSName,
						"mode": "auto",
					},
					"security": "tls",
					"tlsSettings": map[string]any{
						"serverName": p.TLSName,
						"certificates": []map[string]any{{
							"certificateFile": p.TLSCertificatePath,
							"keyFile":         p.TLSKeyPath,
						}},
					},
				},
			}},
			"outbounds": []map[string]any{
				{"tag": "direct", "protocol": "freedom"},
				{"tag": "block", "protocol": "blackhole"},
			},
			"routing": map[string]any{
				"domainStrategy": "IPIfNonMatch",
				"rules": []map[string]any{{
					"type": "field",
					"ip": []string{
						"127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16",
						"100.64.0.0/10", "169.254.0.0/16", "0.0.0.0/8",
						"::1/128", "fc00::/7", "fe80::/10",
					},
					"outboundTag": "block",
				}},
			},
		}
		raw, err := json.MarshalIndent(doc, "", "  ")
		if err != nil {
			return renderedBundle{}, err
		}
		return renderedBundle{files: map[string][]byte{"": append(raw, '\n')}}, nil

	case ServiceOpenVPN:
		users := make([]map[string]string, 0, max(1, len(devices)))
		for _, dev := range devices {
			creds := dev.Credentials()
			users = append(users, map[string]string{
				"deviceId": dev.ID,
				"username": creds.Username,
				"password": creds.OpenVPN,
			})
		}
		if len(users) == 0 {
			users = append(users, map[string]string{
				"deviceId": "",
				"username": unused,
				"password": base64.RawURLEncoding.EncodeToString(credentialMAC(c.RealityPrivateKey, "empty-openvpn")),
			})
		}
		doc := map[string]any{
			"listen":          c.Listen,
			"port":            p.OpenVPN,
			"statsAddress":    svc.StatsAddress,
			"statsSecret":     secret,
			"caCertPath":      p.OpenVPNCACertPath,
			"serverCertPath":  p.OpenVPNServerCertPath,
			"serverKeyPath":   p.OpenVPNServerKeyPath,
			"tlsCryptKeyPath": p.OpenVPNTLSCryptKeyPath,
			"udpSubnetV4":     "10.67.0.1/16",
			"udpSubnetV6":     "fd67:7164:6400::1/64",
			"tcpSubnetV4":     "10.68.0.1/16",
			"tcpSubnetV6":     "fd68:7164:6400::1/64",
			"users":           users,
		}
		raw, err := json.MarshalIndent(doc, "", "  ")
		if err != nil {
			return renderedBundle{}, err
		}
		return renderedBundle{files: map[string][]byte{"": append(raw, '\n')}}, nil

	case ServiceMieru:
		users := make([]map[string]string, 0, max(1, len(devices)))
		for _, dev := range devices {
			creds := dev.Credentials()
			users = append(users, map[string]string{
				"deviceId": dev.ID,
				"username": creds.Username,
				"password": creds.Mieru,
			})
		}
		if len(users) == 0 {
			users = append(users, map[string]string{
				"deviceId": "",
				"username": unused,
				"password": base64.RawURLEncoding.EncodeToString(credentialMAC(c.RealityPrivateKey, "empty-mieru")),
			})
		}
		doc := map[string]any{
			"listen":       c.Listen,
			"port":         p.Mieru,
			"statsAddress": svc.StatsAddress,
			"statsSecret":  secret,
			"mtu":          1400,
			"users":        users,
		}
		raw, err := json.MarshalIndent(doc, "", "  ")
		if err != nil {
			return renderedBundle{}, err
		}
		return renderedBundle{files: map[string][]byte{"": append(raw, '\n')}}, nil

	case ServiceJuicity:
		users := make([]map[string]string, 0, max(1, len(devices)))
		for _, dev := range devices {
			creds := dev.Credentials()
			users = append(users, map[string]string{
				"deviceId": dev.ID,
				"uuid":     creds.UUID,
				"password": creds.Juicity,
			})
		}
		if len(users) == 0 {
			users = append(users, map[string]string{
				"deviceId": "",
				"uuid":     "00000000-0000-4000-8000-000000000000",
				"password": base64.RawURLEncoding.EncodeToString(credentialMAC(c.RealityPrivateKey, "empty-juicity")),
			})
		}
		doc := map[string]any{
			"listen":            c.Listen,
			"port":              p.Juicity,
			"statsAddress":      svc.StatsAddress,
			"statsSecret":       secret,
			"tlsName":           p.TLSName,
			"certificatePath":   p.TLSCertificatePath,
			"keyPath":           p.TLSKeyPath,
			"congestionControl": "bbr",
			"users":             users,
		}
		raw, err := json.MarshalIndent(doc, "", "  ")
		if err != nil {
			return renderedBundle{}, err
		}
		return renderedBundle{files: map[string][]byte{"": append(raw, '\n')}}, nil

	case ServiceTrustTunnel:
		dir := svc.ConfigPath
		listenAddr := net.JoinHostPort(c.Listen, strconv.Itoa(p.TrustTunnel))
		vpnTOML := fmt.Sprintf(`listen_address = %q
credentials_file = %q
rules_file = %q
allow_private_network_connections = false

[listen_protocols.http1]
upload_buffer_size = 32768

[listen_protocols.http2]
initial_connection_window_size = 8388608
initial_stream_window_size = 131072
max_concurrent_streams_num = 1000
max_frame_size = 131072
header_table_size = 65536

[listen_protocols.quic]
recv_udp_payload_size = 1350
send_udp_payload_size = 1350
initial_max_data = 104857600
initial_max_stream_data_bidi_local = 1048576
initial_max_stream_data_bidi_remote = 1048576
initial_max_stream_data_uni = 1048576
initial_max_streams_bidi = 4096
initial_max_streams_uni = 4096
max_connection_window = 25165824
max_stream_window = 16777216
disable_active_migration = true
enable_early_data = true
message_queue_capacity = 4096

[metrics]
address = %q
request_timeout_secs = 5
per_client_metrics = true
`, listenAddr, filepath.Join(dir, "credentials.toml"), filepath.Join(dir, "rules.toml"), svc.StatsAddress)

		hostsTOML := fmt.Sprintf(`[[main_hosts]]
hostname = %q
cert_chain_path = %q
private_key_path = %q
`, p.TLSName, p.TLSCertificatePath, p.TLSKeyPath)

		var credBuf strings.Builder
		for _, dev := range devices {
			creds := dev.Credentials()
			fmt.Fprintf(&credBuf, "[[client]]\nusername = %q\npassword = %q\n\n", creds.Username, creds.TrustTunnel)
		}
		if len(devices) == 0 {
			emptyPass := base64.RawURLEncoding.EncodeToString(credentialMAC(c.RealityPrivateKey, "empty-trusttunnel"))
			fmt.Fprintf(&credBuf, "[[client]]\nusername = %q\npassword = %q\n", unused, emptyPass)
		}
		rulesTOML := "# managed by sing-box-panel\n"
		return renderedBundle{
			isDir: true,
			files: map[string][]byte{
				"vpn.toml":         []byte(vpnTOML),
				"hosts.toml":       []byte(hostsTOML),
				"credentials.toml": []byte(credBuf.String()),
				"rules.toml":       []byte(rulesTOML),
			},
		}, nil

	case ServiceMASQUE:
		users := make([]map[string]string, 0, max(1, len(devices)))
		for _, dev := range devices {
			creds := dev.Credentials()
			users = append(users, map[string]string{
				"deviceId": dev.ID,
				"username": creds.Username,
				"password": creds.MASQUE,
				"ipv4":     creds.MASQUEIPv4,
				"ipv6":     creds.MASQUEIPv6,
			})
		}
		if len(users) == 0 {
			users = append(users, map[string]string{
				"deviceId": "",
				"username": unused,
				"password": base64.RawURLEncoding.EncodeToString(credentialMAC(c.RealityPrivateKey, "empty-masque")),
				"ipv4":     "10.69.255.254",
				"ipv6":     "fd69:7164:6400::fffe",
			})
		}
		doc := map[string]any{
			"listen":          c.Listen,
			"port":            p.MASQUE,
			"statsAddress":    svc.StatsAddress,
			"statsSecret":     secret,
			"tlsName":         p.TLSName,
			"certificatePath": p.TLSCertificatePath,
			"keyPath":         p.TLSKeyPath,
			"mtu":             1350,
			"serverIPv4":      "10.69.0.1/16",
			"serverIPv6":      "fd69:7164:6400::1/64",
			"users":           users,
		}
		raw, err := json.MarshalIndent(doc, "", "  ")
		if err != nil {
			return renderedBundle{}, err
		}
		return renderedBundle{files: map[string][]byte{"": append(raw, '\n')}}, nil

	default:
		return renderedBundle{}, fmt.Errorf("不支持的辅助协议服务: %s", svc.ID)
	}
}

func (r *auxiliaryRuntime) validateBundle(ctx context.Context, bundle renderedBundle) error {
	switch r.cfg.ID {
	case ServiceXray:
		tempPath, err := prepareFile(r.cfg.ConfigPath, bundle.files[""], 0600)
		if err != nil {
			return err
		}
		defer os.Remove(tempPath)
		if err := runCommand(ctx, r.cfg.BinaryPath, "run", "-test", "-c", tempPath); err != nil {
			return fmt.Errorf("xray 配置校验失败: %w", err)
		}
		return nil
	case ServiceOpenVPN, ServiceMieru, ServiceJuicity, ServiceMASQUE:
		tempPath, err := prepareFile(r.cfg.ConfigPath, bundle.files[""], 0600)
		if err != nil {
			return err
		}
		defer os.Remove(tempPath)
		if err := runCommand(ctx, r.cfg.BinaryPath, "check", "-c", tempPath); err != nil {
			return fmt.Errorf("%s 配置校验失败: %w", r.cfg.ID, err)
		}
		return nil
	case ServiceTrustTunnel:
		info, err := os.Stat(r.cfg.BinaryPath)
		if err != nil || info.IsDir() {
			return fmt.Errorf("trusttunnel 可执行文件不可用")
		}
		for _, required := range []string{"vpn.toml", "hosts.toml", "credentials.toml", "rules.toml"} {
			if len(bundle.files[required]) == 0 {
				return fmt.Errorf("trusttunnel 缺少配置文件 %s", required)
			}
		}
		return nil
	default:
		return fmt.Errorf("不支持校验服务 %s", r.cfg.ID)
	}
}

type savedBundle struct {
	isDir bool
	files map[string]savedFile
}

type savedFile struct {
	data []byte
	mode fs.FileMode
}

func readBundle(path string, bundle renderedBundle) (savedBundle, bool, error) {
	saved := savedBundle{isDir: bundle.isDir, files: make(map[string]savedFile, len(bundle.files))}
	equal := true
	if !bundle.isDir {
		data, mode, err := readConfig(path)
		if err != nil {
			return savedBundle{}, false, err
		}
		saved.files[""] = savedFile{data: data, mode: mode}
		equal = bytes.Equal(data, bundle.files[""])
		return saved, equal, nil
	}
	for name, want := range bundle.files {
		full := filepath.Join(path, name)
		data, mode, err := readConfig(full)
		if err != nil {
			return savedBundle{}, false, err
		}
		saved.files[name] = savedFile{data: data, mode: mode}
		if !bytes.Equal(data, want) {
			equal = false
		}
	}
	return saved, equal, nil
}

func writeBundle(path string, bundle renderedBundle) error {
	if !bundle.isDir {
		tempPath, err := prepareFile(path, bundle.files[""], 0600)
		if err != nil {
			return err
		}
		defer os.Remove(tempPath)
		if err := os.Rename(tempPath, path); err != nil {
			return err
		}
		return syncContainingDir(path)
	}
	if err := os.MkdirAll(path, 0700); err != nil {
		return err
	}
	for name, content := range bundle.files {
		target := filepath.Join(path, name)
		tempPath, err := prepareFile(target, content, 0600)
		if err != nil {
			return err
		}
		if err := os.Rename(tempPath, target); err != nil {
			_ = os.Remove(tempPath)
			return err
		}
	}
	return syncContainingDir(filepath.Join(path, "vpn.toml"))
}

func restoreBundle(path string, saved savedBundle) error {
	var errs error
	if !saved.isDir {
		f := saved.files[""]
		return restoreFile(path, f.data, f.mode)
	}
	for name, f := range saved.files {
		errs = errors.Join(errs, restoreFile(filepath.Join(path, name), f.data, f.mode))
	}
	return errs
}

func (r *auxiliaryRuntime) probe(ctx context.Context) (startWindow, error) {
	ctx, cancel := context.WithTimeout(ctx, probeTimeout)
	defer cancel()
	switch r.cfg.ID {
	case ServiceXray:
		return getGRPCStartWindow(ctx, r.grpcConn, "xray")
	case ServiceOpenVPN, ServiceMieru, ServiceJuicity, ServiceMASQUE:
		return r.probeLoopbackHTTP(ctx)
	case ServiceTrustTunnel:
		w, _, err := r.probeTrustTunnel(ctx)
		return w, err
	default:
		return startWindow{}, fmt.Errorf("未知服务 %s", r.cfg.ID)
	}
}

func (r *auxiliaryRuntime) reload(ctx context.Context, previousLatest time.Time) error {
	beforeReload := time.Now()
	cmd := r.cfg.ReloadCommand
	if err := runCommand(ctx, cmd[0], cmd[1:]...); err != nil {
		return err
	}
	healthCtx, cancel := context.WithTimeout(ctx, healthTimeout)
	defer cancel()
	for {
		if r.cfg.ID == ServiceTrustTunnel {
			current, hasStart, err := r.probeTrustTunnel(healthCtx)
			if err == nil {
				if !hasStart {
					next := time.Now().UTC()
					if !next.After(previousLatest) {
						next = previousLatest.Add(time.Millisecond)
					}
					if next.Before(beforeReload) {
						next = beforeReload
					}
					r.fallbackStartNano.Store(next.UnixNano())
					return nil
				}
				if previousLatest.IsZero() || current.earliest.After(previousLatest) || !current.latest.Before(beforeReload) {
					return nil
				}
			}
		} else {
			current, err := r.probe(healthCtx)
			if err == nil && current.earliest.After(previousLatest) && !current.latest.Before(beforeReload) {
				return nil
			}
		}
		if err := waitUntil(healthCtx, time.Now().Add(200*time.Millisecond)); err != nil {
			return fmt.Errorf("辅助服务 %s 未就绪: %w", r.cfg.ID, err)
		}
	}
}

func (r *auxiliaryRuntime) collect(ctx context.Context) (ServiceSnapshot, error) {
	ctx, cancel := context.WithTimeout(ctx, sampleTimeout)
	defer cancel()
	switch r.cfg.ID {
	case ServiceXray:
		return collectGRPCService(ctx, r.grpcConn, ServiceXray, []string{"user>>>" + counterUserPrefix})
	case ServiceOpenVPN, ServiceMieru, ServiceJuicity, ServiceMASQUE:
		return r.collectLoopbackHTTP(ctx)
	case ServiceTrustTunnel:
		return r.collectTrustTunnel(ctx)
	default:
		return ServiceSnapshot{}, fmt.Errorf("不支持采集服务 %s", r.cfg.ID)
	}
}

func getGRPCStartWindow(ctx context.Context, conn *grpc.ClientConn, label string) (startWindow, error) {
	requestedAt := time.Now()
	var response v2raywire.SysStatsResponse
	if err := conn.Invoke(ctx, statsService+"GetSysStats", &v2raywire.SysStatsRequest{}, &response); err != nil {
		return startWindow{}, fmt.Errorf("读取 %s 统计服务运行时间: %w", label, err)
	}
	receivedAt := time.Now()
	uptime := time.Duration(response.GetUptime()) * time.Second
	return startWindow{
		earliest: requestedAt.Add(-uptime - time.Second),
		latest:   receivedAt.Add(-uptime),
	}, nil
}

func collectGRPCService(ctx context.Context, conn *grpc.ClientConn, id ServiceID, patterns []string) (ServiceSnapshot, error) {
	before, err := getGRPCStartWindow(ctx, conn, string(id))
	if err != nil {
		return ServiceSnapshot{}, err
	}
	requestedAt := time.Now()
	var response v2raywire.QueryStatsResponse
	request := &v2raywire.QueryStatsRequest{Patterns: patterns}
	if err := conn.Invoke(ctx, statsService+"QueryStats", request, &response); err != nil {
		return ServiceSnapshot{}, fmt.Errorf("读取 %s 流量计数: %w", id, err)
	}
	readAt := requestedAt.Add(time.Since(requestedAt) / 2)
	after, err := getGRPCStartWindow(ctx, conn, string(id))
	if err != nil {
		return ServiceSnapshot{}, err
	}
	earliest := maxTime(before.earliest, after.earliest)
	latest := minTime(before.latest, after.latest)
	if latest.Before(earliest) {
		return ServiceSnapshot{}, fmt.Errorf("流量采集期间 %s 统计服务已重建", id)
	}
	counters, err := parseCounters(response.GetStat())
	if err != nil {
		return ServiceSnapshot{}, err
	}
	return ServiceSnapshot{
		ServiceID: id,
		StartedAt: earliest.Add(latest.Sub(earliest) / 2),
		ReadAt:    readAt,
		Counters:  counters,
	}, nil
}

type loopbackHealthPayload struct {
	StartedAt time.Time `json:"startedAt"`
	Status    string    `json:"status"`
}

type loopbackStatsPayload struct {
	StartedAt time.Time           `json:"startedAt"`
	ReadAt    time.Time           `json:"readAt"`
	Counters  map[string]Counters `json:"counters"`
}

type loopbackDestinationsPayload struct {
	Seq    uint64               `json:"seq"`
	Events []ObservedConnection `json:"events"`
}

func (r *auxiliaryRuntime) doLoopbackGET(ctx context.Context, path string, dst any) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "http://"+r.cfg.StatsAddress+path, nil)
	if err != nil {
		return err
	}
	if r.secret != "" && r.cfg.ID != ServiceTrustTunnel {
		req.Header.Set("Authorization", "Bearer "+r.secret)
	}
	resp, err := r.httpClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("服务 %s 统计接口 %s 返回 HTTP %d", r.cfg.ID, path, resp.StatusCode)
	}
	if dst == nil {
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		return nil
	}
	return json.NewDecoder(io.LimitReader(resp.Body, 4<<20)).Decode(dst)
}

func (r *auxiliaryRuntime) probeLoopbackHTTP(ctx context.Context) (startWindow, error) {
	var payload loopbackHealthPayload
	if err := r.doLoopbackGET(ctx, "/health", &payload); err != nil {
		return startWindow{}, err
	}
	if payload.StartedAt.IsZero() {
		return startWindow{}, fmt.Errorf("服务 %s 健康检查缺少启动时间", r.cfg.ID)
	}
	return startWindow{earliest: payload.StartedAt, latest: payload.StartedAt}, nil
}

func (r *auxiliaryRuntime) collectLoopbackHTTP(ctx context.Context) (ServiceSnapshot, error) {
	var payload loopbackStatsPayload
	if err := r.doLoopbackGET(ctx, "/stats", &payload); err != nil {
		return ServiceSnapshot{}, err
	}
	if payload.StartedAt.IsZero() {
		return ServiceSnapshot{}, fmt.Errorf("服务 %s 统计响应缺少启动时间", r.cfg.ID)
	}
	readAt := payload.ReadAt
	if readAt.IsZero() {
		readAt = time.Now().UTC()
	}
	counters := make(map[string]Counters, len(payload.Counters))
	for id, c := range payload.Counters {
		if !deviceIDPattern.MatchString(id) || c.Upload < 0 || c.Download < 0 {
			continue
		}
		counters[id] = c
	}
	return ServiceSnapshot{
		ServiceID: r.cfg.ID,
		StartedAt: payload.StartedAt,
		ReadAt:    readAt,
		Counters:  counters,
	}, nil
}

func (r *auxiliaryRuntime) pollLoopbackDestinations(ctx context.Context, since uint64) (uint64, []ObservedConnection, error) {
	var payload loopbackDestinationsPayload
	if err := r.doLoopbackGET(ctx, fmt.Sprintf("/destinations?since=%d", since), &payload); err != nil {
		return since, nil, err
	}
	valid := make([]ObservedConnection, 0, len(payload.Events))
	for _, ev := range payload.Events {
		if !deviceIDPattern.MatchString(ev.DeviceID) || ev.ConnectionID == "" || ev.Address == "" || ev.SeenAt.IsZero() {
			continue
		}
		valid = append(valid, ev)
	}
	return payload.Seq, valid, nil
}

func (r *auxiliaryRuntime) probeTrustTunnel(ctx context.Context) (startWindow, bool, error) {
	if err := r.doLoopbackGET(ctx, "/health-check", nil); err != nil {
		return startWindow{}, false, err
	}
	if start, ok := r.readTrustTunnelStartTime(ctx); ok {
		latest := start
		if start.Nanosecond() == 0 {
			latest = start.Add(time.Second)
		}
		return startWindow{earliest: start, latest: latest}, true, nil
	}
	ns := r.fallbackStartNano.Load()
	if ns == 0 {
		ns = time.Now().UTC().UnixNano()
		if !r.fallbackStartNano.CompareAndSwap(0, ns) {
			ns = r.fallbackStartNano.Load()
		}
	}
	ts := time.Unix(0, ns).UTC()
	return startWindow{earliest: ts, latest: ts}, false, nil
}

func (r *auxiliaryRuntime) readTrustTunnelStartTime(ctx context.Context) (time.Time, bool) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "http://"+r.cfg.StatsAddress+"/metrics", nil)
	if err != nil {
		return time.Time{}, false
	}
	resp, err := r.httpClient.Do(req)
	if err != nil {
		return time.Time{}, false
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return time.Time{}, false
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 2<<20))
	if err != nil {
		return time.Time{}, false
	}
	for _, line := range strings.Split(string(raw), "\n") {
		if strings.HasPrefix(line, "process_start_time_seconds ") {
			fields := strings.Fields(line)
			if len(fields) >= 2 {
				if sec, err := strconv.ParseFloat(fields[1], 64); err == nil && sec > 0 {
					ns := int64(sec * float64(time.Second))
					return time.Unix(0, ns).UTC(), true
				}
			}
		}
	}
	return time.Time{}, false
}

func (r *auxiliaryRuntime) collectTrustTunnel(ctx context.Context) (ServiceSnapshot, error) {
	window, _, err := r.probeTrustTunnel(ctx)
	if err != nil {
		return ServiceSnapshot{}, err
	}
	requestedAt := time.Now()
	var clients []struct {
		Username string `json:"username"`
		Inbound  int64  `json:"inbound"`
		Outbound int64  `json:"outbound"`
	}
	if err := r.doLoopbackGET(ctx, "/clients", &clients); err != nil {
		return ServiceSnapshot{}, err
	}
	readAt := requestedAt.Add(time.Since(requestedAt) / 2)
	counters := make(map[string]Counters)
	for _, client := range clients {
		id, ok := strings.CutPrefix(client.Username, counterUserPrefix)
		if !ok || !deviceIDPattern.MatchString(id) || client.Inbound < 0 || client.Outbound < 0 {
			continue
		}
		counters[id] = Counters{
			Upload:   client.Inbound,
			Download: client.Outbound,
		}
	}
	return ServiceSnapshot{
		ServiceID: ServiceTrustTunnel,
		StartedAt: window.earliest,
		ReadAt:    readAt,
		Counters:  counters,
	}, nil
}
