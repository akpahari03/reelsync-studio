package main

import (
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
)

func TestLocalSession(t *testing.T) {
	dir := t.TempDir()
	a := &server{host: "127.0.0.1:12345", token: "/" + uid() + "/", studio: &studio{Engine: engine(dir), recovery: filepath.Join(dir, "Recovery.reelsync")}}
	request := func(method, path, origin string) int {
		r := httptest.NewRequest(method, "http://"+a.host+path, strings.NewReader(`{"op":"init"}`))
		r.Header.Set("Origin", origin)
		r.Header.Set("Content-Type", "application/json")
		response := httptest.NewRecorder()
		a.ServeHTTP(response, r)
		return response.Code
	}
	if request("GET", a.token, "") != 200 || request("POST", a.token+"api", "http://"+a.host) != 200 {
		t.Fatal("Session initialization failed")
	}
	if request("GET", "/api", "") != 404 || request("GET", a.token+"media/../video", "") != 404 || request("POST", a.token+"api", "https://example.com") != 403 {
		t.Fatal("Unexpected access to the local session")
	}
}
