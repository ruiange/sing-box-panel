package panel

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"fmt"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"strings"
	"time"
)

type openVPNPKI struct {
	CACertPath     string
	CACertPEM      string
	ServerCertPath string
	ServerKeyPath  string
	TLSCryptPath   string
	TLSCryptKey    string
}

// ensureOpenVPNPKI creates or validates a dedicated OpenVPN CA, server leaf
// certificate (with ServerAuth EKU), and 2048-bit tls-crypt static key under
// <certDir>/openvpn without modifying the primary node TLS certificate/pin.
func ensureOpenVPNPKI(certDir, serverName, host string) (openVPNPKI, error) {
	dir := filepath.Join(certDir, "openvpn")
	if err := os.MkdirAll(dir, 0700); err != nil {
		return openVPNPKI{}, err
	}
	info, err := os.Lstat(dir)
	if err != nil {
		return openVPNPKI{}, err
	}
	if !info.IsDir() || info.Mode().Perm() != 0700 {
		return openVPNPKI{}, fmt.Errorf("OpenVPN 证书目录须为权限 0700 的目录")
	}

	caKeyPath := filepath.Join(dir, "ca-key.pem")
	caCertPath := filepath.Join(dir, "ca.pem")
	srvKeyPath := filepath.Join(dir, "server-key.pem")
	srvCertPath := filepath.Join(dir, "server.pem")
	tlsCryptPath := filepath.Join(dir, "tls-crypt.key")

	caKeyPEM, err := readTLSFile(caKeyPath)
	if errors.Is(err, os.ErrNotExist) {
		caKeyPEM, err = generateECPrivateKeyPEM()
		if err == nil {
			err = writePrivateFile(caKeyPath, caKeyPEM)
		}
	}
	if err != nil {
		return openVPNPKI{}, err
	}
	caPriv, err := parseECPrivateKeyPEM(caKeyPEM)
	if err != nil {
		return openVPNPKI{}, err
	}

	caCertPEM, err := readTLSFile(caCertPath)
	if errors.Is(err, os.ErrNotExist) {
		caCertPEM, err = issueOpenVPNCACert(caPriv)
		if err == nil {
			err = writePrivateFile(caCertPath, caCertPEM)
		}
	}
	if err != nil {
		return openVPNPKI{}, err
	}
	caCert, err := parseCertPEM(caCertPEM)
	if err != nil {
		return openVPNPKI{}, err
	}

	srvKeyPEM, err := readTLSFile(srvKeyPath)
	if errors.Is(err, os.ErrNotExist) {
		srvKeyPEM, err = generateECPrivateKeyPEM()
		if err == nil {
			err = writePrivateFile(srvKeyPath, srvKeyPEM)
		}
	}
	if err != nil {
		return openVPNPKI{}, err
	}
	srvPriv, err := parseECPrivateKeyPEM(srvKeyPEM)
	if err != nil {
		return openVPNPKI{}, err
	}

	srvCertPEM, err := readTLSFile(srvCertPath)
	if errors.Is(err, os.ErrNotExist) {
		srvCertPEM, err = issueOpenVPNServerCert(caCert, caPriv, &srvPriv.PublicKey, serverName, host)
		if err == nil {
			err = writePrivateFile(srvCertPath, srvCertPEM)
		}
	}
	if err != nil {
		return openVPNPKI{}, err
	}
	srvCert, err := parseCertPEM(srvCertPEM)
	if err != nil {
		return openVPNPKI{}, err
	}
	if time.Now().After(srvCert.NotAfter) || time.Now().Before(srvCert.NotBefore) {
		return openVPNPKI{}, fmt.Errorf("OpenVPN 服务端证书已失效")
	}

	tlsCryptPEM, err := readTLSFile(tlsCryptPath)
	if errors.Is(err, os.ErrNotExist) {
		tlsCryptPEM, err = generateOpenVPNStaticKey()
		if err == nil {
			err = writePrivateFile(tlsCryptPath, tlsCryptPEM)
		}
	}
	if err != nil {
		return openVPNPKI{}, err
	}

	return openVPNPKI{
		CACertPath:     caCertPath,
		CACertPEM:      strings.TrimSpace(string(caCertPEM)),
		ServerCertPath: srvCertPath,
		ServerKeyPath:  srvKeyPath,
		TLSCryptPath:   tlsCryptPath,
		TLSCryptKey:    strings.TrimSpace(string(tlsCryptPEM)),
	}, nil
}

