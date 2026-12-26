package main

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
)

func uid() string {
	b := make([]byte, 16)
	rand.Read(b)
	b[6] = b[6]&15 | 64
	b[8] = b[8]&63 | 128
	return fmt.Sprintf("%X-%X-%X-%X-%X", b[:4], b[4:6], b[6:8], b[8:10], b[10:])
}

var uuid = regexp.MustCompile("(?i)^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$")

type Options struct {
	Reuse             bool   `json:"reuse"`
	PreventDuplicates bool   `json:"preventDuplicates"`
	Intelligent       bool   `json:"intelligent"`
	PreserveAudio     bool   `json:"preserveAudio"`
	Aspect            string `json:"aspect"`
	Resolution        int    `json:"resolution"`
	Variations        int    `json:"variations"`
}

func defaults() Options { return Options{true, true, true, true, "Original", 1080, 3} }

type Shot struct {
	Source      string    `json:"source"`
	Start       float64   `json:"start"`
	Frames      int       `json:"frames"`
	Duration    float64   `json:"duration"`
	Fingerprint [108]byte `json:"fingerprint"`
	Speed       float64   `json:"speed"`
	Locked      bool      `json:"locked"`
	AllowRepeat bool      `json:"allowRepeat"`
}

func (s Shot) end() float64 { return s.Start + s.Duration*s.Speed }
func (s Shot) repeats(o Shot) bool {
	if s.Source == o.Source && s.Start < o.end()-.00001 && s.end() > o.Start+.00001 {
		return true
	}
	sum := 0
	for i, v := range s.Fingerprint {
		sum += difference(v, o.Fingerprint[i])
	}
	return sum < 216
}

type Project struct {
	Version    int      `json:"version"`
	Reference  Media    `json:"reference"`
	Clips      []Media  `json:"clips"`
	Cuts       []int    `json:"cuts"`
	FPS        float64  `json:"fps"`
	Options    Options  `json:"options"`
	Variations [][]Shot `json:"variations"`
	Selected   int      `json:"selected"`
	Position   float64  `json:"position"`
}

func (p Project) copy() Project {
	p.Clips = slices.Clone(p.Clips)
	p.Cuts = slices.Clone(p.Cuts)
	p.Variations = slices.Clone(p.Variations)
	for i, v := range p.Variations {
		p.Variations[i] = slices.Clone(v)
	}
	return p
}
func (p Project) duration() float64 { return float64(p.Cuts[len(p.Cuts)-1]) / p.FPS }
func (p Project) validate() error {
	bad := errors.New("Invalid project media, settings or shot timing")
	o := p.Options
	if p.Version != 2 || len(p.Clips) > 200 || len(p.Cuts) < 2 || len(p.Cuts) > 301 || p.Cuts[0] != 0 || p.Cuts[len(p.Cuts)-1] > 36000 || p.FPS < 1 || p.FPS > 120 || p.duration() > 300.1 || p.Position < 0 || p.Position > p.duration()+.001 || !slices.Contains([]int{720, 1080, 2160}, o.Resolution) || !slices.Contains([]string{"Original", "9:16", "16:9"}, o.Aspect) || o.Variations < 1 || o.Variations > 5 || len(p.Variations) > 0 && len(p.Variations) != o.Variations || p.Selected < 0 || p.Selected > len(p.Variations) {
		return bad
	}
	for i := 1; i < len(p.Cuts); i++ {
		if p.Cuts[i] <= p.Cuts[i-1] {
			return bad
		}
	}
	ids := map[string]float64{}
	seen := map[string]bool{}
	total := 0.
	for i, m := range append([]Media{p.Reference}, p.Clips...) {
		path := filepath.Clean(m.Path)
		if !uuid.MatchString(m.ID) || ids[m.ID] > 0 || seen[path] || m.Name == "" || len(m.Name) > 1024 || m.Duration <= 0 || m.Duration > 1800 || !validExt(m.Path) || strings.ContainsRune(m.Path, 0) {
			return bad
		}
		seen[path] = true
		ids[m.ID] = m.Duration
		if i > 0 {
			total += m.Duration
		}
	}
	if total > 3600 {
		return errors.New("Use up to one hour of source clips")
	}
	for _, v := range p.Variations {
		if len(v) != len(p.Cuts)-1 {
			return bad
		}
		for i, s := range v {
			if s.Source == p.Reference.ID || ids[s.Source] == 0 || s.Frames != p.Cuts[i+1]-p.Cuts[i] || math.Abs(s.Duration-float64(s.Frames)/p.FPS) > .00001 || s.Speed <= 0 || s.Speed > 1 || s.Start < 0 || s.end() > ids[s.Source]+.001 {
				return bad
			}
		}
	}
	return nil
}

