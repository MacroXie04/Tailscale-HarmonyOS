//go:build cgo

package main

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"sync/atomic"

	"tailscale.com/control/controlclient"
	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnauth"
	"tailscale.com/ipn/ipnlocal"
	"tailscale.com/ipn/localapi"
	"tailscale.com/ipn/store/mem"
	"tailscale.com/net/netmon"
	"tailscale.com/net/tsdial"
	"tailscale.com/tsd"
	"tailscale.com/types/logger"
	"tailscale.com/types/logid"
	"tailscale.com/util/syspolicy/policyclient"
	"tailscale.com/wgengine"
	"tailscale.com/wgengine/netstack"
)

type enginePhase uint8

const (
	phaseCreated enginePhase = iota
	phaseStarting
	phaseRunning
	phaseStopping
	phaseStopped
	phaseDestroyed
)

type backendRuntime struct {
	system   *tsd.System
	monitor  *netmon.Monitor
	dialer   *tsdial.Dialer
	engine   wgengine.Engine
	netstack *netstack.Impl
	backend  *ipnlocal.LocalBackend
	handler  *localapi.Handler
	tun      *detachableTUN
	router   *platformRouter

	apiContext context.Context
	apiCancel  context.CancelFunc
	apiCalls   sync.WaitGroup

	watcher notificationWatcher
}

type engineState struct {
	lifecycle sync.Mutex
	mu        sync.Mutex

	callbacks       *platformCallbacks
	stateDirectory  string
	role            engineRuntimeRole
	stateStore      ipn.StateStore
	secureStore     *callbackStateStore
	logID           logid.PrivateID
	exclusiveLockFD int

	phase         enginePhase
	generation    uint64
	platformReady atomic.Bool
	runtime       *backendRuntime
}

var engineRegistry = struct {
	sync.RWMutex
	nextID uint64
	items  map[uint64]*engineState
}{
	nextID: 1,
	items:  make(map[uint64]*engineState),
}

func newEngineState(
	callbacks *platformCallbacks,
	stateDirectory string,
	role engineRuntimeRole,
) (*engineState, error) {
	if callbacks == nil || !validEngineRuntimeRole(role) {
		return nil, errors.New("invalid engine runtime role")
	}
	logID, err := logid.NewPrivateID()
	if err != nil {
		return nil, fmt.Errorf("create log ID: %w", err)
	}
	state := &engineState{
		callbacks:       callbacks,
		stateDirectory:  stateDirectory,
		role:            role,
		logID:           logID,
		exclusiveLockFD: -1,
		phase:           phaseCreated,
	}
	if callbacks.haveSecureStore() {
		store := &callbackStateStore{callbacks: callbacks}
		state.stateStore = store
		state.secureStore = store
	} else {
		// P3 explicitly permits an identity-free backend. This volatile store
		// is usable only while platformReady is false; mutating LocalAPI calls
		// and platform readiness are rejected without the secure callbacks.
		state.stateStore = new(mem.Store)
	}
	if err := acquireExclusiveEngineLock(state, stateDirectory); err != nil {
		return nil, err
	}
	return state, nil
}

func registerEngine(state *engineState) uint64 {
	engineRegistry.Lock()
	defer engineRegistry.Unlock()
	id := engineRegistry.nextID
	engineRegistry.nextID++
	engineRegistry.items[id] = state
	return id
}

func lookupEngine(id uint64) *engineState {
	engineRegistry.RLock()
	defer engineRegistry.RUnlock()
	return engineRegistry.items[id]
}

func unregisterEngine(id uint64) {
	engineRegistry.Lock()
	delete(engineRegistry.items, id)
	engineRegistry.Unlock()
}

func (state *engineState) logf() logger.Logf {
	return state.callbacks.logger()
}

func (state *engineState) haveRequiredPlatformServices() bool {
	if state.role.isAuthentication() {
		return state.callbacks.haveSecureStore()
	}
	return state.callbacks.havePlatformServices()
}

func (state *engineState) configurePlatformDataPath(
	config *wgengine.Config,
) (*detachableTUN, *platformRouter) {
	if state.role.isAuthentication() {
		// Nil selects Tailscale's in-memory fake device/router/DNS adapters.
		// No OS TUN descriptor or platform route/DNS callback exists in this
		// role, even if a caller accidentally asks LocalBackend to run.
		return nil, nil
	}
	tunDevice := newDetachableTUN(defaultTUNMTU)
	routerAdapter := newPlatformRouter(
		state.callbacks,
		state.platformReady.Load,
	)
	config.Tun = tunDevice
	config.Router = routerAdapter.callback
	config.DNS = routerAdapter.callback
	config.ReconfigureVPN = routerAdapter.reconfigure
	return tunDevice, routerAdapter
}

