package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// What the user keeps, in ~/.config/brb/vpn. It has the keys to the servers: the files are 0600 and stay out of the repo.
type Profiles struct {
	Subs  []*Sub `json:"subs"`
	Nodes []Node `json:"nodes"` // added one by one, not from a subscription
}

type Sub struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	URL      string `json:"url"`
	Updated  int64  `json:"updated"`            // unix seconds
	Interval int    `json:"interval,omitempty"` // hours, as the provider asks
	Upload   int64  `json:"upload,omitempty"`   // bytes, from subscription-userinfo
	Download int64  `json:"download,omitempty"`
	Total    int64  `json:"total,omitempty"`
	Expire   int64  `json:"expire,omitempty"` // unix seconds
	Error    string `json:"error,omitempty"`  // of the last update
	Nodes    []Node `json:"nodes"`
}

type State struct {
	On       bool   `json:"on"`
	Selected string `json:"selected"` // "auto" or a node id
}

type store struct {
	dir      string
	uid, gid int // the files belong to the user even when the service writes them
}

func (s store) path(name string) string { return filepath.Join(s.dir, name) }

// lock keeps the bar and the service from writing the same file at once
func (s store) lock() (func(), error) {
	if err := os.MkdirAll(s.dir, 0o700); err != nil {
		return nil, err
	}
	_ = os.Chown(s.dir, s.uid, s.gid)
	f, err := os.OpenFile(s.path(".lock"), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	_ = f.Chown(s.uid, s.gid)
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX); err != nil {
		f.Close()
		return nil, err
	}
	return func() { _ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN); f.Close() }, nil
}

func (s store) read(name string, v any) error {
	b, err := os.ReadFile(s.path(name))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	return json.Unmarshal(b, v)
}

func (s store) write(name string, v any) error {
	b, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	tmp := s.path(name + ".tmp")
	if err := os.WriteFile(tmp, append(b, '\n'), 0o600); err != nil {
		return err
	}
	_ = os.Chown(tmp, s.uid, s.gid)
	return os.Rename(tmp, s.path(name))
}

func (s store) profiles() (*Profiles, error) {
	p := &Profiles{}
	if err := s.read("profiles.json", p); err != nil {
		return nil, err
	}
	return p, nil
}

func (s store) state() State {
	st := State{Selected: "auto"}
	_ = s.read("state.json", &st)
	if st.Selected == "" {
		st.Selected = "auto"
	}
	return st
}

// change runs fn on the profiles and the state under the lock and saves both
func (s store) change(fn func(p *Profiles, st *State) error) error {
	unlock, err := s.lock()
	if err != nil {
		return err
	}
	defer unlock()
	p, err := s.profiles()
	if err != nil {
		return err
	}
	st := s.state()
	if err := fn(p, &st); err != nil {
		return err
	}
	if err := s.write("profiles.json", p); err != nil {
		return err
	}
	return s.write("state.json", st)
}

// all the nodes in the order the panel shows them: subscriptions first, then the ones added by hand
func (p *Profiles) all() []Node {
	var out []Node
	seen := map[string]bool{}
	for _, sub := range p.Subs {
		for _, n := range sub.Nodes {
			if !seen[n.ID] {
				seen[n.ID] = true
				out = append(out, n)
			}
		}
	}
	for _, n := range p.Nodes {
		if !seen[n.ID] {
			seen[n.ID] = true
			out = append(out, n)
		}
	}
	return out
}

func (p *Profiles) has(id string) bool {
	for _, n := range p.all() {
		if n.ID == id {
			return true
		}
	}
	return false
}

// migrate takes the servers of the old hy2ctl, once
func (s store) migrate(home string) {
	if _, err := os.Stat(s.path("profiles.json")); err == nil {
		return
	}
	var old []struct{ Name, URI string }
	b, err := os.ReadFile(filepath.Join(home, ".config/hysteria/profiles.json"))
	if err != nil || json.Unmarshal(b, &old) != nil || len(old) == 0 {
		return
	}
	_ = s.change(func(p *Profiles, st *State) error {
		for _, o := range old {
			if n, err := newNode(o.URI); err == nil {
				if o.Name != "" {
					n.Name = o.Name
				}
				p.Nodes = append(p.Nodes, n)
			}
		}
		return nil
	})
}

