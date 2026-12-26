package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"math/cmplx"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

var inputs = []string{"-protocol_whitelist", "file", "-format_whitelist", "mov,matroska,webm,avi,hevc,mpeg,mpegts", "-max_pixels", "33554432"}
var formats = "mov mp4 m4v mkv avi webm hevc mts m2ts mpg mpeg"
var tools = map[string]string{"ffmpeg": "ffmpeg", "ffprobe": "ffprobe"}

func command(ctx context.Context, name string, args ...string) *exec.Cmd {
	c := exec.CommandContext(ctx, tools[name], args...)
	hideWindow(c)
	return c
}
func run(ctx context.Context, name string, args ...string) ([]byte, error) {
	c := command(ctx, name, args...)
	var stderr bytes.Buffer
	c.Stderr = &stderr
	out, err := c.Output()
	if err != nil {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, fmt.Errorf("%s: %v %s", name, err, strings.TrimSpace(stderr.String()[:min(stderr.Len(), 400)]))
	}
	return out, nil
}
func in(path string) []string { return append(append([]string{}, inputs...), "-i", path) }
func ff(ctx context.Context, args ...string) ([]byte, error) {
	return run(ctx, "ffmpeg", append([]string{"-nostdin", "-v", "error", "-y", "-max_alloc", "536870912"}, args...)...)
}
func number(n float64) string { return strconv.FormatFloat(n, 'f', 9, 64) }
func parse(s string) float64  { n, _ := strconv.ParseFloat(s, 64); return n }

type Media struct {
	ID       string  `json:"id"`
	Path     string  `json:"path"`
	Name     string  `json:"name"`
	Duration float64 `json:"duration"`
}
type Video struct {
	Media
	Width, Height, Frames  int
	FPS                    float64
	Rate, Audio            string
	AudioStart, VideoStart float64
}

func localFile(path string) error {
	if !filepath.IsAbs(path) || strings.HasPrefix(path, "\\") || strings.HasPrefix(path, "//") || strings.Contains(path[len(filepath.VolumeName(path)):], ":") {
		return errors.New("Choose a local file")
	}
	resolved, err := filepath.EvalSymlinks(path)
	if err != nil {
		return err
	}
	if strings.HasPrefix(resolved, "\\") || strings.HasPrefix(resolved, "//") {
		return errors.New("Choose a local file")
	}
	info, e := os.Lstat(path)
	if e != nil {
		return e
	}
	if !info.Mode().IsRegular() {
		return errors.New("Expected a regular file")
	}
	return nil
}
func validExt(path string) bool {
	ext := strings.ToLower(strings.TrimPrefix(filepath.Ext(path), "."))
	return ext != "" && strings.Contains(" "+formats+" ", " "+ext+" ")
}
func probe(ctx context.Context, path string) (Video, error) {
	v := Video{Media: Media{ID: uid(), Path: path, Name: filepath.Base(path)}}
	if !validExt(path) {
		return v, errors.New("Unsupported video format")
	}
	if err := localFile(path); err != nil {
		return v, err
	}
	data, err := run(ctx, "ffprobe", append([]string{"-v", "error", "-show_streams", "-show_format", "-of", "json"}, in(path)...)...)
	if err != nil {
		return v, err
	}
	var info struct {
		Streams []struct {
			Type          string `json:"codec_type"`
			Codec         string `json:"codec_name"`
			Rate          string `json:"avg_frame_rate"`
			Frames        string `json:"nb_frames"`
			Start         string `json:"start_time"`
			Width, Height int
			Duration      string
			Disposition   struct {
				Cover int `json:"attached_pic"`
			}
			Side []struct{ Rotation int } `json:"side_data_list"`
		}
		Format struct{ Duration string }
	}
	if err = json.Unmarshal(data, &info); err != nil {
		return v, err
	}
	for _, s := range info.Streams {
		if s.Type == "audio" && v.Audio == "" {
			v.Audio = s.Codec
			v.AudioStart = parse(s.Start)
		}
		if s.Type != "video" || s.Disposition.Cover != 0 || v.Width > 0 {
			continue
		}
		v.Width, v.Height = s.Width, s.Height
		if len(s.Side) > 0 && s.Side[0].Rotation%180 != 0 {
			v.Width, v.Height = v.Height, v.Width
		}
		v.VideoStart = parse(s.Start)
		v.Duration = parse(s.Duration)
		if v.Duration == 0 {
			v.Duration = parse(info.Format.Duration)
		}
		v.Frames, _ = strconv.Atoi(s.Frames)
		v.Rate = s.Rate
		parts := strings.Split(s.Rate, "/")
		if len(parts) == 2 {
			v.FPS = parse(parts[0]) / parse(parts[1])
		}
		if !(v.FPS >= 1 && v.FPS <= 120) {
			v.FPS = 30
			v.Rate = "30"
		}
	}
	if v.Width <= 0 || v.Height <= 0 || max(v.Width, v.Height) > 8192 || v.Width*v.Height > 33554432 || max(v.Width, v.Height) > 4*min(v.Width, v.Height) || !(v.Duration > 0 && v.Duration <= 1800) || !(math.Abs(v.VideoStart) <= 86400 && math.Abs(v.AudioStart) <= 86400) {
		return v, fmt.Errorf("Unsupported video, dimensions or duration: %s", v.Name)
	}
	return v, nil
}

