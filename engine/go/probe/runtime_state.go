//go:build cgo

package main

/*
#include "probe_abi.h"
*/
import "C"

import (
	"encoding/binary"
	"runtime"
	"sync"
	"sync/atomic"
	"time"
	"unsafe"
)

type probeStatsSnapshot struct {
	running           bool
	calls             uint64
	goroutinesStarted uint64
	goroutinesStopped uint64
	allocations       uint64
	gcCycles          uint64
	packetsRead       uint64
	bytesRead         uint64
	ipv4Packets       uint64
	ipv6Packets       uint64
	malformedPackets  uint64
	lastErrorCode     int32
}

type probeState struct {
	mutex sync.Mutex

	callbacks   unsafe.Pointer
	started     bool
	destroyed   bool
	stopCh      chan struct{}
	workDone    chan struct{}
	readerDone  chan struct{}
	tunFD       int
	cancelRead  int
	cancelWrite int

	running           atomic.Bool
	calls             atomic.Uint64
	goroutinesStarted atomic.Uint64
	goroutinesStopped atomic.Uint64
	allocations       atomic.Uint64
	gcCycles          atomic.Uint64
	packetsRead       atomic.Uint64
	bytesRead         atomic.Uint64
	ipv4Packets       atomic.Uint64
	ipv6Packets       atomic.Uint64
	malformedPackets  atomic.Uint64
	lastErrorCode     atomic.Int32
}

var probeRegistry = struct {
	sync.RWMutex
	nextID uint64
	items  map[uint64]*probeState
}{
	nextID: 1,
	items:  make(map[uint64]*probeState),
}

func newProbeState(callbacks unsafe.Pointer) *probeState {
	return &probeState{
		callbacks:   callbacks,
		tunFD:       -1,
		cancelRead:  -1,
		cancelWrite: -1,
	}
}

func registerProbe(state *probeState) uint64 {
	probeRegistry.Lock()
	defer probeRegistry.Unlock()
	id := probeRegistry.nextID
	probeRegistry.nextID++
	probeRegistry.items[id] = state
	return id
}

func lookupProbe(id uint64) *probeState {
	probeRegistry.RLock()
	defer probeRegistry.RUnlock()
	return probeRegistry.items[id]
}

func unregisterProbe(id uint64) {
	probeRegistry.Lock()
	delete(probeRegistry.items, id)
	probeRegistry.Unlock()
}

func (state *probeState) start() int32 {
	state.mutex.Lock()
	defer state.mutex.Unlock()
	if state.destroyed {
		return int32(C.TS_PROBE_INVALID_STATE)
	}
	if state.started {
		return int32(C.TS_PROBE_ALREADY_RUNNING)
	}
	state.stopCh = make(chan struct{})
	state.workDone = make(chan struct{})
	state.started = true
	state.running.Store(true)
	state.goroutinesStarted.Add(1)
	callbacks := state.callbacks
	go state.workLoop(state.stopCh, state.workDone)
	emitLog(callbacks, 1, "OHOS Go runtime probe started")
	emitState(callbacks, `{"running":true}`)
	return int32(C.TS_PROBE_OK)
}

func (state *probeState) workLoop(stop <-chan struct{}, done chan<- struct{}) {
	defer close(done)
	defer state.goroutinesStopped.Add(1)
	timer := time.NewTicker(25 * time.Millisecond)
	defer timer.Stop()
	for {
		select {
		case <-stop:
			return
		case <-timer.C:
			state.calls.Add(1)
			state.allocations.Add(1)
			buffer := make([]byte, 256)
			buffer[0] = byte(state.calls.Load())
			runtime.KeepAlive(buffer)
		}
	}
}

