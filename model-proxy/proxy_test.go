// Tests for proxy.go and the startup line: forwarding, header stripping, refusals and logging.
package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// recordedRequest is what the fake upstream saw.
type recordedRequest struct {
	header http.Header
	host   string
	path   string
	body   string
}

// newUpstream starts a fake model server and records every request it gets.
func newUpstream(t *testing.T) (*httptest.Server, *[]recordedRequest) {
	t.Helper()
	seen := &[]recordedRequest{}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		*seen = append(*seen, recordedRequest{header: r.Header.Clone(), host: r.Host, path: r.URL.Path, body: string(body)})
		w.Write([]byte("ok"))
	}))
	t.Cleanup(server.Close)
	return server, seen
}

// newTestProxy builds the proxy in front of an upstream URL and returns it with its log buffer.
func newTestProxy(t *testing.T, upstream string) (http.Handler, *bytes.Buffer) {
	t.Helper()
	logs := &bytes.Buffer{}
	source, err := NewCredentialSource("none", "personal")
	if err != nil {
		t.Fatal(err)
	}
	handler, err := NewProxy(Config{Mode: "personal", Listen: ":0", Upstream: upstream, CredentialSource: "none"}, source, log.New(logs, "", 0))
	if err != nil {
		t.Fatal(err)
	}
	return handler, logs
}

// TestStripsAgentCredentialHeaders checks that the four credential headers never reach the upstream.
func TestStripsAgentCredentialHeaders(t *testing.T) {
	upstream, seen := newUpstream(t)
	handler, _ := newTestProxy(t, upstream.URL)

	request := httptest.NewRequest("POST", "/v1/chat/completions", strings.NewReader("{}"))
	request.Header.Set("Authorization", "Bearer dummy")
	request.Header.Set("api-key", "dummy")
	request.Header.Set("x-api-key", "dummy")
	request.Header.Set("Proxy-Authorization", "Basic dummy")
	request.Header.Set("X-Keep-Me", "yes")
	handler.ServeHTTP(httptest.NewRecorder(), request)

	if len(*seen) != 1 {
		t.Fatalf("upstream got %d requests, want 1", len(*seen))
	}
	got := (*seen)[0].header
	for _, name := range []string{"Authorization", "api-key", "x-api-key", "Proxy-Authorization"} {
		if got.Get(name) != "" {
			t.Errorf("header %s reached the upstream", name)
		}
	}
	if got.Get("X-Keep-Me") != "yes" {
		t.Error("other headers must pass through")
	}
}

// TestNoneSourceAddsNoCredential checks that the none source adds no credential header.
func TestNoneSourceAddsNoCredential(t *testing.T) {
	upstream, seen := newUpstream(t)
	handler, _ := newTestProxy(t, upstream.URL)

	handler.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", "/api/tags", nil))

	got := (*seen)[0].header
	for _, name := range []string{"Authorization", "api-key", "x-api-key", "Proxy-Authorization"} {
		if got.Get(name) != "" {
			t.Errorf("header %s should be absent", name)
		}
	}
}

// TestRefusesOtherDestinations checks the 403 for another host and the 405 for CONNECT.
func TestRefusesOtherDestinations(t *testing.T) {
	upstream, seen := newUpstream(t)
	handler, _ := newTestProxy(t, upstream.URL)

	other := httptest.NewRecorder()
	handler.ServeHTTP(other, httptest.NewRequest("GET", "http://other.example/", nil))
	if other.Code != http.StatusForbidden {
		t.Errorf("absolute URI to another host: status %d, want 403", other.Code)
	}
	if !strings.HasPrefix(other.Body.String(), "agent-airlock:") {
		t.Errorf("403 body should start with agent-airlock:, got %q", other.Body.String())
	}

	connect := httptest.NewRecorder()
	handler.ServeHTTP(connect, httptest.NewRequest("CONNECT", "other.example:443", nil))
	if connect.Code != http.StatusMethodNotAllowed {
		t.Errorf("CONNECT: status %d, want 405", connect.Code)
	}
	if !strings.HasPrefix(connect.Body.String(), "agent-airlock:") {
		t.Errorf("405 body should start with agent-airlock:, got %q", connect.Body.String())
	}

	if len(*seen) != 0 {
		t.Errorf("the upstream got %d requests, want 0", len(*seen))
	}
}

// TestForwardsToUpstreamWhateverTheHost checks that the Host header does not change the destination.
func TestForwardsToUpstreamWhateverTheHost(t *testing.T) {
	upstream, seen := newUpstream(t)
	handler, _ := newTestProxy(t, upstream.URL)

	request := httptest.NewRequest("GET", "/api/tags", nil)
	request.Host = "evil.example"
	recorder := httptest.NewRecorder()
	handler.ServeHTTP(recorder, request)

	if recorder.Code != http.StatusOK || len(*seen) != 1 {
		t.Fatalf("status %d, upstream saw %d requests", recorder.Code, len(*seen))
	}
	if strings.Contains((*seen)[0].host, "evil.example") {
		t.Errorf("upstream saw Host %q", (*seen)[0].host)
	}
}