func (state *engineState) start() int32 {
	state.lifecycle.Lock()
	defer state.lifecycle.Unlock()

	state.mu.Lock()
	switch state.phase {
	case phaseRunning, phaseStarting:
		state.mu.Unlock()
		return resultAlreadyRunning
	case phaseDestroyed:
		state.mu.Unlock()
		return resultInvalidState
	}
	state.phase = phaseStarting
	state.generation++
	generation := state.generation
	state.mu.Unlock()

	runtimeState, err := state.buildBackend(generation)
	if err != nil {
		state.mu.Lock()
		state.phase = phaseStopped
		state.mu.Unlock()
		state.callbacks.log(logLevelError, "Tailscale backend start failed: "+err.Error())
		return resultForError(err)
	}

	state.mu.Lock()
	state.runtime = runtimeState
	state.phase = phaseRunning
	state.mu.Unlock()
	state.callbacks.log(logLevelInfo, "Tailscale backend started")
	return resultOK
}

func (state *engineState) buildBackend(generation uint64) (_ *backendRuntime, retErr error) {
	if err := acquirePlatformSocketHook(state); err != nil {
		return nil, err
	}
	hookOwned := true
	defer func() {
		if retErr != nil && hookOwned {
			releasePlatformSocketHook(state)
		}
	}()

	logf := state.logf()
	system := tsd.NewSystem()
	system.Set(state.stateStore)
	system.Set(policyclient.NoPolicyClient{})

	monitor, err := newPlatformMonitor(system.Bus.Get(), logf)
	if err != nil {
		system.Bus.Get().Close()
		return nil, fmt.Errorf("create network monitor: %w", err)
	}
	monitorOwned := true
	defer func() {
		if retErr != nil && monitorOwned {
			_ = monitor.Close()
			system.Bus.Get().Close()
		}
	}()

	dialer := new(tsdial.Dialer)
	engineConfig := wgengine.Config{
		Dialer:        dialer,
		SetSubsystem:  system.Set,
		NetMon:        monitor,
		HealthTracker: system.HealthTracker.Get(),
		Metrics:       system.UserMetricsRegistry(),
		EventBus:      system.Bus.Get(),
		ExtraRootCAs:  system.ExtraRootCAs,
	}
	tunDevice, routerAdapter :=
		state.configurePlatformDataPath(&engineConfig)

	engine, err := wgengine.NewUserspaceEngine(logf, engineConfig)
	if err != nil {
		return nil, fmt.Errorf("create userspace engine: %w", err)
	}
	engineOwned := true
	defer func() {
		if retErr != nil && engineOwned {
			engine.Close()
		}
	}()
	system.Set(engine)

	var netstackImpl *netstack.Impl
	if !state.role.isAuthentication() {
		netstackImpl, err = netstack.Create(
			logf,
			system.Tun.Get(),
			engine,
			system.MagicSock.Get(),
			dialer,
			system.DNSManager.Get(),
			system.ProxyMapper(),
		)
		if err != nil {
			return nil, fmt.Errorf("create netstack: %w", err)
		}
		system.Set(netstackImpl)
		// HarmonyOS is a client. The kernel/VpnConnection path owns local IPs,
		// and this app must not advertise itself as an exit/subnet router.
		netstackImpl.ProcessLocalIPs = false
		netstackImpl.ProcessSubnets = false
	}
	system.NetstackRouter.Set(false)

	if tunDevice != nil {
		system.Tun.Get().Start()
	}
	localBackend, err := ipnlocal.NewLocalBackend(
		logf,
		state.logID.Public(),
		system,
		controlclient.LocalBackendStartKeyOSNeutral,
	)
	if err != nil {
		return nil, fmt.Errorf("create LocalBackend: %w", err)
	}
	if netstackImpl != nil {
		if err := netstackImpl.Start(localBackend); err != nil {
			localBackend.Shutdown()
			engineOwned = false
			return nil, fmt.Errorf("start netstack: %w", err)
		}
	}

	handler := localapi.NewHandler(localapi.HandlerConfig{
		Actor:    ipnauth.Self,
		Backend:  localBackend,
		Logf:     logf,
		LogID:    state.logID.Public(),
		EventBus: system.Bus.Get(),
	})
	handler.PermitRead = true
	// The ABI performs the platform-ready write gate before entering Handler.
	handler.PermitWrite = true

	apiContext, apiCancel := context.WithCancel(context.Background())
	runtimeState := &backendRuntime{
		system:     system,
		monitor:    monitor,
		dialer:     dialer,
		engine:     engine,
		netstack:   netstackImpl,
		backend:    localBackend,
		handler:    handler,
		tun:        tunDevice,
		router:     routerAdapter,
		apiContext: apiContext,
		apiCancel:  apiCancel,
	}
	runtimeState.watcher.initialize(
		state.callbacks,
		localBackend,
		generation,
		func() uint64 {
			state.mu.Lock()
			defer state.mu.Unlock()
			return state.generation
		},
	)

	if state.secureStore != nil &&
		state.secureStore.observedExisting.Load() &&
		!state.platformReady.Load() {
		localBackend.Shutdown()
		engineOwned = false
		_ = monitor.Close()
		monitorOwned = false
		system.Bus.Get().Close()
		apiCancel()
		return nil, errPlatformNotReady
	}
	if err := localBackend.Start(ipn.Options{}); err != nil {
		localBackend.Shutdown()
		engineOwned = false
		_ = monitor.Close()
		monitorOwned = false
		system.Bus.Get().Close()
		apiCancel()
		return nil, fmt.Errorf("start LocalBackend: %w", err)
	}

	engineOwned = false
	monitorOwned = false
	hookOwned = false
	return runtimeState, nil
}

