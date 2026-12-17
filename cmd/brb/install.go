package main

// brb install: the installer's screens. They check the kit and the backup, let you pick the disk, ask for a password,
// then run install/install.sh, which does the work, and show how it goes. Built for the Linux console of the live
// system: 16 colours and the characters its font has.

import (
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode/utf8"
	"unsafe"
)

const (
	reset   = "\033[0m"
	bold    = "\033[1m"
	dim     = "\033[2m"
	inverse = "\033[7m"
	red     = "\033[31m"
	green   = "\033[32m"
	accent  = "\033[36m"
)

type disk struct {
	Path, Model, Tran string
	Size              int64
	Busy              string // why it cannot be picked
	Parts             []string
}

type installer struct {
	kit, backup, user string
	backupInfo        map[string]string

	mu       sync.Mutex
	checks   []check
	checked  bool
	checkErr string

	disks  []disk
	pick   int
	typed  string
	pass   [2]string
	field  int
	notice string

	steps    []runStep
	current  int
	packages [2]int // set up, of how many
	unpacked int
	heavy    int       // packages that build a driver for the kernel: minutes each
	built    int       // ...of them done
	building time.Time // since when one is being built; zero when none
	exitOK   bool
	written  int64
	tail     []string
	results  []string
	failed   string
	done     bool
	started  time.Time
	frame    int
}

type check struct {
	name, detail string
	done, total  int64
	state        string // "" running, "ok", "bad"
}

type runStep struct {
	id, text string
	weight   float64
	state    string // "", "now", "ok"
}

func install(args []string) error {
	if len(args) < 1 {
		return errors.New("brb install KIT [BACKUP]")
	}
	kit, err := filepath.Abs(args[0])
	if err != nil {
		return err
	}
	in := &installer{kit: kit, pick: -1}
	in.user = hostUser(filepath.Join(kit, "repo/system/host.toml"))
	// the backup is the folder next to the kit (both on the external disk), or the one given: the kit on the
	// stick, the backup on another disk
	backup := filepath.Dir(kit)
	if len(args) > 1 && args[1] != "" {
		if backup, err = filepath.Abs(args[1]); err != nil {
			return err
		}
	}
	if fileExists(filepath.Join(backup, "ok")) {
		in.backup = backup
		in.backupInfo = readKV(filepath.Join(backup, "ok"))
	}
	t, err := rawTerminal()
	if err != nil {
		return err
	}
	defer t.restore()
	defer console(kit)()
	fmt.Print("\033[?25l\033[?1049h")
	defer fmt.Print("\033[?1049l\033[?25h")
	keys := make(chan string, 16)
	go readKeys(keys)
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGWINCH)

	go in.runChecks()
	for screen := in.welcome; screen != nil; {
		screen = screen(keys, sig)
	}
	return nil
}

type screenFn func(keys chan string, sig chan os.Signal) screenFn

// ---------------------------------------------------------------- screens

func (in *installer) welcome(keys chan string, sig chan os.Signal) screenFn {
	tick := time.NewTicker(150 * time.Millisecond)
	defer tick.Stop()
	for {
		in.mu.Lock()
		ready, failed := in.checked, in.checkErr
		var b strings.Builder
		in.header(&b, 1, "Welcome")
		line(&b, bold+"This installs brb on a disk of this computer."+reset)
		line(&b, "The disk you pick is erased. Nothing changes until you type its name.")
		line(&b, "")
		for _, c := range in.checks {
			mark := dim + spinner(in.frame) + reset
			switch c.state {
			case "ok":
				mark = green + "√" + reset
			case "bad":
				mark = red + "x" + reset
			default:
				if c.total == 0 && c.detail == "waiting" {
					mark = dim + "·" + reset
				}
			}
			detail := c.detail
			if c.state == "" && c.total > 0 {
				detail = bar(float64(c.done)/float64(c.total), 24) + fmt.Sprintf(" %3d %%", c.done*100/c.total)
			}
			line(&b, fmt.Sprintf(" %s  %-10s %s", mark, c.name, detail))
		}
		line(&b, "")
		switch {
		case failed != "":
			line(&b, red+failed+reset)
			in.footer(&b, "esc quit")
		case ready:
			if in.backup == "" {
				line(&b, red+"No backup was found: your new home starts empty."+reset)
			}
			in.footer(&b, "enter continue", "esc quit")
		default:
			in.footer(&b, "checking, this takes a few minutes", "esc quit")
		}
		in.mu.Unlock()
		draw(b.String())
		select {
		case k := <-keys:
			switch {
			case k == "esc" || k == "q":
				return nil
			case k == "enter" && ready && failed == "":
				in.disks = listDisks()
				if os.Getenv("BRB_INSTALL_TRY") == "1" {
					// real disks cannot be picked in a try; the pretend one is not a device, so install.sh refuses it
					for i := range in.disks {
						if in.disks[i].Busy == "" {
							in.disks[i].Busy = "not while trying the screens out"
						}
					}
					in.disks = append(in.disks, disk{Path: "/dev/pretend", Model: "Pretend disk", Tran: "nvme", Size: 1e12,
						Parts: []string{"pretend1            1.1 GB  vfat   EFI", "pretend2          998.9 GB  ext4   home"}})
				}
				return in.choose
			}
		case <-tick.C:
			in.frame++
		case <-sig:
		}
	}
}

