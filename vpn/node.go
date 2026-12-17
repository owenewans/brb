package main

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/url"
	"strconv"
	"strings"
)

// Node is one server as the user gave it: the link stays as it came, everything else is read from it when needed.
type Node struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	URI  string `json:"uri"`
}

// Server is a node read for use: a hysteria2 server runs the original hysteria client, anything else is a sing-box
// outbound.
type Server struct {
	Kind     string         // hysteria2, juicity, vless, vmess, trojan, shadowsocks, tuic
	Name     string         // from the link, when it has one
	Host     string         // to keep it outside the tunnel
	Outbound map[string]any // for sing-box, without its tag
	Hy       *Hysteria
	Ju       *Juicity
}

// Hysteria is what the hysteria client needs from a hysteria2:// link.
type Hysteria struct {
	Server       string // host:port, host:port,port or host:from-to (port hopping)
	Auth         string
	SNI          string
	Insecure     bool
	PinSHA256    string
	Obfs         string
	ObfsPassword string
}

func nodeID(uri string) string {
	sum := sha256.Sum256([]byte(strings.TrimSpace(uri)))
	return hex.EncodeToString(sum[:])[:10]
}

func newNode(uri string) (Node, error) {
	uri = strings.TrimSpace(uri)
	s, err := parse(uri)
	if err != nil {
		return Node{}, err
	}
	name := s.Name
	if name == "" {
		name = s.Host
	}
	return Node{ID: nodeID(uri), Name: name, URI: uri}, nil
}

var errSkip = errors.New("not a server link")

func parse(uri string) (*Server, error) {
	scheme, _, ok := strings.Cut(uri, "://")
	if !ok {
		return nil, errSkip
	}
	switch strings.ToLower(scheme) {
	case "hysteria2", "hy2":
		return parseHysteria2(uri)
	case "vless":
		return parseVless(uri)
	case "vmess":
		return parseVmess(uri)
	case "trojan":
		return parseTrojan(uri)
	case "ss":
		return parseShadowsocks(uri)
	case "tuic":
		return parseTuic(uri)
	case "juicity":
		return parseJuicity(uri)
	case "hysteria":
		return nil, errors.New("hysteria v1 is not supported, only hysteria2")
	}
	return nil, fmt.Errorf("%s links are not supported", scheme)
}

// ---------------------------------------------------------------- hysteria2

// hysteria2://auth@host:port,port-port/?sni=&insecure=1&obfs=salamander&obfs-password=&pinSHA256=#name
// The port part may list ports and ranges, which url.Parse refuses, so it is read by hand.
func parseHysteria2(uri string) (*Server, error) {
	_, rest, _ := strings.Cut(uri, "://")
	rest, frag, _ := strings.Cut(rest, "#")
	rest, query, _ := strings.Cut(rest, "?")
	authority, _, _ := strings.Cut(rest, "/")
	auth := ""
	if i := strings.LastIndex(authority, "@"); i >= 0 {
		a, err := url.PathUnescape(authority[:i])
		if err != nil {
			a = authority[:i]
		}
		auth, authority = a, authority[i+1:]
	}
	host, ports := authority, "443"
	if strings.HasPrefix(authority, "[") {
		end := strings.Index(authority, "]")
		if end < 0 {
			return nil, errors.New("broken IPv6 address")
		}
		host = authority[1:end]
		if p, ok := strings.CutPrefix(authority[end+1:], ":"); ok && p != "" {
			ports = p
		}
	} else if h, p, ok := strings.Cut(authority, ":"); ok {
		host = h
		if p != "" {
			ports = p
		}
	}
	if host == "" {
		return nil, errors.New("no server in the link")
	}
	q, _ := url.ParseQuery(query)
	if m := q.Get("mport"); m != "" {
		ports = m
	}
	for _, part := range strings.Split(ports, ",") {
		a, b, _ := strings.Cut(part, "-")
		if _, err := strconv.Atoi(a); err != nil {
			return nil, fmt.Errorf("bad port %q", part)
		}
		if b != "" {
			if _, err := strconv.Atoi(b); err != nil {
				return nil, fmt.Errorf("bad port %q", part)
			}
		}
	}
	hy := &Hysteria{
		Server:       net.JoinHostPort(host, ports),
		Auth:         auth,
		SNI:          q.Get("sni"),
		Insecure:     truthy(q.Get("insecure")) || truthy(q.Get("allowInsecure")),
		PinSHA256:    q.Get("pinSHA256"),
		Obfs:         q.Get("obfs"),
		ObfsPassword: q.Get("obfs-password"),
	}
	if hy.Obfs != "" && hy.Obfs != "salamander" {
		return nil, fmt.Errorf("obfs %q is not supported", hy.Obfs)
	}
	return &Server{Kind: "hysteria2", Name: fragment(frag), Host: host, Hy: hy}, nil
}

