//go:build cgo

package main

/*
#include "probe_abi.h"
#include "probe_shim.h"
*/
import "C"

import "unsafe"

func cloneCallbacks(callbacks *C.ts_probe_callbacks) (unsafe.Pointer, int32) {
	if callbacks != nil {
		if callbacks.struct_size < C.TS_PROBE_CALLBACKS_HEADER_SIZE ||
			abiMajor(uint32(callbacks.abi_version)) != C.TS_PROBE_ABI_VERSION_MAJOR {
			return nil, int32(C.TS_PROBE_ABI_MISMATCH)
		}
	}
	copy := C.ts_probe_callbacks_clone(callbacks)
	if copy == nil {
		return nil, int32(C.TS_PROBE_OUT_OF_MEMORY)
	}
	return unsafe.Pointer(copy), int32(C.TS_PROBE_OK)
}

func freeCallbacks(pointer unsafe.Pointer) {
	C.ts_probe_callbacks_free((*C.ts_probe_callbacks)(pointer))
}

func emitLog(pointer unsafe.Pointer, level int32, message string) {
	if pointer == nil || len(message) == 0 {
		return
	}
	bytes := []byte(message)
	C.ts_probe_emit_log(
		(*C.ts_probe_callbacks)(pointer),
		C.int32_t(level),
		(*C.char)(unsafe.Pointer(&bytes[0])),
		C.size_t(len(bytes)),
	)
}

func emitState(pointer unsafe.Pointer, state string) {
	if pointer == nil || len(state) == 0 {
		return
	}
	bytes := []byte(state)
	C.ts_probe_emit_state(
		(*C.ts_probe_callbacks)(pointer),
		(*C.uint8_t)(unsafe.Pointer(&bytes[0])),
		C.size_t(len(bytes)),
	)
}
