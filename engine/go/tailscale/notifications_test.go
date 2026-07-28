//go:build cgo && !openharmony

package main

import (
	"context"
	"encoding/json"
	"testing"

	"tailscale.com/ipn"
)

func TestNotificationQueueCoalescesLatest(t *testing.T) {
	queue := newCoalescingNotificationQueue()
	queue.push(normalizedNotification{key: "NetMapChanged", json: []byte(`{"n":1}`)})
	queue.push(normalizedNotification{key: "NetMapChanged", json: []byte(`{"n":2}`)})
	payload, ok := queue.pop(context.Background())
	if !ok || string(payload) != `{"n":2}` {
		t.Fatalf("pop = %q, %v; want latest value", payload, ok)
	}
	queue.close()
	if _, ok := queue.pop(context.Background()); ok {
		t.Fatal("closed queue returned an event")
	}
}

func TestNormalizeNotificationUsesStructuredRedactedEvents(t *testing.T) {
	state := ipn.Running
	url := "https://login.tailscale.com/a/example?token=kept-in-process"
	events := normalizeNotification(7, &ipn.Notify{
		State:       &state,
		BrowseToURL: &url,
	})
	if len(events) != 2 {
		t.Fatalf("got %d events, want 2", len(events))
	}
	for _, event := range events {
		var payload map[string]any
		if err := json.Unmarshal(event.json, &payload); err != nil {
			t.Fatal(err)
		}
		if payload["generation"] != float64(7) || payload["schema"] != float64(1) {
			t.Fatalf("bad envelope: %s", event.json)
		}
	}
}
