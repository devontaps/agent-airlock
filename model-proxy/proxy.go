// proxy.go is the reverse proxy: it forwards every request to the one
// configured upstream, removes the agent's credentials, adds its own (if any)
// and logs one line per request without ever logging a header or a body.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strings"
	"time"
)

// proxyHostName is the proxy's own name on the network (its Kubernetes
// Service name). An absolute-form request URI is accepted only for this host.
const proxyHostName = "omp-model-proxy"

// statusClientClosedRequest is the status logged when the caller hangs up
// before the answer arrives. It is not an official HTTP status (nginx made it
// common); it only ever goes in the log, because the caller is already gone.
const statusClientClosedRequest = 499

// maxBodyToParse caps how much of a request body is read to find the model
// name. Prompts can be large, but holding more than 10 MiB in memory just for
// a log field is not worth it; a bigger body is still forwarded, with model=-.
const maxBodyToParse = 10 << 20

// maxModelLength keeps a very long model value from flooding the log.
const maxModelLength = 100

// credentialHeaders are the headers an agent might send as credentials.
// They are deleted before the proxy adds its own credential (FR-1.13).
var credentialHeaders = []string{"Authorization", "api-key", "x-api-key", "Proxy-Authorization"}

// statusRecorder remembers the status code the proxy answered with, so it can
// be logged after the response is written. A plain ResponseWriter cannot be
// asked for it afterwards.
type statusRecorder struct {
	http.ResponseWriter
	status int
}

// WriteHeader records the status and passes it on.
func (recorder *statusRecorder) WriteHeader(status int) {
	recorder.status = status
	recorder.ResponseWriter.WriteHeader(status)
}

// Write passes the bytes on. Writing without a header means status 200.
func (recorder *statusRecorder) Write(data []byte) (int, error) {
	if recorder.status == 0 {
		recorder.status = http.StatusOK
	}
	return recorder.ResponseWriter.Write(data)
}

// Flush passes a flush on to the real writer. Model servers such as Ollama
// stream their answers piece by piece; without Flush the wrapper would hide
// the real writer's Flusher and the agent would get the answer all at once.
func (recorder *statusRecorder) Flush() {
	if flusher, ok := recorder.ResponseWriter.(http.Flusher); ok {
		flusher.Flush()
	}
}

// Unwrap lets http.ResponseController reach the real writer underneath.
func (recorder *statusRecorder) Unwrap() http.ResponseWriter {
	return recorder.ResponseWriter
}

// NewProxy builds the handler that forwards to config.Upstream.
func NewProxy(config Config, source CredentialSource, logger *log.Logger) (http.Handler, error) {
	upstream, err := url.Parse(config.Upstream)
	if err != nil {
		return nil, fmt.Errorf("the upstream %q is not a valid URL: %w", config.Upstream, err)
	}

	reverse := &httputil.ReverseProxy{
		// Rewrite points every outgoing request at the upstream. SetURL also
		// sets the outgoing Host to the upstream's, so the agent's Host header
		// has no say in where the request goes.
		Rewrite: func(request *httputil.ProxyRequest) {
			request.SetURL(upstream)
		},
		// Transport does the credential work, see credentialTransport.
		Transport: &credentialTransport{source: source, inner: http.DefaultTransport},
		// ErrorHandler turns failures into messages the agent's user can act on.
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) {
			w.Header().Set("Content-Type", "text/plain; charset=utf-8")
			if errors.Is(err, errCredential) {
				// The body is fixed text: a credential source's error could
				// carry token text, so the detail goes to the log (cleaned) only.
				logger.Printf("agent-airlock: the credential source %s failed: %s", source.Name(), cleanForLog(err.Error()))
				w.WriteHeader(http.StatusInternalServerError)
				fmt.Fprintln(w, "agent-airlock: the model-proxy could not add its credential. Check the model-proxy's logs and its credential source, then try again.")
				return
			}
			// The caller hung up (agent exited, session closed, request
			// cancelled) before the answer came back. The model server did not
			// fail, so do not log 502: 499 is the usual "client closed request"
			// code. Nobody is left to read a message, so none is written.
			if errors.Is(r.Context().Err(), context.Canceled) {
				w.WriteHeader(statusClientClosedRequest)
				return
			}
			w.WriteHeader(http.StatusBadGateway)
			fmt.Fprintf(w, "agent-airlock: the model server at %s did not answer. Check that it is running (for Ollama: ollama serve) and try again.\n", config.Upstream)
		},
	}

	return &handler{reverse: reverse, logger: logger}, nil
}