// hysteriaConfig is the client's config: a socks5 proxy on a local port that sing-box sends this server's traffic to
func (h *Hysteria) config(port int) map[string]any {
	c := map[string]any{
		"server": h.Server,
		"auth":   h.Auth,
		"socks5": map[string]any{"listen": fmt.Sprintf("127.0.0.1:%d", port)},
		"lazy":   true,
	}
	t := map[string]any{"insecure": h.Insecure}
	if h.SNI != "" {
		t["sni"] = h.SNI
	}
	if h.PinSHA256 != "" {
		t["pinSHA256"] = h.PinSHA256
	}
	c["tls"] = t
	if h.Obfs == "salamander" {
		c["obfs"] = map[string]any{"type": "salamander", "salamander": map[string]any{"password": h.ObfsPassword}}
	}
	return c
}


// Juicity is what juicity-client needs from a juicity:// link.
type Juicity struct {
	Server                string
	UUID                  string
	Password              string
	SNI                   string
	AllowInsecure         bool
	CongestionControl     string
	PinnedCertChainSha256 string
}

// juicity://uuid:password@host:port?congestion_control=bbr&sni=&allow_insecure=1&pinned_certchain_sha256=#name
func parseJuicity(uri string) (*Server, error) {
	u, err := url.Parse(uri)
	if err != nil {
		return nil, err
	}
	host, port, err := hostPort(u, 443)
	if err != nil {
		return nil, err
	}
	q := u.Query()
	password, _ := u.User.Password()
	ju := &Juicity{
		Server:                net.JoinHostPort(host, strconv.Itoa(port)),
		UUID:                  u.User.Username(),
		Password:              password,
		SNI:                   first(q.Get("sni"), host),
		AllowInsecure:         truthy(q.Get("allow_insecure")) || truthy(q.Get("insecure")),
		CongestionControl:     first(q.Get("congestion_control"), "bbr"),
		PinnedCertChainSha256: q.Get("pinned_certchain_sha256"),
	}
	return &Server{Kind: "juicity", Name: fragment(u.Fragment), Host: host, Ju: ju}, nil
}

// config is juicity-client's config: a socks5 proxy on a local port that sing-box sends this server's traffic to
func (j *Juicity) config(port int) map[string]any {
	c := map[string]any{
		"listen":             fmt.Sprintf("127.0.0.1:%d", port),
		"server":             j.Server,
		"uuid":               j.UUID,
		"password":           j.Password,
		"allow_insecure":     j.AllowInsecure,
		"congestion_control": first(j.CongestionControl, "bbr"),
		"log_level":          "warn",
	}
	if j.SNI != "" {
		c["sni"] = j.SNI
	}
	if j.PinnedCertChainSha256 != "" {
		c["pinned_certchain_sha256"] = j.PinnedCertChainSha256
	}
	return c
}

// ---------------------------------------------------------------- the others, for sing-box

func parseVless(uri string) (*Server, error) {
	u, err := url.Parse(uri)
	if err != nil {
		return nil, err
	}
	host, port, err := hostPort(u, 443)
	if err != nil {
		return nil, err
	}
	q := u.Query()
	out := map[string]any{
		"type": "vless", "server": host, "server_port": port,
		"uuid": u.User.Username(), "packet_encoding": "xudp",
	}
	if f := q.Get("flow"); f != "" {
		out["flow"] = f
	}
	if err := streamSettings(out, q, host, q.Get("security"), false); err != nil {
		return nil, err
	}
	return &Server{Kind: "vless", Name: fragment(u.Fragment), Host: host, Outbound: out}, nil
}

func parseTrojan(uri string) (*Server, error) {
	u, err := url.Parse(uri)
	if err != nil {
		return nil, err
	}
	host, port, err := hostPort(u, 443)
	if err != nil {
		return nil, err
	}
	q := u.Query()
	out := map[string]any{"type": "trojan", "server": host, "server_port": port, "password": u.User.Username()}
	sec := q.Get("security")
	if sec == "" {
		sec = "tls" // trojan is tls unless it says otherwise
	}
	if err := streamSettings(out, q, host, sec, false); err != nil {
		return nil, err
	}
	return &Server{Kind: "trojan", Name: fragment(u.Fragment), Host: host, Outbound: out}, nil
}