type Moment struct {
	quality, motion, delta float64
	fingerprint            [108]byte
}

func difference(a, b byte) int { return max(int(a)-int(b), int(b)-int(a)) }
func measure(frame, previous []byte) Moment {
	var m Moment
	var brightness, edges, clipped, change, color int
	for i, v := range frame[:5184] {
		brightness += int(v)
		if v <= 19 || v >= 232 {
			clipped++
		}
		if i%96 > 0 {
			edges += difference(v, frame[i-1])
		}
		if i >= 96 {
			edges += difference(v, frame[i-96])
		}
		if previous != nil {
			change += difference(v, previous[i])
		}
	}
	if previous != nil {
		for i := 5184; i < len(frame); i++ {
			color += difference(frame[i], previous[i])
		}
	}
	for i := range m.fingerprint {
		m.fingerprint[i] = frame[(i/12*6+3)*96+i%12*8+4]
	}
	m.motion = float64(change) / 5184
	m.delta = m.motion + float64(color)/2592
	m.quality = .46*min(1, float64(edges)/5184/48) + .38*(1-math.Abs(float64(brightness)/5184-120)/120) + .16*(1-float64(clipped)/5184)
	return m
}
func scan(ctx context.Context, v Video, rate string) ([]Moment, error) {
	args := append([]string{"-nostdin", "-v", "error"}, in(v.Path)...)
	args = append(args, "-map", "0:V:0", "-vf", "fps="+rate+",scale=96:54:flags=area,format=yuv420p", "-threads", "1", "-f", "rawvideo", "pipe:1")
	c := command(ctx, "ffmpeg", args...)
	pipe, err := c.StdoutPipe()
	if err != nil {
		return nil, err
	}
	if err = c.Start(); err != nil {
		return nil, err
	}
	var moments []Moment
	frame := make([]byte, 7776)
	var prev []byte
	for {
		_, err = io.ReadFull(pipe, frame)
		if err != nil {
			break
		}
		moments = append(moments, measure(frame, prev))
		if len(moments) > 36002 {
			c.Process.Kill()
			break
		}
		if prev == nil {
			prev = make([]byte, len(frame))
		}
		frame, prev = prev, frame
	}
	if e := c.Wait(); e != nil {
		return nil, fmt.Errorf("Could not decode %s: %w", v.Name, e)
	}
	if err != io.EOF || len(moments) == 0 {
		return nil, errors.New("No readable frames in " + v.Name)
	}
	return moments, nil
}

type Sound struct {
	Wave, Beats       []float64
	BPM               float64
	onsets, strengths []float64
}

