package main

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
)

// doctor looks for things that break quietly. It fixes and changes nothing; it
// says what is wrong and which command fixes it.
func doctor(root string) error {
	home := os.Getenv("HOME")
	bad := 0
	say := func(what, fix string) {
		bad++
		fmt.Printf("✗ %s\n", what)
		if fix != "" {
			fmt.Printf("  %s\n", fix)
		}
	}

	// services that are down or keep restarting
	for _, sv := range []struct{ dir, as string }{{"/var/service", "doas "}, {filepath.Join(home, ".config/service"), ""}} {
		names, _ := os.ReadDir(sv.dir)
		for _, n := range names {
			path := filepath.Join(sv.dir, n.Name())
			if _, err := os.Stat(filepath.Join(path, "down")); err == nil {
				continue // turned off on purpose
			}
			args := []string{"sv", "status", path}
			if sv.as != "" && os.Getuid() != 0 {
				args = append([]string{"doas", "-n"}, args...)
			}
			out, _ := exec.Command(args[0], args[1:]...).CombinedOutput()
			if msg := serviceTrouble(string(out)); msg != "" {
				say("Service "+n.Name()+": "+msg, sv.as+"sv restart "+path)
			}
		}
	}

	// programs that are missing libraries after an update
	if all, err := recipes(root); err == nil {
		for _, r := range all {
			if installed(r.Name) == "" {
				continue
			}
			out, _ := exec.Command("xbps-query", "-f", r.Name).Output()
			for _, file := range strings.Fields(string(out)) {
				if !strings.HasPrefix(file, "/usr/bin/") && !strings.HasPrefix(file, "/usr/libexec/") {
					continue
				}
				if real, err := filepath.EvalSymlinks(file); err == nil {
					file = real // for a symlink, ldd looks for libraries in the wrong folder
				}
				ldd, _ := exec.Command("ldd", file).CombinedOutput()
				if miss := missing.FindAllStringSubmatch(string(ldd), -1); len(miss) > 0 {
					say(fmt.Sprintf("%s cannot find %s.", file, miss[0][1]), "Bump rev in pkgs/"+r.Name+".toml and run brb pkg add "+r.Name)
				}
			}
		}
	} else {
		say("Recipes: "+err.Error(), "")
	}

	// graphics card: the kernel module and the libraries must be the same version
	if mod, err := os.ReadFile("/sys/module/nvidia/version"); err == nil {
		if lib := installed("nvidia-libs"); lib != "" {
			if v, _, _ := strings.Cut(lib, "_"); v != strings.TrimSpace(string(mod)) {
				say(fmt.Sprintf("nvidia: the kernel has %s, but the libraries are %s.", strings.TrimSpace(string(mod)), v), "Reboot.")
			}
		}
	}

	// the kernel was updated and the running one's modules are gone, so usb and vpn will not come up
	if rel, err := os.ReadFile("/proc/sys/kernel/osrelease"); err == nil {
		if _, err := os.Stat("/usr/lib/modules/" + strings.TrimSpace(string(rel))); errors.Is(err, os.ErrNotExist) {
			say("The modules for the running kernel are gone.", "Reboot.")
		}
	}

	// configs that have their own checker
	for _, c := range [][]string{
		{"niri", "validate"},
		{"fish", "--no-execute", filepath.Join(home, ".config/fish/config.fish")},
	} {
		if _, err := exec.LookPath(c[0]); err != nil {
			say(c[0]+" is not installed.", "doas xbps-install "+c[0])
			continue
		}
		if out, err := exec.Command(c[0], c[1:]...).CombinedOutput(); err != nil {
			say("The "+c[0]+" config has an error.", firstLine(string(out)))
		}
	}

	// fonts: if one is missing, everything quietly falls back to another
	if p, err := palette(root, home); err == nil {
		for _, k := range []string{"ui", "mono", "emoji"} {
			out, err := exec.Command("fc-list", p[k], "family").Output()
			if err == nil && len(strings.TrimSpace(string(out))) == 0 {
				say("The font "+p[k]+" is not installed.", "")
			}
		}
	}

	// disk space
	if out, err := exec.Command("df", "--output=pcent,target", "/", "/boot", home).Output(); err == nil {
		seen := map[string]bool{}
		for _, l := range strings.Split(string(out), "\n")[1:] {
			var pct int
			var at string
			if n, _ := fmt.Sscanf(l, "%d%% %s", &pct, &at); n == 2 && pct >= 90 && !seen[at] {
				seen[at] = true
				say(fmt.Sprintf("%s is %d%% full.", at, pct), "doas xbps-remove -Oo")
			}
		}
	}

	if bad == 0 {
		fmt.Println("✓ Everything is fine.")
		return nil
	}
	return fmt.Errorf("problems found: %d", bad)
}

var missing = regexp.MustCompile(`(?m)^\s*(\S+) => not found`)
var justStarted = regexp.MustCompile(`^run: .*\(pid \d+\) ([0-4])s`)

// serviceTrouble parses a line of `sv status`.
func serviceTrouble(s string) string {
	s = strings.TrimSpace(s)
	switch {
	case strings.HasPrefix(s, "down:"):
		return "down"
	case strings.HasPrefix(s, "fail:"), strings.HasPrefix(s, "warning:"):
		return firstLine(s)
	case justStarted.MatchString(s):
		return "started less than five seconds ago, so it is probably crashing in a loop"
	}
	return ""
}

func firstLine(s string) string {
	s, _, _ = strings.Cut(strings.TrimSpace(s), "\n")
	return s
}