func (in *installer) choose(keys chan string, sig chan os.Signal) screenFn {
	if in.pick < 0 {
		for i, d := range in.disks {
			if d.Busy == "" {
				in.pick = i
				break
			}
		}
	}
	for {
		var b strings.Builder
		in.header(&b, 2, "Disk")
		line(&b, bold+"Where should brb go?"+reset)
		line(&b, "Everything on the disk you pick will be erased.")
		line(&b, "")
		for i, d := range in.disks {
			row := fmt.Sprintf("%-28s %9s  %-5s %s", trim(d.name(), 28), human(d.Size), orDash(d.Tran), d.Path)
			switch {
			case d.Busy != "":
				line(&b, dim+"    "+row+"  "+d.Busy+reset)
			case i == in.pick:
				line(&b, accent+" ►  "+reset+inverse+" "+row+" "+reset)
			default:
				line(&b, "    "+row)
			}
		}
		if in.pick < 0 {
			line(&b, "")
			line(&b, red+"There is no disk brb can go on."+reset)
			line(&b, "It needs one of 64 GB or more with nothing on it mounted.")
		}
		if in.pick >= 0 {
			d := in.disks[in.pick]
			line(&b, "")
			line(&b, dim+"On "+d.Path+" now:"+reset)
			if len(d.Parts) == 0 {
				line(&b, dim+"    nothing"+reset)
			}
			for _, p := range d.Parts {
				line(&b, dim+"    "+p+reset)
			}
		}
		in.footer(&b, "↑↓ choose", "enter continue", "esc back")
		draw(b.String())
		select {
		case k := <-keys:
			switch k {
			case "up", "down":
				for i := 1; i <= len(in.disks); i++ {
					step := i
					if k == "up" {
						step = -i
					}
					j := ((in.pick+step)%len(in.disks) + len(in.disks)) % len(in.disks)
					if in.disks[j].Busy == "" {
						in.pick = j
						break
					}
				}
			case "enter":
				if in.pick >= 0 {
					in.typed, in.notice = "", ""
					return in.confirm
				}
			case "esc":
				return in.welcome
			}
		case <-sig:
		}
	}
}

func (in *installer) confirm(keys chan string, sig chan os.Signal) screenFn {
	d := in.disks[in.pick]
	for {
		var b strings.Builder
		in.header(&b, 3, "Erase")
		line(&b, red+bold+"Everything on this disk will be erased:"+reset)
		line(&b, "")
		line(&b, fmt.Sprintf("    %s%s%s, %s, %s", bold, d.name(), reset, human(d.Size), d.Path))
		for _, p := range d.Parts {
			line(&b, dim+"      "+p+reset)
		}
		line(&b, "")
		if in.backup != "" {
			line(&b, "Your files come back from the backup in "+in.backup+".")
		} else {
			line(&b, red+"There is no backup: whatever is on the disk is gone for good."+reset)
		}
		line(&b, "")
		line(&b, "To go on, type the disk's name, "+bold+d.Path+reset+":")
		line(&b, "    "+accent+in.typed+reset+"█")
		if in.notice != "" {
			line(&b, "")
			line(&b, red+in.notice+reset)
		}
		in.footer(&b, "enter erase and install", "esc back")
		draw(b.String())
		select {
		case k := <-keys:
			switch {
			case k == "esc":
				in.notice = ""
				return in.choose
			case k == "enter":
				if in.typed == d.Path {
					in.pass, in.field, in.notice = [2]string{}, 0, ""
					return in.password
				}
				in.notice = "That is not " + d.Path + ". Nothing was touched."
			case k == "backspace":
				in.typed = dropLast(in.typed)
				in.notice = ""
			case utf8.RuneCountInString(k) == 1 && k >= " ":
				in.typed += k
				in.notice = ""
			}
		case <-sig:
		}
	}
}

