//go:build cgo && openharmony

package main

import "tailscale.com/net/netmon"

func setPhysicalDefaultRouteInterface(interfaceName string) {
	netmon.UpdateLastKnownDefaultRouteInterface(interfaceName)
}
