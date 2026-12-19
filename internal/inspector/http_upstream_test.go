package inspector

import (
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"testing"
	"time"
)

func startFakeHTTPUpstream(t *testing.T, expectedCSRF string) (int, *httptest.Server) {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/exa.language_server_pb.LanguageServerService/GetStatus" {
			http.NotFound(w, r)
			return
		}
		if expectedCSRF != "" && r.Header.Get("x-codeium-csrf-token") != expectedCSRF {
			w.WriteHeader(http.StatusUnauthorized)
			_, _ = w.Write([]byte(`{"code":"unauthenticated"}`))
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`{}`))
	}))
	t.Cleanup(srv.Close)

	u, err := url.Parse(srv.URL)
	if err != nil {
		t.Fatalf("parse server url: %v", err)
	}
	_, portStr, err := net.SplitHostPort(u.Host)
	if err != nil {
		t.Fatalf("split host port: %v", err)
	}
	port, err := strconv.Atoi(portStr)
	if err != nil {
		t.Fatalf("atoi port: %v", err)
	}
	return port, srv
}

func TestInspector_DaemonDiscovery_HTTPOnly242(t *testing.T) {
	daemonDir := t.TempDir()
	origOverride := daemonDirOverride
	daemonDirOverride = daemonDir
	t.Cleanup(func() { daemonDirOverride = origOverride })

	const csrf = "aaaa1111-bbbb-4ccc-8ddd-eeeeeeeeeeee"
	httpPort, _ := startFakeHTTPUpstream(t, csrf)

	// Mirrors Antigravity 2.42.0 hub_*.json (httpsPort=0, httpPort=<port>, subclientType="hub").
	payload, _ := json.Marshal(map[string]any{
		"pid":           515151,
		"httpsPort":     0,
		"httpPort":      httpPort,
		"lsVersion":     "2.42.0",
		"csrfToken":     csrf,
		"subclientType": "hub",
	})
	if err := os.WriteFile(filepath.Join(daemonDir, "hub_43333.json"), payload, 0o600); err != nil {
		t.Fatalf("write hub json: %v", err)
	}

	insp := NewInspector(time.Hour)
	info := insp.Scan()
	if info == nil {
		t.Fatalf("expected HTTP-only Antigravity 2.42.0 daemon to connect, got nil")
	}
	if !info.IsHealthy {
		t.Fatalf("expected healthy instance, got %+v", info)
	}
	if info.Port != httpPort || info.UpstreamScheme() != "http" || info.Version != "2.42.0" {
		t.Fatalf("unexpected discovered instance: %+v", info)
	}
	if info.UpstreamBaseURL() != "http://127.0.0.1:"+strconv.Itoa(httpPort) {
		t.Fatalf("unexpected base URL: %s", info.UpstreamBaseURL())
	}

	// Subsequent scan must preserve stickiness and re-verify over plain HTTP.
	info2 := insp.Scan()
	if info2 == nil || info2.Port != httpPort || info2.UpstreamScheme() != "http" {
		t.Fatalf("expected sticky HTTP instance on re-scan, got %+v", info2)
	}
}
