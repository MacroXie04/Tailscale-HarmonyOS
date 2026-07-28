//go:build cgo

package main

/*
#include <stdlib.h>
#include <string.h>
#include "abi_shim.h"
*/
import "C"

import (
	"time"
	"unsafe"
)

var (
	engineModeCString   = C.CString(tailscaleEngineMode)
	buildVersionCString = C.CString(tailscaleBuildVersion)
)

func abiMajor(version uint32) uint32 {
	return (version >> 24) & 0xff
}

func engineFromHandle(handle *C.ts_engine) *engineState {
	if handle == nil {
		return nil
	}
	return lookupEngine(uint64(C.ts_harmony_handle_id(handle)))
}

func recoverEngineBoundary(state *engineState, result *C.ts_result) {
	if panicValue := recover(); panicValue != nil {
		if state != nil && state.callbacks != nil {
			state.callbacks.log(
				logLevelError,
				"Tailscale Go panic contained at the C ABI boundary",
			)
		}
		*result = C.ts_result(resultSystemError)
	}
}

func boundedCString(value *C.char, maximum int) (string, int32) {
	if value == nil {
		return "", resultInvalidArgument
	}
	length := int(C.strnlen(value, C.size_t(maximum+1)))
	if length > maximum {
		return "", resultLimitExceeded
	}
	return C.GoStringN(value, C.int(length)), resultOK
}

func allocateResponse(payload []byte) (*C.uint8_t, int32) {
	if len(payload) == 0 {
		return nil, resultOK
	}
	pointer := C.malloc(C.size_t(len(payload)))
	if pointer == nil {
		return nil, resultOutOfMemory
	}
	C.memcpy(pointer, unsafe.Pointer(&payload[0]), C.size_t(len(payload)))
	return (*C.uint8_t)(pointer), resultOK
}

//export ts_abi_version
func ts_abi_version() C.uint32_t {
	return C.uint32_t(C.TS_HARMONY_ABI_VERSION_CURRENT)
}

//export ts_engine_mode_go
func ts_engine_mode_go() *C.char {
	return engineModeCString
}

//export ts_engine_build_version_go
func ts_engine_build_version_go() *C.char {
	return buildVersionCString
}

//export ts_result_string_go
func ts_result_string_go(result C.ts_result) *C.char {
	return (*C.char)(unsafe.Pointer(C.ts_harmony_result_string(result)))
}

//export ts_engine_create_go
func ts_engine_create_go(
	callbacks *C.ts_platform_callbacks,
	stateDirectory *C.char,
	outEngine **C.ts_engine,
) C.ts_result {
	return createEngine(
		callbacks,
		stateDirectory,
		engineRoleVPN,
		outEngine,
	)
}

//export ts_engine_create_v2_go
func ts_engine_create_v2_go(
	callbacks *C.ts_platform_callbacks,
	stateDirectory *C.char,
	role C.ts_engine_role,
	outEngine **C.ts_engine,
) C.ts_result {
	return createEngine(
		callbacks,
		stateDirectory,
		engineRuntimeRole(role),
		outEngine,
	)
}

