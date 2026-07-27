// Copyright (c) 2026 Hongzhe Xie
// SPDX-License-Identifier: BSD-3-Clause

//go:build tailscale_probe_layer02 || tailscale_probe_layer03 || tailscale_probe_layer04 || tailscale_probe_layer05 || tailscale_probe_layer06 || tailscale_probe_layer07

package main

import "tailscale.com/ipn"

var _ ipn.State
