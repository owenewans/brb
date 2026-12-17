package main

import (
	"bufio"
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

// the programs, as packaged; the tests point them elsewhere
var (
	singBin = "/usr/bin/sing-box"
	hyBin   = "/usr/bin/hysteria"
	juBin   = "/usr/bin/juicity-client"
)

const (
	runDir    = "/run/brb-vpn"
	sockPath  = runDir + "/ctl.sock"
	mainAPI   = "127.0.0.1:9790"
	testAPI   = "127.0.0.1:9791"
	mainPorts = 21100
	testPorts = 21600
)

// Runtime is what the service knows that the files don't: whether it is up, which server carries the traffic, the
// measured delays
type Runtime struct {
	Running bool           `json:"running"`
	Busy    bool           `json:"busy"`    // connecting
	Testing bool           `json:"testing"` // measuring the servers
	Error   string         `json:"error,omitempty"`
	Current string         `json:"current,omitempty"` // the node in use
	Since   int64          `json:"since,omitempty"`
	Tested  int64          `json:"tested,omitempty"`
	Delays  map[string]int `json:"delays"` // ms; -1 is no answer
}

type daemon struct {
	st       store
	uid, gid int
	home     string

	mu       sync.Mutex
	eng      *engine
	rt       Runtime
	lastFail time.Time
	tested   string // the servers the last delays are for
	watchers map[chan struct{}]bool
	wake     chan struct{}
}

func runDaemon(username string) error {
	u, err := user.Lookup(username)
	if err != nil {
		return err
	}
	uid, _ := strconv.Atoi(u.Uid)
	gid, _ := strconv.Atoi(u.Gid)
	d := &daemon{
		st:       store{dir: filepath.Join(u.HomeDir, ".config/brb/vpn"), uid: uid, gid: gid},
		uid:      uid,
		gid:      gid,
		home:     u.HomeDir,
		watchers: map[chan struct{}]bool{},
		wake:     make(chan struct{}, 1),
	}
	d.rt.Delays = map[string]int{}
	d.st.migrate(u.HomeDir)
	if err := os.MkdirAll(runDir, 0o755); err != nil {
		return err
	}
	_ = os.Remove(sockPath)
	ln, err := net.Listen("unix", sockPath)
	if err != nil {
		return err
	}
	_ = os.Chown(sockPath, uid, gid)
	_ = os.Chmod(sockPath, 0o600)

	sigs := make(chan os.Signal, 1)
	signalNotify(sigs)
	go func() {
		<-sigs
		d.mu.Lock()
		if d.eng != nil {
			d.eng.stop()
		}
		d.mu.Unlock()
		_ = os.Remove(sockPath)
		os.Exit(0)
	}()

	go d.loop()
	for {
		c, err := ln.Accept()
		if err != nil {
			return err
		}
		go d.serve(c)
	}
}

func (d *daemon) poke() {
	select {
	case d.wake <- struct{}{}:
	default:
	}
}

func (d *daemon) notify() {
	for ch := range d.watchers {
		select {
		case ch <- struct{}{}:
		default:
		}
	}
}

func (d *daemon) loop() {
	tick := time.NewTicker(15 * time.Second)
	subs := time.NewTicker(30 * time.Minute)
	d.reconcile()
	d.autotest()
	go d.st.refresh(nil, true)
	for {
		select {
		case <-d.wake:
		case <-tick.C:
		case <-subs.C:
			if err := d.st.refresh(nil, true); err == nil {
				d.poke()
			}
			continue
		}
		d.reconcile()
		d.autotest()
	}
}

// autotest measures the servers by itself when there are new ones and no tunnel to watch them: the card shows
// how fast each one is before you turn it on
func (d *daemon) autotest() {
	p, err := d.st.profiles()
	if err != nil {
		return
	}
	nodes := p.all()
	sig := signature(nodes)
	d.mu.Lock()
	due := len(nodes) > 0 && d.eng == nil && !d.rt.Busy && !d.rt.Testing && sig != d.tested
	if due {
		d.tested = sig
	}
	d.mu.Unlock()
	if due {
		go func() { _ = d.test() }()
	}
}

// reconcile brings the running tunnel to what the files ask for
func (d *daemon) reconcile() {
	st := d.st.state()
	p, err := d.st.profiles()
	if err != nil {
		d.setError("cannot read the servers: " + err.Error())
		return
	}
	nodes := p.all()
	want := st.On && len(nodes) > 0
	sig := signature(nodes)

	d.mu.Lock()
	eng := d.eng
	if eng != nil && !eng.alive() {
		d.rt.Error = "the tunnel stopped: " + eng.why()
		d.eng, eng = nil, nil
		d.rt.Running, d.rt.Current = false, ""
		d.lastFail = time.Now()
		d.notify()
	}
	if !want {
		if eng != nil {
			d.eng = nil
			d.rt.Running, d.rt.Current, d.rt.Since = false, "", 0
			d.mu.Unlock()
			eng.stop()
			d.mu.Lock()
		}
		if !st.On {
			d.rt.Error = ""
		}
		d.notify()
		d.mu.Unlock()
		return
	}
	if eng != nil && eng.sig == sig {
		d.mu.Unlock()
		if eng.selected != st.Selected {
			if err := eng.choose(st.Selected); err == nil {
				eng.selected = st.Selected
			}
		}
		d.updateCurrent()
		return
	}
	if eng == nil && time.Since(d.lastFail) < 10*time.Second {
		d.mu.Unlock()
		return // let it rest between tries
	}
	d.eng = nil
	d.rt.Busy, d.rt.Running = true, false
	d.notify()
	d.mu.Unlock()
	if eng != nil {
		eng.stop()
	}

	ready, _ := prepare(nodes, mainPorts)
	var ne *engine
	if len(ready) == 0 {
		err = errors.New("none of the servers can be used")
	} else {
		ne, err = start(ready, st.Selected, true, mainAPI, filepath.Join(runDir, "main"), d.uid, d.gid)
	}
	d.mu.Lock()
	d.rt.Busy = false
	if err != nil {
		d.rt.Error = err.Error()
		d.lastFail = time.Now()
	} else {
		ne.sig = sig
		d.eng = ne
		d.rt.Running, d.rt.Error, d.rt.Since = true, "", time.Now().Unix()
		go func() { ne.wait(); d.poke() }()
	}
	d.notify()
	d.mu.Unlock()
	d.updateCurrent()
}

func (d *daemon) setError(msg string) {
	d.mu.Lock()
	d.rt.Error = msg
	d.notify()
	d.mu.Unlock()
}

// updateCurrent asks sing-box which server carries the traffic now, and picks up the delays its own tests found
func (d *daemon) updateCurrent() {
	d.mu.Lock()
	eng := d.eng
	d.mu.Unlock()
	if eng == nil {
		return
	}
	cur, delays := eng.now()
	d.mu.Lock()
	changed := cur != d.rt.Current
	d.rt.Current = cur
	for id, ms := range delays {
		if d.rt.Delays[id] != ms {
			d.rt.Delays[id] = ms
			changed = true
		}
	}
	if changed {
		d.notify()
	}
	d.mu.Unlock()
}

// test measures every server: through the running tunnel, or through a quiet one started just for that
func (d *daemon) test() error {
	d.mu.Lock()
	if d.rt.Testing {
		d.mu.Unlock()
		return nil
	}
	d.rt.Testing = true
	d.notify()
	eng := d.eng
	d.mu.Unlock()
	defer func() {
		d.mu.Lock()
		d.rt.Testing = false
		d.rt.Tested = time.Now().Unix()
		d.notify()
		d.mu.Unlock()
	}()
	p, err := d.st.profiles()
	if err != nil {
		return err
	}
	ready, bad := prepare(p.all(), testPorts)
	temp := eng == nil
	if temp {
		if len(ready) == 0 {
			return errors.New("none of the servers can be used")
		}
		eng, err = start(ready, "auto", false, testAPI, filepath.Join(runDir, "test"), d.uid, d.gid)
		if err != nil {
			return err
		}
		defer eng.stop()
	}
	results := eng.measure(ready)
	d.mu.Lock()
	for id := range bad {
		delete(d.rt.Delays, id)
	}
	for id, ms := range results {
		d.rt.Delays[id] = ms
	}
	d.notify()
	d.mu.Unlock()
	if !temp {
		eng.retest()
		d.updateCurrent()
	}
	return nil
}

func signature(nodes []Node) string {
	h := sha256.New()
	for _, n := range nodes {
		h.Write([]byte(n.URI + "\n"))
	}
	return hex.EncodeToString(h.Sum(nil))
}

// ---------------------------------------------------------------- the control socket

type request struct {
	Cmd  string `json:"cmd"`
	Node string `json:"node,omitempty"`
}

type reply struct {
	OK      bool   `json:"ok"`
	Error   string `json:"error,omitempty"`
	Message string `json:"message,omitempty"`
}

func (d *daemon) serve(c net.Conn) {
	defer c.Close()
	r := bufio.NewReader(c)
	line, err := r.ReadBytes('\n')
	if err != nil {
		return
	}
	var req request
	if json.Unmarshal(line, &req) != nil {
		return
	}
	enc := json.NewEncoder(c)
	switch req.Cmd {
	case "status":
		d.updateCurrent()
		d.mu.Lock()
		_ = enc.Encode(d.rt)
		d.mu.Unlock()
	case "watch":
		ch := make(chan struct{}, 1)
		d.mu.Lock()
		d.watchers[ch] = true
		d.mu.Unlock()
		defer func() { d.mu.Lock(); delete(d.watchers, ch); d.mu.Unlock() }()
		go func() { _, _ = io.Copy(io.Discard, r); c.Close() }()
		t := time.NewTicker(5 * time.Second)
		defer t.Stop()
		for {
			d.mu.Lock()
			err := enc.Encode(d.rt)
			d.mu.Unlock()
			if err != nil {
				return
			}
			select {
			case <-ch:
			case <-t.C:
				d.updateCurrent()
			}
		}
	case "reload":
		d.poke()
		_ = enc.Encode(reply{OK: true})
	case "select":
		d.mu.Lock()
		eng := d.eng
		d.mu.Unlock()
		if eng != nil {
			if err := eng.choose(req.Node); err != nil {
				_ = enc.Encode(reply{Error: err.Error()})
				return
			}
			eng.selected = req.Node
		}
		d.updateCurrent()
		_ = enc.Encode(reply{OK: true})
	case "test":
		if err := d.test(); err != nil {
			_ = enc.Encode(reply{Error: err.Error()})
			return
		}
		_ = enc.Encode(reply{OK: true})
	case "refresh":
		err := d.st.refresh(nil, false)
		d.poke()
		if err != nil {
			_ = enc.Encode(reply{Error: err.Error()})
			return
		}
		_ = enc.Encode(reply{OK: true})
	default:
		_ = enc.Encode(reply{Error: "unknown command " + req.Cmd})
	}
}

// ---------------------------------------------------------------- sing-box and the hysteria clients

type engine struct {
	dir, api, secret string
	sig, selected    string
	sb               *exec.Cmd
	hys              map[string]*exec.Cmd
	done             chan struct{}
	stopping         chan struct{}
	mu               sync.Mutex
}

func start(nodes []ready, selected string, tun bool, api, dir string, uid, gid int) (*engine, error) {
	_ = os.RemoveAll(dir)
	hyDir := filepath.Join(dir, "hysteria")
	if err := os.MkdirAll(hyDir, 0o700); err != nil {
		return nil, err
	}
	// the hysteria clients run as the user and have to get through to their own folder; the rest stays root's
	_ = os.Chmod(dir, 0o711)
	_ = os.Chown(hyDir, uid, gid)
	secret := make([]byte, 16)
	_, _ = rand.Read(secret)
	e := &engine{
		dir: dir, api: api, secret: hex.EncodeToString(secret), selected: selected,
		hys: map[string]*exec.Cmd{}, done: make(chan struct{}), stopping: make(chan struct{}),
	}
	// external clients (hysteria2, juicity), one per server, as the user: sing-box reaches them over socks5
	for _, r := range nodes {
		var bin string
		var args []string
		var conf map[string]any
		cfg := filepath.Join(hyDir, r.node.ID+".json")
		switch {
		case r.srv.Hy != nil:
			bin = hyBin
			args = []string{"client", "-c", cfg, "--log-level", "warn", "--disable-update-check"}
			conf = r.srv.Hy.config(r.port)
		case r.srv.Ju != nil:
			bin = juBin
			args = []string{"run", "-c", cfg}
			conf = r.srv.Ju.config(r.port)
		default:
			continue
		}
		b, _ := json.MarshalIndent(conf, "", "  ")
		if err := os.WriteFile(cfg, b, 0o600); err != nil {
			e.stop()
			return nil, err
		}
		_ = os.Chown(cfg, uid, gid)
		go e.keep(r.node.ID, bin, args, cfg, filepath.Join(hyDir, r.node.ID+".log"), uid, gid)
	}
	exclude := []string{}
	if tun {
		exclude = append(exclude, hysteriaHosts(nodes)...)
	}
	cfg := filepath.Join(dir, "sing-box.json")
	b, _ := json.MarshalIndent(singBox(nodes, selected, api, e.secret, tun, exclude), "", "  ")
	if err := os.WriteFile(cfg, b, 0o600); err != nil {
		e.stop()
		return nil, err
	}
	logf, err := os.Create(filepath.Join(dir, "sing-box.log"))
	if err != nil {
		e.stop()
		return nil, err
	}
	e.sb = exec.Command(singBin, "run", "-c", cfg, "-D", dir, "--disable-color")
	e.sb.Stdout, e.sb.Stderr = logf, logf
	e.sb.SysProcAttr = &syscall.SysProcAttr{Setpgid: true, Pdeathsig: syscall.SIGTERM}
	if err := e.sb.Start(); err != nil {
		logf.Close()
		e.stop()
		return nil, fmt.Errorf("cannot start sing-box: %w", err)
	}
	go func() { _ = e.sb.Wait(); logf.Close(); close(e.done) }()
	deadline := time.Now().Add(8 * time.Second)
	for {
		if _, err := e.call("GET", "/version", nil); err == nil {
			return e, nil
		}
		if !e.alive() {
			why := e.why()
			e.stop()
			return nil, errors.New("sing-box would not start: " + why)
		}
		if time.Now().After(deadline) {
			e.stop()
			return nil, errors.New("sing-box did not answer")
		}
		time.Sleep(150 * time.Millisecond)
	}
}

// keep runs one external client (hysteria or juicity-client) and starts it again when it falls over, until the engine stops
func (e *engine) keep(id, bin string, args []string, cfg, logPath string, uid, gid int) {
	for {
		logf, err := os.OpenFile(logPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
		if err != nil {
			return
		}
		_ = logf.Chown(uid, gid)
		cmd := exec.Command(bin, args...)
		cmd.Stdout, cmd.Stderr = logf, logf
		cmd.Dir = filepath.Dir(cfg)
		cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true, Pdeathsig: syscall.SIGTERM}
		if os.Getuid() == 0 {
			cmd.SysProcAttr.Credential = &syscall.Credential{Uid: uint32(uid), Gid: uint32(gid)}
		}
		cmd.Env = []string{"HOME=/nonexistent", "PATH=/usr/bin"}
		if err := cmd.Start(); err != nil {
			// said in its log, where the card's "no answer" can be looked up, and tried again
			fmt.Fprintf(logf, "brb-vpn: cannot start hysteria: %v\n", err)
			log.Printf("hysteria %s: %v", id, err)
		} else {
			e.mu.Lock()
			e.hys[id] = cmd
			e.mu.Unlock()
			_ = cmd.Wait()
		}
		logf.Close()
		select {
		case <-e.stopping:
			return
		case <-time.After(2 * time.Second):
		}
	}
}

func (e *engine) alive() bool {
	select {
	case <-e.done:
		return false
	default:
		return e.sb != nil
	}
}

func (e *engine) wait() { <-e.done }

var ansi = regexp.MustCompile(`\x1b\[[0-9;]*m`)

// why is the last thing sing-box said
func (e *engine) why() string {
	b, _ := os.ReadFile(filepath.Join(e.dir, "sing-box.log"))
	lines := strings.Split(strings.TrimSpace(ansi.ReplaceAllString(string(b), "")), "\n")
	for i := len(lines) - 1; i >= 0; i-- {
		l := strings.TrimSpace(lines[i])
		if l == "" {
			continue
		}
		// "+0000 2026-12-16 23:59:59 FATAL[0000] start service: ..." -> the message
		if i := strings.Index(l, "] "); i >= 0 {
			l = l[i+2:]
		}
		return plain(l)
	}
	return "it exited"
}

// plain says the usual failures in words; the rest stays as sing-box put it
func plain(msg string) string {
	switch {
	case strings.Contains(msg, "/dev/net/tun"):
		return "the system has no tun device (/dev/net/tun)"
	case strings.Contains(msg, "configure tun") && strings.Contains(msg, "operation not permitted"):
		return "no right to make the tunnel: the service has to run as root"
	case strings.Contains(msg, "address already in use"):
		return "a port it needs is taken by another program: " + msg
	}
	return msg
}

func (e *engine) stop() {
	select {
	case <-e.stopping:
	default:
		close(e.stopping)
	}
	e.mu.Lock()
	procs := []*exec.Cmd{}
	for _, c := range e.hys {
		procs = append(procs, c)
	}
	e.mu.Unlock()
	if e.sb != nil && e.sb.Process != nil {
		procs = append(procs, e.sb)
	}
	for _, c := range procs {
		if c.Process != nil {
			_ = c.Process.Signal(syscall.SIGTERM)
		}
	}
	if e.sb != nil && e.sb.Process != nil {
		select {
		case <-e.done:
		case <-time.After(4 * time.Second):
			_ = e.sb.Process.Kill()
			<-e.done
		}
	}
	for _, c := range procs {
		if c != e.sb && c.Process != nil {
			_ = c.Process.Kill()
		}
	}
}

// call talks to sing-box's clash api
func (e *engine) call(method, path string, body any) ([]byte, error) {
	var rd io.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		rd = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, "http://"+e.api+path, rd)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+e.secret)
	client := &http.Client{Timeout: 12 * time.Second, Transport: &http.Transport{Proxy: nil}}
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	out, _ := io.ReadAll(resp.Body)
	if resp.StatusCode >= 300 {
		return out, fmt.Errorf("sing-box: %s %s", resp.Status, strings.TrimSpace(string(out)))
	}
	return out, nil
}

