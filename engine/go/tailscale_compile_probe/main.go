// Copyright (c) 2026 Hongzhe Xie
// SPDX-License-Identifier: BSD-3-Clause

// The compile probe deliberately has no runtime behavior. Its build-tagged
// files import progressively larger pieces of the pinned Tailscale source
// tree so that the first portability boundary can be identified precisely.
package main

func main() {}
