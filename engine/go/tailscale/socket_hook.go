//go:build cgo

package main

import (
	"errors"
	"sync"
)

var socketHookOwner = struct {
	sync.Mutex
	state *engineState
}{}

func acquirePlatformSocketHook(state *engineState) error {
	socketHookOwner.Lock()
	defer socketHookOwner.Unlock()
	if socketHookOwner.state != nil && socketHookOwner.state != state {
		return errors.New("another Tailscale engine owns the process socket hook")
	}
	if socketHookOwner.state == state {
		return nil
	}
	if err := installPlatformSocketHook(state); err != nil {
		return err
	}
	socketHookOwner.state = state
	return nil
}

func releasePlatformSocketHook(state *engineState) {
	socketHookOwner.Lock()
	defer socketHookOwner.Unlock()
	if socketHookOwner.state != state {
		return
	}
	uninstallPlatformSocketHook()
	socketHookOwner.state = nil
}
