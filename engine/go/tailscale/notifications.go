//go:build cgo

package main

import (
	"context"
	"encoding/json"
	"sync"
	"sync/atomic"

	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnlocal"
)

const notificationQueueCapacity = 64

type normalizedNotification struct {
	key         string
	json        []byte
	coalescible bool
}

type coalescingNotificationQueue struct {
	mu sync.Mutex

	pending []normalizedNotification
	wake    chan struct{}
	closed  bool
}

func newCoalescingNotificationQueue() *coalescingNotificationQueue {
	return &coalescingNotificationQueue{
		wake: make(chan struct{}, 1),
	}
}

func (queue *coalescingNotificationQueue) push(event normalizedNotification) {
	if event.key == "" || len(event.json) == 0 {
		return
	}
	queue.mu.Lock()
	if queue.closed {
		queue.mu.Unlock()
		return
	}
	event.json = append([]byte(nil), event.json...)
	if event.coalescible {
		for index := len(queue.pending) - 1; index >= 0; index-- {
			queued := queue.pending[index]
			if queued.coalescible && queued.key == event.key {
				copy(queue.pending[index:], queue.pending[index+1:])
				queue.pending = queue.pending[:len(queue.pending)-1]
				break
			}
		}
	}
	if len(queue.pending) == notificationQueueCapacity {
		eviction := -1
		for index, queued := range queue.pending {
			if queued.coalescible {
				eviction = index
				break
			}
		}
		if eviction < 0 {
			if event.coalescible {
				queue.mu.Unlock()
				return
			}
			eviction = 0
		}
		copy(queue.pending[eviction:], queue.pending[eviction+1:])
		queue.pending = queue.pending[:len(queue.pending)-1]
	}
	queue.pending = append(queue.pending, event)
	queue.mu.Unlock()
	select {
	case queue.wake <- struct{}{}:
	default:
	}
}

func (queue *coalescingNotificationQueue) pop(
	ctx context.Context,
) ([]byte, bool) {
	for {
		queue.mu.Lock()
		if len(queue.pending) != 0 {
			event := queue.pending[0]
			copy(queue.pending, queue.pending[1:])
			queue.pending = queue.pending[:len(queue.pending)-1]
			queue.mu.Unlock()
			return event.json, true
		}
		closed := queue.closed
		queue.mu.Unlock()
		if closed {
			return nil, false
		}
		select {
		case <-queue.wake:
		case <-ctx.Done():
			return nil, false
		}
	}
}

func (queue *coalescingNotificationQueue) close() {
	queue.mu.Lock()
	queue.closed = true
	queue.pending = nil
	queue.mu.Unlock()
	select {
	case queue.wake <- struct{}{}:
	default:
	}
}

type notificationWatcher struct {
	mu sync.Mutex

	callbacks         *platformCallbacks
	backend           *ipnlocal.LocalBackend
	generation        uint64
	currentGeneration func() uint64

	cancel         context.CancelFunc
	watcherDone    chan struct{}
	dispatcherDone chan struct{}
	queue          *coalescingNotificationQueue
	enabled        atomic.Bool
}

func (watcher *notificationWatcher) initialize(
	callbacks *platformCallbacks,
	backend *ipnlocal.LocalBackend,
	generation uint64,
	currentGeneration func() uint64,
) {
	watcher.callbacks = callbacks
	watcher.backend = backend
	watcher.generation = generation
	watcher.currentGeneration = currentGeneration
}