const maxProject = 2 << 20

func readProject(path string) (Project, error) {
	var p Project
	if !strings.EqualFold(filepath.Ext(path), ".reelsync") {
		return p, errors.New("Choose a .reelsync project")
	}
	info, err := os.Lstat(path)
	if err != nil {
		return p, err
	}
	portable := info.IsDir()
	manifest := path
	if portable {
		manifest = filepath.Join(path, "project.json")
		folder, e := os.Lstat(filepath.Join(path, "Media"))
		if e != nil || !folder.IsDir() {
			return p, errors.New("Missing portable Media folder")
		}
	}
	if err = localFile(manifest); err != nil {
		return p, err
	}
	f, err := os.Open(manifest)
	if err != nil {
		return p, err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, maxProject+1))
	if err != nil || len(data) > maxProject {
		return p, errors.New("Cannot read project or project is too large")
	}
	if err = json.Unmarshal(data, &p); err != nil {
		return p, err
	}
	if err = p.validate(); err != nil {
		return p, err
	}
	for _, m := range p.items() {
		if portable {
			expected := "Media/" + m.ID + strings.ToLower(filepath.Ext(m.Path))
			if m.Path != expected {
				return p, errors.New("Invalid path in portable project")
			}
			m.Path = filepath.Join(path, filepath.FromSlash(expected))
		} else if !filepath.IsAbs(m.Path) && !strings.HasPrefix(m.Path, "/") {
			return p, errors.New("Invalid linked media path")
		}
	}
	return p, nil
}
func (p *Project) items() []*Media {
	items := []*Media{&p.Reference}
	for i := range p.Clips {
		items = append(items, &p.Clips[i])
	}
	return items
}
func copyFile(ctx context.Context, src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	buf := make([]byte, 1<<20)
	for err == nil {
		n, e := in.Read(buf)
		if n > 0 {
			_, err = out.Write(buf[:n])
		}
		if err == nil && e != io.EOF {
			err = e
		}
		if err == nil {
			err = ctx.Err()
		}
		if e == io.EOF {
			break
		}
	}
	if e := out.Close(); err == nil {
		err = e
	}
	if err != nil {
		os.Remove(dst)
	}
	return err
}
func (p Project) save(ctx context.Context, path string, portable bool) error {
	if err := p.validate(); err != nil {
		return err
	}
	p = p.copy()
	stage, err := os.MkdirTemp(filepath.Dir(path), ".reelsync-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(stage)
	manifest := filepath.Join(stage, "project.json")
	if portable {
		if _, e := os.Lstat(path); !os.IsNotExist(e) {
			return errors.New("Choose a new folder name for the portable copy")
		}
		if err = os.Mkdir(filepath.Join(stage, "Media"), 0700); err != nil {
			return err
		}
		for _, m := range p.items() {
			name := "Media/" + m.ID + strings.ToLower(filepath.Ext(m.Path))
			if err = copyFile(ctx, m.Path, filepath.Join(stage, name)); err != nil {
				return err
			}
			m.Path = name
		}
	}
	// Swift's v2 decoder expects arrays even before any clips are imported.
	if p.Clips == nil {
		p.Clips = []Media{}
	}
	if p.Variations == nil {
		p.Variations = [][]Shot{}
	}
	data, err := json.Marshal(p)
	if err != nil {
		return err
	}
	if len(data) > maxProject {
		return errors.New("Project is too large")
	}
	if err = os.WriteFile(manifest, data, 0600); err != nil {
		return err
	}
	if err = ctx.Err(); err != nil {
		return err
	}
	if portable {
		return os.Rename(stage, path)
	}
	return os.Rename(manifest, path)
}
