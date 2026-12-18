package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io/fs"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/BurntSushi/toml"
)

// Files in home/ are ordinary configs with palette keys in place of colours
// and fonts: {{accent}} gives #8a9ba8, {{accent|hex}} 8a9ba8, {{accent|rgb}}
// 138,155,168, {{accent|argb}} ff8a9ba8, and {{home}} the home folder.
//
// The file name decides how the file is written:
//
//	x.merge.json  its keys are merged into the existing json; the rest is left alone
//	x.merge.ini   the same for ini, cfg and files with no extension (x.merge)
//	x.once        written only if the file does not exist yet
var key = regexp.MustCompile(`\{\{([a-z0-9_]+)(?:\|([a-z]+))?\}\}`)

func palette(root, home string) (map[string]string, error) {
	var raw map[string]map[string]string
	if _, err := toml.DecodeFile(filepath.Join(root, "theme", "palette.toml"), &raw); err != nil {
		return nil, err
	}
	p := map[string]string{"home": home}
	for _, section := range raw {
		maps.Copy(p, section)
	}
	return p, nil
}

func render(b []byte, p map[string]string) ([]byte, error) {
	var bad error
	out := key.ReplaceAllFunc(b, func(m []byte) []byte {
		g := key.FindSubmatch(m)
		v, ok := p[string(g[1])]
		if !ok {
			bad = fmt.Errorf("the palette has no %q", g[1])
			return m
		}
		hex := strings.TrimPrefix(v, "#")
		switch string(g[2]) {
		case "":
			return []byte(v)
		case "hex":
			return []byte(hex)
		case "semi": // 138;155;168 for escape codes
			return []byte(strings.ReplaceAll(string(rgb(hex)), ",", ";"))
		case "argb":
			return []byte("ff" + hex)
		case "rgb":
			return rgb(hex)
		}
		bad = fmt.Errorf("unknown format %q", m)
		return m
	})
	return out, bad
}

func rgb(hex string) []byte {
	n, _ := strconv.ParseUint(hex, 16, 32)
	return fmt.Appendf(nil, "%d,%d,%d", n>>16, n>>8&255, n&255)
}

func merge(dst, src map[string]any) {
	for k, v := range src {
		if sub, ok := v.(map[string]any); ok {
			if old, ok := dst[k].(map[string]any); ok {
				merge(old, sub)
				continue
			}
		}
		dst[k] = v
	}
}

func apply(root, home string, dry bool) error {
	p, err := palette(root, home)
	if err != nil {
		return err
	}
	saved := filepath.Join(home, ".local/state/brb/old", time.Now().Format("2006-01-02_15-04-05"))
	changed, err := lay(filepath.Join(root, "home"), home, saved, p, dry)
	if err != nil {
		return err
	}
	patched, err := shell(root, home, dry)
	if err != nil || dry {
		return err
	}
	if patched {
		changed = append(changed, ".config/quickshell/inir/")
	}
	return after(root, p, changed)
}

// lay writes the src tree over dst and reports what changed. Previous
// versions of the files are kept in saved.
func lay(src, dst, saved string, p map[string]string, dry bool) ([]string, error) {
	kept := 0
	var changed []string
	err := filepath.WalkDir(src, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		rel, _ := filepath.Rel(src, path)
		want, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if !bytes.ContainsRune(want[:min(len(want), 8000)], 0) { // leave images alone
			if want, err = render(want, p); err != nil {
				return fmt.Errorf("%s: %w", path, err)
			}
		}
		rel, once := strings.CutSuffix(rel, ".once")
		ext := filepath.Ext(rel)
		stem, merged := strings.CutSuffix(rel, ".merge"+ext)
		if merged {
			rel = stem + ext
		} else if rel, merged = strings.CutSuffix(rel, ".merge"); merged {
			ext = "" // a file with no extension, like easyeffectsrc, is ini
		}
		to := filepath.Join(dst, rel)
		have, readErr := os.ReadFile(to)
		exists := readErr == nil
		if once && exists {
			return nil
		}
		if merged {
			if ext == ".json" {
				want, err = mergeJSON(have, want)
			} else {
				want = mergeINI(have, want)
			}
			if err != nil {
				return fmt.Errorf("%s: %w", to, err)
			}
		} else if exists {
			want = keepShellBlock(have, want)
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		mode := info.Mode().Perm()
		if exists && bytes.Equal(have, want) {
			return nil
		}
		changed = append(changed, rel)
		if dry {
			fmt.Println(map[bool]string{true: "~", false: "+"}[exists], rel)
			return nil
		}
		if exists {
			kept++
			if err := write(filepath.Join(saved, rel), have, 0o600); err != nil {
				return err
			}
			if old, err := os.Stat(to); err == nil && merged {
				mode = old.Mode().Perm()
			}
		}
		return write(to, want, mode)
	})
	if err != nil {
		return changed, err
	}
	switch {
	case len(changed) == 0:
		fmt.Println("Everything is already up to date.")
	case dry:
		fmt.Printf("Files that would change: %d\n", len(changed))
	default:
		fmt.Printf("Files updated: %d\n", len(changed))
		if kept > 0 {
			fmt.Println("Previous versions are in", saved)
		}
	}
	return changed, nil
}

