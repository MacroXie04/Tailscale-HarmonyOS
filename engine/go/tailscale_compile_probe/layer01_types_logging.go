// Copyright (c) 2026 Hongzhe Xie
// SPDX-License-Identifier: BSD-3-Clause

//go:build tailscale_probe_layer01 || tailscale_probe_layer02 || tailscale_probe_layer03 || tailscale_probe_layer04 || tailscale_probe_layer05 || tailscale_probe_layer06 || tailscale_probe_layer07

package main

import (
	"tailscale.com/tailcfg"
	"tailscale.com/types/key"
	"tailscale.com/types/logger"
	"tailscale.com/types/netmap"
)

var (
	_ logger.Logf
	_ key.NodePublic
	_ tailcfg.NodeID
	_ *netmap.NetworkMap
)