func createEngine(
	callbacks *C.ts_platform_callbacks,
	stateDirectory *C.char,
	role engineRuntimeRole,
	outEngine **C.ts_engine,
) (result C.ts_result) {
	result = C.ts_result(resultSystemError)
	var state *engineState
	var registeredID uint64
	var callbackCopy *platformCallbacks
	defer func() {
		if panicValue := recover(); panicValue != nil {
			if registeredID != 0 {
				unregisterEngine(registeredID)
			}
			if state != nil {
				_ = state.destroy()
			} else if callbackCopy != nil {
				callbackCopy.close()
			}
			if outEngine != nil {
				*outEngine = nil
			}
			result = C.ts_result(resultSystemError)
		}
	}()
	if outEngine == nil {
		return C.ts_result(resultInvalidArgument)
	}
	*outEngine = nil
	if !validEngineRuntimeRole(role) {
		return C.ts_result(resultInvalidArgument)
	}

	directory := ""
	if stateDirectory != nil {
		var directoryResult int32
		directory, directoryResult = boundedCString(
			stateDirectory, maximumStateDirectoryLength)
		if directoryResult != resultOK {
			return C.ts_result(directoryResult)
		}
	}
	var callbackResult int32
	callbackCopy, callbackResult = clonePlatformCallbacks(callbacks)
	if callbackResult != resultOK {
		return C.ts_result(callbackResult)
	}
	var err error
	state, err = newEngineState(callbackCopy, directory, role)
	if err != nil {
		callbackCopy.close()
		callbackCopy = nil
		return C.ts_result(resultForError(err))
	}
	id := registerEngine(state)
	registeredID = id
	handle := C.ts_harmony_handle_alloc(C.uint64_t(id))
	if handle == nil {
		unregisterEngine(id)
		registeredID = 0
		_ = state.destroy()
		state = nil
		callbackCopy = nil
		return C.ts_result(resultOutOfMemory)
	}
	*outEngine = handle
	registeredID = 0
	state = nil
	callbackCopy = nil
	return C.ts_result(resultOK)
}

//export ts_engine_start
func ts_engine_start(handle *C.ts_engine) (result C.ts_result) {
	result = C.ts_result(resultSystemError)
	state := engineFromHandle(handle)
	defer recoverEngineBoundary(state, &result)
	if state == nil {
		return C.ts_result(resultInvalidArgument)
	}
	return C.ts_result(state.start())
}

//export ts_engine_set_platform_ready
func ts_engine_set_platform_ready(
	handle *C.ts_engine,
	ready C.int32_t,
) (result C.ts_result) {
	result = C.ts_result(resultSystemError)
	state := engineFromHandle(handle)
	defer recoverEngineBoundary(state, &result)
	if state == nil || (ready != 0 && ready != 1) {
		return C.ts_result(resultInvalidArgument)
	}
	return C.ts_result(state.setPlatformReady(ready == 1))
}

//export ts_engine_set_tun_fd
func ts_engine_set_tun_fd(
	handle *C.ts_engine,
	fd C.int,
) (result C.ts_result) {
	result = C.ts_result(resultSystemError)
	state := engineFromHandle(handle)
	defer recoverEngineBoundary(state, &result)
	if state == nil {
		return C.ts_result(resultInvalidArgument)
	}
	return C.ts_result(state.attachTUN(int(fd), defaultTUNMTU))
}

//export ts_engine_attach_tun
func ts_engine_attach_tun(
	handle *C.ts_engine,
	fd C.int,
	mtu C.uint32_t,
) (result C.ts_result) {
	result = C.ts_result(resultSystemError)
	state := engineFromHandle(handle)
	defer recoverEngineBoundary(state, &result)
	if state == nil {
		return C.ts_result(resultInvalidArgument)
	}
	return C.ts_result(state.attachTUN(int(fd), int(mtu)))
}

//export ts_engine_detach_tun
func ts_engine_detach_tun(handle *C.ts_engine) (result C.ts_result) {
	result = C.ts_result(resultSystemError)
	state := engineFromHandle(handle)
	defer recoverEngineBoundary(state, &result)
	if state == nil {
		return C.ts_result(resultInvalidArgument)
	}
	return C.ts_result(state.detachTUN())
}

//export ts_engine_watch_notifications
func ts_engine_watch_notifications(
	handle *C.ts_engine,
	enabled C.int32_t,
) (result C.ts_result) {
	result = C.ts_result(resultSystemError)
	state := engineFromHandle(handle)
	defer recoverEngineBoundary(state, &result)
	if state == nil || (enabled != 0 && enabled != 1) {
		return C.ts_result(resultInvalidArgument)
	}
	return C.ts_result(state.watchNotifications(enabled == 1))
}

