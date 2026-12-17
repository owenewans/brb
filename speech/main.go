// dictate turns speech into text for the desktop shell, on this machine only.
//
//	dictate             listens to commands on stdin, answers with json lines
//	dictate FILE...     prints the text of sound files (needs ffmpeg)
//
// Commands: start, stop, cancel. Answers: {"level":0.4} while listening,
// {"text":"..."} after stop, {"error":"..."} when something broke.
package main

import (
	"bufio"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const (
	rate    = 16000
	maxTalk = 10 * time.Minute
	idle    = 10 * time.Minute // then the model leaves memory
)

func main() {
	m := newModel(modelDir())
	if len(os.Args) > 1 {
		for _, path := range os.Args[1:] {
			out, err := exec.Command("ffmpeg", "-nostdin", "-loglevel", "error", "-i", path, "-f", "s16le", "-ac", "1", "-ar", "16000", "-").Output()
			if err != nil {
				fail(err)
			}
			text, err := m.long(samples(out))
			if err != nil {
				fail(err)
			}
			fmt.Println(text)
		}
		return
	}
	serve(m, os.Stdin, os.Stdout)
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, "dictate:", err)
	os.Exit(1)
}

func modelDir() string {
	if d := os.Getenv("DICTATE_MODEL"); d != "" {
		return d
	}
	// one the person put in their home wins over the one the installer laid down
	home, _ := os.UserHomeDir()
	if d := filepath.Join(home, ".local/share/brb/speech"); fileExists(filepath.Join(d, "encoder.onnx")) {
		return d
	}
	return "/usr/share/brb/speech"
}

func fileExists(p string) bool { _, err := os.Stat(p); return err == nil }

func serve(m *model, in io.Reader, out io.Writer) {
	var mu sync.Mutex
	enc := json.NewEncoder(out)
	say := func(key string, v any) {
		mu.Lock()
		defer mu.Unlock()
		enc.Encode(map[string]any{key: v})
	}
	lines := make(chan string)
	go func() {
		sc := bufio.NewScanner(in)
		for sc.Scan() {
			lines <- strings.TrimSpace(sc.Text())
		}
		close(lines)
	}()

	var rec *recording
	for {
		var late <-chan time.Time
		if rec != nil {
			late = time.After(time.Until(rec.began.Add(maxTalk)))
		} else {
			late = time.After(idle)
		}
		cmd, ok := "", true
		select {
		case cmd, ok = <-lines:
		case <-late:
			if rec == nil {
				return
			}
			cmd = "stop"
		}
		if !ok {
			if rec != nil {
				rec.end()
			}
			return
		}
		switch cmd {
		case "start":
			if rec != nil {
				continue
			}
			go m.load() // the model gets ready while the person talks
			r, err := record(m, func(v float64) { say("level", v) })
			if err != nil {
				say("error", "No microphone: "+err.Error())
				continue
			}
			rec = r
		case "cancel":
			if rec != nil {
				rec.end()
				rec = nil
			}
		case "stop":
			if rec == nil {
				continue
			}
			text, err := rec.finish()
			rec = nil
			if err != nil {
				say("error", err.Error())
			} else {
				say("text", text)
			}
		}
	}
}

// recording keeps the microphone open. Long speech is cut at pauses and read
// as it goes, so the wait at the end stays short.
type recording struct {
	m     *model
	cmd   *exec.Cmd
	began time.Time
	read  chan error
	pcm   []float32
	parts []chan part
}

type part struct {
	text string
	err  error
}

func record(m *model, level func(float64)) (*recording, error) {
	r := &recording{m: m, began: time.Now(), read: make(chan error, 1)}
	r.cmd = exec.Command("parec", "--raw", "--format=s16le", "--rate=16000", "--channels=1", "--latency-msec=40", "--client-name=dictation")
	out, err := r.cmd.StdoutPipe()
	if err != nil {
		return nil, err
	}
	if err := r.cmd.Start(); err != nil {
		return nil, err
	}
	go func() {
		buf := make([]byte, rate/20*2) // 50 ms
		for {
			n, err := io.ReadFull(out, buf)
			s := samples(buf[:n&^1])
			r.pcm = append(r.pcm, s...)
			if err != nil {
				if err == io.EOF || err == io.ErrUnexpectedEOF {
					err = nil
				}
				r.read <- err
				return
			}
			level(loudness(s))
			if len(r.pcm) >= 20*rate && (loudness(r.pcm[len(r.pcm)-rate/3:]) < .06 || len(r.pcm) >= 28*rate) {
				r.cut()
			}
		}
	}()
	return r, nil
}

func (r *recording) cut() {
	pcm, done := r.pcm, make(chan part, 1)
	r.pcm = nil
	r.parts = append(r.parts, done)
	go func() {
		text, err := r.m.short(pcm)
		done <- part{text, err}
	}()
}

func (r *recording) end() error {
	r.cmd.Process.Signal(os.Interrupt)
	var err error
	select {
	case err = <-r.read:
	case <-time.After(time.Second):
		r.cmd.Process.Kill()
		err = <-r.read
	}
	r.cmd.Wait()
	return err
}

func (r *recording) finish() (string, error) {
	if err := r.end(); err != nil {
		return "", err
	}
	if len(r.parts) == 0 && len(r.pcm) < rate/4 {
		if len(r.pcm) == 0 {
			return "", fmt.Errorf("The microphone gave no sound")
		}
		return "", nil
	}
	r.cut()
	var all []string
	for _, c := range r.parts {
		p := <-c
		if p.err != nil {
			return "", p.err
		}
		if p.text != "" {
			all = append(all, p.text)
		}
	}
	return strings.Join(all, " "), nil
}

func samples(b []byte) []float32 {
	s := make([]float32, len(b)/2)
	for i := range s {
		s[i] = float32(int16(binary.LittleEndian.Uint16(b[2*i:]))) / 32768
	}
	return s
}

// loudness is 0 for silence and 1 for a voice close to the microphone.
func loudness(s []float32) float64 {
	if len(s) == 0 {
		return 0
	}
	var sum float64
	for _, v := range s {
		sum += float64(v) * float64(v)
	}
	db := 10 * math.Log10(sum/float64(len(s))+1e-12)
	return math.Round(min(1, max(0, (db+55)/40))*100) / 100
}
