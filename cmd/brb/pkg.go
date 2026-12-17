package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/BurntSushi/toml"
)

// Recipe describes one package in pkgs/*.toml. In src, tag and build,
// {version} is replaced with the version.
type Recipe struct {
	Name    string   `toml:"name"`
	Version string   `toml:"version"`
	Rev     int      `toml:"rev"`
	Desc    string   `toml:"desc"`
	Home    string   `toml:"home"`
	Repo    string   `toml:"repo"` // owner/name on github, to see new releases
	Tag     string   `toml:"tag"`  // the release tag there, v{version} by default
	Src     []Source `toml:"src"`
	Deps    []string `toml:"deps"`
	Needs   []string `toml:"needs"` // packages needed only while building
	Build   string   `toml:"build"` // sh: runs in the source folder, output goes to $DESTDIR

	path string
}

type Source struct {
	URL    string `toml:"url"`
	SHA256 string `toml:"sha256"`
	As     string `toml:"as"` // put the file alongside under this name, without unpacking
}

func (r Recipe) fill(s string) string { return strings.ReplaceAll(s, "{version}", r.Version) }
func (r Recipe) pkgver() string       { return fmt.Sprintf("%s-%s_%d", r.Name, r.Version, max(r.Rev, 1)) }
func (r Recipe) tag() string {
	if r.Tag == "" {
		return "v" + r.Version
	}
	return r.fill(r.Tag)
}

var goodName = regexp.MustCompile(`^[a-z0-9][a-z0-9+-]*$`)
var goodVersion = regexp.MustCompile(`^[0-9][0-9A-Za-z.]*$`) // xbps does not allow - or _

func load(root, name string) (Recipe, error) {
	var r Recipe
	if !goodName.MatchString(name) {
		return r, fmt.Errorf("invalid package name %q", name)
	}
	r.path = filepath.Join(root, "pkgs", name+".toml")
	md, err := toml.DecodeFile(r.path, &r)
	if err != nil {
		return r, err
	}
	if u := md.Undecoded(); len(u) > 0 {
		return r, fmt.Errorf("%s: unknown key %s", r.path, u[0])
	}
	switch {
	case r.Name != name:
		return r, fmt.Errorf("%s: name = %q, but the file is named %s", r.path, r.Name, name)
	case !goodVersion.MatchString(r.Version):
		return r, fmt.Errorf("%s: version %q is not valid for xbps", r.path, r.Version)
	case r.Build == "":
		return r, fmt.Errorf("%s: build is missing", r.path)
	}
	for _, s := range r.Src {
		if len(s.SHA256) != 64 {
			return r, fmt.Errorf("%s: %s has no sha256", r.path, s.URL)
		}
	}
	return r, nil
}

func recipes(root string) ([]Recipe, error) {
	files, err := filepath.Glob(filepath.Join(root, "pkgs", "*.toml"))
	if err != nil {
		return nil, err
	}
	var all []Recipe
	for _, f := range files {
		r, err := load(root, strings.TrimSuffix(filepath.Base(f), ".toml"))
		if err != nil {
			return nil, err
		}
		all = append(all, r)
	}
	return all, nil
}

func cacheDir() string {
	if d := os.Getenv("BRB_CACHE"); d != "" {
		return d
	}
	return filepath.Join(os.Getenv("HOME"), ".cache/brb")
}
func repoDir() string { return filepath.Join(cacheDir(), "repo") }

func command(dir string, name string, args ...string) *exec.Cmd {
	c := exec.Command(name, args...)
	c.Dir, c.Stdin, c.Stdout, c.Stderr = dir, os.Stdin, os.Stdout, os.Stderr
	return c
}

func asRoot(args ...string) error {
	if os.Getuid() != 0 {
		args = append([]string{"doas"}, args...)
	}
	return command("", args[0], args[1:]...).Run()
}

// fetch returns a file from the cache or the network and always checks the hash.
func fetch(url, sum string) (string, error) {
	path := filepath.Join(cacheDir(), "src", sum+"-"+filepath.Base(url))
	if got, err := fileSum(path); err == nil && got == sum {
		return path, nil
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return "", err
	}
	tmp := path + ".part"
	defer os.Remove(tmp)
	if err := command("", "curl", "-fL", "--retry", "3", "--progress-bar", "-o", tmp, "--", url).Run(); err != nil {
		return "", fmt.Errorf("%s: %w", url, err)
	}
	got, err := fileSum(tmp)
	if err != nil {
		return "", err
	}
	if got != sum {
		return "", fmt.Errorf("%s: hash mismatch\n  expected  %s\n  got       %s", url, sum, got)
	}
	return path, os.Rename(tmp, path)
}

