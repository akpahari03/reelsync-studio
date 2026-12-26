# ReelSync Studio for Windows

This preview targets 64-bit Windows 11. It uses Microsoft Edge for the app window, Windows PowerShell for file dialogs, and FFmpeg for local video processing. The build is unsigned.

## First launch

1. Extract the whole ZIP to a folder you own.
2. Double-click **Install.cmd**. If FFmpeg and FFprobe are missing, setup uses Windows Package Manager to install Gyan.FFmpeg. This needs internet access and may prompt for permission. If WinGet is missing, install or update App Installer from the Microsoft Store.
3. For future sessions, open **ReelSync Studio.exe** directly. Keep Microsoft Edge installed. You can edit offline after setup.

## Edit and export

- Choose **New reference** and select a local video of up to five minutes. Select **Add clips** or **Folder** to import up to 200 clips, totaling up to one hour.
- Click the waveform to seek. Use **Add cut here** or **Remove cut** to adjust the timeline. Changing cuts clears the generated edits. Undo restores them.
- Choose your resolution, aspect ratio and number of variations. Select **Generate**. Use the tabs to compare results.
- Select a shot and choose **Replace clip**. ReelSync suggests a start time. Adjust it with the slider. A short clip plays in slow motion when you accept the replacement. Repeated footage can be confirmed when the reuse or duplicate checks flag it.
- Replacements are locked during regeneration. Choose **Apply to all variations** to replace the same shot throughout. Use **Unlock** to release a choice.
- **Export MP4** saves the selected variation. **Export all** writes numbered MP4s into a folder. Choose an empty folder for bulk exports.

## Projects

**Save** creates a linked v2 .reelsync file. **Open** lets you locate any moved media. **Save portable** creates a new .reelsync folder with the reference, clips and edits. Use **Open portable** to select the entire folder. To transfer a project to or from macOS, copy that folder intact. Windows supports the v2 project format.

ReelSync stores a local recovery draft in %APPDATA%\ReelSync Studio. On startup you can restore unsaved changes. Finish saving before closing the window. Use one session at a time.

## Build from source

Use Go 1.26 and FFmpeg with libx264. From the windows folder, run these commands in PowerShell.

```powershell
go vet ./...
go test -v ./...
go build -trimpath -ldflags "-s -w -H=windowsgui" -o "ReelSync Studio.exe" .
```

The executable embeds the interface. The app starts a private session on the loopback interface and uses a temporary Edge profile. Closing the app window ends the session. Source media stays on the computer.

The preview was cross-compiled on macOS. The editing tests ran on macOS, including project exchange with the Swift app. The Windows workflow checks the build, rendering and desktop launch on a Windows runner.