func generateECPrivateKeyPEM() ([]byte, error) {
	priv, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, err
	}
	der, err := x509.MarshalECPrivateKey(priv)
	if err != nil {
		return nil, err
	}
	return pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: der}), nil
}

func parseECPrivateKeyPEM(raw []byte) (*ecdsa.PrivateKey, error) {
	block, rest := pem.Decode(raw)
	if block == nil || len(rest) != 0 || block.Type != "EC PRIVATE KEY" {
		return nil, fmt.Errorf("OpenVPN 私钥格式无效")
	}
	return x509.ParseECPrivateKey(block.Bytes)
}

func parseCertPEM(raw []byte) (*x509.Certificate, error) {
	block, _ := pem.Decode(raw)
	if block == nil || block.Type != "CERTIFICATE" {
		return nil, fmt.Errorf("OpenVPN 证书格式无效")
	}
	return x509.ParseCertificate(block.Bytes)
}

func randomSerial() (*big.Int, error) {
	limit := new(big.Int).Lsh(big.NewInt(1), 128)
	n, err := rand.Int(rand.Reader, limit)
	if err != nil {
		return nil, err
	}
	return n.Add(n, big.NewInt(1)), nil
}

func issueOpenVPNCACert(caPriv *ecdsa.PrivateKey) ([]byte, error) {
	serial, err := randomSerial()
	if err != nil {
		return nil, err
	}
	now := time.Now()
	tmpl := &x509.Certificate{
		SerialNumber:          serial,
		Subject:               pkix.Name{CommonName: "sing-box-panel OpenVPN CA"},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.AddDate(10, 0, 0),
		KeyUsage:              x509.KeyUsageCertSign | x509.KeyUsageCRLSign,
		BasicConstraintsValid: true,
		IsCA:                  true,
		MaxPathLenZero:        true,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &caPriv.PublicKey, caPriv)
	if err != nil {
		return nil, err
	}
	return pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), nil
}

func issueOpenVPNServerCert(caCert *x509.Certificate, caPriv *ecdsa.PrivateKey, pub *ecdsa.PublicKey, name, host string) ([]byte, error) {
	serial, err := randomSerial()
	if err != nil {
		return nil, err
	}
	now := time.Now()
	tmpl := &x509.Certificate{
		SerialNumber:          serial,
		Subject:               pkix.Name{CommonName: name},
		DNSNames:              []string{name},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.AddDate(5, 0, 0),
		KeyUsage:              x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
		IsCA:                  false,
	}
	if ip := net.ParseIP(host); ip != nil {
		tmpl.IPAddresses = []net.IP{ip}
	} else if host != "" && host != name {
		tmpl.DNSNames = append(tmpl.DNSNames, host)
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, caCert, pub, caPriv)
	if err != nil {
		return nil, err
	}
	return pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), nil
}

func generateOpenVPNStaticKey() ([]byte, error) {
	raw := make([]byte, 256) // 2048-bit OpenVPN static key V1
	if _, err := rand.Read(raw); err != nil {
		return nil, err
	}
	var b strings.Builder
	b.WriteString("-----BEGIN OpenVPN Static key V1-----\n")
	for i := 0; i < len(raw); i += 16 {
		b.WriteString(hex.EncodeToString(raw[i : i+16]))
		b.WriteByte('\n')
	}
	b.WriteString("-----END OpenVPN Static key V1-----\n")
	return []byte(b.String()), nil
}
