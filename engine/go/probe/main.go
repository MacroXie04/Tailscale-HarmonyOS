//go:build cgo

// The probe is intentionally independent from the Tailscale engine. It answers
// whether the installed Go runtime can safely cross the OHOS C ABI boundary.
package main

/*
#include <stdint.h>
*/
import "C"

import (
	"runtime"
	"sync"
	"sync/atomic"
	"syscall"
)

var (
	probeMu      sync.Mutex
	stopChannel  chan struct{}
	stopped      chan struct{}
	duplicatedFD = -1
	callCount    atomic.Uint64
)

//export ts_probe_abi_version
func ts_probe_abi_version() C.uint32_t {
	return 1
}

//export ts_probe_start
func ts_probe_start() C.int {
	probeMu.Lock()
	defer probeMu.Unlock()
	if stopChannel != nil {
		return 1
	}
	stopChannel = make(chan struct{})
	stopped = make(chan struct{})
	go func(ch <-chan struct{}, done chan<- struct{}) {
		defer close(done)
		for {
			select {
			case <-ch:
				return
			default:
				callCount.Add(1)
				runtime.Gosched()
			}
		}
	}(stopChannel, stopped)
	return 0
}

//export ts_probe_ping
func ts_probe_ping(value C.uint64_t) C.uint64_t {
	callCount.Add(1)
	buffer := make([]byte, 4096)
	buffer[0] = byte(value)
	runtime.GC()
	return value + C.uint64_t(buffer[0]) + 1
}

//export ts_probe_set_tun_fd
func ts_probe_set_tun_fd(fd C.int) C.int {
	probeMu.Lock()
	defer probeMu.Unlock()
	if duplicatedFD >= 0 {
		_ = syscall.Close(duplicatedFD)
		duplicatedFD = -1
	}
	dup, err := syscall.Dup(int(fd))
	if err != nil {
		return C.int(-int(err.(syscall.Errno)))
	}
	if err := syscall.SetNonblock(dup, true); err != nil {
		_ = syscall.Close(dup)
		return C.int(-int(err.(syscall.Errno)))
	}
	duplicatedFD = dup
	return 0
}

//export ts_probe_read_tun_once
func ts_probe_read_tun_once() C.int {
	probeMu.Lock()
	fd := duplicatedFD
	probeMu.Unlock()
	if fd < 0 {
		return -1
	}
	buffer := make([]byte, 2048)
	count, err := syscall.Read(fd, buffer)
	if err != nil {
		if err == syscall.EAGAIN || err == syscall.EWOULDBLOCK {
			return 0
		}
		return C.int(-int(err.(syscall.Errno)))
	}
	return C.int(count)
}

//export ts_probe_stop
func ts_probe_stop() C.int {
	probeMu.Lock()
	ch := stopChannel
	done := stopped
	stopChannel = nil
	stopped = nil
	fd := duplicatedFD
	duplicatedFD = -1
	probeMu.Unlock()

	if ch != nil {
		close(ch)
		<-done
	}
	if fd >= 0 {
		_ = syscall.Close(fd)
	}
	return 0
}

func main() {}
