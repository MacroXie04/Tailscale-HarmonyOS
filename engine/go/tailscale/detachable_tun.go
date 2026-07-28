//go:build cgo

package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"sync"

	"github.com/tailscale/wireguard-go/rwcancel"
	"github.com/tailscale/wireguard-go/tun"
)

const defaultTUNMTU = 1280

// detachableTUN is a real tun.Device multiplexer. wgengine owns this stable
// object for one backend lifetime while HarmonyOS VPN rebuilds can replace the
// descriptor-backed child synchronously.
//
// It intentionally starts down and without a child. Reads wait for an
// attachment. Writes while down are dropped so WireGuard shutdown and
// reconfiguration cannot deadlock on a missing platform TUN.
type detachableTUN struct {
	mu sync.Mutex

	current tun.Device
	changed chan struct{}
	closed  chan struct{}
	events  chan tun.Event

	closedFlag bool
	down       bool
	defaultMTU int
}

var _ tun.Device = (*detachableTUN)(nil)

func newDetachableTUN(mtu int) *detachableTUN {
	if mtu == 0 {
		mtu = defaultTUNMTU
	}
	return &detachableTUN{
		changed:    make(chan struct{}),
		closed:     make(chan struct{}),
		events:     make(chan tun.Event, 8),
		down:       true,
		defaultMTU: mtu,
	}
}

func (device *detachableTUN) attach(child tun.Device) error {
	if child == nil {
		return errors.New("nil TUN device")
	}
	if child.BatchSize() < 1 {
		return errors.New("TUN device reported an invalid batch size")
	}

	device.mu.Lock()
	if device.closedFlag {
		device.mu.Unlock()
		return os.ErrClosed
	}
	previous := device.current
	device.current = child
	device.down = false
	close(device.changed)
	device.changed = make(chan struct{})
	device.emitEventLocked(tun.EventUp)
	device.mu.Unlock()

	if previous != nil {
		// The replacement is already authoritative. A descriptor close error
		// must not make the caller close the newly installed child and leave
		// current pointing at a closed device.
		_ = previous.Close()
	}
	return nil
}

func (device *detachableTUN) detach() error {
	device.mu.Lock()
	if device.closedFlag {
		device.mu.Unlock()
		return nil
	}
	previous := device.current
	device.current = nil
	device.down = true
	close(device.changed)
	device.changed = make(chan struct{})
	if previous != nil {
		device.emitEventLocked(tun.EventDown)
	}
	device.mu.Unlock()

	if previous != nil {
		// os.File is logically closed even when Close reports an error. The
		// synchronous ownership transition above must remain successful.
		_ = previous.Close()
	}
	return nil
}

func (device *detachableTUN) emitEventLocked(event tun.Event) {
	select {
	case device.events <- event:
	default:
		// Up/down is level state. Dropping a superseded event is safe because
		// attach/detach is serialized and the latest event remains queued.
	}
}

func (device *detachableTUN) snapshot() (
	child tun.Device,
	down bool,
	changed <-chan struct{},
	closed <-chan struct{},
) {
	device.mu.Lock()
	defer device.mu.Unlock()
	return device.current, device.down, device.changed, device.closed
}

func (device *detachableTUN) childIsCurrent(child tun.Device) bool {
	device.mu.Lock()
	defer device.mu.Unlock()
	return !device.closedFlag && device.current == child
}

func (device *detachableTUN) File() *os.File {
	// The stable multiplexer deliberately has no stable descriptor. Platform
	// code owns replacement children and must never use Linux TUN ioctls on
	// this object.
	panic("detachable HarmonyOS TUN has no stable os.File")
}

func (device *detachableTUN) Read(
	buffers [][]byte,
	sizes []int,
	offset int,
) (int, error) {
	for {
		child, _, changed, closed := device.snapshot()
		if child == nil {
			select {
			case <-changed:
				continue
			case <-closed:
				return 0, os.ErrClosed
			}
		}

		count, err := child.Read(buffers, sizes, offset)
		if err == nil || device.childIsCurrent(child) {
			return count, err
		}
		// Detach/replacement closed the old child to unblock this read.
		// Retry on the new generation instead of terminating WireGuard.
	}
}

func (device *detachableTUN) Write(buffers [][]byte, offset int) (int, error) {
	for {
		child, down, changed, closed := device.snapshot()
		if down {
			return 0, nil
		}
		if child == nil {
			select {
			case <-changed:
				continue
			case <-closed:
				return 0, os.ErrClosed
			}
		}

		count, err := child.Write(buffers, offset)
		if err == nil || device.childIsCurrent(child) {
			return count, err
		}
	}
}

func (device *detachableTUN) MTU() (int, error) {
	child, _, _, closed := device.snapshot()
	select {
	case <-closed:
		return 0, os.ErrClosed
	default:
	}
	if child == nil {
		return device.defaultMTU, nil
	}
	return child.MTU()
}

func (device *detachableTUN) Name() (string, error) {
	child, _, _, closed := device.snapshot()
	select {
	case <-closed:
		return "", os.ErrClosed
	default:
	}
	if child == nil {
		return "tailscale0", nil
	}
	return child.Name()
}