//export ts_engine_network_changed
func ts_engine_network_changed(handle *C.ts_engine) (result C.ts_result) {
	result = C.ts_result(resultSystemError)
	state := engineFromHandle(handle)
	defer recoverEngineBoundary(state, &result)
	if state == nil {
		return C.ts_result(resultInvalidArgument)
	}
	return C.ts_result(state.networkChanged(nil))
}

//export ts_engine_network_changed_v2_go
func ts_engine_network_changed_v2_go(
	handle *C.ts_engine,
	snapshotJSON *C.uint8_t,
	snapshotLength C.size_t,
) (result C.ts_result) {
	result = C.ts_result(resultSystemError)
	state := engineFromHandle(handle)
	defer recoverEngineBoundary(state, &result)
	if state == nil || snapshotJSON == nil || snapshotLength == 0 {
		return C.ts_result(resultInvalidArgument)
	}
	if uint64(snapshotLength) > maximumPhysicalNetworkLength {
		return C.ts_result(resultLimitExceeded)
	}
	payload := C.GoBytes(unsafe.Pointer(snapshotJSON), C.int(snapshotLength))
	snapshot, err := parsePhysicalNetworkSnapshot(payload)
	if err != nil {
		return C.ts_result(resultInvalidArgument)
	}
	return C.ts_result(state.networkChanged(&snapshot))
}

//export ts_engine_localapi_go
func ts_engine_localapi_go(
	handle *C.ts_engine,
	method *C.char,
	requestPath *C.char,
	body *C.uint8_t,
	bodyLength C.size_t,
	response **C.uint8_t,
	responseLength *C.size_t,
	statusCode *C.int,
) (result C.ts_result) {
	result = C.ts_result(resultSystemError)
	state := engineFromHandle(handle)
	defer recoverEngineBoundary(state, &result)
	if response != nil {
		*response = nil
	}
	if responseLength != nil {
		*responseLength = 0
	}
	if statusCode != nil {
		*statusCode = 0
	}
	if state == nil || response == nil ||
		responseLength == nil || statusCode == nil {
		return C.ts_result(resultInvalidArgument)
	}
	methodText, methodResult := boundedCString(
		method, maximumLocalAPIMethodLength)
	if methodResult != resultOK {
		return C.ts_result(methodResult)
	}
	pathText, pathResult := boundedCString(
		requestPath, maximumLocalAPIPathLength)
	if pathResult != resultOK {
		return C.ts_result(pathResult)
	}
	if uint64(bodyLength) > maximumLocalAPIBodyLength ||
		(bodyLength != 0 && body == nil) {
		return C.ts_result(resultLimitExceeded)
	}
	var bodyCopy []byte
	if bodyLength != 0 {
		bodyCopy = C.GoBytes(unsafe.Pointer(body), C.int(bodyLength))
	}
	localResult := state.localAPI(
		methodText, pathText, bodyCopy, legacyLocalAPITimeout)
	if localResult.result != resultOK {
		return C.ts_result(localResult.result)
	}
	allocated, allocationResult := allocateResponse(localResult.body)
	if allocationResult != resultOK {
		return C.ts_result(allocationResult)
	}
	*response = allocated
	*responseLength = C.size_t(len(localResult.body))
	*statusCode = C.int(localResult.statusCode)
	return C.ts_result(resultOK)
}

