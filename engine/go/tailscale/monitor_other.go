//go:build cgo && !openharmony && !tailscale_engine_host_test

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
	return netmon.New(bus, logf)
}
