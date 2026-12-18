// brb-vpn: the tunnel of brb. sing-box takes the machine's traffic; every hysteria2 server is served by the original
// hysteria client, which sing-box reaches over a local socks5 port; vless, vmess, trojan, shadowsocks and tuic servers
// are sing-box's own. It picks the fastest server by itself, or the one you choose.
//
//	brb-vpn on | off | toggle          connect, disconnect
//	brb-vpn select ID|auto             use that server, or the fastest
//	brb-vpn test                       measure every server
//	brb-vpn add TEXT|-                 a subscription address or server links (- reads them from stdin)
//	brb-vpn update [ID...]             fetch subscriptions again
//	brb-vpn remove ID                  a subscription with its servers, or one server
//	brb-vpn list                       the servers, for people
//	brb-vpn status | watch             the state as json, once or on every change (for the bar)
//	brb-vpn run --user NAME            the service itself, as root (runit starts it)
package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
	"time"
)

func signalNotify(c chan os.Signal) { signal.Notify(c, syscall.SIGTERM, syscall.SIGINT) }

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	cmd, args := os.Args[1], os.Args[2:]
	if cmd == "run" {
		if len(args) != 2 || args[0] != "--user" {
			usage()
		}
		if err := runDaemon(args[1]); err != nil {
			fmt.Fprintln(os.Stderr, "brb-vpn:", err)
			os.Exit(1)
		}
		return
	}
	home, _ := os.UserHomeDir()
	st := store{dir: filepath.Join(home, ".config/brb/vpn"), uid: os.Getuid(), gid: os.Getgid()}
	st.migrate(home)
	switch cmd {
	case "status":
		printJSON(merged(st, nil))
	case "watch":
		watch(st)
	case "on", "off", "toggle":
		answer(setOn(st, cmd))
	case "select":
		if len(args) != 1 {
			usage()
		}
		answer("", choose(st, args[0]))
	case "test":
		_, err := ask(request{Cmd: "test"}, 2*time.Minute)
		answer("", err)
	case "add":
		text := strings.Join(args, " ")
		if text == "-" || text == "" {
			b, _ := io.ReadAll(os.Stdin)
			text = string(b)
		}
		msg, err := st.add(text)
		if err == nil {
			_, _ = ask(request{Cmd: "reload"}, 3*time.Second)
		}
		answer(msg, err)
	case "update":
		err := st.refresh(args, false)
		_, _ = ask(request{Cmd: "reload"}, 3*time.Second)
		answer("", err)
	case "remove":
		if len(args) != 1 {
			usage()
		}
		err := st.remove(args[0])
		_, _ = ask(request{Cmd: "reload"}, 3*time.Second)
		answer("", err)
	case "list":
		list(st)
	default:
		usage()
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: brb-vpn on|off|toggle|select ID|test|add TEXT|update [ID...]|remove ID|list|status|watch")
	os.Exit(2)
}

func printJSON(v any) {
	b, _ := json.Marshal(v)
	fmt.Println(string(b))
}

// answer is what the bar reads after an action: {"ok":true,"message":...} or {"ok":false,"error":...}
func answer(msg string, err error) {
	if err != nil {
		printJSON(reply{Error: err.Error()})
		os.Exit(1)
	}
	printJSON(reply{OK: true, Message: msg})
}

// ask sends one request to the service and reads its answer
// ask sends one request and reads the answer; an answer with an error becomes the error
func ask(req request, timeout time.Duration) (json.RawMessage, error) {
	line, err := talk(req, timeout)
	if err != nil {
		return nil, err
	}
	var r reply
	if json.Unmarshal(line, &r) == nil && r.Error != "" {
		return line, errors.New(r.Error)
	}
	return line, nil
}

// talk is ask without reading the answer: the status has an "error" of its own, the tunnel's
func talk(req request, timeout time.Duration) (json.RawMessage, error) {
	c, err := net.DialTimeout("unix", sockPath, 2*time.Second)
	if err != nil {
		return nil, errors.New("the vpn service is not running (sv status brb-vpn)")
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(timeout))
	b, _ := json.Marshal(req)
	if _, err := c.Write(append(b, '\n')); err != nil {
		return nil, err
	}
	return bufio.NewReader(c).ReadBytes('\n')
}

func setOn(st store, how string) (string, error) {
	var empty bool
	err := st.change(func(p *Profiles, s *State) error {
		switch how {
		case "on":
			s.On = true
		case "off":
			s.On = false
		default:
			s.On = !s.On
		}
		empty = s.On && len(p.all()) == 0
		if empty {
			s.On = false
		}
		return nil
	})
	if err != nil {
		return "", err
	}
	if empty {
		return "", errors.New("there are no servers yet: add a subscription or a link first")
	}
	_, err = ask(request{Cmd: "reload"}, 3*time.Second)
	return "", err
}

func choose(st store, id string) error {
	err := st.change(func(p *Profiles, s *State) error {
		if id != "auto" && !p.has(id) {
			return errors.New("there is no server with that id")
		}
		s.Selected = id
		return nil
	})
	if err != nil {
		return err
	}
	_, err = ask(request{Cmd: "select", Node: id}, 5*time.Second)
	return err
}

// ---------------------------------------------------------------- what the bar reads

type nodeView struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Kind  string `json:"kind"`
	Sub   string `json:"sub"`   // the subscription's id, "" for the ones added by hand
	Group string `json:"group"` // the subscription's name, or "Added by hand"
	Delay int    `json:"delay"` // ms; 0 not measured, -1 no answer
	Error string `json:"error,omitempty"`
}