func (in *installer) password(keys chan string, sig chan os.Signal) screenFn {
	for {
		var b strings.Builder
		in.header(&b, 4, "Password")
		line(&b, bold+"A password for "+in.user+reset)
		line(&b, "You sign in without it; it unlocks the screen, doas and the text consoles.")
		line(&b, "")
		for i, name := range []string{"Password", "Again"} {
			cursor := ""
			if i == in.field {
				cursor = "█"
			}
			line(&b, fmt.Sprintf("    %-9s %s%s%s", name, accent, strings.Repeat("•", utf8.RuneCountInString(in.pass[i])), reset+cursor))
		}
		if in.notice != "" {
			line(&b, "")
			line(&b, red+in.notice+reset)
		}
		in.footer(&b, "enter next", "esc back")
		draw(b.String())
		select {
		case k := <-keys:
			switch {
			case k == "esc":
				return in.confirm
			case k == "enter" || k == "tab" || k == "down":
				if in.field == 0 && in.pass[0] != "" {
					in.field = 1
				} else if in.field == 1 && k == "enter" {
					if in.pass[0] == "" || in.pass[0] != in.pass[1] {
						in.pass, in.field, in.notice = [2]string{}, 0, "They do not match. Once more."
						continue
					}
					return in.run
				}
			case k == "up":
				in.field = 0
			case k == "backspace":
				in.pass[in.field] = dropLast(in.pass[in.field])
			case utf8.RuneCountInString(k) == 1 && k >= " ":
				in.pass[in.field] += k
				in.notice = ""
			}
		case <-sig:
		}
	}
}

func (in *installer) run(keys chan string, sig chan os.Signal) screenFn {
	in.steps = []runStep{
		// by the time each takes, measured on a clean install in a VM
		{"disk", "Prepare the disk", 0.02, ""},
		{"packages", "Install the system", 0.80, ""},
		{"account", "Make your account", 0.01, ""},
		{"files", "Bring back your files", 0.18, ""},
		{"desktop", "Set up the desktop", 0.07, ""},
		{"boot", "Set up the boot", 0.06, ""},
		{"verify", "Check the new system", 0.02, ""},
	}
	if in.backup == "" {
		in.steps = append(in.steps[:3], in.steps[4:]...)
	}
	in.current, in.started = -1, time.Now()
	d := in.disks[in.pick]
	cmd := exec.Command("bash", filepath.Join(in.kit, "repo/install/install.sh"))
	cmd.Env = append(os.Environ(), "BRB_DISK="+d.Path, "BRB_ERASE="+d.Path, "BRB_BACKUP="+in.backup, "BRB_CHECKED=1")
	cmd.Stdin = strings.NewReader(in.pass[0] + "\n")
	in.pass = [2]string{}
	out, w := io.Pipe()
	cmd.Stdout, cmd.Stderr = w, w
	if err := cmd.Start(); err != nil {
		in.failed = err.Error()
		return in.finish
	}
	go func() {
		err := cmd.Wait()
		in.mu.Lock()
		in.exitOK = err == nil
		if err != nil && in.failed == "" {
			in.failed = "The installer stopped: " + err.Error() + ". The log is /tmp/brb-install.log."
		}
		in.mu.Unlock()
		w.Close()
	}()
	ended := make(chan struct{})
	go func() {
		s := bufio.NewScanner(out)
		s.Buffer(make([]byte, 64*1024), 1024*1024)
		for s.Scan() {
			in.event(s.Text())
		}
		close(ended)
	}()
	tick := time.NewTicker(150 * time.Millisecond)
	defer tick.Stop()
	for {
		in.mu.Lock()
		var b strings.Builder
		in.header(&b, 5, "Install")
		line(&b, bold+"Installing brb on "+d.Path+reset+dim+"   "+elapsed(time.Since(in.started))+reset)
		line(&b, "")
		for i, s := range in.steps {
			switch s.state {
			case "ok":
				line(&b, " "+green+"√"+reset+"  "+s.text)
			case "now":
				extra := ""
				if s.id == "packages" && in.packages[1] > 0 {
					if !in.building.IsZero() && time.Since(in.building) > 3*time.Second {
						extra = dim + "   building the video driver for this kernel, a few minutes" + reset
					} else if in.packages[0] == 0 {
						extra = dim + fmt.Sprintf("   unpacking %d of %d", in.unpacked, in.packages[1]) + reset
					} else {
						extra = dim + fmt.Sprintf("   setting up %d of %d", in.packages[0], in.packages[1]) + reset
					}
				}
				line(&b, " "+accent+spinner(in.frame)+reset+"  "+bold+s.text+reset+extra)
			default:
				_ = i
				line(&b, " "+dim+"·  "+s.text+reset)
			}
		}
		line(&b, "")
		line(&b, " "+bar(in.progress(), 52)+fmt.Sprintf("  %3.0f %%", in.progress()*100))
		if in.written > 0 {
			line(&b, dim+" "+human(in.written)+" written"+reset)
		}
		line(&b, "")
		for _, l := range in.tail {
			line(&b, dim+" "+trim(l, 74)+reset)
		}
		in.footer(&b, "this takes a while; the computer must stay on")
		in.mu.Unlock()
		draw(b.String())
		select {
		case <-ended:
			return in.finish
		case <-tick.C:
			in.frame++
		case <-keys:
		case <-sig:
		}
	}
}

