<p align="center"><img src="assets/logo.png" width="128" alt="osu! beatmap browser logo"></p>

# osu! beatmap browser

A lightweight beatmap search and downloader for **osu! stable**, for players without osu!direct.

It runs as a separate window and never touches the game client, so there is no risk to your account.

![osu! beatmap browser](docs/screenshot.png)

Also check out [osu! skin studio](https://github.com/FirdausYudha/Osu-Skin-Studio): build your own osu! skin from the skins you have.

## Features

- Search by title, artist, mapper or tags (empty search shows the newest maps)
- Sort by **Newest**, **Most played**, **Most favourited** or **Recently updated**
- **Featured Artist only** toggle for maps of officially licensed songs
- Filter by **mode** (osu! / taiko / catch / mania), **status** (ranked, loved, qualified, pending, graveyard) and **star rating**
- Difficulty chips colored by star rating, with CS / AR / OD / HP shown under each (only the stats that matter for that mode)
- Song preview, cover art, BPM and length
- One-click download with progress, straight into your Songs folder
- Optional instant import: hands the `.osz` to osu! so the map shows up without pressing F5
- Marks maps you already have as **In library**. Maps you add or remove elsewhere are picked up when you come back to the window, or with the refresh button next to **Change...** (F5)
- **Delete maps you have** with the bin button next to **In library**. It asks first and moves the whole set to the Recycle Bin; press F5 in osu! song select afterwards
- Light on resources: idle at 0% CPU and below-normal process priority, so it won't steal frames from osu!

## Requirements

Windows 10 or 11. Nothing to install: it uses the PowerShell 5.1 and WPF that ship with Windows.

## Usage

1. Download the zip from **Releases** (or clone this repo) and extract it anywhere. Inside your osu! folder works too.
2. Double-click `osu-beatmap-browser.exe`, or `osu-search.bat` if you cloned the repo.
   Keep the exe next to `osu-search.ps1` and the `assets` folder: it is only a launcher for the script.
3. On first run it looks for your Songs folder automatically (`%LOCALAPPDATA%\osu!\Songs`, or next to the script). If it can't find it, it asks you to pick one.
   You can change it anytime with **Change...** at the bottom right; the choice is saved in `settings.txt`.

If Windows blocks the script after downloading, right-click `osu-search.ps1` > Properties > tick **Unblock**.
The exe isn't code-signed, so SmartScreen may warn the first time: click **More info > Run anyway**, or use `osu-search.bat`.

## Updates

The app updates itself from this repository when it starts: it compares its files with the newest version on GitHub and downloads only what changed, in the background. **Update** at the top right then says **Restart to update**. That button also checks right away, and has the switch to turn automatic updates off.

Every file is checked before anything is replaced, and the old version is kept in `backups`. If something fails, the old version stays. Your beatmaps and settings are never touched. Changes you made to the program's own files are replaced (find them in `backups`). In a Git clone it never overwrites files: use `git pull`. The exe only starts the script, so it isn't updated.

## How it works

Search and downloads go through the [osu.direct](https://osu.direct) beatmap mirror (unofficial, not run by ppy).
If the mirror is down, searching and downloading stop working until it is back.

## Building the exe

Run `powershell -ExecutionPolicy Bypass -File tools\build-exe.ps1`. It compiles `tools/launcher.cs` with the C# compiler built into Windows and embeds `assets/icon.ico`. The source is ~20 lines, so you can see exactly what the exe does.

## Updating the screenshot

Run `powershell -ExecutionPolicy Bypass -File tools\screenshot.ps1`. It opens the app, waits for maps to load, saves `docs/screenshot.png` and closes the app.

## Disclaimer

Not affiliated with osu! or ppy Pty Ltd. Beatmaps belong to their mappers and artists.
