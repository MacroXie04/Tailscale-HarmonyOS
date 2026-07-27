# goroutine

The probe loader drives concurrent calls from eight native pthreads while the
stress operation creates Go goroutines and forces garbage collections. After
stop, `goroutines_started` and `goroutines_stopped` must match. The loader then
restarts and stops the same opaque handle three times.
