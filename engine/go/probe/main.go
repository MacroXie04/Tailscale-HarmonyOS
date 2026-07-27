//go:build cgo

// The probe validates the OHOS Go runtime and C ABI. It deliberately contains
// no Tailscale engine, authentication, key management, or forwarding logic.
package main

/*
#include <stdlib.h>
#include <string.h>
#include "probe_abi.h"
#include "probe_shim.h"
*/
import "C"

import (
	"encoding/binary"
	"runtime"
	"unsafe"
)

const maximumInputLength = 1024 * 1024

var (
	targetOS           = "unconfigured"
	targetArchitecture = runtime.GOARCH
	runtimeIndicator   = "unconfigured"
	buildCommit        = "unknown"
	patchManifestHash  = "unknown"

	runtimeVersionCString   = C.CString(runtime.Version())
	targetOSCString         = C.CString(targetOS)
	targetArchCString       = C.CString(targetArchitecture)
	runtimeIndicatorCString = C.CString(runtimeIndicator)
	buildCommitCString      = C.CString(buildCommit)
	patchHashCString        = C.CString(patchManifestHash)
)

//export ts_probe_abi_version
func ts_probe_abi_version() C.uint32_t {
	return C.uint32_t(C.TS_PROBE_ABI_VERSION_CURRENT)
}

//export ts_probe_runtime_version
func ts_probe_runtime_version() *C.char {
	return runtimeVersionCString
}

//export ts_probe_target_os
func ts_probe_target_os() *C.char {
	return targetOSCString
}

//export ts_probe_target_architecture
func ts_probe_target_architecture() *C.char {
	return targetArchCString
}

//export ts_probe_runtime_indicator
func ts_probe_runtime_indicator() *C.char {
	return runtimeIndicatorCString
}

//export ts_probe_build_commit
func ts_probe_build_commit() *C.char {
	return buildCommitCString
}

//export ts_probe_patch_manifest_hash
func ts_probe_patch_manifest_hash() *C.char {
	return patchHashCString
}

//export ts_probe_result_string
func ts_probe_result_string(result C.ts_probe_result) *C.char {
	return C.ts_probe_result_string_impl(result)
}

//export ts_probe_create
func ts_probe_create(callbacks *C.ts_probe_callbacks, outProbe **C.ts_probe) (result C.ts_probe_result) {
	result = C.TS_PROBE_SYSTEM_ERROR
	defer func() {
		if recover() != nil {
			if outProbe != nil {
				*outProbe = nil
			}
			result = C.TS_PROBE_PANIC
		}
	}()

	if outProbe == nil {
		return C.TS_PROBE_INVALID_ARGUMENT
	}
	*outProbe = nil
	callbackCopy, callbackResult := cloneCallbacks(callbacks)
	if callbackResult != int32(C.TS_PROBE_OK) {
		return C.ts_probe_result(callbackResult)
	}

	state := newProbeState(callbackCopy)
	id := registerProbe(state)
	handle := C.ts_probe_handle_alloc(C.uint64_t(id))
	if handle == nil {
		unregisterProbe(id)
		state.releaseCallbacks()
		return C.TS_PROBE_OUT_OF_MEMORY
	}
	*outProbe = handle
	return C.TS_PROBE_OK
}

//export ts_probe_start
func ts_probe_start(handle *C.ts_probe) (result C.ts_probe_result) {
	result = C.TS_PROBE_SYSTEM_ERROR
	state := probeFromHandle(handle)
	defer recoverBoundary(state, &result)
	if state == nil {
		return C.TS_PROBE_INVALID_ARGUMENT
	}
	return C.ts_probe_result(state.start())
}

//export ts_probe_call
func ts_probe_call(
	handle *C.ts_probe,
	operation C.uint32_t,
	input *C.uint8_t,
	inputLength C.size_t,
	output **C.uint8_t,
	outputLength *C.size_t,
) (result C.ts_probe_result) {
	result = C.TS_PROBE_SYSTEM_ERROR
	state := probeFromHandle(handle)
	defer recoverBoundary(state, &result)

	if output != nil {
		*output = nil
	}
	if outputLength != nil {
		*outputLength = 0
	}
	if state == nil || output == nil || outputLength == nil {
		return C.TS_PROBE_INVALID_ARGUMENT
	}
	if uint64(inputLength) > maximumInputLength {
		return C.TS_PROBE_LIMIT_EXCEEDED
	}
	if inputLength != 0 && input == nil {
		return C.TS_PROBE_INVALID_ARGUMENT
	}

	var payload []byte
	if inputLength != 0 {
		payload = C.GoBytes(unsafe.Pointer(input), C.int(inputLength))
	}
	produced, callResult := state.call(uint32(operation), payload)
	if callResult != int32(C.TS_PROBE_OK) {
		return C.ts_probe_result(callResult)
	}
	if len(produced) == 0 {
		return C.TS_PROBE_OK
	}
	allocated := C.malloc(C.size_t(len(produced)))
	if allocated == nil {
		state.setError(int32(C.TS_PROBE_OUT_OF_MEMORY))
		return C.TS_PROBE_OUT_OF_MEMORY
	}
	C.memcpy(allocated, unsafe.Pointer(&produced[0]), C.size_t(len(produced)))
	*output = (*C.uint8_t)(allocated)
	*outputLength = C.size_t(len(produced))
	return C.TS_PROBE_OK
}

