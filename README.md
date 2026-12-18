<p align="center"><img src="docs/icon.png" width="128" alt="RipRenamer icon"></p>

# RipRenamer

RipRenamer is a macOS app for people who rip their own DVDs and Blu-rays with MakeMKV and keep them in a media library (Jellyfin, Plex, Emby, Kodi and others). It reads the rips, works out which movie or episode each file is, and renames and files them with scene-style names. Rips can be started from the app, too.

![RipRenamer main window](docs/screenshot.png)

## Features

**Scan and recognition**
- Scans the inbox folder (including subfolders) for MKV files and reads length, video, audio, subtitles and chapters with ffprobe. The inbox is scanned when the app starts (Settings → Folders → "Scan inbox on launch"); a volume that is not mounted is skipped quietly.
- Reads the MakeMKV disc name (e.g. `Doctor Who Series 4 Disc 1_t00`) into title, year, season, disc and title number. It also copes with labels that carry no clear season or episode title.
- Classifies every title as movie, episode, play-all, duplicate, extra or unknown, with a confidence and the reasons for it. Titles that fit no episode are marked as likely extras.

**Movies and series**
- Movies are looked up on TMDB (title, year, runtime). You can pick another match or set an edition.
- Series are looked up on TheTVDB. When several series share a name (Doctor Who 1963, 2005, 2023), the app asks and shows posters, years and networks. Series that already have a folder in your library are listed first, and your choice is remembered.
- Episode numbers come from several kinds of evidence weighed together: disc order, length against the listed runtime (TMDB's when a key is set), the credits read from the video (OCR) matched with TMDB's episode credits, and key frames compared with the episode stills of TheTVDB and TMDB. Frames are compared where the credits are not clear.
- Specials are found through TheTVDB's "airs before/after season" fields and by length, so a Christmas special in a season box lands on the right S00 episode.
- Aired and DVD order are handled per series. The app learns which one your library uses and warns only when the chosen episode would be numbered differently in the other order.
- The details pane shows the episode still next to the closest frame of the file, so you can check a match by eye. Right-click a file to treat it as movie, episode or extra, or to ignore it.

**Naming and filing**
- Scene-style names, a naming convention that media servers recognize, such as `Doctor.Who.2005.S01E01.Rose.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe.mkv`. In Settings → Naming you choose which parts appear: episode title, edition, language, resolution, source, REMUX, HDR and bit depth, video and audio codec, audio channels and your release group tag.
- Renames in place, or moves files into your library: episodes into the existing series and season folder, movies into the first Movies folder. Copies are verified with SHA-256 and files are never overwritten.
- Every run is written to a journal and can be undone.
- Matching subtitle files move along with their video.

**Ripping with MakeMKV**
- RipRenamer detects MakeMKV and shows it in Settings → Ripping.
- The toolbar can be customized: right-click it (or View → Customize Toolbar…) to reorder, hide or group the buttons with spaces.
- With MakeMKV installed, the toolbar has a Start MakeMKV in Terminal button (File → Start MakeMKV in Terminal…, ⇧⌘R). The rip runs in Terminal with a progress bar, and the same button becomes Stop MakeMKV in Terminal while a rip is running.

**Everything else**
- Stop button (⌘.) for scanning and matching.
- Copy Report (⇧⌘C) copies a text report of the files the app is unsure about: label parsing, tracks, candidates, notes and evidence. It holds file names and metadata only, never API keys.
- Test Recognition on Library Samples (⇧⌘T) checks recognition against your existing library without touching it.
- Checks for updates automatically (can be turned off in Settings).

## Requirements

- macOS 15 or later
- `ffmpeg` and `ffprobe`: `brew install ffmpeg`. ffprobe reads the files; ffmpeg is needed for the frame comparison and the credits.
- MakeMKV (optional), only for ripping from inside the app
- Your own API keys for [TMDB](https://www.themoviedb.org/settings/api) and [TheTVDB](https://thetvdb.com/api-information). Enter them in Settings → Services. They are stored in `~/Library/Application Support/RipRenamer/credentials.json` (folder 0700, file 0600), not in the Keychain, so a new build never triggers a password prompt.

## Install

Download `RipRenamer.dmg` from the latest release, open it and drag RipRenamer to Applications.

The app is signed ad hoc, not notarized. If macOS blocks the first launch, open System Settings → Privacy & Security and click "Open Anyway".

## Build from source

You need Xcode or the Command Line Tools (Swift 6).

```sh
./test.sh              # unit tests
./build.sh             # builds build/RipRenamer.zip and build/RipRenamer.dmg
./build.sh install     # also copies it to ~/Applications
```

Build files, including the app bundle itself, go to `~/Library/Caches/RipRenamer-build`, outside OneDrive; only the zip and the disk image land in `build/`. Don't run `swift build`, `swift test` or `swift run` in the project folder without `--scratch-path`: they would create a `.build` folder of several hundred MB there. Use `./build.sh` and `./test.sh`. The installer-style DMG needs [dmgbuild](https://dmgbuild.readthedocs.io); without it `build.sh` makes a plain disk image.

Developer tool: `swift run --scratch-path ~/Library/Caches/RipRenamer-build ripmatch <stills-folder> <file.mkv>...` prints which still each file's key frames match best; add `--credits` to print the text read in the credits instead. It renames nothing.

## Releases

Upload both `build/RipRenamer.dmg` (the recommended download) and `build/RipRenamer.zip`. Installed versions update from `RipRenamer.zip`, so it must stay a release asset.

## Data sources

- This product uses the TMDB API but is not endorsed or certified by TMDB. [themoviedb.org](https://www.themoviedb.org)
- [Metadata provided by TheTVDB. Please consider adding missing information or subscribing.](https://thetvdb.com/subscribe)

## Credits

Created by Börni (burni2001).
