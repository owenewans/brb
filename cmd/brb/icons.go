package main

// brb icons: an icon theme whose app, folder, device and file icons take one colour,
// the way the shell tints the icons it draws itself. The shell runs it whenever its colours change.

import (
	"bufio"
	"errors"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"sync"
)

var (
	// Papirus draws its 16, 24 and 48 pixel icons apart; the others are the same drawings scaled,
	// so three sizes, each serving a range, are enough (and half the files).
	iconSizes    = []string{"16x16", "24x24", "48x48"}
	iconRanges   = map[string]string{"16x16": "Type=Fixed", "24x24": "Type=Scalable\nMinSize=20\nMaxSize=31", "48x48": "Type=Scalable\nMinSize=32\nMaxSize=512"}
	iconContexts = map[string]string{"apps": "Applications", "places": "Places", "devices": "Devices", "mimetypes": "MimeTypes"}
	hexColour    = regexp.MustCompile(`#[0-9a-fA-F]{6}\b|#[0-9a-fA-F]{3}\b`)
)

const iconsHelp = `brb icons tint COLOUR [STRENGTH]   make ~/.local/share/icons/brb-tinted in COLOUR (#rrggbb);
                                  STRENGTH 0 to 100, 100 by default
brb icons off                     remove it`

func icons(args []string) error {
	out := filepath.Join(dataHome(), "icons", "brb-tinted")
	if len(args) == 1 && args[0] == "off" {
		return os.RemoveAll(out)
	}
	if len(args) < 2 || args[0] != "tint" {
		return errors.New(iconsHelp)
	}
	accent, err := parseHex(args[1])
	if err != nil {
		return err
	}
	strength := 1.0
	if len(args) > 2 {
		n, err := strconv.Atoi(args[2])
		if err != nil || n < 0 || n > 100 {
			return errors.New("strength is 0 to 100")
		}
		strength = float64(n) / 100
	}
	// brb's own folders come first, then the themes it inherits
	bases := []string{"/usr/share/icons/brb", "/usr/share/icons/Papirus-Dark", "/usr/share/icons/Papirus"}
	return tintTheme(bases, out, accent, strength)
}

func dataHome() string {
	if d := os.Getenv("XDG_DATA_HOME"); d != "" {
		return d
	}
	return filepath.Join(os.Getenv("HOME"), ".local", "share")
}

type iconJob struct{ from, to string }

// tintTheme writes the theme next to out and swaps it in, so apps never see half of it.
func tintTheme(bases []string, out string, accent [3]float64, strength float64) error {
	tmp := out + ".new"
	if err := os.RemoveAll(tmp); err != nil {
		return err
	}
	var jobs []iconJob
	var dirs []string
	for _, size := range iconSizes {
		for ctx := range iconContexts {
			rel := filepath.Join(size, ctx)
			seen := map[string]bool{}
			if err := os.MkdirAll(filepath.Join(tmp, rel), 0o755); err != nil {
				return err
			}
			dirs = append(dirs, rel)
			for _, base := range bases {
				dir := filepath.Join(base, rel)
				entries, err := os.ReadDir(dir)
				if err != nil {
					continue
				}
				for _, e := range entries {
					name := e.Name()
					if seen[name] || !strings.HasSuffix(name, ".svg") {
						continue
					}
					seen[name] = true
					from := filepath.Join(dir, name)
					to := filepath.Join(tmp, rel, name)
					// a link to an icon of the same folder stays a link: Papirus is mostly aliases
					if e.Type()&os.ModeSymlink != 0 {
						if target, err := os.Readlink(from); err == nil && !strings.Contains(target, "/") {
							if err := os.Symlink(target, to); err != nil {
								return err
							}
							continue
						}
					}
					jobs = append(jobs, iconJob{from, to})
				}
			}
		}
	}
	work := make(chan iconJob)
	errs := make(chan error, 1)
	var wg sync.WaitGroup
	for range runtime.NumCPU() {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for j := range work {
				if err := tintFile(j, accent, strength); err != nil {
					select {
					case errs <- err:
					default:
					}
				}
			}
		}()
	}
	for _, j := range jobs {
		work <- j
	}
	close(work)
	wg.Wait()
	select {
	case err := <-errs:
		return err
	default:
	}
	// links whose icon is missing here would show as broken pictures; drop them
	for _, rel := range dirs {
		entries, _ := os.ReadDir(filepath.Join(tmp, rel))
		for _, e := range entries {
			p := filepath.Join(tmp, rel, e.Name())
			if _, err := os.Stat(p); err != nil {
				os.Remove(p)
			}
		}
	}
	if err := writeIndex(tmp, dirs); err != nil {
		return err
	}
	old := out + ".old"
	os.RemoveAll(old)
	if err := os.Rename(out, old); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if err := os.Rename(tmp, out); err != nil {
		return err
	}
	return os.RemoveAll(old)
}

