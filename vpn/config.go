package main

import (
	"context"
	"net"
	"net/netip"
	"os"
	"sort"
	"time"
)

const (
	tunName  = "brb0"
	probeURL = "https://www.gstatic.com/generate_204"
)

// a node ready to run: a sing-box outbound, and for hysteria2 the client that serves it on a local port
type ready struct {
	node Node
	srv  *Server
	port int // of the hysteria client's socks5, 0 for the others
}

// prepare reads the nodes and gives each hysteria2 server a port; the ones that can't be read come back with the reason
func prepare(nodes []Node, firstPort int) (out []ready, bad map[string]string) {
	bad = map[string]string{}
	port := firstPort
	for _, n := range nodes {
		s, err := parse(n.URI)
		if err != nil {
			bad[n.ID] = err.Error()
			continue
		}
		r := ready{node: n, srv: s}
		if s.Hy != nil || s.Ju != nil {
			r.port = port
			port++
		}
		out = append(out, r)
	}
	return out, bad
}

func outbound(r ready) map[string]any {
	if r.srv.Hy != nil || r.srv.Ju != nil {
		return map[string]any{"type": "socks", "tag": r.node.ID, "server": "127.0.0.1", "server_port": r.port, "version": "5"}
	}
	o := map[string]any{"tag": r.node.ID}
	for k, v := range r.srv.Outbound {
		o[k] = v
	}
	return o
}

// singBox builds the config. With tun it takes the whole machine's traffic; without, it only serves the tests.
func singBox(nodes []ready, selected string, api, secret string, tun bool, exclude []string) map[string]any {
	tags := make([]string, 0, len(nodes))
	outs := []any{}
	for _, r := range nodes {
		tags = append(tags, r.node.ID)
		outs = append(outs, outbound(r))
	}
	def := "auto"
	for _, t := range tags {
		if t == selected {
			def = t
		}
	}
	outs = append(outs,
		map[string]any{
			"type": "urltest", "tag": "auto", "outbounds": tags,
			"url": probeURL, "interval": "3m", "tolerance": 50, "idle_timeout": "30m",
		},
		map[string]any{"type": "selector", "tag": "proxy", "outbounds": append([]string{"auto"}, tags...), "default": def},
		map[string]any{"type": "direct", "tag": "direct"},
	)
	c := map[string]any{
		"log":       map[string]any{"level": logLevel(), "timestamp": true},
		"outbounds": outs,
		"experimental": map[string]any{
			"clash_api": map[string]any{"external_controller": api, "secret": secret},
		},
	}
	if !tun {
		c["route"] = map[string]any{"final": "direct", "auto_detect_interface": true}
		return c
	}
	c["inbounds"] = []any{map[string]any{
		"type": "tun", "tag": "tun", "interface_name": tunName,
		"address":               []string{"172.19.0.1/30", "fdfe:dcba:9876::1/126"},
		"mtu":                   9000,
		"auto_route":            true,
		"strict_route":          true, // nothing gets around it while it runs
		"route_exclude_address": exclude,
	}}
	c["dns"] = map[string]any{
		"servers": []any{
			map[string]any{"type": "https", "tag": "remote", "server": "1.1.1.1", "detour": "proxy"},
			map[string]any{"type": "local", "tag": "local"},
		},
		"final": "remote",
		// apps get no IPv6 addresses: many servers have no IPv6 out, and an app that tries it first gets nothing.
		// The tunnel still takes IPv6 (its address below), so none of it leaks past
		"strategy": "ipv4_only",
	}
	c["route"] = map[string]any{
		"auto_detect_interface":   true,
		"default_domain_resolver": "local",
		"final":                   "proxy",
		"rules": []any{
			map[string]any{"action": "sniff"},
			map[string]any{"protocol": "dns", "action": "hijack-dns"},
			map[string]any{"ip_is_private": true, "outbound": "direct"},
			// the hysteria clients reach their servers themselves
			map[string]any{"process_name": []string{"hysteria", "juicity-client"}, "outbound": "direct"},
		},
	}
	return c
}

// hysteriaHosts are the addresses of the hysteria2 servers, kept outside the tunnel so their own traffic does not loop
// back into it
func hysteriaHosts(nodes []ready) []string {
	hosts := map[string]bool{}
	for _, r := range nodes {
		if r.srv.Hy != nil || r.srv.Ju != nil {
			hosts[r.srv.Host] = true
		}
	}
	var out []string
	seen := map[string]bool{}
	for h := range hosts {
		addrs := []netip.Addr{}
		if a, err := netip.ParseAddr(h); err == nil {
			addrs = append(addrs, a)
		} else {
			ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
			ips, _ := net.DefaultResolver.LookupNetIP(ctx, "ip", h)
			cancel()
			addrs = append(addrs, ips...)
		}
		for _, a := range addrs {
			a = a.Unmap()
			bits := 32
			if a.Is6() {
				bits = 128
			}
			p := netip.PrefixFrom(a, bits).String()
			if !seen[p] {
				seen[p] = true
				out = append(out, p)
			}
		}
	}
	sort.Strings(out)
	return out
}

// logLevel is sing-box's: warn, or BRB_VPN_LOG (debug, info…) on the service to see every connection
func logLevel() string {
	if l := os.Getenv("BRB_VPN_LOG"); l != "" {
		return l
	}
	return "warn"
}
