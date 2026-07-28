//go:build cgo && !openharmony && tailscale_engine_host_test

package main

import (
	"encoding/json"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestRealBackendLifecycleLocalAPIAndWatcher(t *testing.T) {
	events := make(chan []byte, 32)
	var (
		logMu sync.Mutex
		logs  []string
	)
	callbacks := &platformCallbacks{
		testLogSink: func(_ int32, message string) {
			logMu.Lock()
			logs = append(logs, message)
			logMu.Unlock()
		},
		testStateSink: func(payload []byte) {
			select {
			case events <- payload:
			default:
			}
		},
	}
	logDetail := func(extra string) string {
		logMu.Lock()
		defer logMu.Unlock()
		return extra + "\n" + strings.Join(logs, "\n")
	}
	hostSocketDenied := func(extra string) bool {
		detail := logDetail(extra)
		return strings.Contains(detail, "operation not permitted") ||
			strings.Contains(detail, "permission denied")
	}
	state, err := newEngineState(callbacks, "", engineRoleVPN)
	if err != nil {
		if hostSocketDenied(err.Error()) {
			t.Skipf("host sandbox forbids the UDP socket required by magicsock: %v", err)
		}
		t.Fatal(err)
	}
	defer func() {
		if result := state.destroy(); result != resultOK {
			t.Errorf("destroy result = %d", result)
		}
	}()

	for cycle := 0; cycle < 2; cycle++ {
		if result := state.start(); result != resultOK {
			if hostSocketDenied("") {
				t.Skipf(
					"host sandbox forbids the UDP socket required by magicsock (result %d)",
					result,
				)
			}
			t.Fatalf(
				"cycle %d start result = %d\n%s",
				cycle,
				result,
				logDetail(""),
			)
		}
		response := state.localAPI(
			http.MethodGet,
			"/localapi/v0/status",
			nil,
			5*time.Second,
		)
		if response.result != resultOK {
			t.Fatalf("cycle %d LocalAPI result = %d", cycle, response.result)
		}
		if response.statusCode != http.StatusOK || len(response.body) == 0 {
			t.Fatalf(
				"cycle %d LocalAPI status/body = %d/%d bytes",
				cycle,
				response.statusCode,
				len(response.body),
			)
		}

		if result := state.watchNotifications(true); result != resultOK {
			t.Fatalf("cycle %d watch start result = %d", cycle, result)
		}
		select {
		case payload := <-events:
			var envelope struct {
				Schema     uint32 `json:"schema"`
				Generation uint64 `json:"generation"`
				Type       string `json:"type"`
			}
			if err := json.Unmarshal(payload, &envelope); err != nil {
				t.Fatal(err)
			}
			if envelope.Schema != 1 ||
				envelope.Generation == 0 ||
				envelope.Type == "" {
				t.Fatalf("bad notification envelope: %s", payload)
			}
		case <-time.After(5 * time.Second):
			t.Fatalf("cycle %d did not receive initial ipn.Notify", cycle)
		}
		if result := state.watchNotifications(false); result != resultOK {
			t.Fatalf("cycle %d watch stop result = %d", cycle, result)
		}
		if result := state.stop(); result != resultOK {
			t.Fatalf("cycle %d stop result = %d", cycle, result)
		}
		if result := state.stop(); result != resultOK {
			t.Fatalf("cycle %d idempotent stop result = %d", cycle, result)
		}
	}
}

func TestHostSocketHookOwnership(t *testing.T) {
	first := &engineState{}
	second := &engineState{}
	if err := acquirePlatformSocketHook(first); err != nil {
		t.Fatal(err)
	}
	if err := acquirePlatformSocketHook(second); err == nil {
		t.Fatal("second engine unexpectedly acquired process-global socket hook")
	}
	releasePlatformSocketHook(first)
	if err := acquirePlatformSocketHook(second); err != nil {
		t.Fatal(err)
	}
	releasePlatformSocketHook(second)
}