func (state *engineState) stop() int32 {
	state.lifecycle.Lock()
	defer state.lifecycle.Unlock()
	return state.stopLocked()
}

func (state *engineState) stopLocked() int32 {
	state.mu.Lock()
	if state.phase == phaseDestroyed {
		state.mu.Unlock()
		return resultInvalidState
	}
	if state.runtime == nil {
		state.phase = phaseStopped
		state.platformReady.Store(false)
		state.mu.Unlock()
		return resultOK
	}
	state.phase = phaseStopping
	state.generation++
	runtimeState := state.runtime
	state.runtime = nil
	state.platformReady.Store(false)
	state.mu.Unlock()

	runtimeState.watcher.stop()
	runtimeState.apiCancel()
	runtimeState.apiCalls.Wait()
	if runtimeState.tun != nil {
		_ = runtimeState.tun.detach()
	}
	runtimeState.backend.Shutdown()
	_ = runtimeState.monitor.Close()
	runtimeState.system.Bus.Get().Close()
	releasePlatformSocketHook(state)

	state.mu.Lock()
	if state.phase != phaseDestroyed {
		state.phase = phaseStopped
	}
	state.mu.Unlock()
	state.callbacks.log(logLevelInfo, "Tailscale backend stopped")
	return resultOK
}

func (state *engineState) destroy() int32 {
	state.lifecycle.Lock()
	defer state.lifecycle.Unlock()

	if result := state.stopLockedWithoutLifecycle(); result != resultOK {
		return result
	}
	state.mu.Lock()
	state.phase = phaseDestroyed
	state.generation++
	state.mu.Unlock()
	state.callbacks.close()
	releaseExclusiveEngineLock(state)
	return resultOK
}

func (state *engineState) stopLockedWithoutLifecycle() int32 {
	// destroy already owns lifecycle; keep the stop implementation in one
	// place without attempting to lock the non-reentrant mutex again.
	state.mu.Lock()
	if state.phase == phaseDestroyed {
		state.mu.Unlock()
		return resultOK
	}
	if state.runtime == nil {
		state.phase = phaseStopped
		state.platformReady.Store(false)
		state.mu.Unlock()
		return resultOK
	}
	state.phase = phaseStopping
	state.generation++
	runtimeState := state.runtime
	state.runtime = nil
	state.platformReady.Store(false)
	state.mu.Unlock()

	runtimeState.watcher.stop()
	runtimeState.apiCancel()
	runtimeState.apiCalls.Wait()
	if runtimeState.tun != nil {
		_ = runtimeState.tun.detach()
	}
	runtimeState.backend.Shutdown()
	_ = runtimeState.monitor.Close()
	runtimeState.system.Bus.Get().Close()
	releasePlatformSocketHook(state)
	return resultOK
}

