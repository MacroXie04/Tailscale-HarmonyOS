//go:build cgo && !openharmony

package main

import (
	"errors"
	"net/netip"
	"reflect"
	"testing"

	"tailscale.com/net/dns"
)

func TestParsePhysicalNetworkSnapshot(t *testing.T) {
	tests := []struct {
		name      string
		payload   string
		want      physicalNetworkSnapshot
		wantError bool
	}{
		{
			name:    "online",
			payload: `{"schema":1,"available":true,"defaultRouteInterface":"wlan0","dnsServers":["1.1.1.1","2001:4860:4860::8888","::ffff:1.1.1.1"]}`,
			want: physicalNetworkSnapshot{
				available:     true,
				interfaceName: "wlan0",
				baseDNSConfig: &dns.OSConfig{
					Nameservers: []netip.Addr{
						netip.MustParseAddr("1.1.1.1"),
						netip.MustParseAddr("2001:4860:4860::8888"),
					},
				},
			},
		},
		{
			name:    "offline",
			payload: `{"schema":1,"available":false,"defaultRouteInterface":"","dnsServers":[]}`,
			want: physicalNetworkSnapshot{
				available: false,
			},
		},
		{
			name:      "unknown field",
			payload:   `{"schema":1,"available":false,"defaultRouteInterface":"","dnsServers":[],"extra":true}`,
			wantError: true,
		},
		{
			name:      "trailing object",
			payload:   `{"schema":1,"available":false,"defaultRouteInterface":"","dnsServers":[]} {}`,
			wantError: true,
		},
		{
			name:      "missing required field",
			payload:   `{"schema":1,"available":false,"defaultRouteInterface":""}`,
			wantError: true,
		},
		{
			name:      "unsupported schema",
			payload:   `{"schema":2,"available":false,"defaultRouteInterface":"","dnsServers":[]}`,
			wantError: true,
		},
		{
			name:      "offline data",
			payload:   `{"schema":1,"available":false,"defaultRouteInterface":"wlan0","dnsServers":["1.1.1.1"]}`,
			wantError: true,
		},
		{
			name:      "online interface required",
			payload:   `{"schema":1,"available":true,"defaultRouteInterface":"","dnsServers":["1.1.1.1"]}`,
			wantError: true,
		},
		{
			name:      "unsafe interface",
			payload:   `{"schema":1,"available":true,"defaultRouteInterface":"wlan0\nother","dnsServers":["1.1.1.1"]}`,
			wantError: true,
		},
		{
			name:      "non-IP resolver",
			payload:   `{"schema":1,"available":true,"defaultRouteInterface":"wlan0","dnsServers":["resolver.example"]}`,
			wantError: true,
		},
		{
			name:      "zoned resolver",
			payload:   `{"schema":1,"available":true,"defaultRouteInterface":"wlan0","dnsServers":["fe80::1%wlan0"]}`,
			wantError: true,
		},
		{
			name:      "multicast resolver",
			payload:   `{"schema":1,"available":true,"defaultRouteInterface":"wlan0","dnsServers":["ff02::fb"]}`,
			wantError: true,
		},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			got, err := parsePhysicalNetworkSnapshot([]byte(test.payload))
			if test.wantError {
				if err == nil {
					t.Fatalf("parsePhysicalNetworkSnapshot unexpectedly succeeded: %+v", got)
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(got, test.want) {
				t.Fatalf("snapshot = %+v, want %+v", got, test.want)
			}
		})
	}
}

func TestPhysicalNetworkSnapshotInstalledBeforeNetmonEvent(t *testing.T) {
	var order []string
	previousUpdater := updatePhysicalDefaultRouteInterface
	updatePhysicalDefaultRouteInterface = func(interfaceName string) {
		if interfaceName != "rmnet0" {
			t.Fatalf("default route interface = %q", interfaceName)
		}
		order = append(order, "route")
	}
	t.Cleanup(func() {
		updatePhysicalDefaultRouteInterface = previousUpdater
	})

	adapter := newPlatformRouter(&platformCallbacks{}, func() bool { return true })
	snapshot := physicalNetworkSnapshot{
		available:     true,
		interfaceName: "rmnet0",
		baseDNSConfig: &dns.OSConfig{
			Nameservers: []netip.Addr{netip.MustParseAddr("9.9.9.9")},
		},
	}
	applyPhysicalNetworkSnapshot(snapshot, adapter, func() {
		order = append(order, "inject")
		base, err := adapter.callback.GetBaseConfig()
		if err != nil {
			t.Fatalf("GetBaseConfig during InjectEvent: %v", err)
		}
		if got := base.Nameservers; !reflect.DeepEqual(
			got,
			[]netip.Addr{netip.MustParseAddr("9.9.9.9")},
		) {
			t.Fatalf("base DNS during InjectEvent = %v", got)
		}
	})
	if !reflect.DeepEqual(order, []string{"route", "inject"}) {
		t.Fatalf("application order = %v", order)
	}

	base, err := adapter.callback.GetBaseConfig()
	if err != nil {
		t.Fatal(err)
	}
	base.Nameservers[0] = netip.MustParseAddr("8.8.8.8")
	again, err := adapter.callback.GetBaseConfig()
	if err != nil {
		t.Fatal(err)
	}
	if got := again.Nameservers[0].String(); got != "9.9.9.9" {
		t.Fatalf("GetBaseConfig returned aliased storage: %s", got)
	}

	adapter.setBaseConfig(nil)
	if _, err := adapter.callback.GetBaseConfig(); !errors.Is(
		err,
		dns.ErrGetBaseConfigNotSupported,
	) {
		t.Fatalf("GetBaseConfig without physical DNS = %v", err)
	}
}