func (device *detachableTUN) Events() <-chan tun.Event {
	return device.events
}

func (device *detachableTUN) Close() error {
	device.mu.Lock()
	if device.closedFlag {
		device.mu.Unlock()
		return nil
	}
	device.closedFlag = true
	previous := device.current
	device.current = nil
	device.down = true
	close(device.changed)
	close(device.closed)
	if previous != nil {
		device.emitEventLocked(tun.EventDown)
	}
	close(device.events)
	device.mu.Unlock()

	if previous != nil {
		return previous.Close()
	}
	return nil
}

func (device *detachableTUN) BatchSize() int {
	// HarmonyOS currently exposes one packet per descriptor operation.
	return 1
}

// fdTUN is the descriptor-owning child. Its Close waits for in-flight I/O
// after closing the file, making detach synchronous.
type fdTUN struct {
	mu sync.Mutex

	file   *os.File
	cancel *rwcancel.RWCancel
	mtu    int
	name   string
	events chan tun.Event
	closed bool
	io     sync.WaitGroup
}

var _ tun.Device = (*fdTUN)(nil)

func newFDTUN(fd int, mtu int) (*fdTUN, error) {
	if fd < 0 {
		return nil, errors.New("invalid TUN descriptor")
	}
	if mtu < 576 || mtu > 65535 {
		return nil, fmt.Errorf("invalid TUN MTU %d", mtu)
	}
	file := os.NewFile(uintptr(fd), "tailscale-harmony-tun")
	if file == nil {
		return nil, errors.New("failed to adopt TUN descriptor")
	}
	cancel, err := rwcancel.NewRWCancel(fd)
	if err != nil {
		_ = file.Close()
		return nil, fmt.Errorf("create cancellable TUN I/O: %w", err)
	}
	events := make(chan tun.Event, 1)
	events <- tun.EventUp
	return &fdTUN{
		file:   file,
		cancel: cancel,
		mtu:    mtu,
		name:   "tailscale0",
		events: events,
	}, nil
}

func (device *fdTUN) beginIO() (*rwcancel.RWCancel, error) {
	device.mu.Lock()
	defer device.mu.Unlock()
	if device.closed {
		return nil, os.ErrClosed
	}
	device.io.Add(1)
	return device.cancel, nil
}

func (device *fdTUN) endIO() {
	device.io.Done()
}

func (device *fdTUN) File() *os.File {
	device.mu.Lock()
	defer device.mu.Unlock()
	return device.file
}

func (device *fdTUN) Read(
	buffers [][]byte,
	sizes []int,
	offset int,
) (int, error) {
	if len(buffers) == 0 || len(sizes) < len(buffers) {
		return 0, errors.New("invalid TUN read buffers")
	}
	if offset < 0 || offset > len(buffers[0]) {
		return 0, errors.New("invalid TUN read offset")
	}
	cancel, err := device.beginIO()
	if err != nil {
		return 0, err
	}
	defer device.endIO()
	read, err := cancel.Read(buffers[0][offset:])
	if err != nil {
		return 0, err
	}
	if read == 0 {
		return 0, io.ErrNoProgress
	}
	sizes[0] = read
	return 1, nil
}

func (device *fdTUN) Write(buffers [][]byte, offset int) (int, error) {
	cancel, err := device.beginIO()
	if err != nil {
		return 0, err
	}
	defer device.endIO()

	for index, buffer := range buffers {
		if offset < 0 || offset > len(buffer) {
			return index, errors.New("invalid TUN write offset")
		}
		payload := buffer[offset:]
		written, writeErr := cancel.Write(payload)
		if writeErr != nil {
			return index, writeErr
		}
		// A TUN write is one packet, not a byte stream. Retrying a partial
		// write would inject the remainder as a second malformed packet.
		if written != len(payload) {
			return index, io.ErrShortWrite
		}
	}
	return len(buffers), nil
}

func (device *fdTUN) MTU() (int, error) {
	device.mu.Lock()
	defer device.mu.Unlock()
	if device.closed {
		return 0, os.ErrClosed
	}
	return device.mtu, nil
}

func (device *fdTUN) Name() (string, error) {
	device.mu.Lock()
	defer device.mu.Unlock()
	if device.closed {
		return "", os.ErrClosed
	}
	return device.name, nil
}

func (device *fdTUN) Events() <-chan tun.Event {
	return device.events
}

func (device *fdTUN) Close() error {
	device.mu.Lock()
	if device.closed {
		device.mu.Unlock()
		return nil
	}
	device.closed = true
	file := device.file
	cancel := device.cancel
	device.file = nil
	device.cancel = nil
	close(device.events)
	device.mu.Unlock()

	cancelErr := cancel.Cancel()
	device.io.Wait()
	fileErr := file.Close()
	cancel.Close()
	if cancelErr != nil {
		return cancelErr
	}
	return fileErr
}

func (device *fdTUN) BatchSize() int {
	return 1
}
