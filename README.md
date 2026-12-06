# Rip Renamer

macOS app that reads MakeMKV rips of your own DVDs and Blu-rays, recognizes movies and TV episodes, and (from phase 2 on) renames them with scene-style names for a Jellyfin library.

## Status

Phase 1 of 5: scan and analysis.

- Scans the inbox folder (default `/Volumes/Medien3/Rips`) for MKV files, including subfolders.
- Reads length, video, audio, subtitles and chapters with ffprobe.
- Parses the MakeMKV disc name (e.g. `Doctor Who Series 4 Disc 1_t00`) into title, year, season, disc and title number.
- Classifies every title as movie, episode, play-all, duplicate, extra or unknown, with a confidence and its reasons.
- Shows the scene tokens later used for names, e.g. `German.DL.1080p.BluRay.REMUX.AVC.DTS-HD.MA.5.1-boe`.

Nothing is renamed or moved yet.

## Requirements

- Current macOS with Xcode or the Command Line Tools (Swift 6)
- ffprobe: `brew install ffmpeg`

## Build and run

```sh
./test.sh              # unit tests
./build.sh             # builds build/RipRenamer.app
./build.sh install     # also copies it to ~/Applications
```

Build files go to `~/Library/Caches/RipRenamer-build`, outside OneDrive.

Created by Börni (burni2001).
