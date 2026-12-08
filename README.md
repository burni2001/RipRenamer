# RipRenamer

macOS app that reads MakeMKV rips of your own DVDs and Blu-rays, recognizes movies and TV episodes, and (from phase 2 on) renames them with scene-style names for a Jellyfin library.

## Status

Phase 3 of 5: movies (TMDB) and episodes (TheTVDB) are matched and renamed.

- Scans the inbox folder (default `/Volumes/Medien3/Rips`) for MKV files, including subfolders.
- Reads length, video, audio, subtitles and chapters with ffprobe.
- Parses the MakeMKV disc name (e.g. `Doctor Who Series 4 Disc 1_t00`) into title, year, season, disc and title number.
- Classifies every title as movie, episode, play-all, duplicate, extra or unknown, with a confidence and its reasons.
- Shows the scene tokens later used for names, e.g. `German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe`.

- Movies: looks up each movie on TMDB (title, year, runtime), lets you pick another match or set an edition, and renames it to `<scene name> [tmdbid-N]/<scene name>.mkv` inside the scanned folder. Matching subtitle files move along.
- Every run is logged in `~/Library/Application Support/RipRenamer/Journal` and can be undone. Existing files are never overwritten.

- Episodes: finds the series on TheTVDB. When several series share a name (Doctor Who 1963, 2005, 2023), the app asks and shows posters, years and networks; series that already have a folder in your library (e.g. `Doctor Who (2005)`) are listed first or picked directly. The choice is remembered.
- Episode numbers are found by weighing several kinds of evidence at once: the credits read in the video ("Written by", "Directed by" and the cast, matched with TMDB's episode credits), disc order (only a hint), length (±3 min) against the episode runtime (from TMDB when a TMDB key is set, else TheTVDB), and the key frames of the file (one every 2 seconds, skipping recap and trailer) compared with the episode stills of TheTVDB and TMDB. Frames are only compared when the credits are not clear. A special on a disc or titles in the wrong order don't shift the other episodes. Files are renamed in place to e.g. `Doctor.Who.2005.S01E01.Rose.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe.mkv`. Episode titles are German when the rip has German audio.
- The details pane shows TheTVDB's still next to the closest frame of the file, to check a match by eye. Frame comparison needs `ffmpeg` next to `ffprobe` and can be turned off in Settings.
- Right-click a file to treat it as movie, episode or ignore it.
- API keys (TMDB, TheTVDB) are stored in `~/Library/Application Support/RipRenamer/credentials.json` (folder 0700, file 0600), not in the Keychain, so a new build never triggers a password prompt. On first start the old Keychain entries are read once and copied over; they are not deleted.
- **Copy Report** (toolbar, or ⇧⌘C) copies a text report of the files the app didn't recognize or isn't sure about: label parsing, tracks, classification, candidates, notes and the evidence used. Paste it into a bug report or chat. It contains file names and metadata only, never API keys. Right-click gives a report for the selected files, and the toolbar menu one for all files.

- **Test Recognition on Library Samples** (menu, ⇧⌘T) benchmarks recognition against your existing library: it picks 3 random seasons, up to 8 episodes each, ignores the file names, and uses the `SxxExx` in the file name as the answer key. Renaming is disabled during the test.

Moving into the library folders (phase 4) follows.

## Developer tool

`swift run ripmatch <stills-folder> <file.mkv>...` prints which still each file's key frames match best; `swift run ripmatch --credits <file.mkv>...` prints the text read in the credits. Stills are named `<episode-id>.jpg`, as in `~/Library/Caches/RipRenamer/Stills`. It renames nothing.

## Data sources

- This product uses the TMDB API but is not endorsed or certified by TMDB. [themoviedb.org](https://www.themoviedb.org)
- [Metadata provided by TheTVDB. Please consider adding missing information or subscribing.](https://thetvdb.com/subscribe)

## Requirements

- Current macOS with Xcode or the Command Line Tools (Swift 6)
- ffprobe: `brew install ffmpeg`

## Install

Download `RipRenamer.dmg` from the latest release, open it and drag RipRenamer to Applications.

## Build and run

```sh
./test.sh              # unit tests
./build.sh             # builds build/RipRenamer.app, RipRenamer.zip and RipRenamer.dmg
./build.sh install     # also copies it to ~/Applications
```

Build files go to `~/Library/Caches/RipRenamer-build`, outside OneDrive.

Created by Börni (burni2001).

## Releases

Upload both `build/RipRenamer.dmg` (the recommended download) and `build/RipRenamer.zip`. Installed versions update from `RipRenamer.zip`, so it must stay a release asset.
