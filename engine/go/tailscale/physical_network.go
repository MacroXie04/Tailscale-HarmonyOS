//go:build cgo

package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/netip"

	"tailscale.com/net/dns"
)

type physicalNetworkSnapshot struct {
	available     bool
	interfaceName string
	baseDNSConfig *dns.OSConfig
}

type physicalNetworkSnapshotWire struct {
	Schema                uint32    `json:"schema"`
	Available             *bool     `json:"available"`
	DefaultRouteInterface *string   `json:"defaultRouteInterface"`
	DNSServers            *[]string `json:"dnsServers"`
}

func parsePhysicalNetworkSnapshot(payload []byte) (physicalNetworkSnapshot, error) {
	if len(payload) == 0 || len(payload) > maximumPhysicalNetworkLength {
		return physicalNetworkSnapshot{}, errors.New("physical network snapshot length is invalid")
	}
	var wire physicalNetworkSnapshotWire
	decoder := json.NewDecoder(bytes.NewReader(payload))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&wire); err != nil {
		return physicalNetworkSnapshot{}, err
	}
	if err := decoder.Decode(&struct{}{}); err != io.EOF {
		return physicalNetworkSnapshot{}, errors.New("physical network snapshot has trailing data")
	}
	if wire.Schema != 1 {
		return physicalNetworkSnapshot{}, errors.New("unsupported physical network schema")
	}
	if wire.Available == nil ||
		wire.DefaultRouteInterface == nil ||
		wire.DNSServers == nil {
		return physicalNetworkSnapshot{}, errors.New("incomplete physical network snapshot")
	}
	available := *wire.Available
	interfaceName := *wire.DefaultRouteInterface
	dnsServers := *wire.DNSServers
	if len(interfaceName) > maximumPhysicalInterfaceLength ||
		!validPhysicalInterfaceName(interfaceName) {
		return physicalNetworkSnapshot{}, errors.New("invalid physical default-route interface")
	}
	if len(dnsServers) > maximumPhysicalDNSServers {
		return physicalNetworkSnapshot{}, errors.New("too many physical DNS servers")
	}
	if !available && (interfaceName != "" || len(dnsServers) != 0) {
		return physicalNetworkSnapshot{}, errors.New("offline snapshot contains network data")
	}
	if available && interfaceName == "" {
		return physicalNetworkSnapshot{}, errors.New("online snapshot has no default-route interface")
	}

	nameservers := make([]netip.Addr, 0, len(dnsServers))
	seen := make(map[netip.Addr]bool)
	for _, value := range dnsServers {
		address, err := netip.ParseAddr(value)
		if err != nil ||
			address.Zone() != "" ||
			address.IsUnspecified() ||
			address.IsMulticast() {
			return physicalNetworkSnapshot{}, errors.New("invalid physical DNS server")
		}
		address = address.Unmap()
		if seen[address] {
			continue
		}
		seen[address] = true
		nameservers = append(nameservers, address)
	}

	var baseDNSConfig *dns.OSConfig
	if available && len(nameservers) != 0 {
		baseDNSConfig = &dns.OSConfig{
			Nameservers: nameservers,
		}
	}
	return physicalNetworkSnapshot{
		available:     available,
		interfaceName: interfaceName,
		baseDNSConfig: baseDNSConfig,
	}, nil
}

func validPhysicalInterfaceName(value string) bool {
	if value == "" {
		return true
	}
	for _, character := range value {
		if (character >= 'a' && character <= 'z') ||
			(character >= 'A' && character <= 'Z') ||
			(character >= '0' && character <= '9') ||
			character == '_' || character == '-' ||
			character == '.' || character == ':' {
			continue
		}
		return false
	}
	return true
}

var updatePhysicalDefaultRouteInterface = setPhysicalDefaultRouteInterface

func applyPhysicalNetworkSnapshot(
	snapshot physicalNetworkSnapshot,
	routerAdapter *platformRouter,
	injectNetworkEvent func(),
) {
	updatePhysicalDefaultRouteInterface(snapshot.interfaceName)
	routerAdapter.setBaseConfig(snapshot.baseDNSConfig)
	injectNetworkEvent()
}