func fileSum(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

func build(root string, r Recipe) error {
	out := filepath.Join(repoDir(), r.pkgver()+".x86_64.xbps")
	if _, err := os.Stat(out); err == nil {
		return nil
	}
	fmt.Println("==", r.pkgver())
	if len(r.Needs) > 0 {
		if err := need(r.Needs); err != nil {
			return err
		}
	}
	if err := os.MkdirAll(repoDir(), 0o755); err != nil {
		return err
	}
	work, err := os.MkdirTemp(cacheDir(), "build-"+r.Name+"-")
	if err != nil {
		return err
	}
	src, dest := filepath.Join(work, "src"), filepath.Join(work, "dest")
	for _, d := range []string{src, dest} {
		if err := os.Mkdir(d, 0o755); err != nil {
			return err
		}
	}
	for _, s := range r.Src {
		file, err := fetch(r.fill(s.URL), s.SHA256)
		if err != nil {
			return err
		}
		if s.As != "" {
			err = command("", "cp", "--", file, filepath.Join(src, filepath.Base(s.As))).Run()
		} else {
			err = command(src, "tar", "--no-same-owner", "-xf", file).Run()
		}
		if err != nil {
			return fmt.Errorf("%s: could not unpack: %w", file, err)
		}
	}
	log := filepath.Join(cacheDir(), "log", r.Name+".log")
	if err := os.MkdirAll(filepath.Dir(log), 0o755); err != nil {
		return err
	}
	lf, err := os.Create(log)
	if err != nil {
		return err
	}
	defer lf.Close()
	c := exec.Command("sh", "-eu", "-c", r.fill(r.Build))
	c.Dir, c.Stdout, c.Stderr = src, lf, lf
	c.Env = append(os.Environ(), "DESTDIR="+dest, "PKG="+filepath.Join(root, "pkgs", r.Name), "VERSION="+r.Version)
	if err := c.Run(); err != nil {
		tail := command("", "tail", "-n", "25", log)
		tail.Run()
		return fmt.Errorf("%s failed to build; full log: %s, build folder: %s", r.Name, log, work)
	}
	args := []string{"-q", "-A", "x86_64", "-n", r.pkgver(), "-s", r.Desc, "-H", r.Home, "-m", "brb <brb@localhost>"}
	if len(r.Deps) > 0 {
		var deps []string
		for _, d := range r.Deps {
			if !strings.ContainsAny(d, "<>=") {
				d += ">=0"
			}
			deps = append(deps, d)
		}
		args = append(args, "-D", strings.Join(deps, " "))
	}
	if err := command(repoDir(), "xbps-create", append(args, dest)...).Run(); err != nil {
		return fmt.Errorf("xbps-create: %w", err)
	}
	if err := command(repoDir(), "xbps-rindex", "-f", "-a", out).Run(); err != nil {
		return fmt.Errorf("xbps-rindex: %w", err)
	}
	// go makes its module cache read-only, and rm fails on it without this
	exec.Command("chmod", "-R", "u+w", work).Run()
	return os.RemoveAll(work)
}

func installed(name string) string {
	out, err := exec.Command("xbps-query", "-p", "pkgver", name).Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(strings.TrimPrefix(string(out), name+"-"))
}

func need(pkgs []string) error {
	var miss []string
	for _, p := range pkgs {
		if installed(p) == "" {
			miss = append(miss, p)
		}
	}
	if len(miss) == 0 {
		return nil
	}
	// -A: mark as a dependency so xbps-remove -o removes it later
	return asRoot(append([]string{"xbps-install", "-SyA"}, miss...)...)
}

func pkg(root, cmd string, names []string) error {
	switch cmd {
	case "list":
		return listPkgs(root)
	case "build", "add":
	default:
		return fmt.Errorf("no such command: pkg %s", cmd)
	}
	all, err := recipes(root)
	if err != nil {
		return err
	}
	if len(names) == 0 {
		return errors.New("which package? Name one, or use all")
	}
	if len(names) == 1 && names[0] == "all" {
		names = nil
		for _, r := range all {
			names = append(names, r.Name)
		}
	}
	var failed []string
	var done []string
	for _, n := range names {
		r, err := load(root, n)
		if err == nil {
			err = build(root, r)
		}
		if err != nil { // one broken package does not hold up the rest
			fmt.Fprintln(os.Stderr, "brb:", err)
			failed = append(failed, n)
			continue
		}
		done = append(done, n)
	}
	if cmd == "add" && len(done) > 0 {
		args := append([]string{"xbps-install", "-yu", "-R", repoDir()}, done...)
		if err := asRoot(args...); err != nil {
			return err
		}
	}
	if len(failed) > 0 {
		return fmt.Errorf("failed to build: %s", strings.Join(failed, ", "))
	}
	return nil
}

type release struct {
	Tag    string `json:"tag_name"`
	Assets []struct {
		URL    string `json:"browser_download_url"`
		Digest string `json:"digest"`
	} `json:"assets"`
}

func latest(repo string) (release, error) {
	var rel release
	req, _ := http.NewRequest("GET", "https://api.github.com/repos/"+repo+"/releases/latest", nil)
	req.Header.Set("User-Agent", "brb")
	if t := os.Getenv("GITHUB_TOKEN"); t != "" {
		req.Header.Set("Authorization", "Bearer "+t)
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		return rel, err
	}
	defer res.Body.Close()
	if res.StatusCode != 200 {
		return rel, fmt.Errorf("github: %s", res.Status)
	}
	return rel, json.NewDecoder(res.Body).Decode(&rel)
}

// newer returns the newly released version, or an empty string.
func (r Recipe) newer() (string, release, error) {
	if r.Repo == "" {
		return "", release{}, nil
	}
	rel, err := latest(r.Repo)
	if err != nil {
		return "", rel, fmt.Errorf("%s: %w", r.Name, err)
	}
	pre, post, _ := strings.Cut(strings.ReplaceAll(orDefault(r.Tag, "v{version}"), "{version}", "\x00"), "\x00")
	v, ok := strings.CutPrefix(rel.Tag, pre)
	if ok {
		v, ok = strings.CutSuffix(v, post)
	}
	if !ok || !goodVersion.MatchString(v) {
		return "", rel, fmt.Errorf("%s: cannot parse tag %q", r.Name, rel.Tag)
	}
	if v == r.Version {
		return "", rel, nil
	}
	return v, rel, nil
}

func orDefault(s, d string) string {
	if s == "" {
		return d
	}
	return s
}

func listPkgs(root string) error {
	all, err := recipes(root)
	if err != nil {
		return err
	}
	for _, r := range all {
		state := installed(r.Name)
		if state == "" {
			state = "not installed"
		}
		v, _, err := r.newer()
		switch {
		case err != nil:
			state += ", " + err.Error()
		case v != "":
			state += ", new release " + v
		}
		fmt.Printf("%-18s %-10s %s\n", r.Name, r.Version, state)
	}
	return nil
}

// bump updates the version and hashes in a recipe to the latest release.
func bump(r Recipe, v string, rel release) error {
	b, err := os.ReadFile(r.path)
	if err != nil {
		return err
	}
	next := r
	next.Version = v
	out := b
	for _, s := range r.Src {
		url := next.fill(s.URL)
		if url == s.URL {
			continue // this source does not depend on the version
		}
		sum := ""
		for _, a := range rel.Assets {
			if a.URL == url {
				sum = strings.TrimPrefix(a.Digest, "sha256:")
			}
		}
		if len(sum) != 64 {
			res, err := http.Get(url)
			if err != nil {
				return err
			}
			h := sha256.New()
			_, err = io.Copy(h, res.Body)
			res.Body.Close()
			if err != nil {
				return err
			}
			if res.StatusCode != 200 {
				return fmt.Errorf("%s: %s", url, res.Status)
			}
			sum = hex.EncodeToString(h.Sum(nil))
		}
		out = bytes.ReplaceAll(out, []byte(s.SHA256), []byte(sum))
	}
	line := regexp.MustCompile(`(?m)^version *= *".*"$`)
	out = line.ReplaceAll(out, []byte(`version = "`+v+`"`))
	out = regexp.MustCompile(`(?m)^rev *= *\d+$`).ReplaceAll(out, []byte("rev = 1"))
	return write(r.path, out, 0o644)
}

func up(root string) error {
	if err := asRoot("xbps-install", "-Suy"); err != nil {
		return err
	}
	all, err := recipes(root)
	if err != nil {
		return err
	}
	var names []string
	for _, r := range all {
		old, err := os.ReadFile(r.path)
		if err != nil {
			return err
		}
		v, rel, err := r.newer()
		if err != nil {
			fmt.Fprintln(os.Stderr, "brb:", err)
		}
		if v != "" {
			fmt.Printf("%s %s -> %s\n", r.Name, r.Version, v)
			if err := bump(r, v, rel); err != nil {
				fmt.Fprintln(os.Stderr, "brb:", r.Name, err)
				write(r.path, old, 0o644)
				continue
			}
			if r, err = load(root, r.Name); err == nil {
				err = build(root, r)
			}
			if err != nil { // the new one failed to build, so stay on the old one
				fmt.Fprintln(os.Stderr, "brb:", err)
				write(r.path, old, 0o644)
				continue
			}
		}
		if have := installed(r.Name); have != "" && have != strings.TrimPrefix(r.pkgver(), r.Name+"-") {
			names = append(names, r.Name)
		}
	}
	if len(names) == 0 {
		return nil
	}
	return pkg(root, "add", names)
}