func (in *installer) finish(keys chan string, sig chan os.Signal) screenFn {
	in.mu.Lock()
	// it worked when the script said so and ended well; an @fail from it then would be a bug of its own, not a stop
	ok := in.done && in.exitOK
	if ok {
		in.failed = ""
	} else if in.failed == "" {
		in.failed = "The installer ended without finishing. The log is /tmp/brb-install.log."
	}
	in.mu.Unlock()
	for {
		var b strings.Builder
		in.header(&b, 5, "Install")
		if ok {
			line(&b, green+bold+"brb is installed."+reset+dim+"   "+elapsed(time.Since(in.started))+reset)
		} else {
			line(&b, red+bold+"The install did not finish."+reset)
		}
		line(&b, "")
		if in.failed != "" && len(in.results) == 0 {
			// where it stopped
			for _, st := range in.steps {
				switch st.state {
				case "ok":
					line(&b, " "+green+"√"+reset+"  "+st.text)
				case "now":
					line(&b, " "+red+"x  "+st.text+reset)
				default:
					line(&b, " "+dim+"·  "+st.text+reset)
				}
			}
		}
		for _, r := range in.results {
			line(&b, " "+r)
		}
		if in.failed != "" {
			line(&b, "")
			for _, l := range wrap(in.failed, 74) {
				line(&b, red+l+reset)
			}
			line(&b, "")
			for _, l := range in.tail {
				line(&b, dim+" "+trim(l, 74)+reset)
			}
			in.footer(&b, "enter or esc: to the console")
		} else {
			line(&b, "")
			line(&b, "Take out the USB stick, then restart. You will land on the new desktop.")
			in.footer(&b, "enter restart now", "esc to the console")
		}
		draw(b.String())
		select {
		case k := <-keys:
			if k == "enter" && ok && os.Getenv("BRB_INSTALL_TRY") != "1" {
				exec.Command("sync").Run()
				exec.Command("reboot").Run()
				return nil
			}
			if k == "enter" || k == "esc" {
				return nil
			}
		case <-sig:
		}
	}
}

// ---------------------------------------------------------------- what the work says

func (in *installer) event(l string) {
	in.mu.Lock()
	defer in.mu.Unlock()
	if !strings.HasPrefix(l, "@") {
		if l = strings.TrimSpace(l); l != "" {
			in.tail = append(in.tail, l)
			if len(in.tail) > 4 {
				in.tail = in.tail[len(in.tail)-4:]
			}
		}
		return
	}
	word, rest, _ := strings.Cut(l[1:], " ")
	switch word {
	case "step":
		id, _, _ := strings.Cut(rest, " ")
		for i := range in.steps {
			if in.steps[i].id == id {
				for j := 0; j < i; j++ {
					in.steps[j].state = "ok"
				}
				in.steps[i].state = "now"
				in.current = i
			}
		}
	case "packages":
		in.packages[1], _ = strconv.Atoi(rest)
	case "heavy":
		in.heavy, _ = strconv.Atoi(strings.TrimSpace(rest))
	case "building": // 1 while dkms runs, 0 when it does not
		switch on := strings.TrimSpace(rest) == "1"; {
		case on && in.building.IsZero():
			in.building = time.Now()
		case !on && !in.building.IsZero():
			in.built++
			in.building = time.Time{}
		}
	case "unpacked":
		in.unpacked++
		in.tail = append(in.tail[max(0, len(in.tail)-3):], rest)
	case "package":
		in.packages[0]++
		in.tail = append(in.tail[max(0, len(in.tail)-3):], rest)
	case "written":
		// what the new system takes on its disk; xbps clears its own files on the way, so this would fall back
		// now and then, and a count of what is written never goes down
		n, _ := strconv.ParseInt(strings.TrimSpace(rest), 10, 64)
		in.written = max(in.written, n)
	case "check":
		state, text, _ := strings.Cut(rest, " ")
		if state == "ok" {
			in.results = append(in.results, green+"√"+reset+"  "+text)
		} else {
			in.results = append(in.results, red+"x  "+text+reset)
		}
	case "fail":
		if in.failed == "" { // the first says what went wrong; any after it only follow from it
			in.failed = rest
		}
	case "done":
		in.done = true
		for i := range in.steps {
			in.steps[i].state = "ok"
		}
	}
}

