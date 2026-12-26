# ReelSync Studio v2

ReelSync Studio matches your footage to the cuts and audio of a reference video. It runs locally. Select a reference, add clips or a folder, then generate and preview three edits.

**Windows 11 x64 preview** · [Download the ZIP](https://github.com/akpahari03/reelsync-studio/releases/download/v2.0.0-windows.1/ReelSync-Studio-Windows-x64.zip) · [Setup and build instructions](windows/README.md)

Extract the ZIP and run **Install.cmd**. It installs FFmpeg if needed and launches ReelSync in a Microsoft Edge app window. The preview is unsigned. The [Windows build, export tests and desktop launch check](https://github.com/akpahari03/reelsync-studio/actions/runs/51985154847) passed on GitHub Actions.

To move an edit between Windows and macOS, save a portable v2 project and copy the entire .reelsync folder.

**New in v2** · Replace individual shots, lock your choices during regeneration, and save projects with all variations and imported footage. [Install v2](#install-on-a-mac) · [v2.0.0 release](https://github.com/akpahari03/reelsync-studio/releases/tag/v2.0.0) · [v1.0.0 release](https://github.com/akpahari03/reelsync-studio/releases/tag/v1.0.0)

## See ReelSync in action

[**Watch the 24-second demo**](https://cdn.jsdelivr.net/gh/akpahari03/reelsync-studio@c3027d00e92290bf6c65da7b2c3f1d7165ff354f/docs/reelsync-demo.mp4) · [Download MP4](https://github.com/akpahari03/reelsync-studio/raw/refs/heads/main/docs/reelsync-demo.mp4) · Silent video with captions

See how ReelSync turns six sample clips into three edits that follow the same ten shots in an eight-second reference. The demo uses generated mountain biking footage.

[![ReelSync Studio on macOS showing six imported clips, a ten-shot timeline and the second of three variations](docs/reelsync-studio.jpg)](https://cdn.jsdelivr.net/gh/akpahari03/reelsync-studio@c3027d00e92290bf6c65da7b2c3f1d7165ff354f/docs/reelsync-demo.mp4)

<details>
<summary>Play the demo in this README</summary>

![ReelSync imports clips, matches the reference cuts, previews three variations and offers MP4 export.](docs/reelsync-demo.webp)

</details>

## Install on a Mac

On macOS 14 or later, open **Terminal** and paste this command. The [installer](install.sh) builds v2 from source, installs it as `~/Applications/ReelSync Studio v2.app` and opens it. You can keep v1 installed alongside it.

```bash
installer=$(mktemp) && curl -fsSL https://raw.githubusercontent.com/akpahari03/reelsync-studio/main/install.sh -o "$installer" && bash "$installer"
```

The script reuses tools you already have. If needed, it starts Apple's Command Line Tools installer and installs FFmpeg and FFprobe using Homebrew on Apple silicon or MacPorts on Intel and macOS 14. Approve the macOS prompts and enter your administrator password if asked. The first build can take several minutes.

The standalone installer downloads the v2.0.0 build sources from GitHub Releases and checks their SHA-256 digest before building. If you already have the repository, run `bash install.sh` in its folder to build that copy. Running the installer again opens your existing v2 installation. To rebuild v2, first move the existing v2 app out of `~/Applications`.

## Build manually

For a local build in `build/`, use a recent version of Apple's Command Line Tools or Xcode. The automated checks run on macOS 15 using Xcode 16.4 on Apple silicon and Intel.

1. Open **Terminal**. If you need Apple's command line tools, run `xcode-select --install` and let the installation finish.
2. Install the video tools for your Mac. Check **Apple menu → About This Mac** for the chip or processor.

   | Mac | Install the package manager | Run in Terminal |
   | --- | --- | --- |
   | Apple silicon (M-series) | [Homebrew](https://brew.sh/) | `brew install ffmpeg` |
   | Intel | [MacPorts](https://www.macports.org/install.php) for your macOS version | `sudo port install ffmpeg7` |

   The build checks for FFmpeg, FFprobe and the libx264 encoder. It looks in `/opt/homebrew/bin`, `/usr/local/bin` and `/opt/local/bin` in that order. MacPorts can supply `ffmpeg7` and `ffprobe7`. A previous FFmpeg installation in an earlier directory takes priority.

3. Download the [v2.0.0 source ZIP](https://github.com/akpahari03/reelsync-studio/archive/refs/tags/v2.0.0.zip) and unzip it. In Terminal, type `cd ` with a space, drag the extracted folder into the window and press Return. Run these commands from the folder containing `build.sh`.

   ```bash
   bash build.sh
   open "build/ReelSync Studio.app"
   ```

   You can also use `git clone https://github.com/akpahari03/reelsync-studio.git` and `cd reelsync-studio` to work from the repository. Use `git switch --detach v1.0.0` to return to the first release.

## Create a reel

1. Choose a local reference video. The app analyzes visual cuts and audio onsets. The waveform shows estimated beat markers. Use **Edit cuts** to correct any missed or extra cuts.
2. Add your clips or a folder. The app ranks candidate moments by sharpness, exposure and motion. It can reuse different parts of one clip and avoids overlapping selections and visually similar frames. For more variety, use several clips with ample footage.
3. Click **Generate 3 Variations**. The default output is an H.264 MP4 with the reference aspect ratio, a 1080-pixel short edge and the reference audio. The app uses the reference frame rate and hard cuts. It tries VideoToolbox first and falls back to libx264.
4. Preview the variations and use **Export** to save one or all of them. Changing the footage, cuts or preferences clears the previews. Export your favorites before closing the project.

## Edit shots and save projects in v2

Select a variation and click a shot on the timeline. Choose **Replace clip**, select imported footage, then preview the suggested excerpt. Adjust the start time or use the offered slow motion for a short clip. **Apply to all variations** uses the same excerpt in every version. Confirm any repeated footage you want to keep.

Manual replacements lock automatically. Click the lock to let **Regenerate** change the shot again. Use ⌘Z and ⇧⌘Z to undo and redo shot edits.

**Project → Save Project** saves the reference and source paths, cut positions, preferences, all shot choices and your last position in a `.reelsync` file. **Open Project** also reads v1 templates. If media has moved, choose the new location when prompted. After an unexpected quit, you can recover a local draft.

**Save Portable Copy** creates a separate `.reelsync` folder containing the project and copies of the original videos. Move the entire folder and select it in **Open Project**.

## Input limits and troubleshooting

- Use regular local files. Supported extensions include MP4, MOV, M4V, MKV, AVI, WebM, HEVC, MTS, M2TS, MPG and MPEG. Preview playback also depends on macOS codec support.
- References can run up to five minutes with 300 shots. Each source clip can run up to 30 minutes, with up to 200 clips and one hour of source footage in a project. Videos must fit within 8192 pixels on either axis, 33,554,432 pixels per frame and a 4:1 aspect ratio.
- The app uses temporary disk space for previews. Cancel a render with **Cancel**. If a clip is too short or there is too little distinct footage, add more clips or adjust the reuse settings.
- If the build reports missing tools, confirm the installation above and check for another FFmpeg installation taking priority. Intel builds use `x86_64`. On Apple silicon, use a native Terminal session.

## Development

Run `bash Tests/run.sh` after installing the dependencies. The test generates temporary videos and an audio test signal. It checks the cut positions, distinct selections, frame counts, AAC packets, silent portrait output and rejection of invalid inputs. No personal footage is needed.

The SwiftUI interface is in `Interface.swift` and `TimelineView.swift`. `Studio.swift` manages projects and previews. `LocalFiles.swift` validates imports and templates. `Media.swift` runs FFmpeg and FFprobe, `Analysis.swift` detects cuts and audio events, and `Editing.swift` selects and renders the shots.

## License

ReelSync Studio's source is available under the [MIT license](LICENSE). [FFmpeg](https://ffmpeg.org/legal.html) and its codecs are separate dependencies with their own licenses. They are installed separately by the user.
