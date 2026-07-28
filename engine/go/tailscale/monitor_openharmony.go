//go:build cgo && openharmony

package main

import (
	"tailscale.com/net/netmon"
	"tailscale.com/types/logger"
	"tailscale.com/util/eventbus"
)

func newPlatformMonitor(
	bus *eventbus.Bus,
	logf logger.Logf,
) (*netmon.Monitor, error) {
	// The controlled OpenHarmony patch makes this a polling/injected monitor
	// with no netlink or /proc route access. There is deliberately no target
	// fallback: a missing patch fails the cross-build or constructor.
	return netmon.New(bus, logf)
}
