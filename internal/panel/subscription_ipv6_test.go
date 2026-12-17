package panel

import (
	"bytes"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/ruiange/sing-box-panel/internal/store"
	qrcode "github.com/skip2/go-qrcode"
)

func TestSubscriptionIPv6Links(t *testing.T) {
	const (
		ipv4Origin = "http://1.1.1.1:9443"
		ipv6Listen = "[2606:4700:4700::1111]:9443"
		ipv6Origin = "http://" + ipv6Listen
		devicePath = "/api/devices/test-device"
		qrPath     = devicePath + "/subscription-qr?format=sing-box"
	)
	for _, tc := range []struct {
		name, publicURL, listen, domain string
		wantIPv6                        bool
	}{
		{name: "dual stack", publicURL: ipv4Origin, listen: ipv6Listen, wantIPv6: true},
		{name: "HTTPS domain", publicURL: ipv4Origin, listen: ipv6Listen, domain: "panel.example.com", wantIPv6: true},
		{name: "existing IPv6 URL", publicURL: ipv6Origin, listen: ipv6Listen},
		{name: "IPv4 listener", publicURL: ipv4Origin, listen: "0.0.0.0:9443"},
		{name: "local IPv6 listener", publicURL: ipv4Origin, listen: "[fd00::1]:9443"},
		{name: "HTTPS only", publicURL: "https://1.1.1.1:9443", listen: ipv6Listen},
	} {
		t.Run(tc.name, func(t *testing.T) {
			db, err := store.Open(filepath.Join(t.TempDir(), "panel.db"))
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { db.Close() })
			token, err := randomToken()
			if err != nil {
				t.Fatal(err)
			}
			device := store.Device{
				ID: "test-device", Name: "Device", Enabled: true,
				UUID: "840b0ebd-4ea7-4e1e-90d3-b40e45510fb2", SubscriptionToken: token,
				CreatedAt: time.Now().UTC(),
			}
			if err := db.CreateDevice(t.Context(), device); err != nil {
				t.Fatal(err)
			}

			service := NewService(db, &liveTestNode{}, Config{
				PublicURL: tc.publicURL, Listen: tc.listen, DirectHTTP: strings.HasPrefix(tc.publicURL, "http://"),
				Password: "test-password", Endpoint: Endpoint{Host: "1.1.1.1", Port: 8443},
			}, slog.Default())
			primaryOrigin := tc.publicURL
			if tc.domain != "" {
				service.access = &domainAccess{}
				service.access.active.Store(&domainSite{domain: tc.domain})
				primaryOrigin = "https://" + tc.domain
			}
			handler := service.Handler()
			login := httptest.NewRecorder()
			handler.ServeHTTP(login, httptest.NewRequest(http.MethodPost, "/api/auth/login", strings.NewReader(`{"password":"test-password"}`)))
			cookies := login.Result().Cookies()
			if login.Code != http.StatusOK || len(cookies) != 1 {
				t.Fatalf("login returned HTTP %d and %d cookies", login.Code, len(cookies))
			}
			request := func(method, target string, wantStatus int) *httptest.ResponseRecorder {
				t.Helper()
				req := httptest.NewRequest(method, target, nil)
				req.AddCookie(cookies[0])
				response := httptest.NewRecorder()
				handler.ServeHTTP(response, req)
				if response.Code != wantStatus {
					t.Fatalf("%s returned HTTP %d, want %d", method, response.Code, wantStatus)
				}
				return response
			}
			assertQR := func(address, link string) {
				t.Helper()
				response := request(http.MethodGet, qrPath+address, http.StatusOK)
				png, err := qrcode.Encode(link+"/sing-box", qrcode.Medium, 320)
				if err != nil {
					t.Fatal(err)
				}
				if response.Header().Get("Content-Type") != "image/png" || !bytes.Equal(response.Body.Bytes(), png) {
					t.Fatal("QR should encode the selected subscription URL and format")
				}
			}
			assertLinks := func(links map[string]string, token string) {
				t.Helper()
				if links["url"] != primaryOrigin+"/sub/"+token {
					t.Fatal("primary subscription URL changed")
				}
				assertQR("", links["url"])
				ipv6URL, found := links["ipv6Url"]
				if !tc.wantIPv6 {
					if found {
						t.Fatal("IPv6 URL should be omitted without a distinct IPv6 origin")
					}
					request(http.MethodGet, qrPath+"&address=ipv6", http.StatusBadRequest)
					return
				}
				if ipv6URL != ipv6Origin+"/sub/"+token {
					t.Fatal("IPv6 URL should use the IPv6 listener and the same token")
				}
				assertQR("&address=ipv6", ipv6URL)
			}

			links := panelData[map[string]string](t, request(http.MethodGet, devicePath+"/subscription", http.StatusOK).Body.Bytes())
			assertLinks(links, token)
			request(http.MethodGet, qrPath+"&address=invalid", http.StatusBadRequest)
			if tc.wantIPv6 {
				rotated := panelData[map[string]string](t, request(http.MethodPost, devicePath+"/rotate-subscription", http.StatusOK).Body.Bytes())
				newToken := strings.TrimPrefix(rotated["url"], primaryOrigin+"/sub/")
				if len(newToken) != len(token) || newToken == token {
					t.Fatal("rotation should issue a new subscription token")
				}
				assertLinks(rotated, newToken)
				request(http.MethodGet, links["ipv6Url"]+"/sing-box", http.StatusNotFound)
				request(http.MethodGet, rotated["ipv6Url"]+"/sing-box", http.StatusOK)
			}
		})
	}
}

func TestSubscriptionIPv6OriginOnWildcardListener(t *testing.T) {
	cfg := Config{DirectHTTP: true, PublicURL: "http://1.1.1.1:19443", Listen: ":19443"}
	const ipv6Origin = "http://[2606:4700:4700::1111]:19443"
	for _, tc := range []struct{ source, want string }{
		{"2606:4700:4700:0::1111", ipv6Origin},
		{"", ""},
		{"fd00::1", ""},
		{"fe80::1", ""},
		{"8.8.8.8", ""},
		{"::ffff:8.8.8.8", ""},
	} {
		if got := cfg.subscriptionIPv6Origin(func() string { return tc.source }); got != tc.want {
			t.Errorf("route source %q produced origin %q, want %q", tc.source, got, tc.want)
		}
	}

	cfg.Listen = "[::]:19443"
	cfg.PublicURL = ipv6Origin
	if got := cfg.subscriptionIPv6Origin(func() string { return "2606:4700:4700::1001" }); got != ipv6Origin {
		t.Errorf("explicit IPv6 URL produced origin %q, want %q", got, ipv6Origin)
	}
}
