package main

import (
	"context"
	"errors"
	"fmt"
	"math"
	"math/rand"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

type Engine struct {
	Project
	Videos  map[string]Video
	Moments map[string][]Moment
	Sound
	Dir     string
	Outputs []string
}

func engine(dir string) *Engine {
	return &Engine{Project: Project{Version: 2, Options: defaults()}, Videos: map[string]Video{}, Moments: map[string][]Moment{}, Dir: dir}
}
func (e *Engine) load(ctx context.Context, p Project) error {
	for i, m := range p.items() {
		v, err := probe(ctx, m.Path)
		if err != nil {
			return err
		}
		if math.Abs(m.Duration-v.Duration) > .05 {
			return fmt.Errorf("Duration changed for %s", m.Name)
		}
		v.Media = *m
		e.Videos[m.ID] = v
		if i == 0 {
			if math.Abs(v.FPS-p.FPS) > .0001 {
				return errors.New("Reference frame rate changed")
			}
			cuts, s, err := analyze(ctx, v)
			if err != nil {
				return err
			}
			if cuts[len(cuts)-1] != p.Cuts[len(p.Cuts)-1] {
				return errors.New("Reference frame count changed")
			}
			e.Sound = s
		}
	}
	e.Project = p
	return nil
}
func (e *Engine) reference(ctx context.Context, path string) error {
	v, err := probe(ctx, path)
	if err != nil {
		return err
	}
	cuts, s, err := analyze(ctx, v)
	if err != nil {
		return err
	}
	e.Reference = v.Media
	e.Videos[v.ID] = v
	e.Cuts, e.FPS, e.Sound = cuts, v.FPS, s
	return e.validate()
}
func (e *Engine) add(ctx context.Context, paths []string) error {
	p := e.Project.copy()
	for _, path := range paths {
		if slices.ContainsFunc(p.Clips, func(m Media) bool { return strings.EqualFold(m.Path, path) }) {
			continue
		}
		if len(p.Clips) >= 200 {
			return errors.New("Import up to 200 clips")
		}
		v, err := probe(ctx, path)
		if err != nil {
			return err
		}
		e.Videos[v.ID] = v
		p.Clips = append(p.Clips, v.Media)
	}
	if err := p.validate(); err != nil {
		return err
	}
	e.Project = p
	return nil
}
func (e *Engine) samples(ctx context.Context, id string) ([]Moment, error) {
	if samples := e.Moments[id]; len(samples) > 0 {
		return samples, nil
	}
	v, ok := e.Videos[id]
	if !ok || id == e.Reference.ID {
		return nil, errors.New("Clip unavailable")
	}
	samples, err := scan(ctx, v, "12")
	if err == nil {
		e.Moments[id] = samples
	}
	return samples, err
}
func (e *Engine) best(ctx context.Context, index int, id string, used []Shot, manual bool) (Shot, float64, error) {
	var choice Shot
	best := math.Inf(-1)
	frames := e.Cuts[index+1] - e.Cuts[index]
	duration := float64(frames) / e.FPS
	limit := e.Videos[id].Duration - duration
	if limit < -.00001 && !manual {
		return choice, best, nil
	}
	usage := 0
	for _, s := range used {
		if s.Source == id {
			usage++
		}
	}
	if !manual && !e.Options.Reuse && usage > 0 {
		return choice, best, nil
	}
	moments, err := e.samples(ctx, id)
	if err != nil {
		return choice, best, err
	}
	speed := min(1, e.Videos[id].Duration/duration)
	length := max(1, int(math.Ceil(duration*speed*12)))
	last := min(len(moments)-1, int(max(0, limit)*12))
	accent := 0.
	for i, t := range e.onsets {
		if math.Abs(t-float64(e.Cuts[index])/e.FPS) < .05 {
			accent = max(accent, e.strengths[i])
		}
	}
	var quality, motion float64
	for i, m := range moments[:min(length, len(moments))] {
		quality += m.quality
		if i > 0 {
			motion += m.motion
		}
	}
	for offset := 0; offset <= last; offset++ {
		if ctx.Err() != nil {
			return choice, best, ctx.Err()
		}
		stop := min(len(moments), offset+length)
		if offset > 0 {
			quality -= moments[offset-1].quality
			motion -= moments[offset].motion
			if offset+length <= len(moments) {
				quality += moments[stop-1].quality
				motion += moments[stop-1].motion
			}
		}
		count := float64(stop - offset)
		movement := min(1, motion/count/18) - max(0, motion/count-32)/45
		score := -.12 * float64(usage)
		if e.Options.Intelligent {
			score += quality/count + movement*(.15+accent*.15)
		}
		if !manual {
			score += rand.Float64() * .18
		}
		if score <= best {
			continue
		}
		s := Shot{Source: id, Start: float64(offset) / 12, Frames: frames, Duration: duration, Speed: speed, Fingerprint: moments[(offset+stop-1)/2].fingerprint}
		if e.Options.PreventDuplicates && slices.ContainsFunc(used, s.repeats) {
			if !manual {
				continue
			}
			score -= 10
		}
		if score > best {
			choice, best = s, score
		}
	}
	return choice, best, nil
}
func (e *Engine) plan(ctx context.Context, o Options) (Project, error) {
	p := e.Project.copy()
	p.Options = o
	p.Variations = nil
	p.Selected = 0
	if err := p.validate(); err != nil {
		return p, err
	}
	if len(p.Clips) == 0 {
		return p, errors.New("Add clips to generate an edit")
	}
	planner := *e
	planner.Options = o
	for k := 0; k < o.Variations; k++ {
		var prior []Shot
		if k < len(e.Variations) {
			prior = e.Variations[k]
		}
		var shots []Shot
		for attempt := 0; attempt < 4; attempt++ {
			shots = nil
			var used []Shot
			for _, s := range prior {
				if s.Locked {
					used = append(used, s)
				}
			}
			fixed := len(used)
			for i := 0; i < len(p.Cuts)-1; i++ {
				if len(prior) > 0 && prior[i].Locked {
					shots = append(shots, prior[i])
					continue
				}
				best := math.Inf(-1)
				var chosen Shot
				for _, m := range p.Clips {
					s, score, err := planner.best(ctx, i, m.ID, used, false)
					if err != nil {
						return p, err
					}
					for _, v := range p.Variations {
						if v[i].Source == m.ID {
							score -= .45
						}
					}
					if i > 0 && shots[i-1].Source == m.ID || i+1 < len(prior) && prior[i+1].Locked && prior[i+1].Source == m.ID {
						score -= 3
					}
					if score > best {
						chosen, best = s, score
					}
				}
				if chosen.Source == "" {
					return p, fmt.Errorf("Shot %d needs more unused footage. Add clips or adjust reuse settings", i+1)
				}
				used = append(used, chosen)
				shots = append(shots, chosen)
			}
			if fixed == len(shots) || !slices.ContainsFunc(p.Variations, func(v []Shot) bool {
				return slices.EqualFunc(v, shots, func(a, b Shot) bool { return a.Source == b.Source && a.Start == b.Start })
			}) {
				break
			}
			shots = nil
		}
		if shots == nil {
			return p, errors.New("Add more footage or reduce the number of variations")
		}
		p.Variations = append(p.Variations, shots)
	}
	p.Selected = max(1, min(e.Selected, o.Variations))
	return p, nil
}
func (e *Engine) replace(ctx context.Context, c action) (Project, Shot, error) {
	p := e.Project.copy()
	i := c.Index
	if p.Selected < 1 || i < 0 || i >= len(p.Cuts)-1 || !slices.ContainsFunc(p.Clips, func(m Media) bool { return m.ID == c.Source }) {
		return p, Shot{}, errors.New("Select a shot and a clip")
	}
	var used []Shot
	for k, v := range p.Variations {
		if !c.All && k != p.Selected-1 {
			continue
		}
		for j, s := range v {
			if j != i {
				used = append(used, s)
			}
		}
	}
	s, _, err := e.best(ctx, i, c.Source, used, true)
	if err != nil || c.Op == "suggest" {
		return p, s, err
	}
	s.Start = c.Start
	s.Locked = true
	moments := e.Moments[c.Source]
	s.Fingerprint = moments[max(0, min(len(moments)-1, int((s.Start+s.Duration*s.Speed/2)*12)))].fingerprint
	for k, v := range p.Variations {
		if !c.All && k != p.Selected-1 {
			continue
		}
		for j, other := range v {
			if i != j && (!p.Options.Reuse && s.Source == other.Source || p.Options.PreventDuplicates && s.repeats(other)) {
				if !c.Override {
					return p, s, fmt.Errorf("Repeat: This footage overlaps or matches shot %d in variation %d. Use it anyway?", j+1, k+1)
				}
				s.AllowRepeat = true
			}
		}
		v[i] = s
	}
	return p, s, p.validate()
}

func (e *Engine) render(ctx context.Context, p Project, progress func(string)) error {
	if err := p.validate(); err != nil {
		return err
	}
	ref := e.Videos[p.Reference.ID]
	ratio := float64(ref.Width) / float64(ref.Height)
	switch p.Options.Aspect {
	case "9:16":
		ratio = 9. / 16
	case "16:9":
		ratio = 16. / 9
	}
	short := float64(p.Options.Resolution)
	w, h := int(math.Round(max(short, short*ratio)/2))*2, int(math.Round(max(short, short/ratio)/2))*2
	if max(w, h) > 8192 || w*h > 33554432 {
		return errors.New("Choose a smaller resolution")
	}
	outputs := make([]string, len(p.Variations))
	for i, shots := range p.Variations {
		if i < len(e.Outputs) && slices.Equal(shots, e.Variations[i]) && e.Options == p.Options {
			outputs[i] = e.Outputs[i]
			continue
		}
		file := filepath.Join(e.Dir, uid()+".mp4")
		err := e.encode(ctx, p, ref, w, h, shots, file, func(j int) {
			progress(fmt.Sprintf("Rendering variation %d of %d · shot %d of %d", i+1, len(outputs), j+1, len(shots)))
		})
		if err != nil {
			return err
		}
		outputs[i] = file
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	e.Outputs, e.Project = outputs, p
	return nil
}
func (e *Engine) encode(ctx context.Context, p Project, ref Video, w, h int, shots []Shot, file string, progress func(int)) error {
	dir, err := os.MkdirTemp(e.Dir, "render-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	filter := fmt.Sprintf("tpad=stop_mode=clone:stop_duration=0.1,fps=%s,scale=%d:%d:force_original_aspect_ratio=increase:force_divisible_by=2,crop=%d:%d,setsar=1,format=yuv420p", ref.Rate, w, h, w, h)
	var manifest strings.Builder
	for i, s := range shots {
		progress(i)
		name := fmt.Sprintf("part-%d.mp4", i)
		args := append(slices.Clone(inputs), "-ss", number(s.Start), "-i", e.Videos[s.Source].Path, "-map", "0:V:0", "-an", "-vf", "setpts=(PTS-STARTPTS)/"+number(s.Speed)+","+filter, "-frames:v", fmt.Sprint(s.Frames), "-bf", "0", "-g", "10000", "-sc_threshold", "0", "-video_track_timescale", "120000", "-c:v", "libx264", "-preset", "veryfast", "-crf", "17", "-threads", "4", filepath.Join(dir, name))
		if _, err = ff(ctx, args...); err != nil {
			return err
		}
		fmt.Fprintf(&manifest, "file '%s'\nduration %s\n", name, number(s.Duration))
	}
	list := filepath.Join(dir, "parts.txt")
	if err = os.WriteFile(list, []byte(manifest.String()), 0600); err != nil {
		return err
	}
	args := []string{"-protocol_whitelist", "file", "-f", "concat", "-safe", "1", "-i", list}
	audio := p.Options.PreserveAudio && ref.Audio != ""
	if audio {
		args = append(args, inputs...)
		args = append(args, "-itsoffset", number(-ref.VideoStart), "-i", ref.Path, "-map", "0:v:0", "-map", "1:a:0")
		if ref.Audio == "aac" && math.Abs(ref.AudioStart-ref.VideoStart) < .001 {
			args = append(args, "-c:a", "copy")
		} else {
			args = append(args, "-c:a", "aac", "-b:a", "256k")
		}
	}
	step := int(math.Round(120000 / p.FPS))
	timestamps := fmt.Sprintf("setts=pts=N*%d:dts=N*%d:duration=%d", step, step, step)
	args = append(args, "-c:v", "copy", "-bsf:v", timestamps, "-video_track_timescale", "120000", "-t", number(p.duration()), "-movflags", "+faststart", file)
	if _, err = ff(ctx, args...); err != nil {
		return err
	}
	v, err := probe(ctx, file)
	if err != nil {
		return err
	}
	if v.Width != w || v.Height != h || v.Frames != p.Cuts[len(p.Cuts)-1] || math.Abs(v.Duration-p.duration()) > .001 || (v.Audio != "") != audio {
		return errors.New("Export verification failed. Check the source footage and frame rate")
	}
	packets, err := run(ctx, "ffprobe", append([]string{"-v", "error", "-select_streams", "v:0", "-show_entries", "packet=flags", "-of", "csv=p=0"}, in(file)...)...)
	if err != nil {
		return err
	}
	flags := strings.Fields(string(packets))
	for _, cut := range p.Cuts[:len(shots)] {
		if cut >= len(flags) || !strings.Contains(flags[cut], "K") {
			return errors.New("Export is missing a cut")
		}
	}
	return nil
}
