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
	queue.push(normalizedNotification{
		key:         "NetMapChanged",
		json:        []byte(`{"n":1}`),
		coalescible: true,
	})
	queue.push(normalizedNotification{
		key:         "NetMapChanged",
		json:        []byte(`{"n":2}`),
		coalescible: true,
	})
	payload, ok := queue.pop(context.Background())
	if !ok || string(payload) != `{"n":2}` {
		t.Fatalf("pop = %q, %v; want latest value", payload, ok)
	}
	queue.close()
	if _, ok := queue.pop(context.Background()); ok {
		t.Fatal("closed queue returned an event")
	}
}

func TestNotificationQueuePreservesAuthAndErrorEdges(t *testing.T) {
	queue := newCoalescingNotificationQueue()
	for _, event := range []normalizedNotification{
		{key: "BrowseToURL", json: []byte(`{"url":"a"}`)},
		{key: "Error", json: []byte(`{"error":"a"}`)},
		{key: "BrowseToURL", json: []byte(`{"url":"b"}`)},
		{key: "Error", json: []byte(`{"error":"b"}`)},
	} {
		queue.push(event)
	}
	for _, want := range []string{
		`{"url":"a"}`,
		`{"error":"a"}`,
		`{"url":"b"}`,
		`{"error":"b"}`,
	} {
		got, ok := queue.pop(context.Background())
		if !ok || string(got) != want {
			t.Fatalf("pop = %q, %v; want %q", got, ok, want)
		}
	}
}

func TestNotificationQueueDropsSnapshotsBeforeAuthEdges(t *testing.T) {
	queue := newCoalescingNotificationQueue()
	queue.push(normalizedNotification{
		key:         "HealthChanged",
		json:        []byte(`{"health":true}`),
		coalescible: true,
	})
	for i := 1; i < notificationQueueCapacity; i++ {
		queue.push(normalizedNotification{
			key:  "BrowseToURL",
			json: []byte{byte(i)},
		})
	}
	queue.push(normalizedNotification{
		key:  "Error",
		json: []byte(`{"error":"last"}`),
	})

	for i := 1; i < notificationQueueCapacity; i++ {
		got, ok := queue.pop(context.Background())
		if !ok || len(got) != 1 || got[0] != byte(i) {
			t.Fatalf("edge %d = %v, %v", i, got, ok)
		}
	}
	got, ok := queue.pop(context.Background())
	if !ok || string(got) != `{"error":"last"}` {
		t.Fatalf("last edge = %q, %v", got, ok)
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
	if !events[0].coalescible {
		t.Fatal("backend state snapshot must be coalescible")
	}
	if events[1].coalescible {
		t.Fatal("BrowseToURL edge must never be coalescible")
	}
}