// vmess://base64({"v":"2","ps":name,"add":host,"port":..,"id":uuid,"aid":..,"scy":..,"net":..,"type":..,
// "host":..,"path":..,"tls":"tls","sni":..,"alpn":..,"fp":..})
func parseVmess(uri string) (*Server, error) {
	_, body, _ := strings.Cut(uri, "://")
	body, _, _ = strings.Cut(body, "#")
	raw, err := unbase64(body)
	if err != nil {
		return nil, errors.New("the vmess link is not base64")
	}
	var v map[string]any
	if err := json.Unmarshal(raw, &v); err != nil {
		return nil, errors.New("the vmess link has no settings in it")
	}
	host := str(v["add"])
	port, _ := strconv.Atoi(str(v["port"]))
	if host == "" || port == 0 {
		return nil, errors.New("no server in the link")
	}
	aid, _ := strconv.Atoi(str(v["aid"]))
	sec := str(v["scy"])
	if sec == "" {
		sec = "auto"
	}
	out := map[string]any{
		"type": "vmess", "server": host, "server_port": port,
		"uuid": str(v["id"]), "alter_id": aid, "security": sec, "packet_encoding": "xudp",
	}
	q := url.Values{}
	for k, from := range map[string]string{
		"type": "net", "host": "host", "path": "path", "sni": "sni", "alpn": "alpn", "fp": "fp", "headerType": "type",
	} {
		if s := str(v[from]); s != "" {
			q.Set(k, s)
		}
	}
	if str(v["net"]) == "grpc" {
		q.Set("serviceName", str(v["path"]))
	}
	if truthy(str(v["allowInsecure"])) {
		q.Set("allowInsecure", "1")
	}
	if err := streamSettings(out, q, host, str(v["tls"]), false); err != nil {
		return nil, err
	}
	return &Server{Kind: "vmess", Name: str(v["ps"]), Host: host, Outbound: out}, nil
}

// ss://base64(method:password)@host:port#name, ss://method:password@host:port#name (2022 ciphers),
// or the old ss://base64(method:password@host:port)#name
func parseShadowsocks(uri string) (*Server, error) {
	_, body, _ := strings.Cut(uri, "://")
	body, frag, _ := strings.Cut(body, "#")
	body, query, _ := strings.Cut(body, "?")
	body = strings.TrimSuffix(body, "/")
	if !strings.Contains(body, "@") {
		raw, err := unbase64(body)
		if err != nil {
			return nil, errors.New("the shadowsocks link is not readable")
		}
		body = string(raw)
	}
	i := strings.LastIndex(body, "@")
	if i < 0 {
		return nil, errors.New("no server in the link")
	}
	user, hp := body[:i], body[i+1:]
	if raw, err := unbase64(user); err == nil && strings.Contains(string(raw), ":") {
		user = string(raw)
	} else if u, err := url.PathUnescape(user); err == nil {
		user = u
	}
	method, password, ok := strings.Cut(user, ":")
	if !ok {
		return nil, errors.New("no cipher and password in the link")
	}
	host, p, err := net.SplitHostPort(hp)
	if err != nil {
		return nil, err
	}
	port, err := strconv.Atoi(p)
	if err != nil {
		return nil, fmt.Errorf("bad port %q", p)
	}
	q, _ := url.ParseQuery(query)
	if q.Get("plugin") != "" {
		return nil, errors.New("shadowsocks plugins are not supported")
	}
	out := map[string]any{"type": "shadowsocks", "server": host, "server_port": port, "method": method, "password": password}
	return &Server{Kind: "shadowsocks", Name: fragment(frag), Host: host, Outbound: out}, nil
}

// tuic://uuid:password@host:port?congestion_control=bbr&alpn=h3&sni=&udp_relay_mode=native&allow_insecure=1#name
func parseTuic(uri string) (*Server, error) {
	u, err := url.Parse(uri)
	if err != nil {
		return nil, err
	}
	host, port, err := hostPort(u, 443)
	if err != nil {
		return nil, err
	}
	q := u.Query()
	password, _ := u.User.Password()
	out := map[string]any{"type": "tuic", "server": host, "server_port": port, "uuid": u.User.Username(), "password": password}
	if c := q.Get("congestion_control"); c != "" {
		out["congestion_control"] = c
	}
	if m := q.Get("udp_relay_mode"); m != "" {
		out["udp_relay_mode"] = m
	}
	t := map[string]any{"enabled": true, "server_name": first(q.Get("sni"), host)}
	if truthy(q.Get("allow_insecure")) || truthy(q.Get("insecure")) {
		t["insecure"] = true
	}
	if a := q.Get("alpn"); a != "" {
		t["alpn"] = strings.Split(a, ",")
	}
	out["tls"] = t
	return &Server{Kind: "tuic", Name: fragment(u.Fragment), Host: host, Outbound: out}, nil
}

