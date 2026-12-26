//go:build !windows

package main

import (
	"context"
	"errors"
	"fmt"
	"os/exec"
)

func hideWindow(c *exec.Cmd) {}
func windowsTools() error    { return nil }
func message(text string)    { fmt.Println(text) }
func browser(url, profile string) (*exec.Cmd, error) {
	return nil, errors.New("Build for Windows to launch the desktop window")
}
func pick(ctx context.Context, mode, name string) ([]string, error) {
	return nil, errors.New("Windows file picker unavailable")
}
