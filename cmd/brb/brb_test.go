package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestMergeINI(t *testing.T) {
	have := "[General]\nA=1\nTheme=old\n\n[UI]\nx=1\n"
	want := "[General]\nTheme=new\nB=2\n[Extra]\ny=3\n"
	got := string(mergeINI([]byte(have), []byte(want)))
	if exp := "[General]\nA=1\nTheme=new\nB=2\n\n[UI]\nx=1\n\n[Extra]\ny=3\n"; got != exp {
		t.Fatalf("got:\n%s\nwant:\n%s", got, exp)
	}
	if again := string(mergeINI([]byte(got), []byte(want))); again != got {
		t.Fatalf("changed on the second run:\n%s", again)
	}
	if fresh := string(mergeINI(nil, []byte(want))); fresh != "[General]\nTheme=new\nB=2\n\n[Extra]\ny=3\n" {
		t.Fatalf("from scratch: %q", fresh)
	}
}

func TestMergeJSON(t *testing.T) {
	have := []byte(`{"a":{"keep":1,"set":1},"list":[1]}`)
	got, err := mergeJSON(have, []byte(`{"a":{"set":2},"list":[2,3]}`))
	if err != nil || !strings.Contains(string(got), `"keep": 1`) || !strings.Contains(string(got), `"set": 2`) {
		t.Fatalf("%s %v", got, err)
	}
	if same, _ := mergeJSON(got, []byte(`{"a":{"set":2}}`)); string(same) != string(got) {
		t.Fatal("rewrote the file with nothing to change")
	}
}

func TestServiceTrouble(t *testing.T) {
	for in, bad := range map[string]bool{
		"run: /var/service/dbus: (pid 812) 5211s":                            false,
		"run: /var/service/x: (pid 99) 1s":                                   true,
		"down: /var/service/y: 3s, normally up, want up":                     true,
		"fail: /var/service/z: unable to change to service directory":        true,
		"run: /var/service/q: (pid 9) 40s; run: log: (pid 8) 40s":            false,
		"warning: /var/service/w: unable to open supervise/ok: no such file": true,
	} {
		if got := serviceTrouble(in) != ""; got != bad {
			t.Errorf("%q: %v", in, got)
		}
	}
}

// all of home/ renders, gets written, and changes nothing on the second run
func TestApplyRepo(t *testing.T) {
	root, _ := filepath.Abs("../..")
	home := t.TempDir()
	t.Setenv("DBUS_SESSION_BUS_ADDRESS", "")
	t.Setenv("PATH", "")
	old := filepath.Join(home, ".config/zed/settings.json")
	os.MkdirAll(filepath.Dir(old), 0o755)
	os.WriteFile(old, []byte(`{"agent":{"dock":"right"},"theme":"x"}`), 0o600)
	if err := apply(root, home, false); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(old)
	if !strings.Contains(string(b), `"dock": "right"`) || !strings.Contains(string(b), `"dark": "iNiR Dark"`) {
		t.Fatalf("zed: %s", b)
	}
	if i, _ := os.Stat(old); i.Mode().Perm() != 0o600 {
		t.Fatalf("permissions changed: %v", i.Mode())
	}
	before := map[string]string{}
	filepath.Walk(home, func(p string, i os.FileInfo, err error) error {
		if err == nil && !i.IsDir() {
			b, _ := os.ReadFile(p)
			before[p] = string(b)
			if strings.Contains(string(b), "{{") && key.Match(b) {
				t.Errorf("%s: a palette key is left", p)
			}
		}
		return nil
	})
	if err := apply(root, home, false); err != nil {
		t.Fatal(err)
	}
	filepath.Walk(home, func(p string, i os.FileInfo, err error) error {
		if err == nil && !i.IsDir() {
			if b, _ := os.ReadFile(p); before[p] != string(b) {
				t.Errorf("%s changed on the second run", p)
			}
		}
		return nil
	})
}

func TestRecipes(t *testing.T) {
	all, err := recipes("../..")
	if err != nil || len(all) < 10 {
		t.Fatal(len(all), err)
	}
}

// system writes /etc, enables the services it needs, disables the rest, and
// has nothing to do the second time.
func TestSystem(t *testing.T) {
	root, err := filepath.Abs("../..")
	if err != nil {
		t.Fatal(err)
	}
	dst := t.TempDir()
	level := filepath.Join(dst, "etc/runit/runsvdir/default")
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	must(os.MkdirAll(level, 0o755))
	must(os.MkdirAll(filepath.Join(dst, "usr/share/zoneinfo"), 0o755))
	must(os.WriteFile(filepath.Join(dst, "usr/share/zoneinfo/UTC"), nil, 0o644))
	list, err := os.ReadFile(filepath.Join(root, "system/services"))
	must(err)
	names := []string{}
	for _, l := range strings.Split(string(list), "\n") {
		l, _, _ = strings.Cut(l, "#")
		if l = strings.TrimSpace(l); l != "" {
			names = append(names, l)
			sv := filepath.Join(dst, "etc/sv", l)
			must(os.MkdirAll(sv, 0o755))
			must(os.WriteFile(filepath.Join(sv, "run"), nil, 0o755))
		}
	}
	must(os.Symlink("/etc/sv/agetty-tty1", filepath.Join(level, "agetty-tty1")))
	if os.Getuid() != 0 {
		// no reason to run the test as root, so check the parts
		p, err := palette(root, "/home/me")
		must(err)
		p["hostname"], p["user"], p["lang"], p["time"], p["cmdline"] = "h", "me", "l", "t", vtColors(p)
		changed, err := lay(filepath.Join(root, "system/files"), dst, filepath.Join(dst, "old"), p, false)
		must(err)
		if len(changed) == 0 {
			t.Fatal("nothing was written")
		}
		must(services(root, dst, false))
		again, err := lay(filepath.Join(root, "system/files"), dst, filepath.Join(dst, "old"), p, false)
		must(err)
		if len(again) != 0 {
			t.Fatalf("changed on the second run: %v", again)
		}
	}
	have, err := os.ReadDir(level)
	must(err)
	if len(have) != len(names) {
		t.Fatalf("%d services enabled, %d in the list", len(have), len(names))
	}
	if b, _ := os.ReadFile(filepath.Join(dst, "etc/greetd/config.toml")); !strings.Contains(string(b), `user = "me"`) {
		t.Fatal("greetd has the wrong user")
	}
	if fi, err := os.Stat(filepath.Join(dst, "etc/kernel.d/post-install/60-limine")); err != nil || fi.Mode()&0o111 == 0 {
		t.Fatal("the limine hook is not executable")
	}
}
