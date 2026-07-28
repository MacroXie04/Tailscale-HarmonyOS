//go:build cgo && openharmony

package main

import "tailscale.com/net/netns"

func installPlatformSocketHook(state *engineState) error {
	netns.SetOpenHarmonyProtectFunc(func(fd int) error {
		// VPN keeps the existing fail-closed VpnConnection.protect path.
		// Authentication owns no app VPN, so protectPhysicalSocket explicitly
		// permits the physical socket without invoking that callback.
		return state.protectPhysicalSocket(fd)
	})
	return nil
}

func uninstallPlatformSocketHook() {
	netns.SetOpenHarmonyProtectFunc(nil)
}
