<p align="center">
  <img src="assets/Home-Radio-Station.png" alt="Home Radio Station icon" width="128">
</p>

# Home Radio Station

Turn your music into your own radio station for phones and the TV around the house.

![Version](https://img.shields.io/badge/version-v1.03-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Home-Radio-Station)

## ✨ Features

Home Radio Station is a PowerShell/WPF tool that plays your own music as one live radio stream on your home network. Every phone, tablet, computer and TV that tunes in hears the same song at the same moment, like a real station. Nothing goes on the internet: no account, no sign-in and no paid services.

- **Stations**: a name, one or more folders (with the folders inside them) and `.m3u`/`.m3u8` playlists, and Shuffle on or off. Shuffle plays every song once before any repeats. It starts with no stations and never picks a folder by itself: **Choose a music folder...** makes your first one from the folder you pick. Make more for Christmas, a party or Sunday morning.
- **Go on air / Off air**, with an **ON AIR** light, the song on air with its cover, how far through it is, and how many are listening. **Skip** ends the song and plays the next.
- **Up next**: the songs coming, which phones see too. **Find a song** (with a Clear button) and press **Add**: it plays ahead of the station's own choices. Move songs up or take them out.
- **A page for phones**: open `http://<your PC>:8170` in any phone's web browser for a big Play/Stop button, the song on air with its picture, a progress bar and Up next. It keeps itself up to date and shows the song on the phone's lock screen. The address is shown in the app with a **Copy** button.
- **For music apps too**: `http://<your PC>:8170/stream.mp3` is an ordinary internet-radio stream (with the song's name as it changes, ICY metadata) for VLC, foobar2000, Winamp and the like.
- **Cast to TV**: finds the Chromecasts on your network (TVs with Chromecast built in, Chromecast sticks, Google/Nest speakers) and plays the station on the one you pick, with its name and picture. **Stop casting** puts the TV back.
- **Listen here** plays the station on the PC itself.
- **Smooth with FFmpeg**: if FFmpeg is on the PC (it finds it by itself), every song is turned into the same 192k MP3 as it plays, so every player is happy, and FLAC, M4A, OGG, OPUS, WAV and WMA files can be on the station too. Without it, MP3 files are sent as they are.
- **Home network only**: the page and the stream only answer devices on your home network. No admin rights are needed to run it.
- **Light, dark or the same as Windows**, slim scroll bars, Help (F1) and About. It remembers the window's size and place.

## 🖼️ Screenshots

![Home Radio Station on air, with two listening](docs/screenshots/main-window.png)

![The dark look](docs/screenshots/main-window-dark.png)

<p align="center"><img src="docs/screenshots/phone-page.png" alt="The page phones open" width="300"> <img src="docs/screenshots/phone-page-dark.png" alt="The page phones open, dark" width="300"></p>

*The songs, artists and covers in the screenshots are made up.*

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later. It also runs in PowerShell 7.
- Your music as MP3 files, or any common kind with [FFmpeg](https://ffmpeg.org/) installed (optional, free: `winget install Gyan.FFmpeg`).
- Phones, computers and TVs on the same home network as the PC. Your firewall must let them reach port 8170: Help says how (ESET and Windows Firewall).

## 📦 Installation

1. Download `Home-Radio-Station-v1.03.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Home Radio Station.cmd** in the unzipped folder. It makes a **Home Radio Station** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Home Radio Station.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry, runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Home Radio Station v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Home Radio Station.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

`tools\Make-Icon.ps1 -Colour '#RRGGBB'` draws the icon in the app's colour; it isn't part of the release.

## 🚀 Usage

1. Start Home Radio Station (the shortcut, the Start menu, or **Home Radio Station.cmd**).
2. The first time, press **Choose a music folder...** on the left and pick a folder of music: it becomes your first station. Then press **Go on air** (it lights up once the station's songs are found).
3. On a phone, open the address shown top right (such as `http://192.168.1.20:8170`) in the web browser and press **Play**. Or press **Cast to TV**, pick the TV and press **Play on it**.
4. Find a song on the right and press **Add** to play it next. **Skip** moves on.
5. Press **Off air** (or close the app) to stop.

If a phone can't reach the page, the firewall on the PC is keeping it out: Help explains the rule to add.

## ⚙️ Configuration

**Settings** has the port (8170 unless something else uses it), where FFmpeg is and whether to use it, going on air when the app starts, and the look (Light, Dark or the same as Windows). Settings stays open after Save.

**Where settings live:** your settings and stations are in `%APPDATA%\Home Radio Station\` (`settings.json` and `stations.json`). They stay on your PC and are never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch them. Your music is only read, never changed.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

FFmpeg is a trademark of Fabrice Bellard; Chromecast is a trademark of Google LLC. Neither is part of this tool.

Created by Jason Rhodes, built with Claude (Anthropic).
