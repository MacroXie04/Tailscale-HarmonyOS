//go:build cgo

package main

/*
#include <stdlib.h>
#include "abi_shim.h"
*/
import "C"

import (
	"errors"
	"fmt"
	"strings"
	"sync/atomic"
	"syscall"
	"unsafe"

	"tailscale.com/ipn"
	"tailscale.com/types/logger"
)

const (
	maximumLogLength         = 4096
	maximumSecureStateLength = 16 * 1024 * 1024
)

var (
	errPlatformNotReady = errors.New("HarmonyOS platform is not ready")
	errSecureStore      = errors.New("HarmonyOS secure state store failed")
)

type platformError struct {
	result int32
	op     string
}

func (err *platformError) Error() string {
	return fmt.Sprintf("%s: %s", err.op, resultText(err.result))
}

type platformCallbacks struct {
	pointer unsafe.Pointer

	// Go sinks are used only by host unit tests. Production callbacks always
	// live in the C-owned prefix copied by clonePlatformCallbacks.
	testLogSink          func(int32, string)
	testStateSink        func([]byte)
	testProtectSink      func(int) error
	testReconfigureSink  func([]byte, []byte) error
	testSecureSetSink    func(string, []byte) int32
	testSecureDeleteSink func(string) int32
	testHaveSecureStore  bool
}

func clonePlatformCallbacks(callbacks *C.ts_platform_callbacks) (*platformCallbacks, int32) {
	if callbacks != nil {
		if callbacks.struct_size < C.TS_PLATFORM_CALLBACKS_HEADER_SIZE ||
			abiMajor(uint32(callbacks.abi_version)) != C.TS_HARMONY_ABI_VERSION_MAJOR {
			return nil, int32(C.TS_RESULT_ABI_MISMATCH)
		}
	}
	copy := C.ts_harmony_callbacks_clone(callbacks)
	if copy == nil {
		return nil, int32(C.TS_RESULT_OUT_OF_MEMORY)
	}
	return &platformCallbacks{pointer: unsafe.Pointer(copy)}, int32(C.TS_RESULT_OK)
}

func (callbacks *platformCallbacks) cPointer() *C.ts_platform_callbacks {
	if callbacks == nil || callbacks.pointer == nil {
		return nil
	}
	return (*C.ts_platform_callbacks)(callbacks.pointer)
}

func (callbacks *platformCallbacks) close() {
	if callbacks == nil || callbacks.pointer == nil {
		return
	}
	C.ts_harmony_callbacks_free(callbacks.cPointer())
	callbacks.pointer = nil
}

func (callbacks *platformCallbacks) havePlatformServices() bool {
	pointer := callbacks.cPointer()
	return C.ts_harmony_callbacks_have_protect(pointer) != 0 &&
		C.ts_harmony_callbacks_have_reconfigure(pointer) != 0 &&
		callbacks.haveSecureStore()
}

func (callbacks *platformCallbacks) haveSecureStore() bool {
	if callbacks != nil && callbacks.testHaveSecureStore {
		return true
	}
	return C.ts_harmony_callbacks_have_secure_store(callbacks.cPointer()) != 0
}

func (callbacks *platformCallbacks) haveStateChanged() bool {
	if callbacks != nil && callbacks.testStateSink != nil {
		return true
	}
	return C.ts_harmony_callbacks_have_state_changed(callbacks.cPointer()) != 0
}

func (callbacks *platformCallbacks) logger() logger.Logf {
	return func(format string, args ...any) {
		callbacks.log(int32(C.TS_LOG_INFO), fmt.Sprintf(format, args...))
	}
}

func (callbacks *platformCallbacks) log(level int32, message string) {
	if callbacks == nil || message == "" {
		return
	}
	message = redactLogMessage(message)
	if len(message) > maximumLogLength {
		message = message[:maximumLogLength]
	}
	if callbacks.testLogSink != nil {
		callbacks.testLogSink(level, message)
	}
	if callbacks.pointer == nil {
		return
	}
	bytes := []byte(message)
	C.ts_harmony_emit_log(
		callbacks.cPointer(),
		C.ts_log_level(level),
		(*C.char)(unsafe.Pointer(&bytes[0])),
		C.size_t(len(bytes)),
	)
}

