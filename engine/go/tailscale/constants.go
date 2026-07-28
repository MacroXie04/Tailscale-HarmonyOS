//go:build cgo

package main

import "time"

const (
	resultOK               int32 = 0
	resultInvalidArgument  int32 = 1
	resultInvalidState     int32 = 2
	resultAlreadyRunning   int32 = 3
	resultNotSupported     int32 = 4
	resultSystemError      int32 = 5
	resultOutOfMemory      int32 = 6
	resultABIMismatch      int32 = 7
	resultLimitExceeded    int32 = 8
	resultTimeout          int32 = 9
	resultCancelled        int32 = 10
	resultPlatformNotReady int32 = 11
	resultSecureStoreError int32 = 12
)

const (
	logLevelDebug   int32 = 0
	logLevelInfo    int32 = 1
	logLevelWarning int32 = 2
	logLevelError   int32 = 3
)

const (
	maximumStateDirectoryLength    = 4096
	maximumLocalAPIMethodLength    = 16
	maximumLocalAPIPathLength      = 2048
	maximumLocalAPIBodyLength      = 1024 * 1024
	maximumLocalAPIResponseLength  = 4 * 1024 * 1024
	maximumPhysicalNetworkLength   = 64 * 1024
	maximumPhysicalInterfaceLength = 128
	maximumPhysicalDNSServers      = 16
	localAPIContentTypeCapacity    = 96
)

const (
	minimumLocalAPITimeout = 100 * time.Millisecond
	maximumLocalAPITimeout = 60 * time.Second
)

const (
	tailscaleEngineMode   = "Tailscale"
	tailscaleBuildVersion = "v1.98.9+6c167d40fa37aeb51afa7ff336730670ea4762bf"
)