func fft(a []complex128) {
	for i, j := 1, 0; i < len(a); i++ {
		bit := len(a) / 2
		for ; j&bit != 0; bit >>= 1 {
			j ^= bit
		}
		j ^= bit
		if i < j {
			a[i], a[j] = a[j], a[i]
		}
	}
	for n := 2; n <= len(a); n *= 2 {
		w := cmplx.Exp(complex(0, -2*math.Pi/float64(n)))
		for i := 0; i < len(a); i += n {
			z := complex(1, 0)
			for j := i; j < i+n/2; j++ {
				u, t := a[j], a[j+n/2]*z
				a[j], a[j+n/2] = u+t, u-t
				z *= w
			}
		}
	}
}
func sound(ctx context.Context, v Video) (Sound, error) {
	var s Sound
	if v.Audio == "" {
		return s, nil
	}
	data, err := ff(ctx, append(in(v.Path), "-map", "0:a:0", "-t", number(v.Duration), "-ac", "1", "-ar", "48000", "-f", "f32le", "pipe:1")...)
	if err != nil {
		return s, err
	}
	a := make([]complex128, 1024)
	window := make([]float64, 1024)
	for i := range window {
		window[i] = .5 - .5*math.Cos(2*math.Pi*float64(i)/1024)
	}
	var flux []float64
	var prior [400]float64
	var peak, volume float64
	for start := 0; start+4096 <= len(data); start += 960 {
		if ctx.Err() != nil {
			return s, ctx.Err()
		}
		level := 0.
		for i := range a {
			x := float64(math.Float32frombits(binary.LittleEndian.Uint32(data[start+i*4:]))) * window[i]
			if !(math.Abs(x) < 1000) {
				return s, errors.New("Invalid audio")
			}
			level = max(level, math.Abs(x))
			a[i] = complex(x, 0)
		}
		if start%3840 == 0 {
			s.Wave = append(s.Wave, 0)
		}
		s.Wave[len(s.Wave)-1] = max(s.Wave[len(s.Wave)-1], level)
		volume = max(volume, level)
		fft(a)
		rise := 0.
		for i := 1; i < 400; i++ {
			p := cmplx.Abs(a[i])
			rise += max(0, p-prior[i])
			prior[i] = p
		}
		flux = append(flux, rise)
		peak = max(peak, rise)
	}
	if peak < .001 {
		return s, nil
	}
	for i := range s.Wave {
		s.Wave[i] /= volume
	}
	pulses := make([]float64, len(flux))
	for i := 1; i < len(flux)-1; i++ {
		if flux[i] < peak*.035 || flux[i] <= flux[i-1] || flux[i] < flux[i+1] {
			continue
		}
		nearby := flux[max(0, i-7):min(len(flux), i+8)]
		var sum, highest float64
		for _, x := range nearby {
			sum += x
			highest = max(highest, x)
		}
		if flux[i] != highest || flux[i] <= 1.6*sum/float64(len(nearby)) {
			continue
		}
		s.onsets = append(s.onsets, float64(i)*.005+.01)
		s.strengths = append(s.strengths, flux[i]/peak)
		pulses[i] = math.Sqrt(flux[i] / peak)
	}
	best, lag := 1., 0
	for p := 65; p <= 180; p++ {
		score := 0.
		for i := p; i < len(pulses); i++ {
			if pulses[i] == 0 {
				continue
			}
			high := 0.
			for j := max(0, i-p-2); j < min(len(pulses), i-p+3); j++ {
				high = max(high, pulses[j])
			}
			score += pulses[i] * high
		}
		score *= 1 - .002*math.Abs(float64(p-108))
		if score > best {
			best, lag = score, p
		}
	}
	if lag == 0 {
		return s, nil
	}
	best, period, phase := 1.5, 0, 0
	for p := lag*5 - 10; p <= lag*5+10; p++ {
		bins := make([]float64, p)
		for i, t := range s.onsets {
			pos := int(math.Round(t*1000)) % p
			for d := -25; d <= 25; d++ {
				bins[(pos+d+p)%p] += s.strengths[i] * (1 - math.Abs(float64(d))/26)
			}
		}
		for i, x := range bins {
			if x > best {
				best, period, phase = x, p, i
			}
		}
	}
	if period > 0 {
		chosen := map[int]int{}
		for i, t := range s.onsets {
			cycle := int(math.Round((t*1000 - float64(phase)) / float64(period)))
			if math.Abs(t*1000-float64(phase+cycle*period)) >= 35 {
				continue
			}
			if old, ok := chosen[cycle]; !ok || s.strengths[i] > s.strengths[old] {
				chosen[cycle] = i
			}
		}
		for _, i := range chosen {
			s.Beats = append(s.Beats, s.onsets[i])
		}
		sort.Float64s(s.Beats)
		if len(s.Beats) >= 3 {
			s.BPM = 60000 / float64(period)
		}
	}
	return s, nil
}
func analyze(ctx context.Context, v Video) ([]int, Sound, error) {
	if v.Duration > 300 {
		return nil, Sound{}, errors.New("References must be five minutes or shorter")
	}
	s, err := sound(ctx, v)
	if err != nil {
		return nil, s, err
	}
	frames, err := scan(ctx, v, v.Rate)
	if err != nil {
		return nil, s, err
	}
	cuts := []int{0}
	for i := 1; i < len(frames); i++ {
		var near []float64
		for _, m := range frames[max(0, i-3):min(len(frames), i+4)] {
			near = append(near, m.delta)
		}
		sort.Float64s(near)
		threshold := max(34, near[len(near)/2]*1.9+5)
		time := float64(i) / v.FPS
		j := sort.SearchFloat64s(s.onsets, time-.045)
		if j < len(s.onsets) && s.onsets[j] < time+.045 {
			threshold *= .88
		}
		if frames[i].delta >= threshold && frames[i].delta == near[len(near)-1] {
			cuts = append(cuts, i)
		}
	}
	if len(cuts) > 300 || len(frames) > 36000 {
		return nil, s, errors.New("Too many shots or frames")
	}
	return append(cuts, len(frames)), s, nil
}
