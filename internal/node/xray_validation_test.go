package node

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// Set TEST_XRAY_BINARY to the pinned Xray release to validate generated
// configurations with the actual service executable.
func TestXrayGeneratedConfigWithBinary(t *testing.T) {
	binary := os.Getenv("TEST_XRAY_BINARY")
	if binary == "" {
		t.Skip("set TEST_XRAY_BINARY to validate with Xray")
	}
	dir := t.TempDir()
	cert, key := testCertificate(t, dir, "panel-node.invalid")
	profiles := testMultiProtocolProfiles(18443, dir)
	profiles.TLSCertificatePath, profiles.TLSKeyPath = cert, key
	cfg := Config{Listen: "127.0.0.1", RealityPrivateKey: "test-secret", Profiles: profiles}
	svc := AuxiliaryService{ID: ServiceXray, BinaryPath: binary, ConfigPath: filepath.Join(dir, "xray.json"), StatsAddress: "127.0.0.1:10086"}
	rt := &auxiliaryRuntime{cfg: svc}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	for _, devices := range [][]Device{nil, {
		{ID: "e46ecf38-e61c-4ce6-9e5a-9ce253f21b72", UUID: "840b0ebd-4ea7-4e1e-90d3-b40e45510fb2"},
		{ID: "a1b2c3d4-e5f6-4789-8abc-def012345678", UUID: "99999999-4444-4444-8444-111111111111"},
	}} {
		bundle, err := renderAuxiliaryBundle(cfg, svc, devices)
		if err != nil {
			t.Fatal(err)
		}
		if err := rt.validateBundle(ctx, bundle); err != nil {
			t.Fatalf("Xray rejected config with %d devices: %v", len(devices), err)
		}
	}
}
