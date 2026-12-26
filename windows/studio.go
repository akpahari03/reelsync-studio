package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

type action struct {
	Op, Source      string
	Index, Selected int
	Start, Position float64
	All, Override   bool
	Cuts            []int
	Options         Options
}
type studio struct {
	*Engine
	recovery   string
	undo, redo []Project
	dirty      bool
	pick       func(context.Context, string, string) ([]string, error)
	progress   func(string)
}

func (s *studio) draft() error {
	if !s.dirty {
		return nil
	}
	return s.save(context.Background(), s.recovery, false)
}
func (s *studio) reset(e *Engine) {
	s.Engine = e
	s.undo, s.redo = nil, nil
	s.dirty = true
}
func (s *studio) open(ctx context.Context, path string) error {
	p, err := readProject(path)
	if err != nil {
		return err
	}
	for _, m := range p.items() {
		if localFile(m.Path) == nil {
			continue
		}
		files, err := s.pick(ctx, "relink", m.Name)
		if err != nil {
			return err
		}
		if len(files) == 0 {
			return context.Canceled
		}
		m.Path = files[0]
	}
	if err = p.validate(); err != nil {
		return err
	}
	e := engine(s.Dir)
	if err = e.load(ctx, p); err != nil {
		return err
	}
	if err = e.render(ctx, p, s.progress); err != nil {
		return err
	}
	s.reset(e)
	s.dirty = path == s.recovery
	return nil
}
func (s *studio) edit(ctx context.Context, p Project) error {
	old := s.Project
	if err := s.render(ctx, p, s.progress); err != nil {
		return err
	}
	s.undo = append(s.undo, old)
	if len(s.undo) > 30 {
		s.undo = s.undo[1:]
	}
	s.redo = nil
	s.dirty = true
	return nil
}
func (s *studio) history(ctx context.Context, op string) error {
	from, to := &s.undo, &s.redo
	if op == "redo" {
		from, to = to, from
	}
	if len(*from) == 0 {
		return nil
	}
	last := len(*from) - 1
	old := s.Project
	if err := s.render(ctx, (*from)[last], s.progress); err != nil {
		return err
	}
	*from = (*from)[:last]
	*to = append(*to, old)
	s.dirty = true
	return nil
}
func (s *studio) execute(ctx context.Context, c action) (*Shot, error) {
	if s.Reference.ID != "" {
		s.Position = max(0, min(c.Position, s.duration()))
		if c.Selected >= 0 && c.Selected <= len(s.Variations) {
			s.Selected = c.Selected
		}
	}
	if c.Op == "restore" {
		return nil, s.open(ctx, s.recovery)
	}
	if c.Op == "discard" {
		return nil, os.Remove(s.recovery)
	}
	switch c.Op {
	case "reference", "clips", "folder", "open", "portableOpen", "save", "portable", "export", "exportAll":
		paths, err := s.pick(ctx, c.Op, "")
		if err != nil {
			return nil, err
		}
		if len(paths) == 0 {
			return nil, context.Canceled
		}
		path := paths[0]
		switch c.Op {
		case "reference":
			s.progress("Analyzing reference video")
			e := engine(s.Dir)
			if err = e.reference(ctx, path); err != nil {
				return nil, err
			}
			s.reset(e)
		case "open", "portableOpen":
			return nil, s.open(ctx, path)
		case "folder", "clips":
			if c.Op == "folder" {
				paths = nil
				entries, err := os.ReadDir(path)
				if err != nil {
					return nil, err
				}
				for _, entry := range entries {
					if entry.Type().IsRegular() && validExt(entry.Name()) {
						paths = append(paths, filepath.Join(path, entry.Name()))
					}
				}
				if len(paths) == 0 {
					return nil, errors.New("No supported videos in this folder")
				}
			}
			s.progress("Reading source clips")
			if err = s.add(ctx, paths); err != nil {
				return nil, err
			}
			s.dirty = true
		case "save", "portable":
			if !strings.EqualFold(filepath.Ext(path), ".reelsync") || strings.EqualFold(path, s.recovery) {
				return nil, errors.New("Choose a .reelsync filename outside the recovery folder")
			}
			if err = s.save(ctx, path, c.Op == "portable"); err != nil {
				return nil, err
			}
			s.dirty = false
		case "export", "exportAll":
			if s.Selected == 0 {
				return nil, errors.New("Select an edit first")
			}
			if c.Op == "export" {
				if !strings.EqualFold(filepath.Ext(path), ".mp4") {
					return nil, errors.New("Choose an MP4 filename")
				}
				for _, item := range s.items() {
					if strings.EqualFold(path, item.Path) {
						return nil, errors.New("Choose a different name to protect your source footage")
					}
				}
				stage, err := os.MkdirTemp(filepath.Dir(path), ".reelsync-")
				if err != nil {
					return nil, err
				}
				defer os.RemoveAll(stage)
				tmp := filepath.Join(stage, "export.mp4")
				if err = copyFile(ctx, s.Outputs[s.Selected-1], tmp); err != nil {
					return nil, err
				}
				return nil, os.Rename(tmp, path)
			}
			var written []string
			for i, src := range s.Outputs {
				dst := filepath.Join(path, fmt.Sprintf("ReelSync - Variation %d.mp4", i+1))
				if err = copyFile(ctx, src, dst); err != nil {
					for _, file := range written {
						os.Remove(file)
					}
					return nil, err
				}
				written = append(written, dst)
			}
		}
		return nil, nil
	}
	if s.Reference.ID == "" {
		return nil, errors.New("Choose a reference first")
	}
	p := s.Project.copy()
	switch c.Op {
	case "position":
		s.dirty = true
	case "generate":
		s.progress("Choosing the best moments")
		p, err := s.plan(ctx, c.Options)
		if err != nil {
			return nil, err
		}
		return nil, s.edit(ctx, p)
	case "cuts":
		if len(c.Cuts) < 2 || c.Cuts[len(c.Cuts)-1] != p.Cuts[len(p.Cuts)-1] {
			return nil, errors.New("Keep the reference duration")
		}
		p.Cuts = c.Cuts
		p.Selected = 0
		p.Variations = nil
		return nil, s.edit(ctx, p)
	case "remove":
		if c.Index < 0 || c.Index >= len(p.Clips) {
			return nil, errors.New("Clip unavailable")
		}
		p.Clips = slices.Delete(p.Clips, c.Index, c.Index+1)
		return nil, s.edit(ctx, p)
	case "suggest", "replace":
		p, shot, err := s.replace(ctx, c)
		if err != nil {
			return nil, err
		}
		if c.Op == "suggest" {
			return &shot, nil
		}
		return nil, s.edit(ctx, p)
	case "lock":
		if p.Selected == 0 || c.Index < 0 || c.Index >= len(p.Cuts)-1 {
			return nil, errors.New("Select a shot")
		}
		shot := &p.Variations[p.Selected-1][c.Index]
		shot.Locked = !shot.Locked
		return nil, s.edit(ctx, p)
	case "undo", "redo":
		return nil, s.history(ctx, c.Op)
	default:
		return nil, errors.New("Unknown action")
	}
	return nil, nil
}
