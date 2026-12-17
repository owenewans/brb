// Command brb keeps the system the same: it writes the configs from this repo,
// builds the packages that Void lacks, and looks for things that broke quietly.
package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
)

const help = `brb apply [-n]       write the configs into ~ (-n: only show what would change)
brb system [-n]      the same for /etc, services and the boot loader
brb up               update Void and everything in pkgs/
brb pkg list         list the packages built here and any new releases
brb pkg build NAME…  build packages into the local repo
brb pkg add NAME…    build and install packages
brb doctor           look for things that broke quietly
brb icons tint HEX   recolour the icon theme to an accent (the shell runs this)
brb install KIT      install brb from a kit (on the live USB system)
`

func main() {
	if len(os.Args) < 2 {
		fmt.Print(help)
		return
	}
	// fish runs this around every command; it must not look for the repo
	if os.Args[1] == "prompt-spacing" {
		promptSpacing(os.Args[2:])
		return
	}
	// these work without the repo: the shell runs the first, the live system the second
	if os.Args[1] == "icons" || os.Args[1] == "install" {
		do := icons
		if os.Args[1] == "install" {
			do = install
		}
		if err := do(os.Args[2:]); err != nil {
			fmt.Fprintln(os.Stderr, "brb:", err)
			os.Exit(1)
		}
		return
	}
	root, err := findRoot()
	if err == nil {
		err = run(root, os.Args[1], os.Args[2:])
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "brb:", err)
		os.Exit(1)
	}
}

func run(root, cmd string, args []string) error {
	switch cmd {
	case "apply":
		dry := len(args) > 0 && args[0] == "-n"
		return apply(root, os.Getenv("HOME"), dry)
	case "system":
		return system(root, "/", len(args) > 0 && args[0] == "-n")
	case "up":
		return up(root)
	case "pkg":
		if len(args) == 0 {
			return errors.New("pkg list | build | add")
		}
		return pkg(root, args[0], args[1:])
	case "doctor":
		return doctor(root)
	}
	return fmt.Errorf("no such command: %q\n%s", cmd, help)
}

// findRoot finds the repo: $BRB_ROOT, then ~/.brb.
func findRoot() (string, error) {
	for _, dir := range []string{os.Getenv("BRB_ROOT"), filepath.Join(os.Getenv("HOME"), ".brb")} {
		if dir == "" {
			continue
		}
		if _, err := os.Stat(filepath.Join(dir, "system", "host.toml")); err == nil {
			return filepath.EvalSymlinks(dir)
		}
	}
	return "", errors.New("cannot find the repo: it must be in ~/.brb or in $BRB_ROOT")
}