type subView struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Updated  int64  `json:"updated"`
	Used     int64  `json:"used"`
	Total    int64  `json:"total"`
	Expire   int64  `json:"expire"`
	Count    int    `json:"count"`
	Error    string `json:"error,omitempty"`
	Interval int    `json:"interval"`
}

type status struct {
	Service  bool   `json:"service"` // the root service answers
	On       bool   `json:"on"`
	Selected string `json:"selected"`
	Runtime
	Subs  []subView  `json:"subs"`
	Nodes []nodeView `json:"nodes"`
	Iface string     `json:"iface"`
}

func merged(st store, rt *Runtime) status {
	s := status{Iface: tunName, Subs: []subView{}, Nodes: []nodeView{}}
	if rt == nil {
		if raw, err := talk(request{Cmd: "status"}, 3*time.Second); err == nil {
			rt = &Runtime{}
			_ = json.Unmarshal(raw, rt)
		}
	}
	if rt != nil {
		s.Service = true
		s.Runtime = *rt
	}
	if s.Delays == nil {
		s.Delays = map[string]int{}
	}
	state := st.state()
	s.On, s.Selected = state.On, state.Selected
	p, err := st.profiles()
	if err != nil {
		s.Error = err.Error()
		return s
	}
	add := func(n Node, subID, group string) {
		v := nodeView{ID: n.ID, Name: n.Name, Sub: subID, Group: group, Delay: s.Delays[n.ID]}
		if srv, err := parse(n.URI); err != nil {
			v.Error = err.Error()
		} else {
			v.Kind = srv.Kind
		}
		s.Nodes = append(s.Nodes, v)
	}
	seen := map[string]bool{}
	for _, sub := range p.Subs {
		s.Subs = append(s.Subs, subView{
			ID: sub.ID, Name: sub.Name, Updated: sub.Updated, Used: sub.Upload + sub.Download, Total: sub.Total,
			Expire: sub.Expire, Count: len(sub.Nodes), Error: sub.Error, Interval: sub.Interval,
		})
		for _, n := range sub.Nodes {
			if !seen[n.ID] {
				seen[n.ID] = true
				add(n, sub.ID, sub.Name)
			}
		}
	}
	for _, n := range p.Nodes {
		if !seen[n.ID] {
			seen[n.ID] = true
			add(n, "", "Added by hand")
		}
	}
	return s
}

// watch prints the state whenever it changes, and keeps trying while the service is away. The bar starts one
// watcher and keeps it for the whole session, so it outlives an update of brb-vpn: when the program on disk is a
// new one, the watcher goes on as that one, or it would read the servers the old way for the rest of the session
// (after juicity came, the bar still said "juicity links are not supported").
func watch(st store) {
	self := thisProgram()
	for {
		self.goOnAsNew()
		c, err := net.DialTimeout("unix", sockPath, 2*time.Second)
		if err != nil {
			printJSON(merged(st, nil))
			time.Sleep(3 * time.Second)
			continue
		}
		_, _ = c.Write([]byte(`{"cmd":"watch"}` + "\n"))
		r := bufio.NewReader(c)
		for {
			line, err := r.ReadBytes('\n')
			if err != nil {
				break
			}
			self.goOnAsNew()
			var rt Runtime
			if json.Unmarshal(line, &rt) == nil {
				printJSON(merged(st, &rt))
			}
		}
		c.Close()
		time.Sleep(time.Second)
	}
}

// program is the file this process was started from, as it was then
type program struct {
	path string
	info os.FileInfo
}

func thisProgram() program {
	path, err := os.Executable()
	if err != nil {
		return program{}
	}
	info, err := os.Stat(path)
	if err != nil {
		return program{}
	}
	return program{path, info}
}

// replaced: a package manager writes the new file beside the old one and renames it over; a copy changes it in place
func (p program) replaced() bool {
	if p.info == nil {
		return false
	}
	now, err := os.Stat(p.path)
	if err != nil {
		return false
	}
	return !os.SameFile(p.info, now) || !now.ModTime().Equal(p.info.ModTime()) || now.Size() != p.info.Size()
}

func (p program) goOnAsNew() {
	if p.replaced() {
		_ = syscall.Exec(p.path, os.Args, os.Environ())
	}
}

func list(st store) {
	s := merged(st, nil)
	state := "off"
	switch {
	case s.Busy:
		state = "connecting"
	case s.Running:
		state = "on"
	}
	if !s.Service {
		state += " (the service is not running)"
	}
	fmt.Printf("vpn: %s", state)
	if s.Error != "" {
		fmt.Printf(", %s", s.Error)
	}
	fmt.Println()
	group := "\x00"
	nodes := s.Nodes
	sort.SliceStable(nodes, func(i, j int) bool { return nodes[i].Group < nodes[j].Group })
	for _, n := range nodes {
		if n.Group != group {
			group = n.Group
			fmt.Printf("\n%s\n", group)
		}
		mark := " "
		if n.ID == s.Current {
			mark = "●"
		} else if n.ID == s.Selected {
			mark = "○"
		}
		delay := "   —"
		switch {
		case n.Error != "":
			delay = "  ✕ " + n.Error
		case n.Delay > 0:
			delay = fmt.Sprintf("%4d ms", n.Delay)
		case n.Delay < 0:
			delay = "   no answer"
		}
		fmt.Printf("  %s %-10s %-11s %s  %s\n", mark, n.ID, n.Kind, n.Name, delay)
	}
	if s.Selected == "auto" {
		fmt.Println("\nchoosing the fastest by itself")
	}
}
