# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.04] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Getting started, Listening, Stations, Firewall and More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.03] - 2026-12-26

### Changed
- Easier-to-see scrollbars in the light look: the scrollbar handle is now a darker shade, so it stands out from the window behind it. The dark look is unchanged.

### Fixed
- The app now starts in PowerShell 7 as well as Windows PowerShell 5.1 (its shortcut still uses 5.1). Before, PowerShell 7 stopped it at once with a message about "System.Collections.Concurrent". In PowerShell 7, **Listen here** plays the station with WPF's own player, as Windows' newer media player can't be used from there.

## [1.02] - 2026-12-26

### Fixed
- **Cast to TV** could stay on "Connecting" for ever if the TV or speaker took the connection but never answered. Now it gives up after 15 seconds, says "Couldn't reach ..." (check it's switched on and on the same network) and writes a line in the log.

### Changed
- Tidy-up behind the scenes: the places where the app quietly carries on after a harmless hiccup (for example a picture that isn't really a picture) are now explained in the code. Nothing changes in how the app works.

## [1.01] - 2026-12-25

### Changed
- **Help** now names every button: Copy stream link, Look again, Remove folder or playlist and Go on air when the app starts.

## [1.00] - 2026-12-16
First release.

### Added
- Stations: a name, folders and .m3u/.m3u8 playlists, Shuffle (every song once before repeats) or in order; New / Edit / Remove. Starts with no stations: "Choose a music folder..." makes the first one from a folder you pick (no folder is picked for you); Go on air waits until a station has songs.
- Go on air / Off air with an ON AIR light, the song on air with its cover and progress, the number listening, and Skip.
- Up next (moves up, removes) and Find a song (Clear button, Esc, Enter adds the first) to add songs ahead of the station's own.
- One shared live stream on port 8170 (no admin rights): every listener hears the same point, paced in real time, with a 2-second start so players begin at once. Home network only.
- Phone page at / in the app's colour (light or dark as the phone is): big Play/Stop, song, artist, cover, progress, Up next, lock-screen details; /stream.mp3 with ICY song titles for music apps; /now (JSON) and /art (cover from the song's tags or cover.jpg/folder.jpg).
- FFmpeg (found by itself, or picked in Settings) turns every song into constant 192k 44.1 kHz stereo MP3 and adds FLAC, M4A, OGG, OPUS, WAV and WMA; without it MP3 frames are sent as they are, tags left out.
- Listen here (plays the station on the PC) and Cast to TV (finds Chromecasts, plays the stream on one as live audio with the station's name and picture, Stop casting).
- Help on the firewall (ESET and Windows Firewall rules for port 8170; the app never changes firewall settings).
- Midnight colour (#1F2A44, a lighter midnight blue in the dark look), Light / Dark / Follow Windows, slim scroll bars, a solid multi-size taskbar icon (a radio mast sending out waves), "Home Radio Station v1.00" in the title bar, Help (F1), About, Settings that stay open after Save, Windows 11 folder picker, and a window that remembers its size and place.
- Settings and stations in %APPDATA%\Home Radio Station.