func (in *installer) progress() float64 {
	p, total := 0.0, 0.0
	for _, s := range in.steps {
		total += s.weight
		switch s.state {
		case "ok":
			p += s.weight
		case "now":
			if s.id == "packages" && in.packages[1] > 0 {
				p += s.weight * in.packagesDone()
			}
		}
	}
	return min(1, p/total)
}

// packagesDone is how far the packages are, by time rather than by count: on a
// clean install unpacking takes about four tenths, setting up the rest, and a
// driver built for the kernel alone as much as the other set-ups together.
// While one builds, the bar creeps on by the clock instead of standing still.
func (in *installer) packagesDone() float64 {
	n := float64(in.packages[1])
	unpack, setup := 0.40*float64(in.unpacked)/n, float64(in.packages[0])/n
	if in.heavy == 0 {
		return min(1, unpack+0.60*setup)
	}
	build := float64(in.built) / float64(in.heavy)
	if !in.building.IsZero() {
		build += min(0.9, time.Since(in.building).Seconds()/240) / float64(in.heavy)
	}
	// the kernel's own hooks may run dkms again, on top of the packages counted
	return min(1, unpack+0.30*setup+0.30*min(1, build))
}

// ---------------------------------------------------------------- checks before anything

func (in *installer) runChecks() {
	add := func(name string) int {
		in.mu.Lock()
		defer in.mu.Unlock()
		in.checks = append(in.checks, check{name: name})
		return len(in.checks) - 1
	}
	set := func(i int, state, detail string) {
		in.mu.Lock()
		defer in.mu.Unlock()
		in.checks[i].state, in.checks[i].detail = state, detail
	}
	// a failed row says what is wrong in a few words; the line under the rows says what to do
	bad := func(i int, what, todo string) {
		set(i, "bad", what)
		in.mu.Lock()
		defer in.mu.Unlock()
		if in.checkErr == "" {
			in.checkErr = todo
		}
	}
	// every row from the start, so you see what is coming; a row waits with "waiting" until its turn
	i := add("Computer")
	ki := add("Kit")
	bi := -1
	if in.backup != "" {
		bi = add("Backup")
		set(bi, "", "waiting")
	}
	set(ki, "", "waiting")
	switch {
	case os.Getenv("BRB_INSTALL_TRY") == "1":
		// to look at the screens anywhere; install.sh checks the computer again before it touches a disk
		set(i, "ok", "not checked: trying the screens out")
	case !fileExists("/sys/firmware/efi/efivars"):
		bad(i, "not started in UEFI mode", "Turn on UEFI boot in the firmware settings and start from the stick again.")
	case !liveSystem():
		bad(i, "this is not the live system", "Start the computer from the Void USB stick and run the installer there.")
	case os.Getuid() != 0:
		bad(i, "not root", "The installer needs root: log in as root on the live system (password voidlinux).")
	default:
		set(i, "ok", "UEFI, the live system, root")
	}
	i = ki
	if err := in.verify(i, in.kit, filepath.Join(in.kit, "sums")); err != nil {
		bad(i, "damaged: "+err.Error(), "The kit is damaged. Build it again with install/kit.sh and copy it over.")
	} else {
		set(i, "ok", in.kit)
	}
	if bi >= 0 {
		i = bi
		data := filepath.Join(in.backup, "data")
		if err := in.verify(i, data, filepath.Join(data, "sums")); err != nil {
			bad(i, "damaged: "+err.Error(), "The backup is damaged, so nothing was touched. Make it again with install/backup.sh.")
		} else {
			info := in.backupInfo
			set(i, "ok", fmt.Sprintf("%s, of %s on %s, %s files", in.backup, info["user"], strings.ReplaceAll(info["date"], "_", " "), info["files"]))
		}
	}
	in.mu.Lock()
	in.checked = true
	in.mu.Unlock()
}

