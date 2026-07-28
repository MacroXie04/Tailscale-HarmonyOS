//go:build cgo && openharmony

package main

import "tailscale.com/net/netns"

func installPlatformSocketHook(state *engineState) error {
	netns.SetOpenHarmonyProtectFunc(func(fd int) error {
		// Before platform readiness, LocalAPI writes and persisted active
		// profiles are both gated. Allowing the initial bind mirrors the
		// Android mobile backend; set_platform_ready performs DebugRebind
		// synchronously so every socket used afterward is protected.
		if !state.platformReady.Load() {
			return nil
		}
		return state.callbacks.protectSocket(fd)
	})
	return nil
}

func uninstallPlatformSocketHook() {
	netns.SetOpenHarmonyProtectFunc(nil)
}