func (e *engine) choose(id string) error {
	if id == "" {
		id = "auto"
	}
	_, err := e.call("PUT", "/proxies/proxy", map[string]string{"name": id})
	return err
}

// now says which node carries the traffic, and the last delay sing-box measured for each
func (e *engine) now() (string, map[string]int) {
	b, err := e.call("GET", "/proxies", nil)
	if err != nil {
		return "", nil
	}
	var all struct {
		Proxies map[string]struct {
			Now     string `json:"now"`
			History []struct {
				Delay int `json:"delay"`
			} `json:"history"`
		} `json:"proxies"`
	}
	if json.Unmarshal(b, &all) != nil {
		return "", nil
	}
	cur := all.Proxies["proxy"].Now
	if cur == "auto" {
		cur = all.Proxies["auto"].Now
	}
	delays := map[string]int{}
	var silent []string
	for tag, p := range all.Proxies {
		if tag == "proxy" || tag == "auto" || tag == "direct" || tag == "GLOBAL" {
			continue
		}
		if len(p.History) == 0 {
			silent = append(silent, tag)
			continue
		}
		ms := p.History[len(p.History)-1].Delay
		if ms == 0 {
			ms = -1
		}
		delays[tag] = ms
	}
	// sing-box forgets the ones that did not answer; once the others have a time, those are the ones
	if len(delays) > 0 {
		for _, tag := range silent {
			delays[tag] = -1
		}
	}
	return cur, delays
}

// measure asks for every server's delay, twice: the first time a hysteria client may still be shaking hands
func (e *engine) measure(nodes []ready) map[string]int {
	out := map[string]int{}
	var mu sync.Mutex
	var wg sync.WaitGroup
	sem := make(chan struct{}, 16)
	for _, r := range nodes {
		wg.Add(1)
		go func(id string) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			best := -1
			for range 2 {
				q := url.Values{"timeout": {"5000"}, "url": {probeURL}}
				b, err := e.call("GET", "/proxies/"+url.PathEscape(id)+"/delay?"+q.Encode(), nil)
				if err != nil {
					continue
				}
				var res struct {
					Delay int `json:"delay"`
				}
				if json.Unmarshal(b, &res) == nil && res.Delay > 0 && (best < 0 || res.Delay < best) {
					best = res.Delay
				}
			}
			mu.Lock()
			out[id] = best
			mu.Unlock()
		}(r.node.ID)
	}
	wg.Wait()
	return out
}

// retest makes the automatic choice look again
func (e *engine) retest() {
	q := url.Values{"timeout": {"5000"}, "url": {probeURL}}
	_, _ = e.call("GET", "/group/auto/delay?"+q.Encode(), nil)
}
