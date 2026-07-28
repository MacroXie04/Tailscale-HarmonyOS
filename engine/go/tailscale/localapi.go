//go:build cgo

package main

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

const legacyLocalAPITimeout = 10 * time.Second

var (
	errLocalAPIResponseLimit = errors.New("LocalAPI response exceeds limit")
	errLocalAPIWriterClosed  = errors.New("LocalAPI response writer closed")
)

type localAPIResult struct {
	statusCode  int
	body        []byte
	contentType string
	result      int32
}

func validateLocalAPIRequest(
	method string,
	requestPath string,
	bodyLength int,
	timeout time.Duration,
) int32 {
	switch method {
	case http.MethodGet, http.MethodHead,
		http.MethodPost, http.MethodPatch, http.MethodDelete:
	default:
		return resultNotSupported
	}
	if len(method) == 0 || len(method) > maximumLocalAPIMethodLength ||
		len(requestPath) == 0 || len(requestPath) > maximumLocalAPIPathLength {
		return resultLimitExceeded
	}
	if bodyLength < 0 || bodyLength > maximumLocalAPIBodyLength {
		return resultLimitExceeded
	}
	if timeout < minimumLocalAPITimeout || timeout > maximumLocalAPITimeout {
		return resultInvalidArgument
	}
	parsed, err := url.ParseRequestURI(requestPath)
	if err != nil ||
		parsed.IsAbs() ||
		parsed.Host != "" ||
		!strings.HasPrefix(parsed.Path, "/localapi/v0/") ||
		strings.Contains(parsed.Path, "\\") ||
		strings.IndexByte(parsed.Path, 0) >= 0 {
		return resultInvalidArgument
	}
	for _, segment := range strings.Split(parsed.Path, "/") {
		decoded, err := url.PathUnescape(segment)
		if err != nil || decoded == "." || decoded == ".." {
			return resultInvalidArgument
		}
	}
	// Watch delivery has a dedicated bounded generation-scoped ABI. Allowing
	// the streaming HTTP form here would bypass its teardown guarantees.
	if parsed.Path == "/localapi/v0/watch-ipn-bus" {
		return resultNotSupported
	}
	return resultOK
}

func (state *engineState) localAPI(
	method string,
	requestPath string,
	body []byte,
	timeout time.Duration,
) localAPIResult {
	if result := validateLocalAPIRequest(
		method, requestPath, len(body), timeout); result != resultOK {
		return localAPIResult{result: result}
	}
	if method != http.MethodGet && method != http.MethodHead &&
		!state.platformReady.Load() {
		return localAPIResult{result: resultPlatformNotReady}
	}

	state.mu.Lock()
	if state.phase != phaseRunning || state.runtime == nil {
		state.mu.Unlock()
		return localAPIResult{result: resultInvalidState}
	}
	runtimeState := state.runtime
	runtimeState.apiCalls.Add(1)
	state.mu.Unlock()

	ctx, cancel := context.WithTimeout(runtimeState.apiContext, timeout)
	defer cancel()
	request, err := http.NewRequestWithContext(
		ctx,
		method,
		requestPath,
		bytes.NewReader(body),
	)
	if err != nil {
		runtimeState.apiCalls.Done()
		return localAPIResult{result: resultInvalidArgument}
	}
	if len(body) != 0 {
		request.Header.Set("Content-Type", "application/json")
	}
	writer := newBoundedResponseWriter(maximumLocalAPIResponseLength)
	done := make(chan struct{})
	go func() {
		defer runtimeState.apiCalls.Done()
		defer close(done)
		runtimeState.handler.ServeHTTP(writer, request)
	}()

	select {
	case <-done:
		status, responseBody, contentType, exceeded := writer.finish()
		if exceeded {
			return localAPIResult{result: resultLimitExceeded}
		}
		return localAPIResult{
			statusCode:  status,
			body:        responseBody,
			contentType: contentType,
			result:      resultOK,
		}
	case <-ctx.Done():
		writer.close()
		if errors.Is(ctx.Err(), context.DeadlineExceeded) {
			return localAPIResult{result: resultTimeout}
		}
		return localAPIResult{result: resultCancelled}
	}
}

type boundedResponseWriter struct {
	mu sync.Mutex

	header      http.Header
	statusCode  int
	body        []byte
	limit       int
	exceeded    bool
	closed      bool
	wroteHeader bool
}

var _ http.ResponseWriter = (*boundedResponseWriter)(nil)

func newBoundedResponseWriter(limit int) *boundedResponseWriter {
	return &boundedResponseWriter{
		header: make(http.Header),
		limit:  limit,
	}
}

func (writer *boundedResponseWriter) Header() http.Header {
	return writer.header
}

func (writer *boundedResponseWriter) WriteHeader(statusCode int) {
	writer.mu.Lock()
	defer writer.mu.Unlock()
	if writer.closed || writer.wroteHeader {
		return
	}
	writer.statusCode = statusCode
	writer.wroteHeader = true
}

func (writer *boundedResponseWriter) Write(payload []byte) (int, error) {
	writer.mu.Lock()
	defer writer.mu.Unlock()
	if writer.closed {
		return 0, errLocalAPIWriterClosed
	}
	if !writer.wroteHeader {
		writer.statusCode = http.StatusOK
		writer.wroteHeader = true
	}
	if len(payload) > writer.limit-len(writer.body) {
		writer.exceeded = true
		return 0, errLocalAPIResponseLimit
	}
	writer.body = append(writer.body, payload...)
	return len(payload), nil
}

func (writer *boundedResponseWriter) finish() (
	statusCode int,
	body []byte,
	contentType string,
	exceeded bool,
) {
	writer.mu.Lock()
	defer writer.mu.Unlock()
	writer.closed = true
	if !writer.wroteHeader {
		writer.statusCode = http.StatusOK
	}
	return writer.statusCode,
		append([]byte(nil), writer.body...),
		writer.header.Get("Content-Type"),
		writer.exceeded
}

func (writer *boundedResponseWriter) close() {
	writer.mu.Lock()
	writer.closed = true
	writer.mu.Unlock()
}
