//go:build cgo && !openharmony

package main

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"sync/atomic"
	"testing"

	"tailscale.com/wgengine"
)

const engineLockTestDirectoryEnvironment = "TS_HARMONY_ENGINE_LOCK_TEST_DIRECTORY"

func TestAuthenticationRoleOmitsPlatformVPNDataPath(t *testing.T) {
	state := &engineState{
		callbacks: &platformCallbacks{},
		role:      engineRoleAuthentication,
	}
	config := wgengine.Config{}
	tunDevice, routerAdapter := state.configurePlatformDataPath(&config)
	if tunDevice != nil || routerAdapter != nil ||
		config.Tun != nil || config.Router != nil ||
		config.DNS != nil || config.ReconfigureVPN != nil {
		t.Fatal("authentication role installed a TUN, router, DNS, or VPN callback")
	}
	if result := state.attachTUN(0, defaultTUNMTU); result != resultNotSupported {
		t.Fatalf("authentication TUN attach result = %d", result)
	}
	if result := state.detachTUN(); result != resultNotSupported {
		t.Fatalf("authentication TUN detach result = %d", result)
	}
}

func TestAuthenticationRoleUsesDirectPhysicalSockets(t *testing.T) {
	var protected atomic.Int32
	callbacks := &platformCallbacks{
		testProtectSink: func(int) error {
			protected.Add(1)
			return nil
		},
	}
	authentication := &engineState{
		callbacks: callbacks,
		role:      engineRoleAuthentication,
	}
	if err := authentication.protectPhysicalSocket(42); err != nil {
		t.Fatalf("authentication physical socket failed: %v", err)
	}
	if protected.Load() != 0 {
		t.Fatal("authentication invoked VpnConnection.protect")
	}

	vpn := &engineState{callbacks: callbacks, role: engineRoleVPN}
	if err := vpn.protectPhysicalSocket(42); !errors.Is(err, errPlatformNotReady) {
		t.Fatalf("unready VPN socket result = %v", err)
	}
	vpn.platformReady.Store(true)
	if err := vpn.protectPhysicalSocket(42); err != nil {
		t.Fatalf("ready VPN socket failed: %v", err)
	}
	if protected.Load() != 1 {
		t.Fatalf("VPN protect calls = %d, want 1", protected.Load())
	}
}

func TestAuthenticationPlatformReadinessNeedsOnlySecureStore(t *testing.T) {
	callbacks := &platformCallbacks{testHaveSecureStore: true}
	authentication := &engineState{
		callbacks: callbacks,
		role:      engineRoleAuthentication,
	}
	if !authentication.haveRequiredPlatformServices() {
		t.Fatal("authentication rejected an available secure store")
	}
	vpn := &engineState{callbacks: callbacks, role: engineRoleVPN}
	if vpn.haveRequiredPlatformServices() {
		t.Fatal("VPN accepted secure storage without protect/reconfigure callbacks")
	}
}

func TestExclusiveEngineLockHeldUntilDestroy(t *testing.T) {
	directory := t.TempDir()
	first, err := newEngineState(
		&platformCallbacks{},
		directory,
		engineRoleAuthentication,
	)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_ = first.destroy()
	})

	if _, err := newEngineState(
		&platformCallbacks{},
		directory,
		engineRoleVPN,
	); !errors.Is(err, errEngineLocked) {
		t.Fatalf("same-process lock conflict = %v", err)
	}
	runEngineLockHelper(t, directory, true)

	if result := first.stop(); result != resultOK {
		t.Fatalf("stop result = %d", result)
	}
	runEngineLockHelper(t, directory, true)

	lockInfo, err := os.Stat(filepath.Join(directory, engineLockFileName))
	if err != nil {
		t.Fatal(err)
	}
	if lockInfo.Mode().Perm() != 0o600 {
		t.Fatalf("lock mode = %o, want 600", lockInfo.Mode().Perm())
	}

	if result := first.destroy(); result != resultOK {
		t.Fatalf("destroy result = %d", result)
	}
	runEngineLockHelper(t, directory, false)
}

func TestExclusiveEngineLockSubprocess(t *testing.T) {
	directory := os.Getenv(engineLockTestDirectoryEnvironment)
	if directory == "" {
		return
	}
	state, err := newEngineState(
		&platformCallbacks{},
		directory,
		engineRoleAuthentication,
	)
	if err != nil {
		if errors.Is(err, errEngineLocked) {
			os.Exit(23)
		}
		t.Fatal(err)
	}
	if result := state.destroy(); result != resultOK {
		t.Fatalf("destroy result = %d", result)
	}
}

func runEngineLockHelper(t *testing.T, directory string, wantLocked bool) {
	t.Helper()
	command := exec.Command(
		os.Args[0],
		"-test.run=^TestExclusiveEngineLockSubprocess$",
	)
	command.Env = append(
		os.Environ(),
		engineLockTestDirectoryEnvironment+"="+directory,
	)
	err := command.Run()
	if wantLocked {
		var exitError *exec.ExitError
		if !errors.As(err, &exitError) || exitError.ExitCode() != 23 {
			t.Fatalf("cross-process lock conflict = %v", err)
		}
		return
	}
	if err != nil {
		t.Fatalf("cross-process lock after destroy = %v", err)
	}
}
