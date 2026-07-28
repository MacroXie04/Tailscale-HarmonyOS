//go:build cgo && !openharmony

package main

import (
	"bytes"
	"errors"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/tailscale/wireguard-go/tun"
	"golang.org/x/sys/unix"
)

type testTUN struct {
	once     sync.Once
	packets  chan []byte
	writes   chan []byte
	closed   chan struct{}
	events   chan tun.Event
	closeErr error
}

func newTestTUN() *testTUN {
	return &testTUN{
		packets: make(chan []byte, 1),
		writes:  make(chan []byte, 1),
		closed:  make(chan struct{}),
		events:  make(chan tun.Event),
	}
}

func (*testTUN) File() *os.File { return nil }

func (device *testTUN) Read(
	buffers [][]byte,
	sizes []int,
	offset int,
) (int, error) {
	select {
	case packet := <-device.packets:
		copy(buffers[0][offset:], packet)
		sizes[0] = len(packet)
		return 1, nil
	case <-device.closed:
		return 0, os.ErrClosed
	}
}

func (device *testTUN) Write(buffers [][]byte, offset int) (int, error) {
	select {
	case device.writes <- append([]byte(nil), buffers[0][offset:]...):
		return 1, nil
	case <-device.closed:
		return 0, os.ErrClosed
	}
}

func (*testTUN) MTU() (int, error)               { return 1280, nil }
func (*testTUN) Name() (string, error)           { return "test0", nil }
func (device *testTUN) Events() <-chan tun.Event { return device.events }
func (*testTUN) BatchSize() int                  { return 1 }

func (device *testTUN) Close() error {
	device.once.Do(func() {
		close(device.closed)
		close(device.events)
	})
	return device.closeErr
}

func TestDetachableTUNWaitsAndReplaces(t *testing.T) {
	device := newDetachableTUN(1280)
	defer device.Close()

	buffer := make([]byte, 256)
	sizes := make([]int, 1)
	readDone := make(chan error, 1)
	go func() {
		_, err := device.Read([][]byte{buffer}, sizes, 8)
		readDone <- err
	}()

	first := newTestTUN()
	if err := device.attach(first); err != nil {
		t.Fatal(err)
	}
	second := newTestTUN()
	if err := device.attach(second); err != nil {
		t.Fatal(err)
	}
	packet := []byte{0x45, 0, 0, 20}
	second.packets <- packet

	select {
	case err := <-readDone:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("read did not migrate to replacement TUN")
	}
	if !bytes.Equal(buffer[8:8+len(packet)], packet) {
		t.Fatalf("read packet = %x, want %x", buffer[8:8+len(packet)], packet)
	}
}

func TestDetachableTUNDownDropsWrites(t *testing.T) {
	device := newDetachableTUN(1280)
	defer device.Close()
	written, err := device.Write([][]byte{{1, 2, 3}}, 0)
	if err != nil || written != 0 {
		t.Fatalf("Write while down = %d, %v; want 0, nil", written, err)
	}
}

func TestDetachableTUNReplacementSurvivesOldCloseError(t *testing.T) {
	device := newDetachableTUN(1280)
	defer device.Close()

	first := newTestTUN()
	first.closeErr = errors.New("synthetic close error")
	if err := device.attach(first); err != nil {
		t.Fatal(err)
	}
	second := newTestTUN()
	if err := device.attach(second); err != nil {
		t.Fatalf("replacement failed after old close error: %v", err)
	}
	if _, err := device.Write([][]byte{{1, 2, 3}}, 0); err != nil {
		t.Fatal(err)
	}
	select {
	case payload := <-second.writes:
		if !bytes.Equal(payload, []byte{1, 2, 3}) {
			t.Fatalf("replacement write = %v", payload)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("replacement device did not receive write")
	}
}

func TestFDTUNCloseUnblocksRead(t *testing.T) {
	readFile, writeFile, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer writeFile.Close()
	duplicate, err := duplicateDescriptor(int(readFile.Fd()))
	if err != nil {
		t.Fatal(err)
	}
	if err := readFile.Close(); err != nil {
		t.Fatal(err)
	}
	device, err := newFDTUN(duplicate, 1280)
	if err != nil {
		t.Fatal(err)
	}
	readDone := make(chan error, 1)
	go func() {
		buffer := make([]byte, 64)
		sizes := make([]int, 1)
		_, err := device.Read([][]byte{buffer}, sizes, 0)
		readDone <- err
	}()
	if err := device.Close(); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-readDone:
		if !errors.Is(err, os.ErrClosed) {
			t.Fatalf("blocked read error = %v, want os.ErrClosed", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("Close did not unblock fdTUN.Read")
	}
}

func TestFDTUNReadWriteHonorsPacketOffsets(t *testing.T) {
	descriptors, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_DGRAM, 0)
	if err != nil {
		t.Fatal(err)
	}
	peer := descriptors[1]
	defer unix.Close(peer)

	device, err := newFDTUN(descriptors[0], 1280)
	if err != nil {
		unix.Close(descriptors[0])
		t.Fatal(err)
	}
	defer device.Close()

	inbound := []byte{0x45, 0, 0, 20}
	if _, err := unix.Write(peer, inbound); err != nil {
		t.Fatal(err)
	}
	buffer := bytes.Repeat([]byte{0xaa}, 64)
	sizes := make([]int, 1)
	count, err := device.Read([][]byte{buffer}, sizes, 8)
	if err != nil {
		t.Fatal(err)
	}
	if count != 1 || sizes[0] != len(inbound) {
		t.Fatalf("Read = %d packets, %d bytes", count, sizes[0])
	}
	if !bytes.Equal(buffer[8:8+len(inbound)], inbound) {
		t.Fatalf("read payload = %x, want %x", buffer[8:8+len(inbound)], inbound)
	}
	if !bytes.Equal(buffer[:8], bytes.Repeat([]byte{0xaa}, 8)) {
		t.Fatal("read overwrote the packet headroom")
	}

	outbound := append(bytes.Repeat([]byte{0xbb}, 8), []byte{0x60, 0, 0, 0}...)
	written, err := device.Write([][]byte{outbound}, 8)
	if err != nil {
		t.Fatal(err)
	}
	if written != 1 {
		t.Fatalf("Write = %d packets, want 1", written)
	}
	received := make([]byte, 64)
	size, err := unix.Read(peer, received)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(received[:size], outbound[8:]) {
		t.Fatalf("written payload = %x, want %x", received[:size], outbound[8:])
	}
}