// verify reads every file in sums and compares, keeping the check's progress up to date
func (in *installer) verify(i int, dir, sums string) error {
	f, err := os.Open(sums)
	if err != nil {
		return errors.New("no sums")
	}
	defer f.Close()
	type entry struct{ sum, path string }
	var list []entry
	var total int64
	s := bufio.NewScanner(f)
	for s.Scan() {
		sum, path, ok := strings.Cut(s.Text(), "  ")
		if !ok {
			continue
		}
		list = append(list, entry{sum, filepath.Join(dir, path)})
		if st, err := os.Stat(filepath.Join(dir, path)); err == nil {
			total += st.Size()
		}
	}
	in.mu.Lock()
	in.checks[i].total = max(total, 1)
	in.mu.Unlock()
	buf := make([]byte, 4<<20)
	for _, e := range list {
		g, err := os.Open(e.path)
		if err != nil {
			return fmt.Errorf("%s is missing", filepath.Base(e.path))
		}
		h := sha256.New()
		for {
			n, err := g.Read(buf)
			h.Write(buf[:n])
			in.mu.Lock()
			in.checks[i].done += int64(n)
			in.mu.Unlock()
			if err == io.EOF {
				break
			}
			if err != nil {
				g.Close()
				return err
			}
		}
		g.Close()
		if hex.EncodeToString(h.Sum(nil)) != e.sum {
			return fmt.Errorf("%s does not match", filepath.Base(e.path))
		}
	}
	return nil
}

func liveSystem() bool {
	out, _ := exec.Command("findmnt", "-no", "FSTYPE", "/").Output()
	switch strings.TrimSpace(string(out)) {
	case "overlay", "tmpfs", "squashfs":
		return true
	}
	return false
}

// listDisks: every disk with why it cannot be picked, if it cannot. Partitions are tied to their disk by PKNAME:
// lsblk nests them only when NAME is among the columns, so the code accepts both shapes.
func listDisks() []disk {
	out, err := exec.Command("lsblk", "-J", "-b", "-o", "NAME,PATH,PKNAME,SIZE,MODEL,TRAN,TYPE,RO,FSTYPE,LABEL,MOUNTPOINTS", "-e", "7,11,252,254").Output()
	if err != nil {
		return nil
	}
	type node struct {
		Name, Path, Pkname, Model, Tran, Type, Fstype, Label string
		Size                                                 int64
		Ro                                                   bool
		Mountpoints                                          []*string
		Children                                             []node
	}
	var tree struct{ Blockdevices []node }
	if json.Unmarshal(out, &tree) != nil {
		return nil
	}
	var all []node
	var walk func([]node, string)
	walk = func(ns []node, parent string) {
		for _, n := range ns {
			if n.Pkname == "" {
				n.Pkname = parent
			}
			all = append(all, n)
			walk(n.Children, n.Name)
		}
	}
	walk(tree.Blockdevices, "")
	swaps, _ := os.ReadFile("/proc/swaps")
	used := func(n node) bool {
		for _, m := range n.Mountpoints {
			if m != nil && *m != "" {
				return true
			}
		}
		return strings.Contains(string(swaps), n.Path+" ")
	}
	// the disk a node lies on, through partitions and anything stacked on them
	parent := map[string]string{}
	for _, n := range all {
		parent[n.Name] = n.Pkname
	}
	top := func(name string) string {
		for i := 0; i < 16 && parent[name] != ""; i++ {
			name = parent[name]
		}
		return name
	}
	live := liveDisks()
	var disks []disk
	for _, n := range all {
		if n.Type != "disk" || n.Pkname != "" {
			continue
		}
		d := disk{Path: n.Path, Model: strings.TrimSpace(n.Model), Tran: n.Tran, Size: n.Size}
		busy := used(n)
		for _, c := range all {
			if c.Name == n.Name || top(c.Name) != n.Name {
				continue
			}
			busy = busy || used(c)
			if c.Pkname == n.Name {
				d.Parts = append(d.Parts, strings.TrimSpace(fmt.Sprintf("%-16s %9s  %-6s %s", c.Name, human(c.Size), c.Fstype, c.Label)))
			}
		}
		switch {
		case live[n.Name]:
			d.Busy = "the stick this runs from"
		case n.Ro:
			d.Busy = "read-only"
		case busy:
			d.Busy = "mounted"
		case n.Size < 64e9:
			d.Busy = "under 64 GB"
		}
		disks = append(disks, d)
	}
	return disks
}