// The shell keeps lines of its own in one of these files, between two marks: the colours in Firefox's user.js, which
// it rewrites on every wallpaper change. They stay as they are. Written without them, the file lost the colours until
// the next wallpaper, and every apply said it had changed.
var shellBlock = regexp.MustCompile(`(?ms)^// iNiR colours: begin.*?^// iNiR colours: end[^\n]*\n?`)

func keepShellBlock(have, want []byte) []byte {
	block := shellBlock.Find(have)
	if block == nil || shellBlock.Match(want) {
		return want
	}
	if len(want) > 0 && want[len(want)-1] != '\n' {
		want = append(want, '\n')
	}
	return append(want, block...)
}

// after does what writing a file cannot. niri and zed reload their own
// configs.
func after(root string, p map[string]string, changed []string) error {
	touched := func(prefix string) bool {
		return slices.ContainsFunc(changed, func(f string) bool { return strings.HasPrefix(f, prefix) })
	}
	if touched(".config/kitty/") {
		exec.Command("pkill", "-USR1", "-x", "kitty").Run()
	}
	if touched(".config/fontconfig/") {
		exec.Command("fc-cache").Run()
	}
	// the shell does not reload its own files; a running one restarts
	// iNiR runs its own build of quickshell, inir-shell; plain quickshell is qs
	running := exec.Command("pgrep", "-x", "inir-shell").Run() == nil || exec.Command("pgrep", "-x", "qs").Run() == nil
	if touched(".config/quickshell/inir/") && running {
		exec.Command("inir", "restart").Run()
	}
	// the colour templates are filled in only when the wallpaper changes; setting the same one again fills in the new ones
	if wall := currentWallpaper(); wall != "" && touched(".config/matugen/") {
		if running {
			// a shell that has just restarted needs a few seconds before it answers
			var err error
			for range 20 {
				if err = exec.Command("inir", "wallpaperSelector", "set", wall).Run(); err == nil {
					break
				}
				time.Sleep(time.Second)
			}
			if err != nil {
				fmt.Fprintln(os.Stderr, "brb: colours: the shell does not answer; set the wallpaper again to fill in the new templates")
			}
		} else if err := renderColours(wall); err != nil {
			// no shell yet (the installer): without this the prompt, Firefox and the rest wait for the first new wallpaper
			fmt.Fprintln(os.Stderr, "brb: colours:", err)
		}
	}
	// the gtk theme lives in dconf, which cannot be written without a session bus
	if os.Getenv("DBUS_SESSION_BUS_ADDRESS") == "" {
		return nil
	}
	b, err := os.ReadFile(filepath.Join(root, "theme/dconf.ini"))
	if err != nil {
		return err
	}
	if b, err = render(b, p); err != nil {
		return fmt.Errorf("theme/dconf.ini: %w", err)
	}
	c := exec.Command("dconf", "load", "/")
	c.Stdin, c.Stderr = bytes.NewReader(b), os.Stderr
	if err := c.Run(); err != nil {
		fmt.Fprintln(os.Stderr, "brb: dconf:", err)
	}
	return nil
}

// mergeINI sets the values of the keys in want and leaves the other lines of
// have as they were. A missing key goes at the end of its section.
func mergeINI(have, want []byte) []byte {
	lines := strings.Split(strings.TrimRight(string(have), "\n"), "\n")
	if len(bytes.TrimSpace(have)) == 0 {
		lines = nil
	}
	section := ""
	for _, l := range strings.Split(string(want), "\n") {
		l = strings.TrimSpace(l)
		switch {
		case l == "" || l[0] == '#' || l[0] == ';':
			continue
		case l[0] == '[':
			section = l
			continue
		}
		name, _, _ := strings.Cut(l, "=")
		name = strings.TrimSpace(name)
		start := 0
		if section != "" {
			if start = slices.IndexFunc(lines, func(s string) bool { return strings.TrimSpace(s) == section }) + 1; start == 0 {
				if len(lines) > 0 {
					lines = append(lines, "")
				}
				lines = append(lines, section)
				start = len(lines)
			}
		}
		end := start
		found := false
		for i := start; i < len(lines) && !strings.HasPrefix(strings.TrimSpace(lines[i]), "["); i++ {
			if k, _, ok := strings.Cut(lines[i], "="); ok && strings.TrimSpace(k) == name {
				lines[i], found = l, true
				break
			}
			if strings.TrimSpace(lines[i]) != "" {
				end = i + 1
			}
		}
		if !found {
			lines = slices.Insert(lines, end, l)
		}
	}
	return []byte(strings.Join(lines, "\n") + "\n")
}

