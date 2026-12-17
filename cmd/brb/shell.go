package main

import (
	"bytes"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
)

// shell lays brb's part of the desktop over iNiR: the afk, VPN, microphone and dictation module, and two patches,
// one to iNiR itself and one to its Material family. Both are applied with git, once; a patch that no longer fits
// (iNiR updated under it) stops `brb apply` with the reason, instead of leaving half a shell.
func shell(root, home string, dry bool) (bool, error) {
	inir := filepath.Join(home, ".config/quickshell/inir")
	family := filepath.Join(home, ".local/share/inir/plugins/ii")
	if _, err := os.Stat(filepath.Join(inir, "shell.qml")); err != nil {
		fmt.Println("the shell is not installed yet, skipping its patches")
		return false, nil
	}
	changed := false
	for _, p := range []struct{ file, dir, strip string }{
		{"shell/inir.patch", inir, "1"},
		{"shell/ii.patch", family, "3"}, // the patch is made in inir-hub, where the family is families/ii
	} {
		patch := filepath.Join(root, p.file)
		git := func(args ...string) error {
			c := exec.Command("git", append([]string{"apply", "-p" + p.strip}, append(args, patch)...)...)
			c.Dir = p.dir
			var out bytes.Buffer
			c.Stderr = &out
			if err := c.Run(); err != nil {
				return errors.New(out.String())
			}
			return nil
		}
		if git("--reverse", "--check") == nil {
			continue // already in
		}
		if err := git("--check"); err != nil {
			return changed, fmt.Errorf("%s does not fit %s any more (did the shell update?):\n%s", p.file, p.dir, err)
		}
		changed = true
		if dry {
			fmt.Println("~", p.file)
			continue
		}
		if err := git(); err != nil {
			return changed, fmt.Errorf("%s: %w", p.file, err)
		}
		fmt.Println("applied", p.file)
	}
	mod := filepath.Join(inir, "modules/brb")
	same, err := sameTree(filepath.Join(root, "shell/brb"), mod)
	if err != nil {
		return changed, err
	}
	if !same {
		changed = true
		if dry {
			fmt.Println("~ shell/brb")
		} else if err := copyTree(filepath.Join(root, "shell/brb"), mod); err != nil {
			return changed, err
		}
	}
	return changed, nil
}

func sameTree(a, b string) (bool, error) {
	same := true
	n := 0
	err := filepath.WalkDir(a, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !same {
			return err
		}
		n++
		rel, _ := filepath.Rel(a, path)
		x, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		y, err := os.ReadFile(filepath.Join(b, rel))
		same = err == nil && bytes.Equal(x, y)
		return nil
	})
	if err != nil || !same {
		return same, err
	}
	m := 0
	filepath.WalkDir(b, func(path string, d fs.DirEntry, err error) error {
		if err == nil && !d.IsDir() {
			m++
		}
		return nil
	})
	return n == m, nil
}

// copyTree replaces dst with a copy of src, swapping it in whole.
func copyTree(src, dst string) error {
	tmp := dst + ".brb-new"
	os.RemoveAll(tmp)
	err := filepath.WalkDir(src, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(src, path)
		to := filepath.Join(tmp, rel)
		if d.IsDir() {
			return os.MkdirAll(to, 0o755)
		}
		b, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		return os.WriteFile(to, b, 0o644)
	})
	if err != nil {
		return err
	}
	old := dst + ".brb-old"
	os.RemoveAll(old)
	if err := os.Rename(dst, old); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if err := os.Rename(tmp, dst); err != nil {
		return err
	}
	return os.RemoveAll(old)
}
