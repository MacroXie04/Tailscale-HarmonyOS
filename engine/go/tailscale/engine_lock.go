//go:build cgo

package main

/*
#include <errno.h>
#include <stdlib.h>
#include "abi_shim.h"
*/
import "C"

import (
	"errors"
	"fmt"
	"sync"
	"unsafe"
)

const engineLockFileName = ".tailscale-harmony-engine.lock"

var errEngineLocked = errors.New("another Tailscale engine owns the app state")

var exclusiveEngineOwner = struct {
	sync.Mutex
	state *engineState
}{}

func acquireExclusiveEngineLock(
	state *engineState,
	stateDirectory string,
) error {
	exclusiveEngineOwner.Lock()
	defer exclusiveEngineOwner.Unlock()
	if state == nil {
		return errors.New("nil engine lock owner")
	}
	if exclusiveEngineOwner.state != nil {
		return errEngineLocked
	}

	lockFD := -1
	if stateDirectory != "" {
		directory := C.CString(stateDirectory)
		if directory == nil {
			return errors.New("allocate engine lock directory")
		}
		lockFD = int(C.ts_harmony_engine_lock_acquire(directory))
		C.free(unsafe.Pointer(directory))
		if lockFD < 0 {
			lockErrno := -lockFD
			if lockErrno == int(C.EACCES) || lockErrno == int(C.EAGAIN) {
				return errEngineLocked
			}
			return fmt.Errorf("acquire app engine lock: errno %d", lockErrno)
		}
	}

	state.exclusiveLockFD = lockFD
	exclusiveEngineOwner.state = state
	return nil
}

func releaseExclusiveEngineLock(state *engineState) {
	exclusiveEngineOwner.Lock()
	defer exclusiveEngineOwner.Unlock()
	if state == nil || exclusiveEngineOwner.state != state {
		return
	}
	C.ts_harmony_engine_lock_release(C.int(state.exclusiveLockFD))
	state.exclusiveLockFD = -1
	exclusiveEngineOwner.state = nil
}
