// Copyright (c) 2026 Hongzhe Xie
// SPDX-License-Identifier: BSD-3-Clause

//go:build tailscale_probe_layer05 || tailscale_probe_layer06 || tailscale_probe_layer07

package main

import "tailscale.com/wgengine"

var _ wgengine.Engine