func (state *probeState) call(operation uint32, input []byte) ([]byte, int32) {
	state.mutex.Lock()
	if !state.started || state.destroyed {
		state.mutex.Unlock()
		return nil, int32(C.TS_PROBE_INVALID_STATE)
	}
	callbacks := state.callbacks
	state.mutex.Unlock()
	state.calls.Add(1)

	switch operation {
	case C.TS_PROBE_OPERATION_ECHO:
		output := make([]byte, len(input))
		copy(output, input)
		state.allocations.Add(1)
		return output, int32(C.TS_PROBE_OK)
	case C.TS_PROBE_OPERATION_STRESS:
		iterations := uint64(1)
		if len(input) == 8 {
			iterations = binary.LittleEndian.Uint64(input)
		} else if len(input) != 0 {
			return nil, int32(C.TS_PROBE_INVALID_ARGUMENT)
		}
		if iterations > 100000 {
			return nil, int32(C.TS_PROBE_LIMIT_EXCEEDED)
		}
		state.runStress(iterations)
		return uint64Payload(iterations), int32(C.TS_PROBE_OK)
	case C.TS_PROBE_OPERATION_CALLBACK:
		emitLog(callbacks, 0, "OHOS Go probe callback cycle")
		emitState(callbacks, `{"callback":"completed"}`)
		return nil, int32(C.TS_PROBE_OK)
	case C.TS_PROBE_OPERATION_PANIC_TEST:
		panic("intentional probe panic containment test")
	default:
		return nil, int32(C.TS_PROBE_NOT_SUPPORTED)
	}
}

func (state *probeState) runStress(iterations uint64) {
	var wait sync.WaitGroup
	for index := uint64(0); index < iterations; index++ {
		state.allocations.Add(1)
		buffer := make([]byte, 4096)
		buffer[0] = byte(index)
		runtime.KeepAlive(buffer)
		if index%100 == 0 {
			runtime.GC()
			state.gcCycles.Add(1)
		}
		// The target gate invokes this workload with 10,000 iterations. One
		// short-lived timer goroutine per ten iterations exercises 1,000
		// goroutine/channel/timer start-stop operations while the existing
		// 100-iteration GC cadence forces exactly 100 collection cycles.
		if index%10 == 0 {
			wait.Add(1)
			state.goroutinesStarted.Add(1)
			go func() {
				defer wait.Done()
				defer state.goroutinesStopped.Add(1)
				timer := time.NewTimer(time.Microsecond)
				<-timer.C
			}()
		}
	}
	wait.Wait()
}

func (state *probeState) stop() int32 {
	state.mutex.Lock()
	if state.destroyed || !state.started {
		state.mutex.Unlock()
		return int32(C.TS_PROBE_OK)
	}
	stopCh := state.stopCh
	workDone := state.workDone
	readerDone := state.readerDone
	cancelWrite := state.cancelWrite
	callbacks := state.callbacks
	state.started = false
	state.stopCh = nil
	state.workDone = nil
	state.mutex.Unlock()

	close(stopCh)
	signalCancellation(cancelWrite)
	<-workDone
	if readerDone != nil {
		<-readerDone
	}

	state.mutex.Lock()
	state.closeReaderDescriptorsLocked()
	state.readerDone = nil
	state.running.Store(false)
	state.mutex.Unlock()
	emitState(callbacks, `{"running":false}`)
	emitLog(callbacks, 1, "OHOS Go runtime probe stopped")
	return int32(C.TS_PROBE_OK)
}

func (state *probeState) destroy() {
	state.mutex.Lock()
	state.destroyed = true
	callbacks := state.callbacks
	state.callbacks = nil
	state.mutex.Unlock()
	freeCallbacks(callbacks)
}

func (state *probeState) releaseCallbacks() {
	state.mutex.Lock()
	callbacks := state.callbacks
	state.callbacks = nil
	state.mutex.Unlock()
	freeCallbacks(callbacks)
}

func (state *probeState) setError(code int32) {
	state.lastErrorCode.Store(code)
}

func (state *probeState) recordPanic() {
	state.setError(int32(C.TS_PROBE_PANIC))
	state.mutex.Lock()
	callbacks := state.callbacks
	state.mutex.Unlock()
	emitLog(callbacks, 3, "Go probe panic contained at C ABI boundary")
}

func (state *probeState) statsSnapshot() probeStatsSnapshot {
	return probeStatsSnapshot{
		running:           state.running.Load(),
		calls:             state.calls.Load(),
		goroutinesStarted: state.goroutinesStarted.Load(),
		goroutinesStopped: state.goroutinesStopped.Load(),
		allocations:       state.allocations.Load(),
		gcCycles:          state.gcCycles.Load(),
		packetsRead:       state.packetsRead.Load(),
		bytesRead:         state.bytesRead.Load(),
		ipv4Packets:       state.ipv4Packets.Load(),
		ipv6Packets:       state.ipv6Packets.Load(),
		malformedPackets:  state.malformedPackets.Load(),
		lastErrorCode:     state.lastErrorCode.Load(),
	}
}