func redactLogMessage(message string) string {
	// Tailscale's logging already redacts key material. This additional
	// boundary rule keeps browser authentication query strings and fragments
	// out of the native log callback.
	for _, scheme := range []string{"https://", "http://"} {
		searchAt := 0
		for {
			relative := strings.Index(message[searchAt:], scheme)
			if relative < 0 {
				break
			}
			start := searchAt + relative
			end := len(message)
			if separator := strings.IndexAny(message[start:], " \t\r\n\"'<>"); separator >= 0 {
				end = start + separator
			}
			urlText := message[start:end]
			if sensitive := strings.IndexAny(urlText, "?#"); sensitive >= 0 {
				replacement := urlText[:sensitive] + "?<redacted>"
				message = message[:start] + replacement + message[end:]
				searchAt = start + len(replacement)
			} else {
				searchAt = end
			}
		}
	}
	return message
}

func (callbacks *platformCallbacks) protectSocket(fd int) error {
	if callbacks != nil && callbacks.testProtectSink != nil {
		return callbacks.testProtectSink(fd)
	}
	result := int32(C.ts_harmony_protect_socket(callbacks.cPointer(), C.int(fd)))
	if result == int32(C.TS_RESULT_OK) {
		return nil
	}
	return &platformError{result: result, op: "protect socket"}
}

func (callbacks *platformCallbacks) reconfigure(routerJSON, dnsJSON []byte) error {
	if callbacks != nil && callbacks.testReconfigureSink != nil {
		return callbacks.testReconfigureSink(
			append([]byte(nil), routerJSON...),
			append([]byte(nil), dnsJSON...),
		)
	}
	var routerPointer *C.uint8_t
	if len(routerJSON) != 0 {
		routerPointer = (*C.uint8_t)(unsafe.Pointer(&routerJSON[0]))
	}
	var dnsPointer *C.uint8_t
	if len(dnsJSON) != 0 {
		dnsPointer = (*C.uint8_t)(unsafe.Pointer(&dnsJSON[0]))
	}
	result := int32(C.ts_harmony_request_vpn_reconfigure(
		callbacks.cPointer(),
		routerPointer,
		C.size_t(len(routerJSON)),
		dnsPointer,
		C.size_t(len(dnsJSON)),
	))
	if result == int32(C.TS_RESULT_OK) {
		return nil
	}
	return &platformError{result: result, op: "reconfigure VPN"}
}

func (callbacks *platformCallbacks) emitState(json []byte) {
	if !callbacks.haveStateChanged() || len(json) == 0 {
		return
	}
	if callbacks.testStateSink != nil {
		callbacks.testStateSink(append([]byte(nil), json...))
		return
	}
	C.ts_harmony_emit_state_changed(
		callbacks.cPointer(),
		(*C.uint8_t)(unsafe.Pointer(&json[0])),
		C.size_t(len(json)),
	)
}

// callbackStateStore keeps identity bytes outside Go. The callback contract
// treats TS_RESULT_INVALID_STATE as a missing key. Every other read failure is
// fatal, which prevents a temporary HUKS/storage problem from silently
// generating a new machine identity.
type callbackStateStore struct {
	callbacks        *platformCallbacks
	observedExisting atomic.Bool
}

var _ ipn.StateStore = (*callbackStateStore)(nil)

func (store *callbackStateStore) String() string {
	return "HarmonyOS secure callback state store"
}

