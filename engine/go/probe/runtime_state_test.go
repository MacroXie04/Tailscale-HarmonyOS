//go:build cgo

package main

import (
	"encoding/binary"
	"os"
	"sync"
	"syscall"
	"testing"
	"time"
)

func TestProbeStateLifecycleAndStress(t *testing.T) {
	state := newProbeState(nil)
	if result := state.start(); result != 0 {
		t.Fatalf("start returned %d", result)
	}
	if result := state.start(); result == 0 {
		t.Fatal("second start unexpectedly succeeded")
	}

	input := make([]byte, 8)
	binary.LittleEndian.PutUint64(input, 1000)
	output, result := state.call(2, input)
	if result != 0 || binary.LittleEndian.Uint64(output) != 1000 {
		t.Fatalf("stress result=%d output=%v", result, output)
	}
	if result := state.stop(); result != 0 {
		t.Fatalf("stop returned %d", result)
	}
	if result := state.stop(); result != 0 {
		t.Fatalf("second stop returned %d", result)
	}
	stats := state.statsSnapshot()
	if stats.running || stats.allocations < 1000 || stats.gcCycles < 10 ||
		stats.goroutinesStarted < 101 {
		t.Fatalf("unexpected stats: %+v", stats)
	}
	if stats.goroutinesStarted != stats.goroutinesStopped {
		t.Fatalf("goroutine mismatch: %+v", stats)
	}
	state.destroy()
}

func TestConcurrentStatsSnapshots(t *testing.T) {
	state := newProbeState(nil)
	if result := state.start(); result != 0 {
		t.Fatalf("start returned %d", result)
	}
	var wait sync.WaitGroup
	for index := 0; index < 8; index++ {
		wait.Add(1)
		go func() {
			defer wait.Done()
			for sample := 0; sample < 1000; sample++ {
				_ = state.statsSnapshot()
			}
		}()
	}
	wait.Wait()
	if result := state.stop(); result != 0 {
		t.Fatalf("stop returned %d", result)
	}
}

func TestPacketClassification(t *testing.T) {
	state := newProbeState(nil)
	ipv4 := make([]byte, 20)
	ipv4[0] = 0x45
	ipv4[3] = 20
	ipv6 := make([]byte, 40)
	ipv6[0] = 0x60
	state.recordPacket(ipv4)
	state.recordPacket(ipv6)
	state.recordPacket([]byte{0x45})
	stats := state.statsSnapshot()
	if stats.packetsRead != 3 || stats.ipv4Packets != 1 ||
		stats.ipv6Packets != 1 || stats.malformedPackets != 1 {
		t.Fatalf("unexpected packet stats: %+v", stats)
	}
}

func TestTunDescriptorOwnershipAndCancellation(t *testing.T) {
	reader, writer, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	defer writer.Close()

	state := newProbeState(nil)
	defer func() {
		_ = state.stop()
		state.destroy()
	}()

	retained, err := syscall.Dup(int(reader.Fd()))
	if err != nil {
		t.Fatal(err)
	}
	if result := state.attachTun(retained); result == 0 {
		_ = syscall.Close(retained)
		t.Fatal("attach before start unexpectedly succeeded")
	}
	assertDescriptorOpen(t, retained, true)
	if err := syscall.Close(retained); err != nil {
		t.Fatal(err)
	}

	if result := state.start(); result != 0 {
		t.Fatalf("start returned %d", result)
	}
	transferred, err := syscall.Dup(int(reader.Fd()))
	if err != nil {
		t.Fatal(err)
	}
	if result := state.attachTun(transferred); result != 0 {
		_ = syscall.Close(transferred)
		t.Fatalf("attach returned %d", result)
	}
	if result := state.stop(); result != 0 {
		t.Fatalf("stop returned %d", result)
	}
	assertDescriptorOpen(t, transferred, false)
	if _, err := reader.Stat(); err != nil {
		t.Fatalf("original descriptor was affected: %v", err)
	}

	if result := state.start(); result != 0 {
		t.Fatalf("restart returned %d", result)
	}
	transferred, err = syscall.Dup(int(reader.Fd()))
	if err != nil {
		t.Fatal(err)
	}
	if result := state.attachTun(transferred); result != 0 {
		_ = syscall.Close(transferred)
		t.Fatalf("second attach returned %d", result)
	}
	ipv4 := make([]byte, 20)
	ipv4[0] = 0x45
	ipv4[3] = 20
	if _, err := writer.Write(ipv4); err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(time.Second)
	for state.statsSnapshot().packetsRead == 0 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	if stats := state.statsSnapshot(); stats.packetsRead != 1 ||
		stats.ipv4Packets != 1 {
		t.Fatalf("reader did not classify packet: %+v", stats)
	}
	if result := state.stop(); result != 0 {
		t.Fatalf("second stop returned %d", result)
	}
	assertDescriptorOpen(t, transferred, false)
}

func assertDescriptorOpen(t *testing.T, descriptor int, wantOpen bool) {
	t.Helper()
	var descriptorInfo syscall.Stat_t
	err := syscall.Fstat(descriptor, &descriptorInfo)
	if wantOpen && err != nil {
		t.Fatalf("descriptor %d unexpectedly closed: %v", descriptor, err)
	}
	if !wantOpen && err == nil {
		t.Fatalf("descriptor %d unexpectedly open", descriptor)
	}
}
