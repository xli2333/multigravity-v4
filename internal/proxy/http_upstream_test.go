package proxy

import (
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"strings"
	"testing"
	"time"

	"antigravity-mobile/internal/inspector"

	"github.com/gorilla/websocket"
)

type staticHTTPDiscoverer struct {
	info *inspector.InstanceInfo
}

func (s *staticHTTPDiscoverer) Current() *inspector.InstanceInfo { return s.info }
func (s *staticHTTPDiscoverer) Scan() *inspector.InstanceInfo    { return s.info }
func (s *staticHTTPDiscoverer) Start()                           {}
func (s *staticHTTPDiscoverer) Stop()                            {}
func (s *staticHTTPDiscoverer) OnUpdate(func(inspector.InstanceInfo)) {
}

func TestProxy_HTTPOnlyUpstream_RPCReverseProxyWSAndDesktop242(t *testing.T) {
	ClearDesktopStaticCache()
	t.Cleanup(ClearDesktopStaticCache)

	const csrf = "http-only-csrf-token"

	wsUpgrader := websocket.Upgrader{
		CheckOrigin: func(r *http.Request) bool { return true },
	}
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("x-codeium-csrf-token") != csrf {
			http.Error(w, "missing csrf", http.StatusUnauthorized)
			return
		}
		switch r.URL.Path {
		case "/":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = w.Write([]byte(`<!DOCTYPE html><html lang="en"><head><title>Antigravity</title><link rel="stylesheet" href="/jetbox.css?v=abc123"><link rel="stylesheet" href="/compiled_tailwind.css?v=def456"></head><body><script>window.__APP_CONFIG__={"csrfToken":"old","productName":"antigravity"};</script><script src="/prism_bundle.js?v=789"></script><script src="/main.js?v=deadbeef"></script></body></html>`))
		case "/workers/pdfjs_loader.mjs":
			w.Header().Set("Content-Type", "application/javascript")
			_, _ = w.Write([]byte("export const ok = true;\n"))
		case "/antigravityCascadeDone.mp3":
			w.Header().Set("Content-Type", "audio/mpeg")
			_, _ = w.Write([]byte("ID3mockmp3"))
		case "/exa.language_server_pb.LanguageServerService/GetUserStatus":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"userStatus":{"email":"ag242@example.com","name":"AG 242"}}`))
		case "/exa.language_server_pb.LanguageServerService/GetStatus":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"ok":true}`))
		case "/connect-websocket":
			c, err := wsUpgrader.Upgrade(w, r, nil)
			if err != nil {
				return
			}
			defer c.Close()
			mt, msg, err := c.ReadMessage()
			if err != nil {
				return
			}
			_ = c.WriteMessage(mt, append([]byte("echo:"), msg...))
		default:
			http.NotFound(w, r)
		}
	}))
	defer upstream.Close()

	u, err := url.Parse(upstream.URL)
	if err != nil {
		t.Fatalf("parse upstream url: %v", err)
	}
	_, portStr, err := net.SplitHostPort(u.Host)
	if err != nil {
		t.Fatalf("split host port: %v", err)
	}
	port, err := strconv.Atoi(portStr)
	if err != nil {
		t.Fatalf("atoi port: %v", err)
	}

	info := inspector.InstanceInfo{
		PID:       98765,
		Port:      port,
		Scheme:    "http",
		CSRFToken: csrf,
		IsHealthy: true,
		Version:   "2.42.0",
	}

	p := NewProxy(&staticHTTPDiscoverer{info: &info})
	t.Cleanup(p.Shutdown)
	p.updateUpstream(info)

	if got := p.ActiveUpstreamScheme(); got != "http" {
		t.Fatalf("expected ActiveUpstreamScheme=http, got %q", got)
	}
	if got := p.UpstreamBaseURL(port); got != "http://127.0.0.1:"+portStr {
		t.Fatalf("unexpected UpstreamBaseURL: %s", got)
	}
	if got := p.upstreamWSURL(port, "/connect-websocket"); got != "ws://127.0.0.1:"+portStr+"/connect-websocket" {
		t.Fatalf("unexpected upstreamWSURL: %s", got)
	}

	// 1. Direct RPC over plain HTTP
	email, name, err := p.GetActiveUserStatus()
	if err != nil {
		t.Fatalf("GetActiveUserStatus failed over HTTP: %v", err)
	}
	if email != "ag242@example.com" || name != "AG 242" {
		t.Fatalf("unexpected user status: email=%q name=%q", email, name)
	}

	// 2. Reverse proxy passthrough over plain HTTP
	req := httptest.NewRequest(http.MethodPost, "/exa.language_server_pb.LanguageServerService/GetStatus", strings.NewReader("{}"))
	rec := httptest.NewRecorder()
	p.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"ok":true`) {
		t.Fatalf("expected 200 OK from HTTP reverse proxy, got %d body=%s", rec.Code, rec.Body.String())
	}

	// 3. Desktop Static /workers/* & audio over plain HTTP + traversal security check
	if !IsDesktopStaticPath("/workers/pdfjs_loader.mjs") || !IsDesktopStaticPath("/antigravityCascadeDone.mp3") || !IsDesktopStaticPath("/antigravityActionRequired.mp3") {
		t.Fatal("expected /workers/* and alert .mp3 paths to be recognized by IsDesktopStaticPath")
	}
	recWorker := httptest.NewRecorder()
	p.HandleDesktopStatic(recWorker, httptest.NewRequest(http.MethodGet, "/workers/pdfjs_loader.mjs", nil))
	if recWorker.Code != http.StatusOK {
		t.Fatalf("GET /workers/pdfjs_loader.mjs = %d (%s)", recWorker.Code, recWorker.Body.String())
	}
	recAudio := httptest.NewRecorder()
	p.HandleDesktopStatic(recAudio, httptest.NewRequest(http.MethodGet, "/antigravityCascadeDone.mp3", nil))
	if recAudio.Code != http.StatusOK {
		t.Fatalf("GET /antigravityCascadeDone.mp3 = %d (%s)", recAudio.Code, recAudio.Body.String())
	}
	for _, bad := range []string{"/workers/../etc/passwd", "/workers/secret.json", "/workers/.hidden.js", "/workers/a/b/c.js"} {
		recBad := httptest.NewRecorder()
		p.HandleDesktopStatic(recBad, httptest.NewRequest(http.MethodGet, bad, nil))
		if recBad.Code != http.StatusBadRequest {
			t.Errorf("GET %s = %d, want 400", bad, recBad.Code)
		}
	}

	// 4. Desktop index hashed ?v=<hash> asset tag rewrite over plain HTTP
	recIdx := httptest.NewRecorder()
	p.HandleDesktopIndex(recIdx, httptest.NewRequest(http.MethodGet, "/desktop", nil))
	if recIdx.Code != http.StatusOK {
		t.Fatalf("GET /desktop = %d", recIdx.Code)
	}
	idxBody := recIdx.Body.String()
	if strings.Contains(idxBody, "deadbeef") || !strings.Contains(idxBody, `src="/main.js?v=`+desktopAssetVersion+`"`) {
		t.Fatalf("expected hashed main.js tag to be rewritten, body=%s", idxBody)
	}

	// 5. WebSocket proxy dialing ws:// upstream
	gwSrv := httptest.NewServer(http.HandlerFunc(p.HandleWebSocket))
	defer gwSrv.Close()
	wsURL := "ws" + strings.TrimPrefix(gwSrv.URL, "http") + "/connect-websocket"
	dialer := websocket.Dialer{HandshakeTimeout: 3 * time.Second}
	clientConn, _, err := dialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatalf("dial gateway ws failed: %v", err)
	}
	defer clientConn.Close()
	if err := clientConn.WriteMessage(websocket.TextMessage, []byte("ping-http-242")); err != nil {
		t.Fatalf("write ws message: %v", err)
	}
	_, reply, err := clientConn.ReadMessage()
	if err != nil {
		t.Fatalf("read ws reply: %v", err)
	}
	if string(reply) != "echo:ping-http-242" {
		t.Fatalf("unexpected ws reply: %q", string(reply))
	}
}