func (store *callbackStateStore) ReadState(key ipn.StateKey) ([]byte, error) {
	keyText := string(key)
	if keyText == "" || strings.IndexByte(keyText, 0) >= 0 {
		return nil, fmt.Errorf("%w: invalid state key", errSecureStore)
	}
	cKey := C.CString(keyText)
	if cKey == nil {
		return nil, fmt.Errorf("%w: allocating state key", errSecureStore)
	}
	defer C.free(unsafe.Pointer(cKey))

	var value *C.uint8_t
	var valueLength C.size_t
	result := int32(C.ts_harmony_secure_store_get(
		store.callbacks.cPointer(), cKey, &value, &valueLength))
	if result == int32(C.TS_RESULT_INVALID_STATE) {
		return nil, ipn.ErrStateNotExist
	}
	if result != int32(C.TS_RESULT_OK) {
		return nil, &platformError{result: result, op: "secure state read"}
	}
	if uint64(valueLength) > maximumSecureStateLength {
		if value != nil {
			C.ts_harmony_secure_store_free(
				store.callbacks.cPointer(), unsafe.Pointer(value), valueLength)
		}
		return nil, fmt.Errorf("%w: stored value exceeds limit", errSecureStore)
	}
	if valueLength != 0 && value == nil {
		return nil, fmt.Errorf("%w: callback returned a nil value", errSecureStore)
	}
	if value == nil {
		store.observedExisting.Store(true)
		return []byte{}, nil
	}
	defer C.ts_harmony_secure_store_free(
		store.callbacks.cPointer(), unsafe.Pointer(value), valueLength)
	store.observedExisting.Store(true)
	return C.GoBytes(unsafe.Pointer(value), C.int(valueLength)), nil
}

func (store *callbackStateStore) WriteState(key ipn.StateKey, value []byte) error {
	keyText := string(key)
	if keyText == "" || strings.IndexByte(keyText, 0) >= 0 {
		return fmt.Errorf("%w: invalid state key", errSecureStore)
	}
	if len(value) > maximumSecureStateLength {
		return fmt.Errorf("%w: value exceeds limit", errSecureStore)
	}
	cKey := C.CString(keyText)
	if cKey == nil {
		return fmt.Errorf("%w: allocating state key", errSecureStore)
	}
	defer C.free(unsafe.Pointer(cKey))
	if value == nil {
		var result int32
		if store.callbacks.testSecureDeleteSink != nil {
			result = store.callbacks.testSecureDeleteSink(keyText)
		} else {
			result = int32(C.ts_harmony_secure_store_delete(
				store.callbacks.cPointer(), cKey))
		}
		if result != int32(C.TS_RESULT_OK) {
			return &platformError{result: result, op: "secure state delete"}
		}
		store.observedExisting.Store(true)
		return nil
	}

	if store.callbacks.testSecureSetSink != nil {
		valueCopy := make([]byte, len(value))
		copy(valueCopy, value)
		result := store.callbacks.testSecureSetSink(
			keyText, valueCopy)
		if result != int32(C.TS_RESULT_OK) {
			return &platformError{result: result, op: "secure state write"}
		}
		store.observedExisting.Store(true)
		return nil
	}
	var valuePointer *C.uint8_t
	if len(value) != 0 {
		valuePointer = (*C.uint8_t)(unsafe.Pointer(&value[0]))
	}
	result := int32(C.ts_harmony_secure_store_set(
		store.callbacks.cPointer(),
		cKey,
		valuePointer,
		C.size_t(len(value)),
	))
	if result != int32(C.TS_RESULT_OK) {
		return &platformError{result: result, op: "secure state write"}
	}
	store.observedExisting.Store(true)
	return nil
}

func duplicateDescriptor(fd int) (int, error) {
	duplicate := int(C.ts_harmony_dup_cloexec(C.int(fd)))
	if duplicate < 0 {
		return -1, syscall.Errno(-duplicate)
	}
	return duplicate, nil
}

func closeDescriptor(fd int) {
	if fd >= 0 {
		_ = syscall.Close(fd)
	}
}

func resultText(result int32) string {
	return C.GoString(C.ts_harmony_result_string(C.ts_result(result)))
}