//export ts_engine_localapi_v1_go
func ts_engine_localapi_v1_go(
	handle *C.ts_engine,
	request *C.ts_localapi_request,
	response *C.ts_localapi_response,
) (result C.ts_result) {
	result = C.ts_result(resultSystemError)
	state := engineFromHandle(handle)
	defer recoverEngineBoundary(state, &result)
	if state == nil || request == nil || response == nil {
		return C.ts_result(resultInvalidArgument)
	}
	if request.struct_size < C.TS_LOCALAPI_REQUEST_V1_SIZE ||
		response.struct_size < C.TS_LOCALAPI_RESPONSE_V1_SIZE ||
		abiMajor(uint32(request.abi_version)) != C.TS_HARMONY_ABI_VERSION_MAJOR ||
		abiMajor(uint32(response.abi_version)) != C.TS_HARMONY_ABI_VERSION_MAJOR {
		return C.ts_result(resultABIMismatch)
	}
	response.status_code = 0
	response.response_body = nil
	response.response_body_length = 0
	C.memset(
		unsafe.Pointer(&response.content_type[0]),
		0,
		C.TS_LOCALAPI_CONTENT_TYPE_CAPACITY,
	)
	if uint64(request.method_length) > maximumLocalAPIMethodLength ||
		uint64(request.path_length) > maximumLocalAPIPathLength ||
		uint64(request.body_length) > maximumLocalAPIBodyLength ||
		(request.method_length != 0 && request.method == nil) ||
		(request.path_length != 0 && request.path == nil) ||
		(request.body_length != 0 && request.body == nil) {
		return C.ts_result(resultLimitExceeded)
	}
	methodText := C.GoStringN(request.method, C.int(request.method_length))
	pathText := C.GoStringN(request.path, C.int(request.path_length))
	var bodyCopy []byte
	if request.body_length != 0 {
		bodyCopy = C.GoBytes(
			unsafe.Pointer(request.body), C.int(request.body_length))
	}
	timeout := time.Duration(request.timeout_ms) * time.Millisecond
	localResult := state.localAPI(methodText, pathText, bodyCopy, timeout)
	if localResult.result != resultOK {
		return C.ts_result(localResult.result)
	}
	allocated, allocationResult := allocateResponse(localResult.body)
	if allocationResult != resultOK {
		return C.ts_result(allocationResult)
	}
	response.struct_size = C.TS_LOCALAPI_RESPONSE_V1_SIZE
	response.abi_version = C.TS_HARMONY_ABI_VERSION_CURRENT
	response.status_code = C.int32_t(localResult.statusCode)
	response.response_body = allocated
	response.response_body_length = C.size_t(len(localResult.body))
	contentType := localResult.contentType
	if len(contentType) >= localAPIContentTypeCapacity {
		contentType = contentType[:localAPIContentTypeCapacity-1]
	}
	if len(contentType) != 0 {
		C.memcpy(
			unsafe.Pointer(&response.content_type[0]),
			unsafe.Pointer(unsafe.StringData(contentType)),
			C.size_t(len(contentType)),
		)
	}
	return C.ts_result(resultOK)
}

//export ts_engine_stop
func ts_engine_stop(handle *C.ts_engine) (result C.ts_result) {
	result = C.ts_result(resultSystemError)
	state := engineFromHandle(handle)
	defer recoverEngineBoundary(state, &result)
	if state == nil {
		return C.ts_result(resultInvalidArgument)
	}
	return C.ts_result(state.stop())
}

//export ts_engine_destroy
func ts_engine_destroy(handle **C.ts_engine) (result C.ts_result) {
	result = C.ts_result(resultSystemError)
	var state *engineState
	defer recoverEngineBoundary(state, &result)
	if handle == nil || *handle == nil {
		return C.ts_result(resultOK)
	}
	id := uint64(C.ts_harmony_handle_id(*handle))
	state = lookupEngine(id)
	if state == nil {
		return C.ts_result(resultInvalidArgument)
	}
	if destroyResult := state.destroy(); destroyResult != resultOK {
		return C.ts_result(destroyResult)
	}
	unregisterEngine(id)
	C.ts_harmony_handle_free(*handle)
	*handle = nil
	return C.ts_result(resultOK)
}

//export ts_buffer_free
func ts_buffer_free(buffer unsafe.Pointer) {
	C.free(buffer)
}
