//go:build cgo

package main

import (
	"encoding/json"
	"errors"
	"net/netip"
	"sync"

	"tailscale.com/net/dns"
	"tailscale.com/wgengine/router"
)

type platformRouter struct {
	mu sync.Mutex

	callbacks     *platformCallbacks
	platformReady func() bool
	routerConfig  *router.Config
	dnsConfig     *dns.OSConfig
	callback      *router.CallbackRouter
}

func newPlatformRouter(
	callbacks *platformCallbacks,
	platformReady func() bool,
) *platformRouter {
	adapter := &platformRouter{
		callbacks:     callbacks,
		platformReady: platformReady,
	}
	adapter.callback = &router.CallbackRouter{
		SetBoth:  adapter.setBoth,
		SplitDNS: false,
		GetBaseConfigFunc: func() (dns.OSConfig, error) {
			// VpnConnection owns the complete resolver view. The base platform
			// resolver is not exposed through the Stage-model VPN API.
			return dns.OSConfig{}, dns.ErrGetBaseConfigNotSupported
		},
		InitialMTU: defaultTUNMTU,
	}
	return adapter
}

func (adapter *platformRouter) setBoth(
	routerConfig *router.Config,
	dnsConfig *dns.OSConfig,
) error {
	routerClone := routerConfig.Clone()
	var dnsClone *dns.OSConfig
	if dnsConfig != nil {
		copy := *dnsConfig
		copy.Hosts = cloneHostEntries(copy.Hosts)
		copy.Nameservers = append([]netip.Addr(nil), copy.Nameservers...)
		copy.SearchDomains = append(copy.SearchDomains[:0:0], copy.SearchDomains...)
		copy.MatchDomains = append(copy.MatchDomains[:0:0], copy.MatchDomains...)
		dnsClone = &copy
	}

	adapter.mu.Lock()
	wasActive := configRequiresPlatform(adapter.routerConfig, adapter.dnsConfig)
	adapter.routerConfig = routerClone
	adapter.dnsConfig = dnsClone
	adapter.mu.Unlock()

	isActive := configRequiresPlatform(routerClone, dnsClone)
	if !isActive && !wasActive {
		return nil
	}
	if !adapter.platformReady() {
		// There is nothing to clear when the platform has already been marked
		// unavailable. The native owner tears down VpnConnection itself.
		if !isActive {
			return nil
		}
		return errPlatformNotReady
	}
	return adapter.apply(routerClone, dnsClone)
}

func (adapter *platformRouter) reconfigure() error {
	adapter.mu.Lock()
	routerConfig := adapter.routerConfig.Clone()
	var dnsConfig *dns.OSConfig
	if adapter.dnsConfig != nil {
		copy := *adapter.dnsConfig
		copy.Hosts = cloneHostEntries(copy.Hosts)
		copy.Nameservers = append([]netip.Addr(nil), copy.Nameservers...)
		copy.SearchDomains = append(copy.SearchDomains[:0:0], copy.SearchDomains...)
		copy.MatchDomains = append(copy.MatchDomains[:0:0], copy.MatchDomains...)
		dnsConfig = &copy
	}
	adapter.mu.Unlock()

	if !configRequiresPlatform(routerConfig, dnsConfig) {
		return nil
	}
	if !adapter.platformReady() {
		return errPlatformNotReady
	}
	return adapter.apply(routerConfig, dnsConfig)
}

func (adapter *platformRouter) apply(
	routerConfig *router.Config,
	dnsConfig *dns.OSConfig,
) error {
	routerJSON, err := marshalRouterConfig(routerConfig)
	if err != nil {
		return err
	}
	dnsJSON, err := marshalDNSConfig(dnsConfig)
	if err != nil {
		return err
	}
	return adapter.callbacks.reconfigure(routerJSON, dnsJSON)
}

func configRequiresPlatform(
	routerConfig *router.Config,
	dnsConfig *dns.OSConfig,
) bool {
	return routerConfig != nil || (dnsConfig != nil && !dnsConfig.IsZero())
}

type routerConfigPayload struct {
	Schema       uint32   `json:"schema"`
	Active       bool     `json:"active"`
	LocalAddrs   []string `json:"localAddrs,omitempty"`
	Routes       []string `json:"routes,omitempty"`
	LocalRoutes  []string `json:"localRoutes,omitempty"`
	SubnetRoutes []string `json:"subnetRoutes,omitempty"`
	MTU          int      `json:"mtu,omitempty"`
}

func marshalRouterConfig(config *router.Config) ([]byte, error) {
	payload := routerConfigPayload{Schema: 1, Active: config != nil}
	if config == nil {
		return json.Marshal(payload)
	}
	// These fields are Linux implementation details. Seeing any of them at
	// the HarmonyOS boundary means platform classification regressed.
	if config.SNATSubnetRoutes ||
		config.StatefulFiltering ||
		config.NetfilterMode != 0 ||
		config.NetfilterKind != "" ||
		config.RemoveCGNATDropRule {
		return nil, errors.New("refusing Linux-only router configuration on HarmonyOS")
	}
	payload.LocalAddrs = prefixesToStrings(config.LocalAddrs)
	payload.Routes = prefixesToStrings(config.Routes)
	payload.LocalRoutes = prefixesToStrings(config.LocalRoutes)
	payload.SubnetRoutes = prefixesToStrings(config.SubnetRoutes)
	payload.MTU = config.NewMTU
	return json.Marshal(payload)
}

type dnsHostPayload struct {
	Address string   `json:"address"`
	Hosts   []string `json:"hosts"`
}

type dnsConfigPayload struct {
	Schema        uint32           `json:"schema"`
	Active        bool             `json:"active"`
	Hosts         []dnsHostPayload `json:"hosts,omitempty"`
	Nameservers   []string         `json:"nameservers,omitempty"`
	SearchDomains []string         `json:"searchDomains,omitempty"`
	MatchDomains  []string         `json:"matchDomains,omitempty"`
}

func marshalDNSConfig(config *dns.OSConfig) ([]byte, error) {
	payload := dnsConfigPayload{
		Schema: 1,
		Active: config != nil && !config.IsZero(),
	}
	if config == nil {
		return json.Marshal(payload)
	}
	for _, host := range config.Hosts {
		if host == nil {
			continue
		}
		payload.Hosts = append(payload.Hosts, dnsHostPayload{
			Address: host.Addr.String(),
			Hosts:   append([]string(nil), host.Hosts...),
		})
	}
	for _, nameserver := range config.Nameservers {
		payload.Nameservers = append(payload.Nameservers, nameserver.String())
	}
	for _, domain := range config.SearchDomains {
		payload.SearchDomains = append(payload.SearchDomains, string(domain))
	}
	for _, domain := range config.MatchDomains {
		payload.MatchDomains = append(payload.MatchDomains, string(domain))
	}
	return json.Marshal(payload)
}

func cloneHostEntries(entries []*dns.HostEntry) []*dns.HostEntry {
	if entries == nil {
		return nil
	}
	clone := make([]*dns.HostEntry, 0, len(entries))
	for _, entry := range entries {
		if entry == nil {
			clone = append(clone, nil)
			continue
		}
		copy := *entry
		copy.Hosts = append([]string(nil), copy.Hosts...)
		clone = append(clone, &copy)
	}
	return clone
}

func prefixesToStrings(prefixes []netip.Prefix) []string {
	if prefixes == nil {
		return nil
	}
	result := make([]string, 0, len(prefixes))
	for _, prefix := range prefixes {
		result = append(result, prefix.String())
	}
	return result
}