// liveDisks: the disks under the live system's medium. Started from Ventoy, the image is a device-mapper
// device over the stick, so the stick itself has nothing mounted and would look free.
func liveDisks() map[string]bool {
	out := map[string]bool{}
	info, err := os.ReadFile("/proc/self/mountinfo")
	if err != nil {
		return out
	}
	var src string
	for _, l := range strings.Split(string(info), "\n") {
		f := strings.Fields(l)
		if len(f) < 10 || f[4] != "/run/initramfs/live" {
			continue
		}
		for i := 6; i < len(f)-2; i++ {
			if f[i] == "-" {
				src = f[i+2]
			}
		}
	}
	if src == "" {
		return out
	}
	if r, err := filepath.EvalSymlinks(src); err == nil {
		src = r
	}
	var walk func(name string, depth int)
	walk = func(name string, depth int) {
		if depth > 8 {
			return
		}
		slaves, _ := os.ReadDir("/sys/class/block/" + name + "/slaves")
		if len(slaves) > 0 {
			for _, sl := range slaves {
				walk(sl.Name(), depth+1)
			}
			return
		}
		// a partition: its disk is the folder it sits in
		if p, err := filepath.EvalSymlinks("/sys/class/block/" + name); err == nil && fileExists(filepath.Join(p, "partition")) {
			name = filepath.Base(filepath.Dir(p))
		}
		out[name] = true
	}
	walk(filepath.Base(src), 0)
	return out
}

// ---------------------------------------------------------------- drawing

// margin puts the 80 columns in the middle of a wide screen
var margin = "  "

func (in *installer) header(b *strings.Builder, n int, name string) {
	cols, rows := termSize()
	width := min(cols-4, 80)
	margin = strings.Repeat(" ", max(2, (cols-width)/2))
	// over the last frame instead of clearing it: a cleared console flickers
	b.WriteString("\033[H" + strings.Repeat("\033[K\n", max(1, (rows-30)/3)))
	left := bold + "brb" + reset + dim + "  installer" + reset
	right := fmt.Sprintf("%s%d of 5  %s%s", dim, n, name, reset)
	pad := width - 14 - len(fmt.Sprintf("%d of 5  %s", n, name))
	b.WriteString(margin + left + strings.Repeat(" ", max(1, pad)) + right + "\033[K\n")
	b.WriteString(margin + dim + strings.Repeat("─", width) + reset + "\033[K\n\033[K\n")
}

func (in *installer) footer(b *strings.Builder, keys ...string) {
	_, rows := termSize()
	b.WriteString("\033[J") // what the last frame had below this one
	b.WriteString(fmt.Sprintf("\033[%d;1H", rows-max(1, (rows-30)/3)))
	b.WriteString(margin + dim + strings.Join(keys, "    ") + reset)
}

func line(b *strings.Builder, s string) { b.WriteString(margin + s + "\033[K\n") }

func draw(s string) { os.Stdout.WriteString(s) }

// the Linux console font has only the cp437 characters, so every glyph here comes from that set
func spinner(frame int) string { return []string{"·", "∙", "•", "∙"}[frame%4] }

func bar(f float64, width int) string {
	f = max(0, min(1, f))
	full := int(f * float64(width))
	return accent + strings.Repeat("█", full) + reset + dim + strings.Repeat("░", width-full) + reset
}

func human(n int64) string {
	switch {
	case n >= 1e12:
		return fmt.Sprintf("%.1f TB", float64(n)/1e12)
	case n >= 1e9:
		return fmt.Sprintf("%.1f GB", float64(n)/1e9)
	case n >= 1e6:
		return fmt.Sprintf("%.0f MB", float64(n)/1e6)
	}
	return fmt.Sprintf("%d kB", n/1000)
}

func elapsed(d time.Duration) string {
	return fmt.Sprintf("%d:%02d", int(d.Minutes()), int(d.Seconds())%60)
}

func trim(s string, n int) string {
	if utf8.RuneCountInString(s) <= n {
		return s
	}
	r := []rune(s)
	return string(r[:n-1]) + "~"
}

func wrap(s string, n int) []string {
	var out []string
	cur := ""
	for _, w := range strings.Fields(s) {
		if cur != "" && len(cur)+1+len(w) > n {
			out = append(out, cur)
			cur = ""
		}
		if cur != "" {
			cur += " "
		}
		cur += w
	}
	return append(out, cur)
}

// a disk that does not say what it is (virtual ones) is still a disk
func (d disk) name() string {
	if d.Model == "" {
		return "Unnamed disk"
	}
	return d.Model
}

func orDash(s string) string {
	if s == "" {
		return "-"
	}
	return s
}

func dropLast(s string) string {
	if s == "" {
		return s
	}
	_, n := utf8.DecodeLastRuneInString(s)
	return s[:len(s)-n]
}

