//go:build cgo && !openharmony

package main

import (
	"net/http"
	"strings"
	"testing"
	"time"
)

func TestValidateLocalAPIRequest(t *testing.T) {
	tests := []struct {
		name    string
		method  string
		path    string
		body    int
		timeout time.Duration
		want    int32
	}{
		{"status", http.MethodGet, "/localapi/v0/status", 0, time.Second, resultOK},
		{"query", http.MethodGet, "/localapi/v0/status?peers=false", 0, time.Second, resultOK},
		{"method", "TRACE", "/localapi/v0/status", 0, time.Second, resultNotSupported},
		{"prefix", http.MethodGet, "/debug/status", 0, time.Second, resultInvalidArgument},
		{"traversal", http.MethodGet, "/localapi/v0/%2e%2e/status", 0, time.Second, resultInvalidArgument},
		{"watch", http.MethodGet, "/localapi/v0/watch-ipn-bus", 0, time.Second, resultNotSupported},
		{"body", http.MethodPost, "/localapi/v0/prefs", maximumLocalAPIBodyLength + 1, time.Second, resultLimitExceeded},
		{"timeout-low", http.MethodGet, "/localapi/v0/status", 0, 99 * time.Millisecond, resultInvalidArgument},
		{"timeout-high", http.MethodGet, "/localapi/v0/status", 0, 61 * time.Second, resultInvalidArgument},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			if got := validateLocalAPIRequest(
				test.method, test.path, test.body, test.timeout); got != test.want {
				t.Fatalf("result = %d, want %d", got, test.want)
			}
		})
	}
}

func TestBoundedResponseWriter(t *testing.T) {
	writer := newBoundedResponseWriter(4)
	writer.Header().Set("Content-Type", "application/json")
	if _, err := writer.Write([]byte("1234")); err != nil {
		t.Fatal(err)
	}
	if _, err := writer.Write([]byte("5")); err != errLocalAPIResponseLimit {
		t.Fatalf("overflow error = %v, want %v", err, errLocalAPIResponseLimit)
	}
	status, body, contentType, exceeded := writer.finish()
	if status != http.StatusOK ||
		string(body) != "1234" ||
		contentType != "application/json" ||
		!exceeded {
		t.Fatalf("finish = %d, %q, %q, %v", status, body, contentType, exceeded)
	}
}

func TestLocalAPIPathLength(t *testing.T) {
	path := "/localapi/v0/" + strings.Repeat("x", maximumLocalAPIPathLength)
	if got := validateLocalAPIRequest(
		http.MethodGet, path, 0, time.Second); got != resultLimitExceeded {
		t.Fatalf("result = %d, want limit exceeded", got)
	}
}
