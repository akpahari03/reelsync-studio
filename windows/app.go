package main

import (
	"context"
	"embed"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

//go:embed ui/*
var assets embed.FS

type server struct {
	host, token string
	studio      *studio
	mu          sync.Mutex
	cancel      context.CancelFunc
	status      string
	files       map[string]string
	cache       sync.Map
}

func (a *server) progress(text string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.status = text
}
func (a *server) state() map[string]any {
	s := a.studio
	var outputs []string
	a.files = map[string]string{}
	for _, file := range s.Outputs {
		id := filepath.Base(file)
		outputs = append(outputs, id)
		a.files[id] = file
	}
	for _, m := range s.items() {
		if m.ID != "" {
			a.files[m.ID] = m.Path
		}
	}
	_, err := os.Stat(s.recovery)
	return map[string]any{"project": s.Project, "wave": s.Wave, "beats": s.Beats, "bpm": s.BPM, "outputs": outputs, "undo": len(s.undo) > 0, "redo": len(s.redo) > 0, "recovery": err == nil && s.Reference.ID == ""}
}

// Only serve files belonging to this session. Transcode inputs for Edge so
// formats such as HEVC and MKV can be scrubbed without system codecs.
func (a *server) media(w http.ResponseWriter, r *http.Request, key string) {
	id, kind, _ := strings.Cut(key, "/")
	a.mu.Lock()
	file := a.files[id]
	dir := a.studio.Dir
	a.mu.Unlock()
	if file == "" || kind != "thumb" && kind != "video" {
		http.NotFound(w, r)
		return
	}
	mime := "video/mp4"
	if kind == "thumb" || !strings.HasSuffix(id, ".mp4") {
		if kind == "thumb" {
			mime = "image/jpeg"
		}
		type cached struct {
			sync.Once
			path string
			err  error
		}
		value, _ := a.cache.LoadOrStore(key+file, &cached{})
		item := value.(*cached)
		item.Do(func() {
			ext := ".mp4"
			args := append(in(file), "-map", "0:V:0")
			if kind == "thumb" {
				ext = ".jpg"
				args = append(args, "-vf", "scale=200:-2", "-frames:v", "1", "-q:v", "4")
			} else {
				args = append(args, "-map", "0:a:0?", "-c:a", "aac", "-vf", "scale=640:640:force_original_aspect_ratio=decrease:force_divisible_by=2,format=yuv420p", "-c:v", "libx264", "-preset", "ultrafast", "-crf", "24", "-movflags", "+faststart")
			}
			item.path = filepath.Join(dir, uid()+ext)
			_, item.err = ff(context.Background(), append(args, item.path)...)
		})
		if item.err != nil {
			http.Error(w, item.err.Error(), 500)
			return
		}
		file = item.path
	}
	w.Header().Set("Content-Type", mime)
	http.ServeFile(w, r, file)
}
func (a *server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Host != a.host || !strings.HasPrefix(r.URL.Path, a.token) {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Cross-Origin-Resource-Policy", "same-origin")
	w.Header().Set("Content-Security-Policy", "default-src 'self'; object-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'")
	path := strings.TrimPrefix(r.URL.Path, a.token)
	if r.Method == "GET" || r.Method == "HEAD" {
		if strings.HasPrefix(path, "media/") {
			a.media(w, r, strings.TrimPrefix(path, "media/"))
			return
		}
		switch path {
		case "":
			path = "index.html"
		case "app.css", "app.js":
		default:
			http.NotFound(w, r)
			return
		}
		data, err := assets.ReadFile("ui/" + path)
		if err != nil {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", map[string]string{"index.html": "text/html; charset=utf-8", "app.js": "text/javascript; charset=utf-8", "app.css": "text/css"}[path])
		w.Write(data)
		return
	}
	if r.Method != "POST" || path != "api" || r.Header.Get("Origin") != "http://"+a.host || r.Header.Get("Content-Type") != "application/json" {
		http.Error(w, "Forbidden", 403)
		return
	}
	var c action
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 32768)).Decode(&c) != nil {
		http.Error(w, "Invalid action", 400)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	a.mu.Lock()
	if c.Op == "status" || c.Op == "cancel" {
		if c.Op == "cancel" && a.cancel != nil {
			a.cancel()
		}
		status := a.status
		a.mu.Unlock()
		json.NewEncoder(w).Encode(map[string]string{"status": status})
		return
	}
	if a.cancel != nil {
		a.mu.Unlock()
		http.Error(w, "Busy", 409)
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	a.cancel = cancel
	a.status = "Working…"
	a.mu.Unlock()
	var shot *Shot
	var err error
	if c.Op != "init" {
		shot, err = a.studio.execute(ctx, c)
	}
	cancel()
	if err == nil && c.Op != "init" && c.Op != "suggest" && c.Op != "discard" {
		if a.studio.dirty {
			err = a.studio.draft()
		} else if c.Op != "position" {
			os.Remove(a.studio.recovery)
		}
	}
	a.mu.Lock()
	result := a.state()
	a.cancel = nil
	a.status = ""
	a.mu.Unlock()
	if err != nil {
		if errors.Is(err, context.Canceled) {
			result["cancelled"] = true
		} else {
			result["error"] = err.Error()
		}
	}
	if shot != nil {
		result["shot"] = shot
	}
	json.NewEncoder(w).Encode(result)
}

func desktop() error {
	if err := windowsTools(); err != nil {
		return err
	}
	config, err := os.UserConfigDir()
	if err != nil {
		return err
	}
	folder := filepath.Join(config, "ReelSync Studio")
	if err = os.MkdirAll(folder, 0700); err != nil {
		return err
	}
	dir, err := os.MkdirTemp("", "ReelSync-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer listener.Close()
	a := &server{host: listener.Addr().String(), token: "/" + uid() + "/"}
	a.studio = &studio{Engine: engine(dir), recovery: filepath.Join(folder, "Recovery.reelsync"), pick: pick, progress: a.progress}
	httpServer := &http.Server{Handler: a, ReadHeaderTimeout: 5 * time.Second}
	go httpServer.Serve(listener)
	edge, err := browser("http://"+a.host+a.token, filepath.Join(dir, "Edge"))
	if err != nil {
		return err
	}
	err = edge.Wait()
	a.mu.Lock()
	if a.cancel != nil {
		a.cancel()
	}
	a.mu.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	httpServer.Shutdown(ctx)
	if err != nil {
		return fmt.Errorf("Edge closed unexpectedly: %w", err)
	}
	return nil
}
func main() {
	if err := desktop(); err != nil {
		message(err.Error())
	}
}
