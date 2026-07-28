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
	baseDNSConfig *dns.OSConfig
	appliedActive bool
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
		SetBoth:           adapter.setBoth,
		SplitDNS:          false,
		GetBaseConfigFunc: adapter.getBaseConfig,
		InitialMTU:        defaultTUNMTU,
	}
	return adapter
}

func (adapter *platformRouter) setBoth(
	routerConfig *router.Config,
	dnsConfig *dns.OSConfig,
) error {
	routerClone := routerConfig.Clone()
	dnsClone := cloneDNSConfig(dnsConfig)

	adapter.mu.Lock()
	adapter.routerConfig = routerClone
	adapter.dnsConfig = dnsClone
	adapter.mu.Unlock()
	return nil
}

func (adapter *platformRouter) reconfigure() error {
	adapter.mu.Lock()
	routerConfig := adapter.routerConfig.Clone()
	dnsConfig := cloneDNSConfig(adapter.dnsConfig)
	wasActive := adapter.appliedActive
	adapter.mu.Unlock()

	isActive := configRequiresPlatform(routerConfig, dnsConfig)
	if !isActive && !wasActive {
		return nil
	}
	if !adapter.platformReady() {
		// There is nothing to clear when the platform has already been marked
		// unavailable. The native owner tears down VpnConnection itself.
		if !isActive {
			adapter.mu.Lock()
			adapter.appliedActive = false
			adapter.mu.Unlock()
			return nil
		}
		return errPlatformNotReady
	}
	if err := adapter.apply(routerConfig, dnsConfig); err != nil {
		return err
	}
	adapter.mu.Lock()
	adapter.appliedActive = isActive
	adapter.mu.Unlock()
	return nil
}

func (adapter *platformRouter) setBaseConfig(config *dns.OSConfig) {
	adapter.mu.Lock()
	adapter.baseDNSConfig = cloneDNSConfig(config)
	adapter.mu.Unlock()
}

func (adapter *platformRouter) getBaseConfig() (dns.OSConfig, error) {
	adapter.mu.Lock()
	config := cloneDNSConfig(adapter.baseDNSConfig)
	adapter.mu.Unlock()
	if config == nil {
		return dns.OSConfig{}, dns.ErrGetBaseConfigNotSupported
	}
	return *config, nil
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
	// LocalBackend populates Linux netfilter defaults even though the
	// OpenHarmony build uses a callback router and never installs those rules.
	// They are inert for a client-only configuration. Advertising this device
	// as a subnet router is not implemented, so reject that capability rather
	// than rejecting the harmless defaults present on every real config.
	if len(config.SubnetRoutes) != 0 {
		return nil, errors.New("subnet-router advertisement is unsupported on HarmonyOS")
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

func cloneDNSConfig(config *dns.OSConfig) *dns.OSConfig {
	if config == nil {
		return nil
	}
	copy := *config
	copy.Hosts = cloneHostEntries(copy.Hosts)
	copy.Nameservers = append([]netip.Addr(nil), copy.Nameservers...)
	copy.SearchDomains = append(copy.SearchDomains[:0:0], copy.SearchDomains...)
	copy.MatchDomains = append(copy.MatchDomains[:0:0], copy.MatchDomains...)
	return &copy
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
