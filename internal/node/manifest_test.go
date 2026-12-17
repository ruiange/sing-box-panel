package node

import (
	"testing"
)

func TestProtocolManifestIntegrityAndLegacyFreeze(t *testing.T) {
	manifest := ProtocolManifest()
	if len(manifest) != 28 {
		t.Fatalf("manifest has %d protocols; want 28 (13 existing + 15 new)", len(manifest))
	}
	seenCodes := make(map[string]bool, len(manifest))
	seenKeys := make(map[string]bool, len(manifest))
	seenOffsets := make(map[int]bool, len(manifest))
	for _, spec := range manifest {
		if seenCodes[spec.Code] {
			t.Fatalf("duplicate protocol code %q", spec.Code)
		}
		seenCodes[spec.Code] = true
		if seenKeys[spec.Key] {
			t.Fatalf("duplicate protocol key %q", spec.Key)
		}
		seenKeys[spec.Key] = true
		if spec.PortOffset < 0 || spec.PortOffset > ProtocolPortSpan {
			t.Fatalf("protocol %s port offset %d out of range [0,%d]", spec.Code, spec.PortOffset, ProtocolPortSpan)
		}
		if seenOffsets[spec.PortOffset] {
			t.Fatalf("duplicate port offset %d for %s", spec.PortOffset, spec.Code)
		}
		seenOffsets[spec.PortOffset] = true
		if !spec.TCP && !spec.UDP {
			t.Fatalf("protocol %s has neither TCP nor UDP", spec.Code)
		}
		if spec.AccountingSource == "" {
			t.Fatalf("protocol %s missing accounting source", spec.Code)
		}
	}

	// Freeze E01-E13 port offsets so existing deployments keep identical ports.
	legacyOffsets := map[string]int{
		"E01": 0, "E02": 1, "E03": 2, "E04": 3, "E05": 4, "E06": 5, "E07": 6,
		"E08": 7, "E09": 8, "E10": 9, "E11": 10, "E12": 11, "E13": 12,
	}
	for _, spec := range manifest {
		if want, ok := legacyOffsets[spec.Code]; ok && spec.PortOffset != want {
			t.Fatalf("legacy protocol %s offset = %d; want frozen %d", spec.Code, spec.PortOffset, want)
		}
	}
	// Ensure all N01-N15 codes are present.
	for _, code := range []string{
		"N01", "N02", "N03", "N04", "N05", "N06", "N07", "N08",
		"N09", "N10", "N11", "N12", "N13", "N14", "N15",
	} {
		if !seenCodes[code] {
			t.Fatalf("missing required protocol %s in manifest", code)
		}
	}
}

func TestLegacyCredentialDerivationStable(t *testing.T) {
	dev := Device{
		ID:         "e46ecf38-e61c-4ce6-9e5a-9ce253f21b72",
		UUID:       "840b0ebd-4ea7-4e1e-90d3-b40e45510fb2",
		TunnelSlot: 1,
	}
	c := dev.Credentials()
	// Verify stability across repeated invocations and case-insensitivity of UUID.
	devUpper := Device{ID: dev.ID, UUID: "840B0EBD-4EA7-4E1E-90D3-B40E45510FB2", TunnelSlot: 1}
	c2 := devUpper.Credentials()
	if c != c2 {
		t.Fatalf("credentials not deterministic across UUID case: %+v != %+v", c, c2)
	}
	if c.Username != "device_"+dev.ID {
		t.Fatalf("unexpected username %q", c.Username)
	}
	if c.Hysteria2 == "" || c.TUIC == "" || c.ShadowTLS == "" || c.ShadowSS == "" ||
		c.Shadowsocks == "" || c.Trojan == "" || c.AnyTLS == "" || c.Naive == "" || c.VMessUUID == "" {
		t.Fatalf("missing legacy credential fields: %+v", c)
	}
}
