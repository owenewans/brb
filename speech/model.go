package main

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"

	ort "github.com/yalue/onnxruntime_go"
)

// GigaAM v2 multilingual: an encoder and a transducer loop, both onnx.
type model struct {
	dir     string
	once    sync.Once
	err     error
	run     sync.Mutex
	vocab   []string
	encoder *ort.DynamicAdvancedSession
	advance *ort.DynamicAdvancedSession
}

func newModel(dir string) *model { return &model{dir: dir} }

func (m *model) load() error {
	m.once.Do(func() { m.err = m.open() })
	return m.err
}

func (m *model) open() error {
	b, err := os.ReadFile(filepath.Join(m.dir, "vocab.json"))
	if err != nil {
		return fmt.Errorf("The speech model is not installed in %s", m.dir)
	}
	if err := json.Unmarshal(b, &m.vocab); err != nil {
		return err
	}
	lib := os.Getenv("DICTATE_ORT")
	if lib == "" {
		lib = "/usr/lib/brb/libonnxruntime.so"
	}
	ort.SetSharedLibraryPath(lib)
	if err := ort.InitializeEnvironment(ort.WithLogLevelError()); err != nil {
		return err
	}
	o, err := ort.NewSessionOptions()
	if err != nil {
		return err
	}
	defer o.Destroy()
	o.SetIntraOpNumThreads(min(12, max(2, runtime.NumCPU()/2)))
	m.encoder, err = ort.NewDynamicAdvancedSession(filepath.Join(m.dir, "encoder.onnx"),
		[]string{"audio_signal", "length", "language_vector"}, []string{"encoded_len", "head_outputs"}, o)
	if err != nil {
		return err
	}
	m.advance, err = ort.NewDynamicAdvancedSession(filepath.Join(m.dir, "advance.onnx"),
		[]string{"projected", "lengths"}, []string{"tokens"}, o)
	return err
}

// long reads a whole file, cut at its quietest places.
func (m *model) long(pcm []float32) (string, error) {
	var all []string
	for len(pcm) > 0 {
		n := len(pcm)
		if n > 28*rate {
			n = quietest(pcm[:28*rate], 15*rate)
		}
		text, err := m.short(pcm[:n])
		if err != nil {
			return "", err
		}
		if text != "" {
			all = append(all, text)
		}
		pcm = pcm[n:]
	}
	return strings.Join(all, " "), nil
}

func quietest(pcm []float32, from int) int {
	const w = rate / 4
	best, at := math.Inf(1), len(pcm)
	for i := from; i+w <= len(pcm); i += w / 4 {
		var sum float64
		for _, v := range pcm[i : i+w] {
			sum += float64(v) * float64(v)
		}
		if sum < best {
			best, at = sum, i+w/2
		}
	}
	return at
}

// short reads up to half a minute.
func (m *model) short(pcm []float32) (string, error) {
	if err := m.load(); err != nil {
		return "", err
	}
	mel, frames := features(pcm)
	if frames < 10 {
		return "", nil
	}
	m.run.Lock()
	defer m.run.Unlock()

	x, err := ort.NewTensor(ort.NewShape(1, bands, int64(frames)), mel)
	if err != nil {
		return "", err
	}
	defer x.Destroy()
	n, err := ort.NewTensor(ort.NewShape(1), []int64{int64(frames)})
	if err != nil {
		return "", err
	}
	defer n.Destroy()
	tag := make([]float32, 32)
	tag[0] = 1 // the language is found by ear
	lang, err := ort.NewTensor(ort.NewShape(1, 32), tag)
	if err != nil {
		return "", err
	}
	defer lang.Destroy()

	enc := []ort.Value{nil, nil}
	if err := m.encoder.Run([]ort.Value{x, n, lang}, enc); err != nil {
		return "", err
	}
	defer enc[0].Destroy()
	defer enc[1].Destroy()
	dec := []ort.Value{nil}
	if err := m.advance.Run([]ort.Value{enc[1], enc[0]}, dec); err != nil {
		return "", err
	}
	defer dec[0].Destroy()
	tokens, ok := dec[0].(*ort.Tensor[int64])
	if !ok {
		return "", fmt.Errorf("The speech model answered with %T", dec[0])
	}
	// [steps, heads, 1]: the first head writes with punctuation
	heads := int(tokens.GetShape()[1])
	var ids []int64
	for i, id := range tokens.GetData() {
		if i%heads == 0 && id >= 0 {
			ids = append(ids, id)
		}
	}
	return m.spell(ids), nil
}

func (m *model) spell(ids []int64) string {
	var b strings.Builder
	for _, id := range ids {
		if int(id) >= len(m.vocab) {
			continue
		}
		p := m.vocab[id]
		if len(p) == 6 && strings.HasPrefix(p, "<0x") {
			if c, err := strconv.ParseUint(p[3:5], 16, 8); err == nil {
				b.WriteByte(byte(c))
				continue
			}
		}
		if p == "<unk>" {
			continue
		}
		b.WriteString(strings.ReplaceAll(p, "▁", " "))
	}
	return strings.TrimSpace(b.String())
}

const (
	bands  = 64
	window = 320
	hop    = 160
	bins   = window/2 + 1
)

type table struct {
	cos, sin [bins][window]float32
	mel      [bands][bins]float32
}

var tables = sync.OnceValue(func() *table {
	t := new(table)
	for k := range bins {
		for i := range window {
			s, c := math.Sincos(2 * math.Pi * float64(k*i%window) / window)
			hann := .5 - .5*math.Cos(2*math.Pi*float64(i)/window)
			t.cos[k][i], t.sin[k][i] = float32(c*hann), float32(s*hann)
		}
	}
	toMel := func(f float64) float64 { return 2595 * math.Log10(1+f/700) }
	var at [bands + 2]float64
	for i := range at {
		at[i] = 700 * (math.Pow(10, toMel(rate/2)*float64(i)/(bands+1)/2595) - 1)
	}
	for b := range bands {
		for k := range bins {
			f := float64(k) * rate / window
			t.mel[b][k] = float32(max(0, min((f-at[b])/(at[b+1]-at[b]), (at[b+2]-f)/(at[b+2]-at[b+1]))))
		}
	}
	return t
})

// features is the log mel spectrogram the model was taught on.
func features(pcm []float32) ([]float32, int) {
	if len(pcm) < window {
		return nil, 0
	}
	t := tables()
	frames := (len(pcm)-window)/hop + 1
	out := make([]float32, bands*frames)
	var wg sync.WaitGroup
	const step = 256
	for from := 0; from < frames; from += step {
		wg.Go(func() {
			var power [bins]float32
			for f := from; f < min(from+step, frames); f++ {
				s := pcm[f*hop : f*hop+window]
				for k := range bins {
					var re, im float32
					for i, v := range s {
						re += v * t.cos[k][i]
						im += v * t.sin[k][i]
					}
					power[k] = re*re + im*im
				}
				for b := range bands {
					var sum float32
					for k, w := range t.mel[b] {
						sum += w * power[k]
					}
					out[b*frames+f] = float32(math.Log(math.Min(1e9, math.Max(1e-9, float64(sum)))))
				}
			}
		})
	}
	wg.Wait()
	return out, frames
}
