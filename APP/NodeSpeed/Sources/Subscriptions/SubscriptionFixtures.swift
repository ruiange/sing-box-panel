import Foundation

/// Credential-free sample sing-box subscription payloads mirroring `internal/panel/subscription.go`.
/// Intended for parser verification and SwiftUI previews without real tokens, UUIDs, or keys.
enum SubscriptionFixtures {
    /// Legacy single-protocol panel subscription (`Profiles == nil`), exposing only a `proxy` VLESS Reality outbound.
    static let singleProtocolJSON = #"""
    {
      "inbounds": [
        {
          "type": "mixed",
          "tag": "local",
          "listen": "127.0.0.1",
          "listen_port": 7890
        }
      ],
      "outbounds": [
        {
          "type": "vless",
          "tag": "proxy",
          "server": "203.0.113.10",
          "server_port": 8443,
          "uuid": "00000000-0000-4000-8000-000000000001",
          "flow": "xtls-rprx-vision",
          "tls": {
            "enabled": true,
            "server_name": "example.com",
            "utls": {
              "enabled": true,
              "fingerprint": "chrome"
            },
            "reality": {
              "enabled": true,
              "public_key": "EXAMPLE_PUBLIC_KEY_PLACEHOLDER_ONLY",
              "short_id": "0123456789abcdef"
            }
          }
        }
      ],
      "route": {
        "final": "proxy"
      }
    }
    """#

    /// Multi-protocol panel subscription (`Profiles != nil`) with all 13 selectable protocols,
    /// `shadowtls-transport` detour helper, and `proxy` selector outbound.
    static let multiProtocolJSON = #"""
    {
      "dns": {
        "servers": [
          {
            "type": "local",
            "tag": "system"
          }
        ],
        "final": "system"
      },
      "inbounds": [
        {
          "type": "mixed",
          "tag": "local",
          "listen": "127.0.0.1",
          "listen_port": 7890
        }
      ],
      "outbounds": [
        {
          "type": "vless",
          "tag": "示例 Mac · VLESS Reality",
          "server": "203.0.113.10",
          "server_port": 8443,
          "uuid": "00000000-0000-4000-8000-000000000001",
          "flow": "xtls-rprx-vision",
          "tls": {
            "enabled": true,
            "server_name": "example.com",
            "utls": {
              "enabled": true,
              "fingerprint": "chrome"
            },
            "reality": {
              "enabled": true,
              "public_key": "EXAMPLE_PUBLIC_KEY_PLACEHOLDER_ONLY",
              "short_id": "0123456789abcdef"
            }
          }
        },
        {
          "type": "hysteria2",
          "tag": "示例 Mac · Hysteria2",
          "server": "203.0.113.10",
          "server_port": 8444,
          "password": "example-hy2-password-placeholder",
          "tls": {
            "enabled": true,
            "server_name": "panel-node.invalid",
            "alpn": ["h3"],
            "certificate_public_key_sha256": ["AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="]
          }
        },
        {
          "type": "tuic",
          "tag": "示例 Mac · TUIC",
          "server": "203.0.113.10",
          "server_port": 8445,
          "uuid": "00000000-0000-4000-8000-000000000001",
          "password": "example-tuic-password-placeholder",
          "congestion_control": "bbr",
          "udp_relay_mode": "native",
          "tls": {
            "enabled": true,
            "server_name": "panel-node.invalid",
            "alpn": ["h3"],
            "certificate_public_key_sha256": ["AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="]
          }
        },
        {
          "type": "shadowsocks",
          "tag": "示例 Mac · ShadowTLS",
          "method": "2022-blake3-aes-128-gcm",
          "password": "example-base-key:example-shadow-ss-key",
          "detour": "shadowtls-transport",
          "udp_over_tcp": true
        },
        {
          "type": "shadowsocks",
          "tag": "示例 Mac · Shadowsocks",
          "server": "203.0.113.10",
          "server_port": 8447,
          "method": "2022-blake3-aes-128-gcm",
          "password": "example-base-key:example-ss-key"
        },
        {
          "type": "trojan",
          "tag": "示例 Mac · Trojan",
          "server": "203.0.113.10",
          "server_port": 8448,
          "password": "example-trojan-password-placeholder",
          "tls": {
            "enabled": true,
            "server_name": "panel-node.invalid",
            "certificate_public_key_sha256": ["AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="]
          }
        },
        {
          "type": "vmess",
          "tag": "示例 Mac · VMess WS",
          "server": "203.0.113.10",
          "server_port": 8449,
          "uuid": "00000000-0000-4000-8000-000000000002",
          "security": "aes-128-gcm",
          "transport": {
            "type": "ws",
            "path": "/panel"
          }
        },
        {
          "type": "vless",
          "tag": "示例 Mac · VLESS WS TLS",
          "server": "203.0.113.10",
          "server_port": 8450,
          "uuid": "00000000-0000-4000-8000-000000000001",
          "tls": {
            "enabled": true,
            "server_name": "panel-node.invalid",
            "alpn": ["http/1.1"],
            "certificate_public_key_sha256": ["AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="]
          },
          "transport": {
            "type": "ws",
            "path": "/panel"
          }
        },
        {
          "type": "vless",
          "tag": "示例 Mac · H2 Reality",
          "server": "203.0.113.10",
          "server_port": 8451,
          "uuid": "00000000-0000-4000-8000-000000000001",
          "tls": {
            "enabled": true,
            "server_name": "example.com",
            "alpn": ["h2"],
            "utls": {
              "enabled": true,
              "fingerprint": "chrome"
            },
            "reality": {
              "enabled": true,
              "public_key": "EXAMPLE_PUBLIC_KEY_PLACEHOLDER_ONLY",
              "short_id": "0123456789abcdef"
            }
          },
          "transport": {
            "type": "http",
            "path": "/panel",
            "host": ["example.com"]
          }
        },
        {
          "type": "vless",
          "tag": "示例 Mac · gRPC Reality",
          "server": "203.0.113.10",
          "server_port": 8452,
          "uuid": "00000000-0000-4000-8000-000000000001",
          "tls": {
            "enabled": true,
            "server_name": "example.com",
            "alpn": ["h2"],
            "utls": {
              "enabled": true,
              "fingerprint": "chrome"
            },
            "reality": {
              "enabled": true,
              "public_key": "EXAMPLE_PUBLIC_KEY_PLACEHOLDER_ONLY",
              "short_id": "0123456789abcdef"
            }
          },
          "transport": {
            "type": "grpc",
            "service_name": "panel-grpc"
          }
        },
        {
          "type": "anytls",
          "tag": "示例 Mac · AnyTLS",
          "server": "203.0.113.10",
          "server_port": 8453,
          "password": "example-anytls-password-placeholder",
          "tls": {
            "enabled": true,
            "server_name": "panel-node.invalid",
            "certificate_public_key_sha256": ["AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="]
          }
        },
        {
          "type": "naive",
          "tag": "示例 Mac · Naive HTTP2",
          "server": "203.0.113.10",
          "server_port": 8454,
          "username": "example-user",
          "password": "example-naive-password-placeholder",
          "quic": false,
          "udp_over_tcp": true,
          "tls": {
            "enabled": true,
            "server_name": "panel-node.invalid",
            "certificate": ["-----BEGIN CERTIFICATE-----\nEXAMPLE\n-----END CERTIFICATE-----"]
          }
        },
        {
          "type": "naive",
          "tag": "示例 Mac · Naive HTTP3",
          "server": "203.0.113.10",
          "server_port": 8455,
          "username": "example-user",
          "password": "example-naive-password-placeholder",
          "quic": true,
          "quic_congestion_control": "bbr",
          "tls": {
            "enabled": true,
            "server_name": "panel-node.invalid",
            "certificate": ["-----BEGIN CERTIFICATE-----\nEXAMPLE\n-----END CERTIFICATE-----"]
          }
        },
        {
          "type": "shadowtls",
          "tag": "shadowtls-transport",
          "server": "203.0.113.10",
          "server_port": 8446,
          "version": 3,
          "password": "example-shadowtls-password-placeholder",
          "tls": {
            "enabled": true,
            "server_name": "example.com"
          }
        },
        {
          "type": "selector",
          "tag": "proxy",
          "default": "示例 Mac · VLESS Reality",
          "outbounds": [
            "示例 Mac · VLESS Reality",
            "示例 Mac · Hysteria2",
            "示例 Mac · TUIC",
            "示例 Mac · ShadowTLS",
            "示例 Mac · Shadowsocks",
            "示例 Mac · Trojan",
            "示例 Mac · VMess WS",
            "示例 Mac · VLESS WS TLS",
            "示例 Mac · H2 Reality",
            "示例 Mac · gRPC Reality",
            "示例 Mac · AnyTLS",
            "示例 Mac · Naive HTTP2",
            "示例 Mac · Naive HTTP3"
          ]
        }
      ],
      "route": {
        "final": "proxy",
        "default_domain_resolver": "system"
      }
    }
    """#

    /// Verifies that protocol detection relies on outbound fields and `detour` dependencies rather than display names.
    static let misleadingNamesJSON = #"""
    {
      "outbounds": [
        {
          "type": "shadowsocks",
          "tag": "普通 Shadowsocks（实为组合）",
          "method": "2022-blake3-aes-128-gcm",
          "password": "example-base-key:example-shadow-ss-key",
          "detour": "outer-stls"
        },
        {
          "type": "shadowtls",
          "tag": "outer-stls",
          "server": "2001:db8::1",
          "server_port": 8446,
          "version": 3,
          "password": "example-shadowtls-password-placeholder",
          "tls": {
            "enabled": true,
            "server_name": "example.com"
          }
        },
        {
          "type": "shadowsocks",
          "tag": "备用线路 B",
          "server": "2001:db8::1",
          "server_port": 8447,
          "method": "2022-blake3-aes-128-gcm",
          "password": "example-base-key:example-ss-key"
        },
        {
          "type": "vless",
          "tag": "VLESS Reality（实为 H2）",
          "server": "2001:db8::1",
          "server_port": 8451,
          "uuid": "00000000-0000-4000-8000-000000000001",
          "tls": {
            "enabled": true,
            "server_name": "example.com",
            "reality": {
              "enabled": true,
              "public_key": "EXAMPLE_PUBLIC_KEY_PLACEHOLDER_ONLY",
              "short_id": "0123456789abcdef"
            }
          },
          "transport": {
            "type": "http",
            "path": "/panel"
          }
        },
        {
          "type": "vless",
          "tag": "主线路 A",
          "server": "2001:db8::1",
          "server_port": 8443,
          "uuid": "00000000-0000-4000-8000-000000000001",
          "flow": "xtls-rprx-vision",
          "tls": {
            "enabled": true,
            "server_name": "example.com",
            "reality": {
              "enabled": true,
              "public_key": "EXAMPLE_PUBLIC_KEY_PLACEHOLDER_ONLY",
              "short_id": "0123456789abcdef"
            }
          }
        },
        {
          "type": "selector",
          "tag": "proxy",
          "default": "主线路 A",
          "outbounds": [
            "普通 Shadowsocks（实为组合）",
            "备用线路 B",
            "VLESS Reality（实为 H2）",
            "主线路 A"
          ]
        }
      ],
      "route": {
        "final": "proxy"
      }
    }
    """#

    /// Subscription containing only protocols unsupported by standard Darwin sing-box (Naive HTTP/2 & HTTP/3).
    static let unsupportedOnlyJSON = #"""
    {
      "outbounds": [
        {
          "type": "naive",
          "tag": "示例设备 · Naive HTTP2",
          "server": "203.0.113.10",
          "server_port": 8454,
          "username": "example-user",
          "password": "example-naive-password-placeholder",
          "quic": false,
          "udp_over_tcp": true,
          "tls": {
            "enabled": true,
            "server_name": "panel-node.invalid",
            "certificate": ["-----BEGIN CERTIFICATE-----\nEXAMPLE\n-----END CERTIFICATE-----"]
          }
        },
        {
          "type": "naive",
          "tag": "示例设备 · Naive HTTP3",
          "server": "203.0.113.10",
          "server_port": 8455,
          "username": "example-user",
          "password": "example-naive-password-placeholder",
          "quic": true,
          "quic_congestion_control": "bbr",
          "tls": {
            "enabled": true,
            "server_name": "panel-node.invalid",
            "certificate": ["-----BEGIN CERTIFICATE-----\nEXAMPLE\n-----END CERTIFICATE-----"]
          }
        },
        {
          "type": "selector",
          "tag": "proxy",
          "default": "示例设备 · Naive HTTP2",
          "outbounds": [
            "示例设备 · Naive HTTP2",
            "示例设备 · Naive HTTP3"
          ]
        }
      ],
      "route": {
        "final": "proxy"
      }
    }
    """#

    static var singleProtocolData: Data { Data(singleProtocolJSON.utf8) }
    static var multiProtocolData: Data { Data(multiProtocolJSON.utf8) }
    static var misleadingNamesData: Data { Data(misleadingNamesJSON.utf8) }
    static var unsupportedOnlyData: Data { Data(unsupportedOnlyJSON.utf8) }
}
