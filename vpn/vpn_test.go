package main

import (
	"encoding/base64"
	"encoding/json"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

func TestParse(t *testing.T) {
	vm, _ := json.Marshal(map[string]any{"v": "2", "ps": "vm ws", "add": "a.example", "port": 443, "id": "u-1", "aid": "0",
		"net": "ws", "path": "/p?ed=2048", "host": "cdn.example", "tls": "tls", "sni": "s.example"})
	cases := []struct {
		uri, kind, name, want string // want: a field to check, as key=value on the outbound or hysteria config
	}{
		{"hysteria2://pass%40word@h.example:443,5000-6000/?sni=s.example&insecure=1&obfs=salamander&obfs-password=xyz#My%20HY", "hysteria2", "My HY", "server=h.example:443,5000-6000"},
		{"hy2://p@[2001:db8::1]:8443?pinSHA256=AB#v6", "hysteria2", "v6", "server=[2001:db8::1]:8443"},
		{"hy2://p@h.example?mport=20000-30000", "hysteria2", "", "server=h.example:20000-30000"},
		{"vless://u-1@v.example:443?security=reality&pbk=PK&sid=ab&sni=www.example&flow=xtls-rprx-vision&type=tcp#Reality", "vless", "Reality", "flow=xtls-rprx-vision"},
		{"vless://u-1@v.example:443?security=tls&type=ws&path=%2Fws%3Fed%3D2048&host=cdn.example#WS", "vless", "WS", "transport.path=/ws"},
		{"vless://u-1@v.example:443?security=tls&type=grpc&serviceName=svc", "vless", "", "transport.service_name=svc"},
		{"trojan://pw@t.example:443?sni=s.example#Troj", "trojan", "Troj", "password=pw"},
		{"vmess://" + base64.StdEncoding.EncodeToString(vm), "vmess", "vm ws", "transport.max_early_data=2048"},
		{"ss://" + base64.RawURLEncoding.EncodeToString([]byte("aes-128-gcm:pw")) + "@s.example:8388#SS", "shadowsocks", "SS", "method=aes-128-gcm"},
		{"ss://2022-blake3-aes-128-gcm:a%2Bb%3D@s.example:8388#SS22", "shadowsocks", "SS22", "password=a+b="},
		{"ss://" + base64.StdEncoding.EncodeToString([]byte("chacha20-ietf-poly1305:pw@old.example:1234")) + "#Old", "shadowsocks", "Old", "server_port=1234"},
		{"tuic://u-1:pw@q.example:443?congestion_control=bbr&alpn=h3&sni=s.example#T", "tuic", "T", "password=pw"},
		{"juicity://u-1:pw@j.example:443?congestion_control=bbr&sni=s.example&allow_insecure=1&pinned_certchain_sha256=HASH#J", "juicity", "J", "pinned_certchain_sha256=HASH"},
	}
	for _, c := range cases {
		s, err := parse(c.uri)
		if err != nil {
			t.Errorf("%s: %v", c.uri, err)
			continue
		}
		if s.Kind != c.kind || s.Name != c.name {
			t.Errorf("%s: got %s %q", c.uri, s.Kind, s.Name)
		}
		var obj map[string]any
		switch {
		case s.Hy != nil:
			obj = s.Hy.config(1)
		case s.Ju != nil:
			obj = s.Ju.config(1)
		default:
			obj = s.Outbound
		}
		key, want, _ := cut(c.want)
		if got := lookup(obj, key); got != want {
			t.Errorf("%s: %s = %q, want %q", c.uri, key, got, want)
		}
	}
	for _, bad := range []string{"hysteria://x@h:1", "vless://u@h:1?type=xhttp&security=tls", "ss://YWVz@h:1?plugin=obfs", "foo"} {
		if _, err := parse(bad); err == nil {
			t.Errorf("%s: no error", bad)
		}
	}
}

func cut(s string) (string, string, bool) {
	for i := range s {
		if s[i] == '=' {
			return s[:i], s[i+1:], true
		}
	}
	return s, "", false
}

func lookup(m map[string]any, key string) string {
	var cur any = m
	for _, part := range splitDot(key) {
		mm, ok := cur.(map[string]any)
		if !ok {
			return ""
		}
		cur = mm[part]
	}
	return str(cur)
}

func splitDot(s string) []string {
	var out []string
	start := 0
	for i := range s {
		if s[i] == '.' {
			out = append(out, s[start:i])
			start = i + 1
		}
	}
	return append(out, s[start:])
}

func TestSplit(t *testing.T) {
	blob := base64.StdEncoding.EncodeToString([]byte("hy2://a@h:1#x\nvless://u@h:2#y\n"))
	subs, links := split("https://sub.example/abc\n" + blob + "  trojan://p@h:3")
	if len(subs) != 1 || len(links) != 3 {
		t.Fatalf("got %v %v", subs, links)
	}
	_, links = split("hy2://a@h:1#🇳🇱 Amsterdam  2\nvless://u@h:2#y z\r\ntrojan://p@h:3")
	if len(links) != 3 || links[0] != "hy2://a@h:1#🇳🇱 Amsterdam 2" || links[1] != "vless://u@h:2#y z" {
		t.Fatalf("names with spaces: %q", links)
	}
	for _, link := range []string{"hy2://a@h.example:1?insecure=1#🇳🇱 Amsterdam 2", "vless://11111111-1111-1111-1111-111111111111@h.example:2?security=none#🇳🇱 Amsterdam 2",
		"trojan://p@h.example:3#🇳🇱 Amsterdam 2", "ss://YWVzLTEyOC1nY206cA@h.example:4#🇳🇱 Amsterdam 2"} {
		if n, err := newNode(link); err != nil || n.Name != "🇳🇱 Amsterdam 2" {
			t.Errorf("%s: %q %v", link, n.Name, err)
		}
	}
}

// the config sing-box gets, checked by sing-box itself (BRB_SINGBOX=path)
func TestSingBoxAccepts(t *testing.T) {
	bin := os.Getenv("BRB_SINGBOX")
	if bin == "" {
		t.Skip("BRB_SINGBOX not set")
	}
	nodes := []Node{}
	for _, u := range []string{
		"hy2://p@h.example:443?insecure=1#a",
		"vless://11111111-1111-1111-1111-111111111111@v.example:443?security=reality&pbk=" + url.QueryEscape("Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw") + "&sid=ab&sni=www.example&flow=xtls-rprx-vision#b",
		"vless://11111111-1111-1111-1111-111111111111@v.example:443?security=tls&type=ws&path=%2Fws%3Fed%3D2048&host=cdn.example#c",
		"trojan://pw@t.example:443?sni=s.example&type=grpc&serviceName=g#d",
		"ss://2022-blake3-aes-128-gcm:" + url.QueryEscape("k5BkmTlx5oKdkwqL01cA/Q==") + "@s.example:8388#e",
		"tuic://11111111-1111-1111-1111-111111111111:pw@q.example:443?congestion_control=bbr&alpn=h3#f",
	} {
		n, err := newNode(u)
		if err != nil {
			t.Fatal(u, err)
		}
		nodes = append(nodes, n)
	}
	ready, bad := prepare(nodes, 21000)
	if len(bad) > 0 {
		t.Fatal(bad)
	}
	for _, tun := range []bool{true, false} {
		cfg := singBox(ready, ready[2].node.ID, "127.0.0.1:9", "s", tun, []string{"192.0.2.1/32"})
		b, _ := json.MarshalIndent(cfg, "", " ")
		path := filepath.Join(t.TempDir(), "c.json")
		_ = os.WriteFile(path, b, 0o600)
		if out, err := exec.Command(bin, "check", "-c", path).CombinedOutput(); err != nil || len(out) > 0 {
			t.Fatalf("tun=%v: %v\n%s\n%s", tun, err, out, b)
		}
	}
}

// a real run against local servers (BRB_RIG=1, with BRB_HYSTERIA and BRB_SSPW): the original hysteria clients, the
// delays, a switch of server
func TestRig(t *testing.T) {
	if os.Getenv("BRB_RIG") == "" {
		t.Skip("BRB_RIG not set")
	}
	singBin, hyBin = os.Getenv("BRB_SINGBOX"), os.Getenv("BRB_HYSTERIA")
	vm, _ := json.Marshal(map[string]any{"v": "2", "ps": "vmess ws", "add": "127.0.0.1", "port": "4443",
		"id": "22222222-2222-2222-2222-222222222222", "aid": "0", "net": "ws", "path": "/v", "tls": ""})
	links := []string{
		"hysteria2://pw1@127.0.0.1:4431/?sni=test.local&insecure=1#hy plain",
		"hy2://pw2@127.0.0.1:4432?sni=test.local&insecure=1&obfs=salamander&obfs-password=obfs-pass#hy obfs",
		"vless://11111111-1111-1111-1111-111111111111@127.0.0.1:4440?security=none#vless",
		"trojan://tp@127.0.0.1:4441?sni=test.local&allowInsecure=1#trojan",
		"ss://2022-blake3-aes-128-gcm:" + url.QueryEscape(os.Getenv("BRB_SSPW")) + "@127.0.0.1:4442#ss",
		"vmess://" + base64.StdEncoding.EncodeToString(vm),
		"hysteria2://pw1@127.0.0.1:4499/?insecure=1#dead",
	}
	var nodes []Node
	for _, l := range links {
		n, err := newNode(l)
		if err != nil {
			t.Fatal(l, err)
		}
		nodes = append(nodes, n)
	}
	ready, _ := prepare(nodes, 21700)
	e, err := start(ready, "auto", false, "127.0.0.1:9799", t.TempDir(), os.Getuid(), os.Getgid())
	if err != nil {
		t.Fatal(err)
	}
	defer e.stop()
	res := e.measure(ready)
	for _, n := range nodes {
		t.Logf("%-10s %-12s %d ms", n.ID, n.Name, res[n.ID])
		if (n.Name == "dead") != (res[n.ID] < 0) {
			t.Errorf("%s: %d", n.Name, res[n.ID])
		}
	}
	if err := e.choose(nodes[1].ID); err != nil {
		t.Fatal(err)
	}
	if cur, _ := e.now(); cur != nodes[1].ID {
		t.Errorf("now %s, want %s", cur, nodes[1].ID)
	}
	if err := e.choose("auto"); err != nil {
		t.Fatal(err)
	}
	e.retest()
	cur, _ := e.now()
	t.Logf("auto chose %s", cur)
	if cur == nodes[6].ID || cur == "" {
		t.Errorf("auto chose %q", cur)
	}
}
