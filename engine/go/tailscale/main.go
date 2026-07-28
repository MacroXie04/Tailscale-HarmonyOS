//go:build cgo

package main

// The package is built as a c-shared library. All public entry points are
// exported from abi.go; main is intentionally empty.
func main() {}
