//go:build cgo && !openharmony

package main

// Host tests never establish a platform VPN. Target builds select the
// OpenHarmony implementation, which requires the reviewed netns patch.
func installPlatformSocketHook(*engineState) error {
	return nil
}

func uninstallPlatformSocketHook() {}