// errCredential marks a failure to add the proxy's own credential.
var errCredential = errors.New("could not add the proxy's credential")

// credentialTransport removes the agent's credential headers and adds the
// proxy's own, just before the request goes out. It runs after ReverseProxy
// has removed hop-by-hop headers, so an agent sending "Connection: Authorization"
// cannot make the proxy drop its own credential.
type credentialTransport struct {
	source CredentialSource
	inner  http.RoundTripper
}

// RoundTrip sends a copy of the request with the credential headers replaced.
// If the credential cannot be added, nothing is sent.
func (t *credentialTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	// A RoundTripper must not change the request it is given, so work on a copy.
	outgoing := request.Clone(request.Context())
	for _, name := range credentialHeaders {
		outgoing.Header.Del(name)
	}
	if err := t.source.Apply(outgoing); err != nil {
		return nil, fmt.Errorf("%w: %v", errCredential, err)
	}
	return t.inner.RoundTrip(outgoing)
}

// handler is the proxy's http.Handler: checks, strips, forwards, logs.
type handler struct {
	reverse *httputil.ReverseProxy
	logger  *log.Logger
}

// ServeHTTP answers one request from the agent.
func (h *handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	started := time.Now()
	recorder := &statusRecorder{ResponseWriter: w}
	model := "-"

	// Log the line after the response is done, whatever the outcome.
	defer func() {
		status := recorder.status
		if status == 0 {
			status = http.StatusOK
		}
		h.logger.Printf("method=%s path=%s status=%d duration_ms=%d model=%s",
			r.Method, r.URL.EscapedPath(), status, time.Since(started).Milliseconds(), model)
	}()

	if refuse(recorder, r) {
		return
	}

	model = readModel(r)

	h.reverse.ServeHTTP(recorder, r)
}

// refuse answers 403 or 405 for requests that try to use the proxy as a
// general forward proxy. It reports whether it answered.
func refuse(w http.ResponseWriter, r *http.Request) bool {
	if r.Method == http.MethodConnect {
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		w.WriteHeader(http.StatusMethodNotAllowed)
		fmt.Fprintln(w, "agent-airlock: the model-proxy does not tunnel connections (CONNECT). It only forwards model requests to its one model server.")
		return true
	}
	// An absolute-form request URI (GET http://host/ ...) has a host in the URL.
	// Only the proxy's own name is accepted; anything else is someone trying
	// to reach another destination through it.
	if r.URL.Host != "" && !strings.EqualFold(r.URL.Hostname(), proxyHostName) {
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		w.WriteHeader(http.StatusForbidden)
		fmt.Fprintf(w, "agent-airlock: the model-proxy only forwards to its one model server, not to %s.\n", r.URL.Hostname())
		return true
	}
	return false
}

// readModel returns the top-level "model" of a JSON body, or "-". It reads
// the body once and puts it back on the request so it is forwarded unchanged.
// The body itself is never logged.
func readModel(r *http.Request) string {
	if r.Body == nil || r.Body == http.NoBody {
		return "-"
	}

	original := r.Body
	data, err := io.ReadAll(io.LimitReader(original, maxBodyToParse+1))

	// Put back what was read, plus whatever is left unread.
	r.Body = struct {
		io.Reader
		io.Closer
	}{io.MultiReader(bytes.NewReader(data), original), original}

	if err != nil || len(data) > maxBodyToParse {
		return "-"
	}

	var fields map[string]json.RawMessage
	if json.Unmarshal(data, &fields) != nil {
		return "-"
	}
	var model string
	if json.Unmarshal(fields["model"], &model) != nil || model == "" {
		return "-"
	}
	return cleanForLog(model)
}

// cleanForLog keeps a model name on one line: control characters and spaces
// become "_" and the length is capped.
func cleanForLog(value string) string {
	cleaned := strings.Map(func(r rune) rune {
		if r <= ' ' || r == 0x7f {
			return '_'
		}
		return r
	}, value)
	if len(cleaned) > maxModelLength {
		cleaned = cleaned[:maxModelLength]
	}
	return cleaned
}