func (state *engineState) runningRuntime() (*backendRuntime, int32) {
	state.mu.Lock()
	defer state.mu.Unlock()
	if state.phase != phaseRunning || state.runtime == nil {
		return nil, resultInvalidState
	}
	return state.runtime, resultOK
}

func (state *engineState) setPlatformReady(ready bool) int32 {
	state.lifecycle.Lock()
	defer state.lifecycle.Unlock()

	if ready && !state.haveRequiredPlatformServices() {
		return resultPlatformNotReady
	}
	state.mu.Lock()
	if state.phase == phaseDestroyed {
		state.mu.Unlock()
		return resultInvalidState
	}
	runtimeState := state.runtime
	state.platformReady.Store(ready)
	state.mu.Unlock()

	if runtimeState == nil {
		return resultOK
	}
	if !ready {
		if runtimeState.tun != nil {
			_ = runtimeState.tun.detach()
		}
		runtimeState.system.MagicSock.Get().SetNetworkUp(false)
		runtimeState.backend.DisconnectControl()
		return resultOK
	}
	if runtimeState.router != nil {
		if err := runtimeState.router.reconfigure(); err != nil {
			state.platformReady.Store(false)
			return resultForError(err)
		}
	}
	runtimeState.backend.DebugRebind()
	runtimeState.monitor.InjectEvent()
	return resultOK
}

func (state *engineState) attachTUN(fd int, mtu int) int32 {
	state.lifecycle.Lock()
	defer state.lifecycle.Unlock()

	if fd < 0 || mtu < 576 || mtu > 65535 {
		return resultInvalidArgument
	}
	if state.role.isAuthentication() {
		return resultNotSupported
	}
	runtimeState, result := state.runningRuntime()
	if result != resultOK {
		return result
	}
	duplicate, err := duplicateDescriptor(fd)
	if err != nil {
		return resultSystemError
	}
	child, err := newFDTUN(duplicate, mtu)
	if err != nil {
		closeDescriptor(duplicate)
		return resultInvalidArgument
	}
	if err := runtimeState.tun.attach(child); err != nil {
		_ = child.Close()
		return resultSystemError
	}
	return resultOK
}

func (state *engineState) detachTUN() int32 {
	state.lifecycle.Lock()
	defer state.lifecycle.Unlock()

	if state.role.isAuthentication() {
		return resultNotSupported
	}
	runtimeState, result := state.runningRuntime()
	if result != resultOK {
		return result
	}
	if err := runtimeState.tun.detach(); err != nil {
		return resultSystemError
	}
	return resultOK
}

func (state *engineState) watchNotifications(enabled bool) int32 {
	state.lifecycle.Lock()
	defer state.lifecycle.Unlock()

	runtimeState, result := state.runningRuntime()
	if result != resultOK {
		return result
	}
	if enabled {
		if !state.callbacks.haveStateChanged() {
			return resultNotSupported
		}
		runtimeState.watcher.start()
	} else {
		runtimeState.watcher.stop()
	}
	return resultOK
}

func (state *engineState) networkChanged(snapshot *physicalNetworkSnapshot) int32 {
	state.lifecycle.Lock()
	defer state.lifecycle.Unlock()

	runtimeState, result := state.runningRuntime()
	if result != resultOK {
		return result
	}
	if snapshot == nil {
		runtimeState.monitor.InjectEvent()
		return resultOK
	}
	if runtimeState.router == nil {
		updatePhysicalDefaultRouteInterface(snapshot.interfaceName)
		runtimeState.monitor.InjectEvent()
	} else {
		applyPhysicalNetworkSnapshot(
			*snapshot,
			runtimeState.router,
			runtimeState.monitor.InjectEvent,
		)
	}
	return resultOK
}

func resultForError(err error) int32 {
	if err == nil {
		return resultOK
	}
	if errors.Is(err, errPlatformNotReady) {
		return resultPlatformNotReady
	}
	if errors.Is(err, errSecureStore) {
		return resultSecureStoreError
	}
	if errors.Is(err, errEngineLocked) {
		return resultAlreadyRunning
	}
	var callbackError *platformError
	if errors.As(err, &callbackError) {
		switch callbackError.result {
		case resultPlatformNotReady:
			return resultPlatformNotReady
		case resultSecureStoreError:
			return resultSecureStoreError
		case resultInvalidArgument:
			return resultInvalidArgument
		case resultNotSupported:
			return resultNotSupported
		}
	}
	return resultSystemError
}
