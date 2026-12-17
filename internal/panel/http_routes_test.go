package panel

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestPanelPageRoutes(t *testing.T) {
	dir := t.TempDir()
	const index = `<!doctype html><html><title>Panel fixture</title></html>`
	if err := os.WriteFile(filepath.Join(dir, "index.html"), []byte(index), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(dir, "assets"), 0700); err != nil {
		t.Fatal(err)
	}
	const asset = "body { color: black }"
	if err := os.WriteFile(filepath.Join(dir, "assets", "panel.css"), []byte(asset), 0600); err != nil {
		t.Fatal(err)
	}
	handler := (&Service{cfg: Config{WebDir: dir}}).Handler()
	get := func(route string) *httptest.ResponseRecorder {
		result := httptest.NewRecorder()
		handler.ServeHTTP(result, httptest.NewRequest(http.MethodGet, route, nil))
		return result
	}

	for _, route := range []string{
		"/", "/m", "/m/",
		"/overview", "/overview/", "/m/overview", "/m/overview/",
		"/devices", "/devices/", "/m/devices", "/m/devices/",
		"/traffic", "/traffic/", "/m/traffic", "/m/traffic/?deviceId=phone%2F1",
		"/analysis", "/analysis/", "/m/analysis", "/m/analysis/",
		"/access", "/access/", "/m/access", "/m/access/",
	} {
		t.Run(route, func(t *testing.T) {
			result := get(route)
			if result.Code != http.StatusOK || result.Body.String() != index ||
				result.Header().Get("Cache-Control") != "no-cache" ||
				!strings.HasPrefix(result.Header().Get("Content-Type"), "text/html") {
				t.Fatalf("%s did not serve the panel: status=%d, content type=%q, body=%q",
					route, result.Code, result.Header().Get("Content-Type"), result.Body)
			}
		})
	}

	for _, route := range []string{"/docs", "/m/docs", "/m/docs/?deviceId=phone%2F1"} {
		result := get(route)
		if result.Code != http.StatusOK || result.Body.String() != scalarHTML {
			t.Errorf("%s did not serve Scalar: status=%d, body=%q", route, result.Code, result.Body)
		}
	}
	if result := get("/assets/panel.css"); result.Code != http.StatusOK || result.Body.String() != asset ||
		result.Header().Get("Cache-Control") != "no-cache" {
		t.Errorf("asset did not retain its response: status=%d, body=%q", result.Code, result.Body)
	}
	if result := get("/api/missing"); result.Code != http.StatusNotFound ||
		!strings.HasPrefix(result.Header().Get("Content-Type"), "application/json") {
		t.Errorf("API 404 did not retain its JSON response: status=%d, body=%q", result.Code, result.Body)
	}
	if result := get("/sub/invalid/clash"); result.Code != http.StatusNotFound ||
		result.Header().Get("Cache-Control") != "no-store, private" {
		t.Errorf("subscription 404 did not retain the subscription headers: status=%d, headers=%v", result.Code, result.Header())
	}
	for _, route := range []string{"/m/typo", "/m/docs/typo", "/m/traffic/typo", "/devices//", "/typo", "/assets/unknown.css"} {
		result := get(route)
		if result.Code != http.StatusNotFound {
			t.Errorf("%s returned status %d, want 404", route, result.Code)
		}
	}
}

func TestPanelAssetDelivery(t *testing.T) {
	dir := t.TempDir()
	if err := os.Mkdir(filepath.Join(dir, "assets"), 0700); err != nil {
		t.Fatal(err)
	}
	const script = "/assets/DesktopPanel-CWrmt5p9.js"
	const style = "/assets/ArrowUpOutlined-Dz3k_cxU.css"
	// Distinct bodies identify which on-disk variant the handler selected.
	for name, body := range map[string]string{
		"index.html": "panel", script: "original", script + ".gz": "gzip", script + ".br": "brotli",
		style: "css", style + ".gz": "gzip-css", "/assets/old-01234567.js": "original",
	} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0600); err != nil {
			t.Fatal(err)
		}
	}
	handler := (&Service{cfg: Config{WebDir: dir}}).Handler()
	for _, tc := range []struct {
		name, path, accept, byteRange, encoding, body string
	}{
		{"https", script, "gzip, deflate, br, zstd", "", "br", "brotli"},
		{"http", script, "gzip, deflate", "", "gzip", "gzip"},
		{"preference", script, "br;q=0.5, GZIP;q=1", "", "gzip", "gzip"},
		{"exclude", script, "br;q=0, *;q=0.5", "", "gzip", "gzip"},
		{"identity", script, "gzip;q=0, br;q=0", "", "", "original"},
		{"plain", script, "", "", "", "original"},
		{"missing brotli", style, "br, gzip", "", "gzip", "gzip-css"},
		{"legacy build", "/assets/old-01234567.js", "br, gzip", "", "", "original"},
		{"resume", script, "gzip, br", "bytes=3-", "", "ginal"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodGet, tc.path, nil)
			req.Header.Set("Accept-Encoding", tc.accept)
			if tc.byteRange != "" {
				req.Header.Set("Range", tc.byteRange)
			}
			result := httptest.NewRecorder()
			handler.ServeHTTP(result, req)
			h := result.Header()
			status := http.StatusOK
			if tc.byteRange != "" {
				status = http.StatusPartialContent
				if h.Get("Content-Range") != "bytes 3-7/8" {
					t.Errorf("unexpected range: %v", h)
				}
			}
			if result.Code != status || result.Body.String() != tc.body || h.Get("Content-Encoding") != tc.encoding ||
				result.Result().ContentLength != int64(len(tc.body)) {
				t.Fatalf("status=%d, headers=%v, body=%q", result.Code, h, result.Body)
			}
			contentType := h.Get("Content-Type")
			if (tc.path == style && !strings.HasPrefix(contentType, "text/css")) ||
				(tc.path != style && !strings.Contains(contentType, "javascript")) ||
				h.Get("Cache-Control") != "public, max-age=31536000, immutable" || h.Get("Vary") != "Accept-Encoding" {
				t.Errorf("unexpected headers: %v", h)
			}
		})
	}

	for _, route := range []string{"/assets/missing-01234567.js", "/api/auth/session"} {
		req := httptest.NewRequest(http.MethodGet, route, nil)
		req.Header.Set("Accept-Encoding", "br, gzip")
		result := httptest.NewRecorder()
		handler.ServeHTTP(result, req)
		if result.Header().Get("Content-Encoding") != "" || strings.Contains(result.Header().Get("Cache-Control"), "immutable") {
			t.Errorf("%s received asset headers: %v", route, result.Header())
		}
	}
}

func TestPanelPageRoutesWithoutWebBuild(t *testing.T) {
	handler := (&Service{cfg: Config{WebDir: t.TempDir()}}).Handler()
	result := httptest.NewRecorder()
	handler.ServeHTTP(result, httptest.NewRequest(http.MethodGet, "/m/traffic", nil))
	if result.Code != http.StatusServiceUnavailable {
		t.Errorf("missing web build returned status %d, want 503", result.Code)
	}
}
