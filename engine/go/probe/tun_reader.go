//go:build cgo

package main

/*
#include "probe_abi.h"
#include "probe_shim.h"
*/
import "C"

import "unsafe"

const maximumPacketSize = 65536

func (state *probeState) attachTun(tunFD int) int32 {
	state.mutex.Lock()
	defer state.mutex.Unlock()
	if state.destroyed || !state.started {
		return int32(C.TS_PROBE_INVALID_STATE)
	}
	if state.tunFD >= 0 || state.readerDone != nil {
		return int32(C.TS_PROBE_ALREADY_RUNNING)
	}
	descriptors := [2]C.int{-1, -1}
	if result := int32(C.ts_probe_create_cancel_pipe(&descriptors[0])); result != 0 {
		state.setError(-result)
		return int32(C.TS_PROBE_SYSTEM_ERROR)
	}
	state.tunFD = tunFD
	state.cancelRead = int(descriptors[0])
	state.cancelWrite = int(descriptors[1])
	state.readerDone = make(chan struct{})
	state.goroutinesStarted.Add(1)
	go state.tunReadLoop(tunFD, state.cancelRead, state.readerDone)
	return int32(C.TS_PROBE_OK)
}

func (state *probeState) tunReadLoop(tunFD int, cancelFD int, done chan<- struct{}) {
	defer close(done)
	defer state.goroutinesStopped.Add(1)
	packet := make([]byte, maximumPacketSize)
	for {
		result := int(C.ts_probe_poll_read(
			C.int(tunFD),
			C.int(cancelFD),
			(*C.uint8_t)(unsafe.Pointer(&packet[0])),
			C.size_t(len(packet)),
		))
		if result == 0 {
			return
		}
		if result < 0 {
			state.setError(int32(-result))
			return
		}
		state.recordPacket(packet[:result])
	}
}

func (state *probeState) recordPacket(packet []byte) {
	state.packetsRead.Add(1)
	state.bytesRead.Add(uint64(len(packet)))
	if len(packet) == 0 {
		state.malformedPackets.Add(1)
		return
	}
	switch packet[0] >> 4 {
	case 4:
		if len(packet) < 20 {
			state.malformedPackets.Add(1)
			return
		}
		headerLength := int(packet[0]&0x0f) * 4
		totalLength := int(packet[2])<<8 | int(packet[3])
		if headerLength < 20 || headerLength > len(packet) ||
			totalLength < headerLength || totalLength > len(packet) {
			state.malformedPackets.Add(1)
			return
		}
		state.ipv4Packets.Add(1)
	case 6:
		if len(packet) < 40 {
			state.malformedPackets.Add(1)
			return
		}
		payloadLength := int(packet[4])<<8 | int(packet[5])
		if payloadLength != 0 && payloadLength > len(packet)-40 {
			state.malformedPackets.Add(1)
			return
		}
		state.ipv6Packets.Add(1)
	default:
		state.malformedPackets.Add(1)
	}
}

func (state *probeState) closeReaderDescriptorsLocked() {
	closeDescriptor(state.tunFD)
	closeDescriptor(state.cancelRead)
	closeDescriptor(state.cancelWrite)
	state.tunFD = -1
	state.cancelRead = -1
	state.cancelWrite = -1
}

func signalCancellation(descriptor int) {
	if descriptor >= 0 {
		_ = C.ts_probe_signal_cancel(C.int(descriptor))
	}
}

func closeDescriptor(descriptor int) {
	if descriptor >= 0 {
		C.ts_probe_close_fd(C.int(descriptor))
	}
}
