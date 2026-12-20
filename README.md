# pendrive-music

`pendrive.sh` prepares a FAT32 USB stick for an old car stereo (2010 Honda).

The stereo plays files in the order their entries sit in each FAT folder table
(not by name), and it can't display accents. This script copies music without
accents in names and rewrites folder tables in alphabetical order.

Track names keep their `01 - ` prefix so they sort, but the stereo already shows
the position ("01 | 01 - Title"). So every mp3 on the drive gets ID3 tags built
from its path, and the stereo shows the clean title instead:

```
Artist/1978 - Album/02 - Title.mp3  →  title "Title", track 2,
                                       album "1978 - Album", artist "Artist", year 1978
```

## Install

```sh
ln -sfn "$PWD/pendrive.sh" ~/.local/bin/pendrive   # ~/.local/bin must be on PATH
brew install yt-dlp ffmpeg fatsort                 # ffmpeg for tags and `dl`, fatsort for `fatsort`
```

## Usage

The USB drive defaults to `/Volumes/KINGSTON`; override with `PENDRIVE_VOLUME=/Volumes/X`.

| Command | What it does |
|---|---|
| `sync [SRC] [DEST]` | Copy new files/folders from SRC (default: current folder) to DEST (default: the drive), never overwriting; names written accent-free, mp3s tagged |
| `fix-order [DIR]` | Strip accents under DIR (default: the drive), then rewrite every folder table alphabetically |
| `rename [DIR]` | Only strip accents |
| `fatsort [DEVICE]` | Sort FAT tables with fatsort (unmounts the drive, needs sudo) |
| `dl [--skip N...] [-X TEXT]... URL` | Download as mp3 into the current folder. `--skip 4 -3` drops the 4th and last three tracks; `-X "(Remastered)"` strips text from titles |
| `tag [DIR]` | Write ID3 tags (v2.3 + v1) to every mp3 under DIR (default: the drive) from its path. Audio isn't re-encoded; already-correct files are skipped |
| `info [DIR]` | Artists, albums, songs, hours of music and space used, plus free space |
| `help` | Full help |

Typical flow:

```sh
cd ~/Music/pendrive/Artist
pendrive dl --skip -1 "https://www.youtube.com/playlist?list=..."
cd ~/Music/pendrive && pendrive sync
pendrive fix-order
```
