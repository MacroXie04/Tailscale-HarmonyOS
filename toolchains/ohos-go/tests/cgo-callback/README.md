# cgo callback

The probe loader installs native log, state, and socket-protection callback
slots. It verifies log/state calls from Go-created threads, concurrent
C-to-Go calls, panic containment at the exported ABI, and no callbacks after
synchronous destroy. The socket-protection slot is retained for real engine
integration and is not fabricated by this probe, which opens no socket.