// streamSettings adds tls (or reality) and the transport the link names, the way v2ray-style links spell them
func streamSettings(out map[string]any, q url.Values, host, security string, _ bool) error {
	switch security {
	case "tls", "reality", "xtls":
		t := map[string]any{"enabled": true, "server_name": first(q.Get("sni"), q.Get("peer"), host)}
		if truthy(q.Get("allowInsecure")) || truthy(q.Get("insecure")) {
			t["insecure"] = true
		}
		if a := q.Get("alpn"); a != "" {
			t["alpn"] = strings.Split(a, ",")
		}
		fp := q.Get("fp")
		if security == "reality" {
			if q.Get("pbk") == "" {
				return errors.New("the reality link has no public key")
			}
			r := map[string]any{"enabled": true, "public_key": q.Get("pbk")}
			if sid := q.Get("sid"); sid != "" {
				r["short_id"] = sid
			}
			t["reality"] = r
			fp = first(fp, "chrome") // sing-box speaks reality only through utls
		}
		if fp != "" && fp != "none" {
			t["utls"] = map[string]any{"enabled": true, "fingerprint": fp}
		}
		out["tls"] = t
	case "", "none":
	default:
		return fmt.Errorf("security %q is not supported", security)
	}
	path := q.Get("path")
	hostHeader := q.Get("host")
	switch kind := first(q.Get("type"), "tcp"); kind {
	case "tcp", "raw":
		if q.Get("headerType") == "http" {
			return errors.New("tcp with http camouflage is not supported")
		}
	case "ws", "websocket":
		ws := map[string]any{"type": "ws", "path": first(path, "/")}
		// ?ed=2048 in the path is early data, which sing-box sets apart
		if p, rawq, ok := strings.Cut(path, "?"); ok {
			pq, _ := url.ParseQuery(rawq)
			if ed, err := strconv.Atoi(pq.Get("ed")); err == nil && ed > 0 {
				ws["path"] = first(p, "/")
				ws["max_early_data"] = ed
				ws["early_data_header_name"] = "Sec-WebSocket-Protocol"
			}
		}
		if hostHeader != "" {
			ws["headers"] = map[string]any{"Host": hostHeader}
		}
		out["transport"] = ws
	case "grpc":
		out["transport"] = map[string]any{"type": "grpc", "service_name": q.Get("serviceName")}
	case "http", "h2":
		h := map[string]any{"type": "http"}
		if hostHeader != "" {
			h["host"] = strings.Split(hostHeader, ",")
		}
		if path != "" {
			h["path"] = path
		}
		out["transport"] = h
	case "httpupgrade":
		h := map[string]any{"type": "httpupgrade", "path": first(path, "/")}
		if hostHeader != "" {
			h["host"] = hostHeader
		}
		out["transport"] = h
	default:
		return fmt.Errorf("the %s transport is not supported by sing-box", kind)
	}
	return nil
}

// ---------------------------------------------------------------- small things

func hostPort(u *url.URL, def int) (string, int, error) {
	host := u.Hostname()
	if host == "" {
		return "", 0, errors.New("no server in the link")
	}
	port := def
	if p := u.Port(); p != "" {
		n, err := strconv.Atoi(p)
		if err != nil {
			return "", 0, fmt.Errorf("bad port %q", p)
		}
		port = n
	}
	return host, port, nil
}

func fragment(f string) string {
	if s, err := url.PathUnescape(f); err == nil {
		f = s
	}
	return strings.TrimSpace(f)
}

func truthy(s string) bool {
	switch strings.ToLower(s) {
	case "1", "true", "yes":
		return true
	}
	return false
}

func first(s ...string) string {
	for _, x := range s {
		if x != "" {
			return x
		}
	}
	return ""
}

func str(v any) string {
	switch x := v.(type) {
	case nil:
		return ""
	case string:
		return x
	case float64:
		return strconv.FormatFloat(x, 'f', -1, 64)
	default:
		return fmt.Sprint(x)
	}
}

func unbase64(s string) ([]byte, error) {
	s = strings.Map(func(r rune) rune {
		if r == '\n' || r == '\r' || r == ' ' || r == '\t' {
			return -1
		}
		return r
	}, s)
	for _, enc := range []*base64.Encoding{base64.StdEncoding, base64.RawStdEncoding, base64.URLEncoding, base64.RawURLEncoding} {
		if b, err := enc.DecodeString(s); err == nil {
			return b, nil
		}
	}
	return nil, errors.New("not base64")
}
