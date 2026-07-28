//go:build cgo && !openharmony && tailscale_engine_host_test

package main

import (
	"tailscale.com/net/netmon"
	"tailscale.com/types/logger"
	"tailscale.com/util/eventbus"
)

func newPlatformMonitor(
	bus *eventbus.Bus,
	_ logger.Logf,
) (*netmon.Monitor, error) {
	// Added by the controlled OpenHarmony patch. This constructor gives the
	// real engine a functioning event-bus client without opening host route
	// monitors. The backend stays WantRunning=false, so this integration test
	// cannot contact a control plane.
	return netmon.NewStaticWithBus(bus), nil
}
