//go:build cgo && openharmony

package main

import "tailscale.com/net/netns"

func installPlatformSocketHook(state *engineState) error {
	netns.SetOpenHarmonyProtectFunc(func(fd int) error {
		// VpnConnection.protect is valid before VpnConnection.create. The
		// native owner must therefore install the platform callbacks and mark
		// them ready before starting LocalBackend. Never permit an initial
		// unprotected bind: it could become a recursive outer socket as soon
		// as a default route is installed.
		if !state.platformReady.Load() {
			return errPlatformNotReady
		}
		return state.callbacks.protectSocket(fd)
	})
	return nil
}

func uninstallPlatformSocketHook() {
	netns.SetOpenHarmonyProtectFunc(nil)
}
