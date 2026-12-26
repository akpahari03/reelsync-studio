package main

import (
	"context"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestWorkflow(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	e := engine(dir)
	reference := filepath.Join(dir, "reference.mp4")
	clips := []string{}
	create := func(file, video string) {
		t.Helper()
		_, err := ff(ctx, "-f", "lavfi", "-i", video, "-f", "lavfi", "-i", "anullsrc=r=48000", "-shortest", "-c:v", "libx264", "-c:a", "aac", file)
		if err != nil {
			t.Fatal(err)
		}
	}
	create(reference, "color=red:s=160x90:r=30:d=1[a];color=blue:s=160x90:r=30:d=1[b];[a][b]concat=n=2:v=1:a=0")
	for i, src := range []string{"testsrc2", "testsrc", "smptebars", "color=green"} {
		file := filepath.Join(dir, src+".mp4")
		duration := "3"
		if i == 3 {
			duration = "0.5"
		}
		config := src + "=size=160x90:rate=30:duration=" + duration
		if i == 3 {
			config = src + ":s=160x90:r=30:d=" + duration
		}
		create(file, config)
		clips = append(clips, file)
	}
	check := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	check(e.reference(ctx, reference))
	if !slices.Equal(e.Cuts, []int{0, 30, 60}) {
		t.Fatal(e.Cuts)
	}
	check(e.add(ctx, clips))
	s := studio{Engine: e, progress: func(string) {}}
	o := defaults()
	o.Resolution = 720
	_, err := s.execute(ctx, action{Op: "generate", Options: o})
	check(err)
	original := s.Variations[0][0]
	edit := action{Op: "replace", Index: 0, Selected: 1, Source: s.Clips[3].ID, All: true, Position: .5}
	_, err = s.execute(ctx, edit)
	check(err)
	for _, v := range s.Variations {
		if !v[0].Locked || v[0].Speed != .5 {
			t.Fatal("Bad replacement")
		}
	}
	check(s.history(ctx, "undo"))
	if s.Variations[0][0] != original {
		t.Fatal("Undo failed")
	}
	check(s.history(ctx, "redo"))
	edit.Index = 1
	if _, err = s.execute(ctx, edit); err == nil || !strings.HasPrefix(err.Error(), "Repeat:") {
		t.Fatal("Missing repeat warning")
	}
	edit.Override = true
	_, err = s.execute(ctx, edit)
	check(err)
	_, err = s.execute(ctx, action{Op: "generate", Options: o, Selected: 2, Position: .5})
	check(err)
	if s.Variations[1][0].Source != edit.Source || !s.Variations[1][1].AllowRepeat {
		t.Fatal("Locks lost")
	}
	for _, portable := range []bool{false, true} {
		path := filepath.Join(dir, "linked.reelsync")
		if portable {
			path = filepath.Join(dir, "portable.reelsync")
		}
		check(s.save(ctx, path, portable))
		p, err := readProject(path)
		check(err)
		if p.Position != .5 || p.Selected != 2 || len(p.Clips) != 4 || !slices.Equal(p.Variations[1], s.Variations[1]) {
			t.Fatal("Incomplete project")
		}
		if portable {
			check(os.Remove(reference))
			check(s.open(ctx, path))
			if len(s.Outputs) != 3 {
				t.Fatal("Missing previews")
			}
		}
	}
}

func TestReference(t *testing.T) {
	path := os.Getenv("REEL_TEST_REFERENCE")
	if path == "" {
		t.Skip("No local reference")
	}
	ctx := context.Background()
	e := engine(t.TempDir())
	if err := e.reference(ctx, path); err != nil {
		t.Fatal(err)
	}
	t.Log(e.Cuts, e.BPM)
	clips, err := filepath.Glob(filepath.Join(os.Getenv("REEL_TEST_CLIPS"), "*.mp4"))
	if err != nil {
		t.Fatal(err)
	}
	if err = e.add(ctx, clips); err != nil {
		t.Fatal(err)
	}
	o := defaults()
	o.Variations = 1
	o.Resolution = 720
	p, err := e.plan(ctx, o)
	if err != nil {
		t.Fatal(err)
	}
	if err = e.render(ctx, p, func(string) {}); err != nil {
		t.Fatal(err)
	}
}
