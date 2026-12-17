package main

import (
	"bufio"
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/BurntSushi/toml"
)

// Host is system/host.toml: what makes this machine different from any other.
type Host struct {
	Name   string `toml:"hostname"`
	User   string `toml:"user"`
	Zone   string `toml:"timezone"`
	Lang   string `toml:"lang"`
	Time   string `toml:"time"`
	Kernel string `toml:"cmdline"`
}

// vtColors turns the palette into kernel parameters, so the bare console at
// boot has the same colours as kitty.
func vtColors(p map[string]string) string {
	names := strings.Fields("base red green yellow slate accent cyan text outline red_hi green_hi yellow_hi accent accent_hi cyan_hi strong")
	var ch [3][]string
	for _, n := range names {
		v, _ := strconv.ParseUint(strings.TrimPrefix(p[n], "#"), 16, 32)
		for i := range ch {
			ch[i] = append(ch[i], fmt.Sprint(v>>(16-8*i)&255))
		}
	}
	return fmt.Sprintf("vt.default_red=%s vt.default_grn=%s vt.default_blu=%s",
		strings.Join(ch[0], ","), strings.Join(ch[1], ","), strings.Join(ch[2], ","))
}

// system writes system/files into the root and enables exactly the services
// listed in system/services.
func system(root, dst string, dry bool) error {
	if !dry && os.Getuid() != 0 {
		self, err := os.Executable()
		if err != nil {
			return err
		}
		return asRoot("env", "BRB_ROOT="+root, self, "system")
	}
	var h Host
	if _, err := toml.DecodeFile(filepath.Join(root, "system/host.toml"), &h); err != nil {
		return err
	}
	if h.Name == "" || h.User == "" {
		return errors.New("system/host.toml: hostname and user are required")
	}
	p, err := palette(root, filepath.Join("/home", h.User))
	if err != nil {
		return err
	}
	p["hostname"], p["user"], p["lang"], p["time"] = h.Name, h.User, h.Lang, h.Time
	p["cmdline"] = strings.TrimSpace(h.Kernel + " " + vtColors(p))

	saved := filepath.Join(dst, "var/lib/brb/old", time.Now().Format("2006-01-02_15-04-05"))
	changed, err := lay(filepath.Join(root, "system/files"), dst, saved, p, dry)
	if err != nil {
		return err
	}
	if err := services(root, dst, dry); err != nil {
		return err
	}
	if dry {
		return nil
	}

	zone := filepath.Join(dst, "etc/localtime")
	if now, _ := os.Readlink(zone); now != "/usr/share/zoneinfo/"+h.Zone {
		if _, err := os.Stat(filepath.Join(dst, "usr/share/zoneinfo", h.Zone)); err != nil {
			return fmt.Errorf("no such time zone: %q", h.Zone)
		}
		os.Remove(zone)
		if err := os.Symlink("/usr/share/zoneinfo/"+h.Zone, zone); err != nil {
			return err
		}
	}
	if dst != "/" {
		return nil
	}
	// what to reload if it changed
	for _, step := range []struct {
		file string
		run  []string
	}{
		{"etc/default/libc-locales", []string{"xbps-reconfigure", "-f", "glibc-locales"}},
		{"etc/udev/rules.d/", []string{"udevadm", "control", "--reload"}},
		{"etc/sysctl.d/", []string{"sysctl", "--system", "-q"}},
		{"etc/default/limine", []string{"/etc/kernel.d/post-install/60-limine"}},
	} {
		if slices.ContainsFunc(changed, func(f string) bool { return strings.HasPrefix(f, step.file) }) {
			if err := command("/", step.run[0], step.run[1:]...).Run(); err != nil {
				fmt.Fprintf(os.Stderr, "brb: %s: %v\n", strings.Join(step.run, " "), err)
			}
		}
	}
	return nil
}

func services(root, dst string, dry bool) error {
	f, err := os.Open(filepath.Join(root, "system/services"))
	if err != nil {
		return err
	}
	defer f.Close()
	want := map[string]bool{}
	for sc := bufio.NewScanner(f); sc.Scan(); {
		name, _, _ := strings.Cut(sc.Text(), "#")
		if name = strings.TrimSpace(name); name != "" {
			want[name] = true
		}
	}
	level := filepath.Join(dst, "etc/runit/runsvdir/default")
	have, err := os.ReadDir(level)
	if err != nil {
		return err
	}
	for _, e := range have {
		if want[e.Name()] {
			delete(want, e.Name())
			continue
		}
		fmt.Println("- service", e.Name())
		if !dry && e.Type()&os.ModeSymlink != 0 { // don't remove a real folder; it may have been made by hand
			if err := os.Remove(filepath.Join(level, e.Name())); err != nil {
				return err
			}
		}
	}
	for _, name := range slices.Sorted(maps.Keys(want)) {
		if _, err := os.Stat(filepath.Join(dst, "etc/sv", name, "run")); err != nil {
			// in a dry run the service may exist only in the repo so far
			if _, err := os.Stat(filepath.Join(root, "system/files/etc/sv", name, "run")); err != nil || !dry {
				return fmt.Errorf("no service %s in /etc/sv", name)
			}
		}
		fmt.Println("+ service", name)
		if !dry {
			if err := os.Symlink("/etc/sv/"+name, filepath.Join(level, name)); err != nil {
				return err
			}
		}
	}
	return nil
}