// TestNeverLogsHeadersOrBodies checks that the model is logged but no header value or body text is.
func TestNeverLogsHeadersOrBodies(t *testing.T) {
	upstream, seen := newUpstream(t)
	handler, logs := newTestProxy(t, upstream.URL)

	body := `{"model":"m1","prompt":"SECRET-BODY-7"}`
	request := httptest.NewRequest("POST", "/v1/chat/completions", strings.NewReader(body))
	request.Header.Set("X-Custom", "SECRET-HEADER-7")
	handler.ServeHTTP(httptest.NewRecorder(), request)

	if (*seen)[0].body != body {
		t.Errorf("the upstream must get the body unchanged, got %q", (*seen)[0].body)
	}
	if !strings.Contains(logs.String(), "model=m1") {
		t.Errorf("log should contain model=m1, got %q", logs.String())
	}
	if strings.Contains(logs.String(), "SECRET-HEADER-7") || strings.Contains(logs.String(), "SECRET-BODY-7") {
		t.Errorf("log leaked a secret: %q", logs.String())
	}
}

// TestLogsQueryFreePath checks the log line format and that the query string is left out.
func TestLogsQueryFreePath(t *testing.T) {
	upstream, _ := newUpstream(t)
	handler, logs := newTestProxy(t, upstream.URL)

	handler.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", "/api/tags?key=SECRET-Q", nil))

	line := logs.String()
	if strings.Contains(line, "SECRET-Q") || strings.Contains(line, "?") {
		t.Errorf("log leaked the query: %q", line)
	}
	if !strings.HasPrefix(line, "method=GET path=/api/tags status=200 duration_ms=") || !strings.HasSuffix(line, " model=-\n") {
		t.Errorf("unexpected log line: %q", line)
	}
}

// TestUpstreamDownGivesClearError checks the 502 and its message when the model server does not answer.
func TestUpstreamDownGivesClearError(t *testing.T) {
	dead := httptest.NewServer(http.NotFoundHandler())
	url := dead.URL
	dead.Close()
	handler, logs := newTestProxy(t, url)

	recorder := httptest.NewRecorder()
	handler.ServeHTTP(recorder, httptest.NewRequest("GET", "/api/tags", nil))

	want := "agent-airlock: the model server at " + url + " did not answer. Check that it is running (for Ollama: ollama serve) and try again."
	if recorder.Code != http.StatusBadGateway {
		t.Errorf("status %d, want 502", recorder.Code)
	}
	if strings.TrimSpace(recorder.Body.String()) != want {
		t.Errorf("body = %q, want %q", recorder.Body.String(), want)
	}
	if !strings.Contains(logs.String(), "status=502") {
		t.Errorf("log should record status=502, got %q", logs.String())
	}
}

// TestClientGivingUpIsLoggedAs499 checks that a caller who hangs up before the
// answer is logged as 499 (client closed the request), not as a 502 that looks
// like the model server failed.
func TestClientGivingUpIsLoggedAs499(t *testing.T) {
	started := make(chan struct{})
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// Why: Go only notices a closed connection after the body has been read.
		io.Copy(io.Discard, r.Body)
		close(started)
		<-r.Context().Done() // the model is "thinking" until the proxy hangs up on it
	}))
	defer upstream.Close()
	handler, logs := newTestProxy(t, upstream.URL)

	ctx, hangUp := context.WithCancel(context.Background())
	request := httptest.NewRequest("POST", "/v1/chat/completions", strings.NewReader(`{"model":"m1"}`)).WithContext(ctx)
	recorder := httptest.NewRecorder()
	done := make(chan struct{})
	go func() {
		handler.ServeHTTP(recorder, request)
		close(done)
	}()
	<-started
	hangUp()
	<-done

	if !strings.Contains(logs.String(), "status=499") || !strings.Contains(logs.String(), "model=m1") {
		t.Errorf("log should record status=499 and model=m1, got %q", logs.String())
	}
	if strings.Contains(logs.String(), "status=502") {
		t.Errorf("a caller hanging up must not be logged as 502, got %q", logs.String())
	}
}

// TestModelDashWhenNotJSON checks model=- for non-JSON bodies and bodies with no model.
func TestModelDashWhenNotJSON(t *testing.T) {
	upstream, seen := newUpstream(t)
	for _, body := range []string{"not json", `{"prompt":"x"}`, `[1,2]`, `{"model":42}`} {
		handler, logs := newTestProxy(t, upstream.URL)
		handler.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("POST", "/x", strings.NewReader(body)))
		if !strings.Contains(logs.String(), "model=-") {
			t.Errorf("body %q: want model=-, got %q", body, logs.String())
		}
	}
	if len(*seen) != 4 {
		t.Errorf("upstream saw %d requests, want 4", len(*seen))
	}
}