func (watcher *notificationWatcher) start() {
	watcher.mu.Lock()
	if watcher.cancel != nil {
		watcher.mu.Unlock()
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	queue := newCoalescingNotificationQueue()
	watcherDone := make(chan struct{})
	dispatcherDone := make(chan struct{})
	watcher.cancel = cancel
	watcher.queue = queue
	watcher.watcherDone = watcherDone
	watcher.dispatcherDone = dispatcherDone
	watcher.enabled.Store(true)
	watcher.mu.Unlock()

	go func() {
		defer close(dispatcherDone)
		for {
			payload, ok := queue.pop(ctx)
			if !ok {
				return
			}
			if !watcher.enabled.Load() ||
				watcher.currentGeneration() != watcher.generation {
				continue
			}
			watcher.callbacks.emitState(payload)
		}
	}()

	go func() {
		defer close(watcherDone)
		mask := ipn.NotifyWatchEngineUpdates |
			ipn.NotifyInitialState |
			ipn.NotifyInitialPrefs |
			ipn.NotifyInitialNetMap |
			ipn.NotifyInitialHealthState |
			ipn.NotifyRateLimit
		watcher.backend.WatchNotifications(
			ctx,
			mask,
			nil,
			func(notification *ipn.Notify) bool {
				if !watcher.enabled.Load() ||
					watcher.currentGeneration() != watcher.generation {
					return false
				}
				for _, event := range normalizeNotification(
					watcher.generation, notification) {
					queue.push(event)
				}
				return true
			},
		)
	}()
}

func (watcher *notificationWatcher) stop() {
	watcher.mu.Lock()
	if watcher.cancel == nil {
		watcher.mu.Unlock()
		return
	}
	cancel := watcher.cancel
	watcherDone := watcher.watcherDone
	dispatcherDone := watcher.dispatcherDone
	queue := watcher.queue
	watcher.cancel = nil
	watcher.watcherDone = nil
	watcher.dispatcherDone = nil
	watcher.queue = nil
	watcher.enabled.Store(false)
	watcher.mu.Unlock()

	cancel()
	<-watcherDone
	queue.close()
	<-dispatcherDone
}

func normalizeNotification(
	generation uint64,
	notification *ipn.Notify,
) []normalizedNotification {
	if notification == nil {
		return nil
	}
	var events []normalizedNotification
	add := func(key string, values map[string]any) {
		values["schema"] = 1
		values["generation"] = generation
		values["type"] = key
		payload, err := json.Marshal(values)
		if err == nil {
			events = append(events, normalizedNotification{
				key:         key,
				json:        payload,
				coalescible: canCoalesceNormalizedNotification(key),
			})
		}
	}

	if notification.State != nil {
		add("BackendStateChanged", map[string]any{
			"state": notification.State.String(),
		})
	}
	if notification.BrowseToURL != nil {
		add("BrowseToURL", map[string]any{
			"url": *notification.BrowseToURL,
		})
	}
	if notification.Prefs != nil {
		add("PrefsChanged", map[string]any{
			"valid": notification.Prefs.Valid(),
		})
	}
	if notification.NetMap != nil {
		add("NetMapChanged", map[string]any{
			"present": true,
		})
	}
	if notification.Engine != nil {
		add("EngineStatusChanged", map[string]any{
			"rxBytes":   notification.Engine.RBytes,
			"txBytes":   notification.Engine.WBytes,
			"livePeers": notification.Engine.NumLive,
			"liveDERPs": notification.Engine.LiveDERPs,
		})
	}
	if notification.Health != nil {
		add("HealthChanged", map[string]any{
			"present": true,
		})
	}
	if notification.LoginFinished != nil {
		add("LoginProfilesChanged", map[string]any{
			"loginFinished": true,
		})
	}
	if notification.ErrMessage != nil {
		message := redactLogMessage(*notification.ErrMessage)
		if len(message) > 1024 {
			message = message[:1024]
		}
		add("Error", map[string]any{
			"message": message,
		})
	}
	return events
}

func canCoalesceNormalizedNotification(key string) bool {
	switch key {
	case "BackendStateChanged",
		"PrefsChanged",
		"NetMapChanged",
		"EngineStatusChanged",
		"HealthChanged",
		"LoginProfilesChanged":
		return true
	case "BrowseToURL", "Error":
		return false
	default:
		return false
	}
}
