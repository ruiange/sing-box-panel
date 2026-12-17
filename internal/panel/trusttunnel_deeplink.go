package panel

import (
	"encoding/base64"
	"encoding/binary"
	"encoding/pem"
	"fmt"
)

// TrustTunnel deep-link TLV tags (verified against TrustTunnel v1.3.1 deeplink/src/types.rs).
const (
	ttTagVersion          byte = 0x00
	ttTagHostname         byte = 0x01
	ttTagAddress          byte = 0x02
	ttTagCustomSNI        byte = 0x03
	ttTagHasIPv6          byte = 0x04
	ttTagUsername         byte = 0x05
	ttTagPassword         byte = 0x06
	ttTagSkipVerification byte = 0x07
	ttTagCertificate      byte = 0x08
	ttTagUpstreamProtocol byte = 0x09
	ttTagName             byte = 0x0C

	ttProtocolHTTP2 byte = 0x01
	ttProtocolHTTP3 byte = 0x02
	ttCurrentVer         = uint64(1)
)

type trustTunnelDeepLinkConfig struct {
	Hostname         string
	Addresses        []string
	Username         string
	Password         string
	CertificatePEM   string
	UpstreamProtocol string // "http2" or "http3"
	Name             string
}

func appendQUICVarint(dst []byte, v uint64) []byte {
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

func appendTTTLV(dst []byte, tag byte, val []byte) []byte {
	dst = appendQUICVarint(dst, uint64(tag))
	dst = appendQUICVarint(dst, uint64(len(val)))
	return append(dst, val...)
}

func encodeTrustTunnelDeepLink(cfg trustTunnelDeepLinkConfig) string {
	var payload []byte
	ver := appendQUICVarint(nil, ttCurrentVer)
	payload = appendTTTLV(payload, ttTagVersion, ver)
	if cfg.Hostname != "" {
		payload = appendTTTLV(payload, ttTagHostname, []byte(cfg.Hostname))
	}
	if cfg.Username != "" {
		payload = appendTTTLV(payload, ttTagUsername, []byte(cfg.Username))
	}
	if cfg.Password != "" {
		payload = appendTTTLV(payload, ttTagPassword, []byte(cfg.Password))
	}
	for _, addr := range cfg.Addresses {
		payload = appendTTTLV(payload, ttTagAddress, []byte(addr))
	}
	if cfg.CertificatePEM != "" {
		if block, _ := pem.Decode([]byte(cfg.CertificatePEM)); block != nil && len(block.Bytes) > 0 {
			payload = appendTTTLV(payload, ttTagCertificate, block.Bytes)
		}
	}
	if cfg.UpstreamProtocol == "http3" {
		payload = appendTTTLV(payload, ttTagUpstreamProtocol, []byte{ttProtocolHTTP3})
	}
	if cfg.Name != "" {
		payload = appendTTTLV(payload, ttTagName, []byte(cfg.Name))
	}
	return "tt://?" + base64.RawURLEncoding.EncodeToString(payload)
}

func renderTrustTunnelClientTOML(cfg trustTunnelDeepLinkConfig) string {
	proto := cfg.UpstreamProtocol
	if proto != "http3" {
		proto = "http2"
	}
	var addrs string
	for i, addr := range cfg.Addresses {
		if i > 0 {
			addrs += ", "
		}
		addrs += fmt.Sprintf("%q", addr)
	}
	return fmt.Sprintf(`hostname = %q
addresses = [%s]
custom_sni = ""
has_ipv6 = true
username = %q
password = %q
skip_verification = false
certificate = """
%s
"""
upstream_protocol = %q
anti_dpi = false
name = %q
`, cfg.Hostname, addrs, cfg.Username, cfg.Password, cfg.CertificatePEM, proto, cfg.Name)
}