// ---------------------------------------------------------------- what the user pastes

// split reads pasted text: subscription addresses, server links, or a base64 blob of links
func split(text string) (subs []string, links []string) {
	for _, line := range strings.Split(text, "\n") {
		named := false // the last link has a #name: a word after it with no :// is more of that name ("#🇳🇱 Amsterdam")
		for _, tok := range strings.Fields(line) {
			switch {
			case strings.HasPrefix(tok, "http://") || strings.HasPrefix(tok, "https://"):
				subs = append(subs, tok)
				named = false
			case strings.Contains(tok, "://"):
				links = append(links, tok)
				named = strings.Contains(tok, "#")
			case named:
				links[len(links)-1] += " " + tok
			default:
				if raw, err := unbase64(tok); err == nil {
					_, more := split(string(raw))
					links = append(links, more...)
				}
			}
		}
	}
	return subs, links
}

// ---------------------------------------------------------------- subscriptions

// the user agent decides the answer's format; this one gets the plain list of links from the common panels
const subAgent = "v2rayN/7.10.0"

func fetchSub(rawURL string) (*Sub, error) {
	client := &http.Client{Timeout: 25 * time.Second}
	req, err := http.NewRequest("GET", rawURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", subAgent)
	resp, err := client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("could not reach the subscription: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return nil, fmt.Errorf("the subscription answered %s", resp.Status)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
	if err != nil {
		return nil, err
	}
	sub := &Sub{URL: rawURL, Updated: time.Now().Unix()}
	sub.Name = subTitle(resp.Header.Get("profile-title"))
	if sub.Name == "" {
		if u, err := url.Parse(rawURL); err == nil {
			sub.Name = u.Hostname()
		}
	}
	for _, kv := range strings.Split(resp.Header.Get("subscription-userinfo"), ";") {
		k, v, _ := strings.Cut(strings.TrimSpace(kv), "=")
		n, _ := strconv.ParseInt(strings.TrimSpace(v), 10, 64)
		switch k {
		case "upload":
			sub.Upload = n
		case "download":
			sub.Download = n
		case "total":
			sub.Total = n
		case "expire":
			sub.Expire = n
		}
	}
	if h, err := strconv.Atoi(strings.TrimSpace(resp.Header.Get("profile-update-interval"))); err == nil && h > 0 {
		sub.Interval = h
	}
	text := string(body)
	if !strings.Contains(text, "://") {
		if raw, err := unbase64(text); err == nil {
			text = string(raw)
		}
	}
	_, links := split(text)
	for _, l := range links {
		if n, err := newNode(l); err == nil {
			sub.Nodes = append(sub.Nodes, n)
		}
	}
	if len(sub.Nodes) == 0 {
		return nil, errors.New("the subscription has no servers this can use")
	}
	return sub, nil
}

func subTitle(h string) string {
	if b64, ok := strings.CutPrefix(h, "base64:"); ok {
		if raw, err := unbase64(b64); err == nil {
			return strings.TrimSpace(string(raw))
		}
	}
	return strings.TrimSpace(h)
}

// due says whether a subscription should be fetched again
func (s *Sub) due(now time.Time) bool {
	hours := s.Interval
	if hours <= 0 {
		hours = 12
	}
	return now.Sub(time.Unix(s.Updated, 0)) >= time.Duration(hours)*time.Hour
}

// refresh fetches subscriptions again (the ones with the given ids, or all when none) and keeps the old list of one that
// fails, with the error
func (s store) refresh(ids []string, onlyDue bool) error {
	p, err := s.profiles()
	if err != nil {
		return err
	}
	want := map[string]bool{}
	for _, id := range ids {
		want[id] = true
	}
	fresh := map[string]*Sub{}
	errs := map[string]string{}
	now := time.Now()
	for _, sub := range p.Subs {
		if len(want) > 0 && !want[sub.ID] || onlyDue && !sub.due(now) {
			continue
		}
		got, err := fetchSub(sub.URL)
		if err != nil {
			errs[sub.ID] = err.Error()
			continue
		}
		fresh[sub.ID] = got
	}
	if len(fresh) == 0 && len(errs) == 0 {
		return nil
	}
	err = s.change(func(p *Profiles, st *State) error {
		for _, sub := range p.Subs {
			if got := fresh[sub.ID]; got != nil {
				name := sub.Name
				*sub = *got
				sub.ID = sub.URL2ID()
				if name != "" && got.Name == hostOf(got.URL) {
					sub.Name = name
				}
			} else if e, ok := errs[sub.ID]; ok {
				sub.Error = e
			}
		}
		if st.Selected != "auto" && !p.has(st.Selected) {
			st.Selected = "auto"
		}
		return nil
	})
	if err != nil {
		return err
	}
	if len(errs) > 0 && len(fresh) == 0 {
		for _, e := range errs {
			return errors.New(e)
		}
	}
	return nil
}

func (s *Sub) URL2ID() string { return nodeID(s.URL) }

func hostOf(raw string) string {
	if u, err := url.Parse(raw); err == nil {
		return u.Hostname()
	}
	return ""
}

// add takes pasted text: new subscriptions are fetched, links become nodes; it says what it added
func (s store) add(text string) (string, error) {
	subURLs, links := split(text)
	if len(subURLs) == 0 && len(links) == 0 {
		return "", errors.New("there is no link in that: paste a subscription address or server links")
	}
	var subs []*Sub
	var problems []string
	for _, u := range subURLs {
		sub, err := fetchSub(u)
		if err != nil {
			problems = append(problems, err.Error())
			continue
		}
		sub.ID = sub.URL2ID()
		subs = append(subs, sub)
	}
	var nodes []Node
	for _, l := range links {
		n, err := newNode(l)
		if err != nil {
			problems = append(problems, err.Error())
			continue
		}
		nodes = append(nodes, n)
	}
	if len(subs) == 0 && len(nodes) == 0 {
		return "", errors.New(strings.Join(dedupe(problems), "; "))
	}
	added := 0
	err := s.change(func(p *Profiles, st *State) error {
		for _, sub := range subs {
			replaced := false
			for i, old := range p.Subs {
				if old.ID == sub.ID {
					p.Subs[i] = sub
					replaced = true
				}
			}
			if !replaced {
				p.Subs = append(p.Subs, sub)
			}
			added += len(sub.Nodes)
		}
		for _, n := range nodes {
			if !p.has(n.ID) {
				p.Nodes = append(p.Nodes, n)
				added++
			}
		}
		return nil
	})
	if err != nil {
		return "", err
	}
	msg := fmt.Sprintf("%d %s", added, plural(added, "server", "servers"))
	if len(subs) > 0 {
		msg += fmt.Sprintf(" from %d %s", len(subs), plural(len(subs), "subscription", "subscriptions"))
	}
	if len(problems) > 0 {
		msg += "; skipped: " + strings.Join(dedupe(problems), "; ")
	}
	return msg, nil
}

// remove drops a subscription with its servers, or one server added by hand
func (s store) remove(id string) error {
	return s.change(func(p *Profiles, st *State) error {
		n := len(p.Subs) + len(p.Nodes)
		subs := p.Subs[:0]
		for _, sub := range p.Subs {
			if sub.ID != id {
				subs = append(subs, sub)
			}
		}
		p.Subs = subs
		nodes := p.Nodes[:0]
		for _, nd := range p.Nodes {
			if nd.ID != id {
				nodes = append(nodes, nd)
			}
		}
		p.Nodes = nodes
		if len(p.Subs)+len(p.Nodes) == n {
			return errors.New("there is nothing with that id")
		}
		if st.Selected != "auto" && !p.has(st.Selected) {
			st.Selected = "auto"
		}
		if len(p.all()) == 0 {
			st.On = false
		}
		return nil
	})
}

func plural(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}

func dedupe(in []string) []string {
	seen := map[string]bool{}
	var out []string
	for _, s := range in {
		if !seen[s] {
			seen[s] = true
			out = append(out, s)
		}
	}
	sort.Strings(out)
	return out
}
