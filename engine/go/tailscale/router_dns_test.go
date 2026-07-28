//go:build cgo && !openharmony

package main

import (
	"encoding/json"
	"errors"
	"net/netip"
	"reflect"
	"testing"

	"tailscale.com/health"
	"tailscale.com/net/dns"
	"tailscale.com/net/netmon"
	"tailscale.com/net/tsdial"
	"tailscale.com/types/dnstype"
	"tailscale.com/types/preftype"
	"tailscale.com/util/dnsname"
	"tailscale.com/util/eventbus/eventbustest"
	"tailscale.com/wgengine/router"
)

func TestPlatformRouterFlushesOneCombinedBatch(t *testing.T) {
	type appliedBatch struct {
		router routerConfigPayload
		dns    dnsConfigPayload
	}
	var applied []appliedBatch
	callbacks := &platformCallbacks{
		testReconfigureSink: func(routerJSON, dnsJSON []byte) error {
			var batch appliedBatch
			if err := json.Unmarshal(routerJSON, &batch.router); err != nil {
				t.Fatalf("decode router payload: %v", err)
			}
			if err := json.Unmarshal(dnsJSON, &batch.dns); err != nil {
				t.Fatalf("decode DNS payload: %v", err)
			}
			applied = append(applied, batch)
			return nil
		},
	}
	adapter := newPlatformRouter(callbacks, func() bool { return true })
	routerConfig := &router.Config{
		LocalAddrs: []netip.Prefix{netip.MustParsePrefix("100.64.0.1/32")},
		Routes:     []netip.Prefix{netip.MustParsePrefix("0.0.0.0/0")},
	}
	dnsConfig := dns.OSConfig{
		Nameservers: []netip.Addr{netip.MustParseAddr("100.100.100.100")},
	}

	if err := adapter.callback.Set(routerConfig); err != nil {
		t.Fatal(err)
	}
	if err := adapter.callback.SetDNS(dnsConfig); err != nil {
		t.Fatal(err)
	}
	if len(applied) != 0 {
		t.Fatalf("router/DNS setters emitted %d partial callbacks; want zero", len(applied))
	}
	if err := adapter.reconfigure(); err != nil {
		t.Fatal(err)
	}
	if len(applied) != 1 {
		t.Fatalf("batch flush emitted %d callbacks; want one", len(applied))
	}
	if !applied[0].router.Active ||
		len(applied[0].router.Routes) != 1 ||
		applied[0].router.Routes[0] != "0.0.0.0/0" {
		t.Fatalf("router payload = %+v", applied[0].router)
	}
	if !applied[0].dns.Active ||
		len(applied[0].dns.Nameservers) != 1 ||
		applied[0].dns.Nameservers[0] != "100.100.100.100" {
		t.Fatalf("DNS payload = %+v", applied[0].dns)
	}

	if err := adapter.callback.Set(nil); err != nil {
		t.Fatal(err)
	}
	if err := adapter.callback.SetDNS(dns.OSConfig{}); err != nil {
		t.Fatal(err)
	}
	if len(applied) != 1 {
		t.Fatalf("clear setters emitted partial callbacks: %d", len(applied))
	}
	if err := adapter.reconfigure(); err != nil {
		t.Fatal(err)
	}
	if len(applied) != 2 {
		t.Fatalf("clear batch emitted %d total callbacks; want two", len(applied))
	}
	if applied[1].router.Active || applied[1].dns.Active {
		t.Fatalf("clear batch remained active: %+v", applied[1])
	}
}

func TestMarshalRouterConfigAcceptsClientDefaultsButRejectsSubnetRouter(t *testing.T) {
	config := &router.Config{
		LocalAddrs: []netip.Prefix{netip.MustParsePrefix("100.64.0.1/32")},
		Routes: []netip.Prefix{
			netip.MustParsePrefix("0.0.0.0/0"),
			netip.MustParsePrefix("::/0"),
			netip.MustParsePrefix("100.64.0.0/10"),
		},
		SNATSubnetRoutes:    true,
		StatefulFiltering:   true,
		NetfilterMode:       preftype.NetfilterOn,
		NetfilterKind:       "nftables",
		RemoveCGNATDropRule: true,
	}
	payload, err := marshalRouterConfig(config)
	if err != nil {
		t.Fatalf("realistic client defaults were rejected: %v", err)
	}
	var wire routerConfigPayload
	if err := json.Unmarshal(payload, &wire); err != nil {
		t.Fatal(err)
	}
	if !wire.Active ||
		!reflect.DeepEqual(
			wire.Routes,
			[]string{"0.0.0.0/0", "::/0", "100.64.0.0/10"},
		) {
		t.Fatalf("client router payload = %+v", wire)
	}

	config.SubnetRoutes =
		[]netip.Prefix{netip.MustParsePrefix("192.0.2.0/24")}
	if _, err := marshalRouterConfig(config); err == nil {
		t.Fatal("subnet-router advertisement unexpectedly crossed the platform boundary")
	}
}

func TestMagicDNSReadsPhysicalBaseResolvers(t *testing.T) {
	adapter := newPlatformRouter(&platformCallbacks{}, func() bool { return true })
	adapter.setBaseConfig(&dns.OSConfig{
		Nameservers: []netip.Addr{netip.MustParseAddr("1.1.1.1")},
	})

	bus := eventbustest.NewBus(t)
	dialer := tsdial.NewDialer(netmon.NewStatic())
	dialer.SetBus(bus)
	manager := dns.NewManager(
		t.Logf,
		adapter.callback,
		health.NewTracker(bus),
		dialer,
		nil,
		nil,
		"openHarmony",
		bus,
	)
	if manager == nil {
		t.Skip("DNS support omitted by build tags")
	}
	t.Cleanup(func() {
		if err := manager.Down(); err != nil {
			t.Errorf("close DNS manager: %v", err)
		}
	})

	tailnetDomain, err := dnsname.ToFQDN("tailnet.ts.net")
	if err != nil {
		t.Fatal(err)
	}
	magicDNS := dns.Config{
		AcceptDNS: true,
		Routes: map[dnsname.FQDN][]*dnstype.Resolver{
			tailnetDomain: nil,
		},
	}
	if err := manager.Set(magicDNS); err != nil {
		t.Fatalf("MagicDNS with physical fallback failed: %v", err)
	}

	adapter.setBaseConfig(nil)
	if err := manager.RecompileDNSConfig(); !errors.Is(
		err,
		dns.ErrGetBaseConfigNotSupported,
	) {
		t.Fatalf("MagicDNS without a physical fallback = %v", err)
	}

	adapter.setBaseConfig(&dns.OSConfig{
		Nameservers: []netip.Addr{netip.MustParseAddr("9.9.9.9")},
	})
	if err := manager.RecompileDNSConfig(); err != nil {
		t.Fatalf("MagicDNS did not accept refreshed physical DNS: %v", err)
	}
}