func fileExists(p string) bool { _, err := os.Stat(p); return err == nil }

func readKV(p string) map[string]string {
	m := map[string]string{}
	b, _ := os.ReadFile(p)
	for _, l := range strings.Split(string(b), "\n") {
		if k, v, ok := strings.Cut(l, "="); ok {
			m[k] = v
		}
	}
	return m
}

func hostUser(p string) string {
	b, _ := os.ReadFile(p)
	for _, l := range strings.Split(string(b), "\n") {
		if k, v, ok := strings.Cut(l, "="); ok && strings.TrimSpace(k) == "user" {
			v, _, _ = strings.Cut(v, "#")
			return strings.Trim(strings.TrimSpace(v), `"`)
		}
	}
	return "you"
}

// ---------------------------------------------------------------- the terminal

type terminal struct{ old syscall.Termios }

func rawTerminal() (*terminal, error) {
	t := &terminal{}
	if err := ioctl(0, syscall.TCGETS, unsafe.Pointer(&t.old)); err != nil {
		return nil, errors.New("the installer needs a terminal")
	}
	raw := t.old
	raw.Lflag &^= syscall.ECHO | syscall.ICANON | syscall.ISIG | syscall.IEXTEN
	raw.Iflag &^= syscall.IXON | syscall.ICRNL | syscall.BRKINT | syscall.INPCK | syscall.ISTRIP
	raw.Cc[syscall.VMIN], raw.Cc[syscall.VTIME] = 1, 0
	if err := ioctl(0, syscall.TCSETS, unsafe.Pointer(&raw)); err != nil {
		return nil, err
	}
	return t, nil
}

func (t *terminal) restore() { ioctl(0, syscall.TCSETS, unsafe.Pointer(&t.old)) }

func termSize() (int, int) {
	var ws struct{ rows, cols, x, y uint16 }
	if ioctl(1, syscall.TIOCGWINSZ, unsafe.Pointer(&ws)) != nil || ws.cols == 0 {
		return 80, 24
	}
	return int(ws.cols), int(ws.rows)
}

func ioctl(fd int, req uint, arg unsafe.Pointer) error {
	if _, _, e := syscall.Syscall(syscall.SYS_IOCTL, uintptr(fd), uintptr(req), uintptr(arg)); e != 0 {
		return e
	}
	return nil
}

// readKeys turns bytes into key names: "up", "enter", "esc", or the character typed
func readKeys(keys chan string) {
	r := bufio.NewReader(os.Stdin)
	for {
		c, _, err := r.ReadRune()
		if err != nil {
			close(keys)
			return
		}
		switch c {
		case '\r', '\n':
			keys <- "enter"
		case 127, 8:
			keys <- "backspace"
		case '\t':
			keys <- "tab"
		case 3:
			keys <- "esc"
		case 27:
			if r.Buffered() == 0 {
				keys <- "esc"
				continue
			}
			b1, _ := r.ReadByte()
			if b1 != '[' && b1 != 'O' {
				keys <- "esc"
				continue
			}
			b2, _ := r.ReadByte()
			switch b2 {
			case 'A':
				keys <- "up"
			case 'B':
				keys <- "down"
			}
		default:
			keys <- string(c)
		}
	}
}

// console makes the bare Linux console look like brb for the installer: the
// palette of the installed system, and Terminus big enough for the screen
// (the live system starts with an 8x16 font, tiny at 1080p). What it returns
// puts the colours back.
func console(kit string) func() {
	if os.Getenv("TERM") != "linux" {
		return func() {}
	}
	if cols, _ := termSize(); cols >= 150 {
		font := "ter-v32n.psf.gz"
		if cols < 200 {
			font = "ter-v24n.psf.gz"
		}
		if f := filepath.Join(kit, "tools", font); fileExists(f) {
			cmd := exec.Command("setfont", f)
			cmd.Stdin, cmd.Stdout = os.Stdin, os.Stdout
			cmd.Run()
		}
	}
	p, err := palette(filepath.Join(kit, "repo"), os.Getenv("HOME"))
	if err != nil {
		return func() {}
	}
	var b strings.Builder
	for i, n := range strings.Fields("base red green yellow slate accent cyan text outline red_hi green_hi yellow_hi accent accent_hi cyan_hi strong") {
		fmt.Fprintf(&b, "\033]P%X%s", i, strings.TrimPrefix(p[n], "#"))
	}
	os.Stdout.WriteString(b.String() + "\033[2J")
	return func() { os.Stdout.WriteString("\033]R") }
}