func mergeJSON(have, want []byte) ([]byte, error) {
	dst, src := map[string]any{}, map[string]any{}
	if len(bytes.TrimSpace(have)) > 0 {
		if err := json.Unmarshal(have, &dst); err != nil {
			return nil, err
		}
	}
	if err := json.Unmarshal(want, &src); err != nil {
		return nil, err
	}
	before, _ := json.Marshal(dst)
	merge(dst, src)
	if after, _ := json.Marshal(dst); bytes.Equal(before, after) && len(have) > 0 {
		return have, nil // nothing to change, so don't reformat someone else's file
	}
	var out bytes.Buffer
	enc := json.NewEncoder(&out)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	err := enc.Encode(dst)
	return out.Bytes(), err
}

// write writes the whole file or nothing, so a program never sees half a config.
func write(path string, b []byte, mode fs.FileMode) error {
	// if the file is a symlink, write to where it points
	if real, err := filepath.EvalSymlinks(path); err == nil {
		path = real
	}
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".brb-")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.Write(b)
	if e := f.Chmod(mode); err == nil {
		err = e
	}
	if e := f.Close(); err == nil {
		err = e
	}
	if err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}

// renderColours colours everything from the wallpaper for when no shell runs to do it: the two steps the shell
// itself runs when the wallpaper changes (the palette and the templates, then the terminals and the apps), with its
// own settings, so the first session looks the way every later one does.
func renderColours(wall string) error {
	home, _ := os.UserHomeDir()
	accel := filepath.Join(home, ".local/share/inir/accel/current/inir-accel")
	shell := filepath.Join(home, ".config/quickshell/inir")
	if _, err := os.Stat(accel); err != nil {
		return err
	}
	palette := "auto"
	if b, err := os.ReadFile(filepath.Join(home, ".config/inir/config.json")); err == nil {
		var c struct {
			Appearance struct {
				Palette struct{ Type string } `json:"palette"`
			} `json:"appearance"`
		}
		if json.Unmarshal(b, &c) == nil && c.Appearance.Palette.Type != "" {
			palette = c.Appearance.Palette.Type
		}
	}
	regen := []string{"switchwall-native", shell, "--noswitch", "--auto-only", "--image", wall}
	if palette != "auto" {
		regen = append(regen, "--type", palette)
	}
	for _, args := range [][]string{regen, {"applycolor-native", filepath.Join(shell, "defaults/colors")}} {
		var out bytes.Buffer
		c := exec.Command(accel, args...)
		c.Stdout, c.Stderr = &out, &out
		if err := c.Run(); err != nil {
			return fmt.Errorf("%s: %v: %s", args[0], err, bytes.TrimSpace(out.Bytes()))
		}
	}
	// and the app icons in the scheme's colour, as the shell would do a few seconds into the first session
	b, err := os.ReadFile(filepath.Join(home, ".local/state/quickshell/user/generated/colors.json"))
	if err != nil {
		return err
	}
	var colours struct{ Primary string }
	if err := json.Unmarshal(b, &colours); err != nil {
		return err
	}
	accent, err := parseHex(colours.Primary)
	if err != nil {
		return err
	}
	return tintTheme([]string{"/usr/share/icons/brb", "/usr/share/icons/Papirus-Dark", "/usr/share/icons/Papirus"},
		filepath.Join(home, ".local/share/icons/brb-tinted"), accent, 1)
}

// currentWallpaper is the picture the shell shows now, from its settings
func currentWallpaper() string {
	home, _ := os.UserHomeDir()
	b, err := os.ReadFile(filepath.Join(home, ".config/inir/config.json"))
	if err != nil {
		return ""
	}
	var c struct {
		Background struct {
			WallpaperPath string `json:"wallpaperPath"`
		} `json:"background"`
	}
	if json.Unmarshal(b, &c) != nil {
		return ""
	}
	if _, err := os.Stat(c.Background.WallpaperPath); err != nil {
		return ""
	}
	return c.Background.WallpaperPath
}