func writeIndex(dir string, dirs []string) error {
	f, err := os.Create(filepath.Join(dir, "index.theme"))
	if err != nil {
		return err
	}
	w := bufio.NewWriter(f)
	fmt.Fprintf(w, "[Icon Theme]\nName=brb-tinted\nComment=brb, in the colour of the shell\nInherits=brb,Papirus-Dark,hicolor\nDirectories=%s\n", strings.Join(dirs, ","))
	for _, rel := range dirs {
		size, ctx := filepath.Split(rel)
		px := strings.SplitN(strings.TrimSuffix(size, "/"), "x", 2)[0]
		fmt.Fprintf(w, "\n[%s]\nContext=%s\nSize=%s\n%s\n", rel, iconContexts[ctx], px, iconRanges[strings.TrimSuffix(size, "/")])
	}
	if err := w.Flush(); err != nil {
		f.Close()
		return err
	}
	return f.Close()
}

func tintFile(j iconJob, accent [3]float64, strength float64) error {
	b, err := os.ReadFile(j.from)
	if err != nil {
		return nil // a dangling link in the source theme: leave it out
	}
	s := hexColour.ReplaceAllStringFunc(string(b), func(h string) string {
		c, err := parseHex(h)
		if err != nil {
			return h
		}
		return toHex(tint(c, accent, strength))
	})
	return os.WriteFile(j.to, []byte(s), 0o644)
}

func parseHex(h string) ([3]float64, error) {
	h = strings.TrimPrefix(strings.TrimSpace(h), "#")
	if len(h) == 3 {
		h = string([]byte{h[0], h[0], h[1], h[1], h[2], h[2]})
	}
	v, err := strconv.ParseUint(h, 16, 32)
	if len(h) != 6 || err != nil {
		return [3]float64{}, fmt.Errorf("%q is not a colour like #4f8a9b", h)
	}
	return [3]float64{float64(v>>16&255) / 255, float64(v>>8&255) / 255, float64(v&255) / 255}, nil
}

func toHex(c [3]float64) string {
	b := func(x float64) int { return int(math.Round(math.Max(0, math.Min(1, x)) * 255)) }
	return fmt.Sprintf("#%02x%02x%02x", b(c[0]), b(c[1]), b(c[2]))
}

// tint keeps how light a colour is and gives it the accent's hue; the accent's colourfulness
// fades towards black and white so highlights and shadows stay clean.
func tint(c, accent [3]float64, strength float64) [3]float64 {
	l, a, b := oklab(c)
	_, aa, ab := oklab(accent)
	chroma := math.Hypot(aa, ab)
	hue := math.Atan2(ab, aa)
	k := 1 - math.Pow(2*l-1, 4)
	nc := chroma * math.Max(0, k)
	ta, tb := nc*math.Cos(hue), nc*math.Sin(hue)
	a, b = a+(ta-a)*strength, b+(tb-b)*strength
	// pull the colourfulness back until it fits on screen
	for i := 0; i < 12; i++ {
		out := fromOklab(l, a, b)
		if out[0] >= -0.001 && out[0] <= 1.001 && out[1] >= -0.001 && out[1] <= 1.001 && out[2] >= -0.001 && out[2] <= 1.001 {
			return out
		}
		a, b = a*0.8, b*0.8
	}
	return fromOklab(l, 0, 0)
}

func linear(x float64) float64 {
	if x <= 0.04045 {
		return x / 12.92
	}
	return math.Pow((x+0.055)/1.055, 2.4)
}

func gamma(x float64) float64 {
	if x <= 0.0031308 {
		return x * 12.92
	}
	return 1.055*math.Pow(x, 1/2.4) - 0.055
}

func oklab(c [3]float64) (float64, float64, float64) {
	r, g, b := linear(c[0]), linear(c[1]), linear(c[2])
	l := math.Cbrt(0.4122214708*r + 0.5363325363*g + 0.0514459929*b)
	m := math.Cbrt(0.2119034982*r + 0.6806995451*g + 0.1073969566*b)
	s := math.Cbrt(0.0883024619*r + 0.2817188376*g + 0.6299787005*b)
	return 0.2104542553*l + 0.7936177850*m - 0.0040720468*s,
		1.9779984951*l - 2.4285922050*m + 0.4505937099*s,
		0.0259040371*l + 0.7827717662*m - 0.8086757660*s
}

func fromOklab(L, a, b float64) [3]float64 {
	l := L + 0.3963377774*a + 0.2158037573*b
	m := L - 0.1055613458*a - 0.0638541728*b
	s := L - 0.0894841775*a - 1.2914855480*b
	l, m, s = l*l*l, m*m*m, s*s*s
	return [3]float64{
		gamma(4.0767416621*l - 3.3077115913*m + 0.2309699292*s),
		gamma(-1.2684380046*l + 2.6097574011*m - 0.3413193965*s),
		gamma(-0.0041960863*l - 0.7034186147*m + 1.7076147010*s),
	}
}
