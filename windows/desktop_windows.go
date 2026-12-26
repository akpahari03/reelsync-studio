package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"unsafe"
)

func hideWindow(c *exec.Cmd) {
	c.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: 0x08000000}
}
func message(text string) {
	title, _ := syscall.UTF16PtrFromString("ReelSync Studio")
	body, _ := syscall.UTF16PtrFromString(text)
	syscall.NewLazyDLL("user32.dll").NewProc("MessageBoxW").Call(0, uintptr(unsafe.Pointer(body)), uintptr(unsafe.Pointer(title)), 0x10)
}
func windowsTools() error {
	dirs := []string{filepath.Join(os.Getenv("LOCALAPPDATA"), "Microsoft", "WinGet", "Links"), filepath.Join(os.Getenv("ProgramFiles"), "WinGet", "Links")}
	for name := range tools {
		path := ""
		var err error
		for _, dir := range dirs {
			candidate := filepath.Join(dir, name+".exe")
			if _, e := os.Stat(candidate); e == nil {
				path = candidate
				break
			}
		}
		if path == "" {
			path, err = exec.LookPath(name + ".exe")
		}
		if err != nil || !filepath.IsAbs(path) {
			return errors.New("FFmpeg is required. Run Install.cmd in the extracted folder to set it up.")
		}
		tools[name] = path
	}
	return nil
}
func browser(url, profile string) (*exec.Cmd, error) {
	for _, root := range []string{"ProgramFiles(x86)", "ProgramFiles", "LOCALAPPDATA"} {
		path := filepath.Join(os.Getenv(root), "Microsoft", "Edge", "Application", "msedge.exe")
		if _, err := os.Stat(path); err == nil {
			c := exec.Command(path, "--app="+url, "--user-data-dir="+profile, "--no-first-run", "--no-default-browser-check", "--disable-background-mode", "--disable-extensions")
			return c, c.Start()
		}
	}
	return nil, errors.New("Microsoft Edge is required to open ReelSync Studio.")
}

const pickerScript = `$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$mode = $env:REEL_DIALOG
if ($mode -in 'folder','portableOpen','exportAll') {
 $dialog = [Windows.Forms.FolderBrowserDialog]::new()
 $dialog.Description = $env:REEL_TITLE
 $dialog.ShowNewFolderButton = $mode -eq 'exportAll'
 if ($dialog.ShowDialog() -eq 'OK') { [Console]::WriteLine($dialog.SelectedPath) }
} else {
 if ($mode -in 'export','save','portable') {
  $dialog = [Windows.Forms.SaveFileDialog]::new()
  $dialog.FileName = $env:REEL_DEFAULT
  $dialog.OverwritePrompt = $true
 } else {
  $dialog = [Windows.Forms.OpenFileDialog]::new()
  $dialog.Multiselect = $mode -eq 'clips'
 }
 $dialog.Title = $env:REEL_TITLE
 $dialog.Filter = $env:REEL_FILTER
 $dialog.RestoreDirectory = $true
 if ($dialog.ShowDialog() -eq 'OK') {
  foreach ($file in $dialog.FileNames) { [Console]::WriteLine($file) }
 }
}
$dialog.Dispose()`

func pick(ctx context.Context, mode, name string) ([]string, error) {
	titles := map[string]string{"reference": "Choose your reference video", "clips": "Add source clips", "folder": "Choose a folder of clips", "open": "Open a linked project", "portableOpen": "Select the entire .reelsync folder", "save": "Save project", "portable": "Name the new portable project folder", "export": "Export the current variation", "exportAll": "Choose a destination folder", "relink": "Locate " + name}
	filter := "Video files|*." + strings.ReplaceAll(formats, " ", ";*.")
	defaultName := "ReelSync.reelsync"
	switch mode {
	case "open", "save", "portable":
		filter = "ReelSync project|*.reelsync"
	case "export":
		filter = "MP4 video|*.mp4"
		defaultName = "ReelSync.mp4"
	}
	exe := filepath.Join(os.Getenv("SystemRoot"), "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
	c := exec.CommandContext(ctx, exe, "-NoLogo", "-NoProfile", "-STA", "-NonInteractive", "-Command", pickerScript)
	c.Env = append(os.Environ(), "REEL_DIALOG="+mode, "REEL_TITLE="+titles[mode], "REEL_FILTER="+filter, "REEL_DEFAULT="+defaultName)
	hideWindow(c)
	data, err := c.Output()
	if err != nil {
		return nil, fmt.Errorf("Windows file picker failed: %w", err)
	}
	if len(data) == 0 {
		return nil, nil
	}
	items := strings.Split(strings.TrimRight(string(data), "\r\n"), "\n")
	for i := range items {
		items[i] = strings.TrimSuffix(items[i], "\r")
	}
	return items, nil
}