// TestStartupLineShowsModeAndPath checks the first log line names the mode and the model path (#24).
func TestStartupLineShowsModeAndPath(t *testing.T) {
	config := Config{Mode: "personal", Listen: ":8080", Upstream: "http://host.containers.internal:11434", CredentialSource: "none"}
	source, _ := NewCredentialSource("none", "personal")

	got := StartupLine(config, source)
	want := "omp-model-proxy: mode=personal credential-source=none upstream=http://host.containers.internal:11434 listen=:8080"
	if got != want {
		t.Errorf("startup line = %q, want %q", got, want)
	}
}

// stubSource is a credential source that adds a fixed Authorization header, or fails.
type stubSource struct {
	fail bool
}

// Name returns the stub's name.
func (stubSource) Name() string { return "stub" }

// Apply adds the proxy's own credential, or returns an error that carries token text.
func (s stubSource) Apply(request *http.Request) error {
	if s.fail {
		return errors.New("token SECRET-TOKEN-7 expired\nforged line")
	}
	request.Header.Set("Authorization", "Bearer PROXY-OWN")
	return nil
}

// newStubProxy builds the proxy with a custom credential source.
func newStubProxy(t *testing.T, upstream string, source CredentialSource) (http.Handler, *bytes.Buffer) {
	t.Helper()
	logs := &bytes.Buffer{}
	handler, err := NewProxy(Config{Mode: "personal", Listen: ":0", Upstream: upstream, CredentialSource: "stub"}, source, log.New(logs, "", 0))
	if err != nil {
		t.Fatal(err)
	}
	return handler, logs
}

// TestAgentCannotDropProxyCredential checks that "Connection: Authorization" from the agent does not remove the proxy's own credential.
func TestAgentCannotDropProxyCredential(t *testing.T) {
	upstream, seen := newUpstream(t)
	handler, _ := newStubProxy(t, upstream.URL, stubSource{})

	request := httptest.NewRequest("GET", "/api/tags", nil)
	request.Header.Set("Connection", "Authorization")
	request.Header.Set("Authorization", "Bearer AGENT")
	handler.ServeHTTP(httptest.NewRecorder(), request)

	if len(*seen) != 1 {
		t.Fatalf("upstream got %d requests, want 1", len(*seen))
	}
	if got := (*seen)[0].header.Get("Authorization"); got != "Bearer PROXY-OWN" {
		t.Errorf("upstream saw Authorization %q, want the proxy's own", got)
	}
}

// TestCredentialFailureGives500WithoutDetail checks the fixed 500 body, that nothing is forwarded, and that the log detail is cleaned.
func TestCredentialFailureGives500WithoutDetail(t *testing.T) {
	upstream, seen := newUpstream(t)
	handler, logs := newStubProxy(t, upstream.URL, stubSource{fail: true})

	recorder := httptest.NewRecorder()
	handler.ServeHTTP(recorder, httptest.NewRequest("GET", "/api/tags", nil))

	if recorder.Code != http.StatusInternalServerError {
		t.Errorf("status %d, want 500", recorder.Code)
	}
	if !strings.HasPrefix(recorder.Body.String(), "agent-airlock:") || strings.Contains(recorder.Body.String(), "SECRET-TOKEN-7") {
		t.Errorf("bad 500 body: %q", recorder.Body.String())
	}
	if len(*seen) != 0 {
		t.Errorf("upstream got %d requests, want 0", len(*seen))
	}
	if strings.Count(logs.String(), "\n") != 2 || !strings.Contains(logs.String(), "status=500") {
		t.Errorf("log should be exactly the detail line and the request line, got %q", logs.String())
	}
}

// TestLogsEscapedPath checks that an encoded newline in the path cannot forge a log line.
func TestLogsEscapedPath(t *testing.T) {
	upstream, _ := newUpstream(t)
	handler, logs := newTestProxy(t, upstream.URL)

	handler.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", "/a%0Amethod=FAKE?key=SECRET-Q", nil))

	if strings.Count(logs.String(), "\n") != 1 || !strings.Contains(logs.String(), "path=/a%0Amethod=FAKE ") {
		t.Errorf("unexpected log: %q", logs.String())
	}
	if strings.Contains(logs.String(), "SECRET-Q") {
		t.Errorf("log leaked the query: %q", logs.String())
	}
}

// TestForwardsAbsoluteFormToOwnHost checks that an absolute-form URI for the proxy's own name is forwarded (R10).
func TestForwardsAbsoluteFormToOwnHost(t *testing.T) {
	upstream, seen := newUpstream(t)
	handler, _ := newTestProxy(t, upstream.URL)

	recorder := httptest.NewRecorder()
	handler.ServeHTTP(recorder, httptest.NewRequest("GET", "http://omp-model-proxy:8080/api/tags", nil))

	if recorder.Code != http.StatusOK || len(*seen) != 1 || (*seen)[0].path != "/api/tags" {
		t.Errorf("status %d, upstream saw %+v", recorder.Code, *seen)
	}
}