//export ts_probe_set_tun_fd
func ts_probe_set_tun_fd(handle *C.ts_probe, tunFD C.int) (result C.ts_probe_result) {
	result = C.TS_PROBE_SYSTEM_ERROR
	state := probeFromHandle(handle)
	defer recoverBoundary(state, &result)
	if state == nil || tunFD < 0 {
		return C.TS_PROBE_INVALID_ARGUMENT
	}
	return C.ts_probe_result(state.attachTun(int(tunFD)))
}

//export ts_probe_get_stats
func ts_probe_get_stats(handle *C.ts_probe, stats *C.ts_probe_stats) (result C.ts_probe_result) {
	result = C.TS_PROBE_SYSTEM_ERROR
	state := probeFromHandle(handle)
	defer recoverBoundary(state, &result)
	if state == nil || stats == nil {
		return C.TS_PROBE_INVALID_ARGUMENT
	}
	if stats.struct_size < C.TS_PROBE_STATS_HEADER_SIZE ||
		abiMajor(uint32(stats.abi_version)) != C.TS_PROBE_ABI_VERSION_MAJOR {
		return C.TS_PROBE_ABI_MISMATCH
	}

	snapshot := state.statsSnapshot()
	callerSize := C.size_t(stats.struct_size)
	var filled C.ts_probe_stats
	filled.struct_size = C.TS_PROBE_STATS_V1_SIZE
	filled.abi_version = C.TS_PROBE_ABI_VERSION_CURRENT
	filled.calls = C.uint64_t(snapshot.calls)
	filled.goroutines_started = C.uint64_t(snapshot.goroutinesStarted)
	filled.goroutines_stopped = C.uint64_t(snapshot.goroutinesStopped)
	filled.allocations = C.uint64_t(snapshot.allocations)
	filled.gc_cycles = C.uint64_t(snapshot.gcCycles)
	filled.packets_read = C.uint64_t(snapshot.packetsRead)
	filled.bytes_read = C.uint64_t(snapshot.bytesRead)
	filled.ipv4_packets = C.uint64_t(snapshot.ipv4Packets)
	filled.ipv6_packets = C.uint64_t(snapshot.ipv6Packets)
	filled.malformed_packets = C.uint64_t(snapshot.malformedPackets)
	filled.last_error_code = C.int32_t(snapshot.lastErrorCode)
	if snapshot.running {
		filled.running = 1
	}
	copySize := callerSize
	if copySize > C.size_t(C.TS_PROBE_STATS_V1_SIZE) {
		copySize = C.size_t(C.TS_PROBE_STATS_V1_SIZE)
	}
	C.memcpy(unsafe.Pointer(stats), unsafe.Pointer(&filled), copySize)
	return C.TS_PROBE_OK
}

//export ts_probe_stop
func ts_probe_stop(handle *C.ts_probe) (result C.ts_probe_result) {
	result = C.TS_PROBE_SYSTEM_ERROR
	state := probeFromHandle(handle)
	defer recoverBoundary(state, &result)
	if state == nil {
		return C.TS_PROBE_INVALID_ARGUMENT
	}
	return C.ts_probe_result(state.stop())
}

//export ts_probe_destroy
func ts_probe_destroy(handle **C.ts_probe) (result C.ts_probe_result) {
	result = C.TS_PROBE_SYSTEM_ERROR
	var state *probeState
	defer recoverBoundary(state, &result)
	if handle == nil || *handle == nil {
		return C.TS_PROBE_OK
	}
	id := uint64(C.ts_probe_handle_id(*handle))
	state = lookupProbe(id)
	if state == nil {
		return C.TS_PROBE_INVALID_ARGUMENT
	}
	if stopResult := state.stop(); stopResult != int32(C.TS_PROBE_OK) {
		return C.ts_probe_result(stopResult)
	}
	unregisterProbe(id)
	state.destroy()
	C.ts_probe_handle_free(*handle)
	*handle = nil
	return C.TS_PROBE_OK
}

//export ts_probe_buffer_free
func ts_probe_buffer_free(buffer unsafe.Pointer) {
	C.free(buffer)
}

func recoverBoundary(state *probeState, result *C.ts_probe_result) {
	if recovered := recover(); recovered != nil {
		if state != nil {
			state.recordPanic()
		}
		*result = C.TS_PROBE_PANIC
	}
}

func probeFromHandle(handle *C.ts_probe) *probeState {
	if handle == nil {
		return nil
	}
	return lookupProbe(uint64(C.ts_probe_handle_id(handle)))
}

func abiMajor(version uint32) uint32 {
	return (version >> 24) & 0xff
}

func uint64Payload(value uint64) []byte {
	output := make([]byte, 8)
	binary.LittleEndian.PutUint64(output, value)
	return output
}

func main() {}
