package main

import (
	"bufio"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"testing"
	"time"

	"github.com/daeuniverse/outbound/protocol"
	"github.com/daeuniverse/outbound/protocol/juicity"
	"github.com/daeuniverse/outbound/protocol/trojanc"
	"github.com/daeuniverse/outbound/protocol/tuic"
	"github.com/daeuniverse/quic-go"
	"github.com/google/uuid"
)

func TestJuicityRealE2EAndPerDeviceAccounting(t *testing.T) {
	dir := t.TempDir()
	certPath, keyPath, certPEM := writeTestCert(t, dir, "juicity-test.invalid")

	udpLn, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := udpLn.LocalAddr().(*net.UDPAddr).Port
	udpLn.Close()

	tcpLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	statsAddr := tcpLn.Addr().String()
	tcpLn.Close()

	dev1ID := "device-juicity-1"
	dev1UUID := uuid.MustParse("840b0ebd-4ea7-4e1e-90d3-b40e45510fb2")
	dev1Pass := "juicity-secret-pass-1"

	cfg := config{
		Listen:            "127.0.0.1",
		Port:              port,
		StatsAddress:      statsAddr,
		StatsSecret:       "test-stats-secret",
		TLSName:           "juicity-test.invalid",
		CertificatePath:   certPath,
		KeyPath:           keyPath,
		CongestionControl: "bbr",
		Users: []userSpec{
			{DeviceID: dev1ID, UUID: dev1UUID.String(), Password: dev1Pass},
		},
	}

	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()

	hub := newStatsHub("juicity", cfg.StatsSecret)
	srv, err := newJuicityServer(cfg, hub)
	if err != nil {
		t.Fatal(err)
	}
	httpSrv, _, err := hub.startServer(cfg.StatsAddress)
	if err != nil {
		t.Fatal(err)
	}
	defer httpSrv.Close()

	go func() { _ = srv.serve(ctx) }()
	time.Sleep(150 * time.Millisecond)

	pool := x509.NewCertPool()
	pool.AppendCertsFromPEM(certPEM)
	tlsConf := &tls.Config{
		NextProtos: []string{"h3"},
		ServerName: "juicity-test.invalid",
		RootCAs:    pool,
	}

	// 1. Wrong password must be rejected.
	badConn, err := quic.DialAddr(ctx, net.JoinHostPort("127.0.0.1", strconv.Itoa(port)), tlsConf, &quic.Config{})
	if err != nil {
		t.Fatalf("dial juicity (bad auth): %v", err)
	}
	badUni, err := badConn.OpenUniStreamSync(ctx)
	if err != nil {
		t.Fatal(err)
	}
	badToken, _ := tuic.GenToken(badConn.ConnectionState(), dev1UUID, "wrong-password")
	badAuth := tuic.NewAuthenticate(dev1UUID, badToken, juicity.Version0)
	bw := bufio.NewWriter(badUni)
	_ = badAuth.WriteTo(bw)
	_ = bw.Flush()
	_ = badUni.Close()
	select {
	case <-badConn.Context().Done():
	case <-time.After(3 * time.Second):
		t.Fatal("expected Juicity server to close connection on invalid password")
	}

	// 2. Valid device connects over QUIC, authenticates, and fetches https://1.1.1.1/cdn-cgi/trace.
	qConn, err := quic.DialAddr(ctx, net.JoinHostPort("127.0.0.1", strconv.Itoa(port)), tlsConf, &quic.Config{})
	if err != nil {
		t.Fatalf("dial juicity: %v", err)
	}
	defer qConn.CloseWithError(0, "")

	uni, err := qConn.OpenUniStreamSync(ctx)
	if err != nil {
		t.Fatal(err)
	}
	tok, err := tuic.GenToken(qConn.ConnectionState(), dev1UUID, dev1Pass)
	if err != nil {
		t.Fatal(err)
	}
	authMsg := tuic.NewAuthenticate(dev1UUID, tok, juicity.Version0)
	aw := bufio.NewWriter(uni)
	if err := authMsg.WriteTo(aw); err != nil {
		t.Fatal(err)
	}
	if err := aw.Flush(); err != nil {
		t.Fatal(err)
	}

	// 2a. Private IP (127.0.0.1) must be rejected.
	privStream, err := qConn.OpenStreamSync(ctx)
	if err != nil {
		t.Fatal(err)
	}
	privConn := juicity.NewConn(privStream, &trojanc.Metadata{
		Metadata: protocol.Metadata{IsClient: true, Type: protocol.MetadataTypeIPv4, Hostname: "127.0.0.1", Port: 80},
		Network:  "tcp",
	}, nil)
	_, _ = privConn.Write([]byte("GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"))
	_ = privConn.SetReadDeadline(time.Now().Add(2 * time.Second))
	tmp := make([]byte, 64)
	if n, err := privConn.Read(tmp); err == nil && n > 0 {
		t.Fatalf("expected private IP request to be blocked, got %d bytes", n)
	}
	_ = privConn.Close()

	// 2b. Real public HTTPS request to 1.1.1.1:443 via Juicity TCP stream!
	stream, err := qConn.OpenStreamSync(ctx)
	if err != nil {
		t.Fatal(err)
	}
	jConn := juicity.NewConn(stream, &trojanc.Metadata{
		Metadata: protocol.Metadata{IsClient: true, Type: protocol.MetadataTypeIPv4, Hostname: "1.1.1.1", Port: 443},
		Network:  "tcp",
	}, nil)
	defer jConn.Close()

	tlsOverJuicity := tls.Client(streamConnWrapper{jConn}, &tls.Config{ServerName: "1.1.1.1"})
	if err := tlsOverJuicity.HandshakeContext(ctx); err != nil {
		t.Fatalf("TLS over Juicity failed: %v", err)
	}
	if _, err := io.WriteString(tlsOverJuicity, "GET /cdn-cgi/trace HTTP/1.1\r\nHost: 1.1.1.1\r\nConnection: close\r\n\r\n"); err != nil {
		t.Fatal(err)
	}
	resp, err := http.ReadResponse(bufio.NewReader(tlsOverJuicity), nil)
	if err != nil {
		t.Fatalf("HTTP response over Juicity failed: %v", err)
	}
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || len(body) == 0 {
		t.Fatalf("unexpected Juicity HTTP response: status=%d len=%d", resp.StatusCode, len(body))
	}

	// 3. Verify loopback /stats reports exact per-device upload & download > 0!
	req, _ := http.NewRequestWithContext(ctx, http.MethodGet, fmt.Sprintf("http://%s/stats", statsAddr), nil)
	req.Header.Set("Authorization", "Bearer "+cfg.StatsSecret)
	statsResp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer statsResp.Body.Close()
	var statsDoc struct {
		Counters map[string]struct {
			Upload   int64 `json:"upload"`
			Download int64 `json:"download"`
		} `json:"counters"`
	}
	if err := json.NewDecoder(statsResp.Body).Decode(&statsDoc); err != nil {
		t.Fatal(err)
	}
	c := statsDoc.Counters[dev1ID]
	if c.Upload <= 0 || c.Download <= 0 {
		t.Fatalf("Juicity stats did not record both directions for %s: %+v", dev1ID, c)
	}
}

func writeTestCert(t *testing.T, dir, name string) (string, string, []byte) {
	t.Helper()
	priv, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: name},
		DNSNames:     []string{name},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &priv.PublicKey, priv)
	if err != nil {
		t.Fatal(err)
	}
	keyDER, err := x509.MarshalECPrivateKey(priv)
	if err != nil {
		t.Fatal(err)
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER})
	certPath := filepath.Join(dir, "cert.pem")
	keyPath := filepath.Join(dir, "key.pem")
	if err := os.WriteFile(certPath, certPEM, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(keyPath, keyPEM, 0600); err != nil {
		t.Fatal(err)
	}
	return certPath, keyPath, certPEM
}

type streamConnWrapper struct{ *juicity.Conn }

func (streamConnWrapper) LocalAddr() net.Addr  { return &net.TCPAddr{} }
func (streamConnWrapper) RemoteAddr() net.Addr { return &net.TCPAddr{} }
