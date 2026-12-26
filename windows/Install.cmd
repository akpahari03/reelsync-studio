@echo off
setlocal
cd /d "%~dp0"
if not exist "ReelSync Studio.exe" (
  echo Extract the full ReelSync Studio ZIP before running setup.
  pause
  exit /b 1
)
where.exe ffmpeg.exe >nul 2>&1 && where.exe ffprobe.exe >nul 2>&1 && goto launch
if exist "%LOCALAPPDATA%\Microsoft\WinGet\Links\ffmpeg.exe" if exist "%LOCALAPPDATA%\Microsoft\WinGet\Links\ffprobe.exe" goto launch
if exist "%ProgramFiles%\WinGet\Links\ffmpeg.exe" if exist "%ProgramFiles%\WinGet\Links\ffprobe.exe" goto launch
where.exe winget.exe >nul 2>&1
if errorlevel 1 (
  echo Install or update App Installer from the Microsoft Store, then run Install.cmd again.
  pause
  exit /b 1
)
echo Installing FFmpeg and FFprobe through Windows Package Manager...
winget install --id Gyan.FFmpeg --exact --source winget --accept-package-agreements --accept-source-agreements
if errorlevel 1 (
  echo Installation failed. Check the Windows Package Manager message above.
  pause
  exit /b 1
)
:launch
start "" "%~dp0ReelSync Studio.exe"
