#!/usr/bin/env bash
# pendrive.sh — prepare a FAT32 USB stick for an old car stereo (2010 Honda).
#
# The stereo plays files in the order their entries sit in each FAT folder
# table (not by name), and it can't display accents.
#
# VOLUME = the USB drive: /Volumes/KINGSTON (override: PENDRIVE_VOLUME=/Volumes/X)
#
# Commands:
#   sync [SRC] [DEST]   copy new files/folders from SRC (default: current folder)
#                       to DEST (default: VOLUME), never overwriting existing
#                       ones; names written accent-free, mp3s tagged (see tag)
#   fix-order [DIR]     strip accents from names under DIR (default: VOLUME), then
#                       rewrite every folder table in alphabetical order
#   rename [DIR]        only strip accents from names under DIR (default: VOLUME)
#   fatsort [DEVICE]    sort the FAT tables with fatsort (default: VOLUME's device;
#                       unmounts it, sudo)
#   dl [--skip N...] [-X|--strip TEXT]... URL [yt-dlp options]
#                       download as mp3 (yt-dlp -t mp3) into the current folder;
#                       --skip drops playlist tracks: 4 = the 4th track,
#                       -1 = the last one, -3 = the last three
#                       e.g. --skip 4 -3   or   --skip 4,-3
#                       -X, --strip removes TEXT from song titles (repeatable)
#                       e.g. --strip "- Genesis" -X "(Remastered)"
#   tag [DIR]           write ID3 tags (v2.3 + v1) to every mp3 under DIR
#                       (default: VOLUME), taken from its path, accent-free:
#                       Artist/1978 - Album/02 - Title.mp3 → title "Title",
#                       track 2, album "1978 - Album", artist, year 1978
#                       (the stereo then shows "Title", not "02 - Title")
#   info [DIR]          artists, albums, songs (.mp3), hours of music and space
#                       used under DIR (default: current folder), and the free
#                       space here and on VOLUME
#   help                show this help
#
# Typical use:
#   pendrive dl --skip -1 "https://www.youtube.com/playlist?list=..."
#   cd ~/Music/pendrive && pendrive sync
#   pendrive fix-order
set -euo pipefail
export LC_ALL=C   # byte-order sort: "01_" < "02_" < "10_", no locale surprises
VOLUME=${PENDRIVE_VOLUME:-/Volumes/KINGSTON}

# ---------- output: everything this script says is tagged "♪ pendrive" ----------
# so it stands out from yt-dlp/mv output. Colors only when printing to a terminal.
if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
  C_TAG=$'\e[1;35m' C_DIM=$'\e[2m' C_OK=$'\e[1;32m' C_WARN=$'\e[1;33m' C_ERR=$'\e[1;31m' C_OFF=$'\e[0m'
else
  C_TAG='' C_DIM='' C_OK='' C_WARN='' C_ERR='' C_OFF=''
fi
TAG="${C_TAG}♪ pendrive${C_OFF}"
say()  { echo "$TAG ${C_DIM}│${C_OFF} $*"; }
warn() { echo "$TAG ${C_WARN}!${C_OFF} $*" >&2; }
die()  { echo "$TAG ${C_ERR}✗ $*${C_OFF}" >&2; exit 1; }
banner() { echo "$TAG ${C_DIM}▸${C_OFF} ${C_TAG}$1${C_OFF}"; }   # start of a command
done_msg() { echo "$TAG ${C_OK}✓ $*${C_OFF}"; }                   # end of a command
usage() { awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; }

confirm() {
  read -rp "$TAG ${C_DIM}│${C_OFF} Type YES to continue: " ok
  [[ $ok == YES ]] || die "aborted"
}

check_dir() {
  [[ -d ${1:-} ]] || die "'${1:-}' is not a directory (see: pendrive help)"
  local real
  real=$(cd "$1" && pwd -P)   # resolve ".", "..", symlinks before comparing
  [[ $real != / && $real != "$(cd "$HOME" && pwd -P)" ]] || die "refusing to run on $real"
}

# ---------- helpers ----------

# The drive must be plugged in for commands that default to it.
need_volume() {
  [[ -d $VOLUME ]] || die "$VOLUME isn't mounted. Plug in the drive (or set PENDRIVE_VOLUME)."
}

# KB → "12.3 MB" / "4.56 GB"
human() { awk -v k="$1" 'BEGIN { if (k >= 1048576) printf "%.2f GB", k / 1048576; else printf "%.1f MB", k / 1024 }'; }

# "free total mountpoint" (KB) for the filesystem holding $1
disk_info() { df -Pk "$1" | awk 'NR == 2 { m = $6; for (i = 7; i <= NF; i++) m = m " " $i; print $4, $2, m }'; }

# Plain-ASCII version of a name: decompose (ó → o + accent mark), drop the marks,
# curly quotes/dashes → plain ones, delete other non-ASCII (¿ ¡ …) and the
# characters FAT can't store (? " * : < > | \), then trim leftover spaces
# ("Piano Bar ¿?" -> "Piano Bar"). Slashes are kept, so it also works on paths.
ascii() {
  perl -CSA -MUnicode::Normalize -e '$_ = NFD($ARGV[0]); s/\p{Mn}//g;
    tr/\x{2018}\x{2019}\x{2013}\x{2014}/\x27\x27\-\-/;
    s/[^\x20-\x7e]//g; s/[?"*:<>|\\]//g;
    s/  +/ /g; s{ +(?=/|$|\.[^./ ]+$)}{}g; s{(?<=/) +|^ +}{}g;   # tidy spaces left behind
    print' "$1"
}

# macOS's FSKit FAT driver lists names decomposed (NFD: "u" + umlaut mark) but
# rename only finds them in the form stored on disk (often composed, NFC: "ü").
# So if mv fails, retry with the name converted to NFC.
mv_to() {
  local src=$1 dst=$2 nfc
  mv "$src" "$dst" 2>/dev/null && return
  nfc=$(iconv -f UTF-8-MAC -t UTF-8 <<<"$src" 2>/dev/null) || nfc=$src
  mv "$nfc" "$dst"
}
mv_into() { mv_to "$1" "$2/"; }

# Remove macOS ._ metadata files, which some stereos try to play.
clean_dotfiles() { find "$1" -name '._*' -type f -delete 2>/dev/null || true; }

# ---------- rename: strip accents in place ----------
strip_accents() {
  local path dir base new
  # -depth: rename a folder's contents before the folder itself
  while IFS= read -r -d '' path; do
    dir=${path%/*} base=${path##*/}
    new=$(ascii "$base")
    if [[ $new == "$base" || -z $new ]]; then continue; fi
    # rename from inside the folder so only the file's own name has to match
    if (cd "$dir" && [[ ! -e $new ]] && mv_to "$base" "$new"); then
      say "renamed: $base -> $new"
    else
      warn "skipped: $path (\"$new\" already exists or rename failed)"
    fi
  done < <(find "$1" -depth -mindepth 1 ! -path '*/.*' -print0)
}

cmd_rename() {
  local root=${1:-}
  [[ -n $root ]] || { need_volume; root=$VOLUME; }
  root=${root%/}
  check_dir "$root"
  say "This will remove accents from every file/folder name under $root."
  confirm
  strip_accents "$root"
  done_msg "Done."
}

# ---------- tags: ID3 built from the path ----------
# rel = path under the library/drive root. Layout Artist/[YYYY - ]Album/[NN - ]Title.mp3;
# Artist/Title.mp3 works too. Track prefix = 1-3 digits, so "2015 - Fugue State.mp3"
# (a whole album as one file) keeps its year in the title.
# Sets T_TITLE T_TRACK T_ALBUM T_ARTIST T_YEAR (empty = not written).
tags_for() {
  local rel base parts n
  rel=$(ascii "$1") base=${rel##*/} T_TRACK='' T_ALBUM='' T_ARTIST='' T_YEAR=''
  base=${base%.*}
  if [[ $base =~ ^([0-9]{1,3})\ -\ (.+)$ ]]; then
    T_TRACK=$((10#${BASH_REMATCH[1]})) base=${BASH_REMATCH[2]}
  fi
  T_TITLE=$base
  IFS=/ read -ra parts <<<"$rel"
  n=${#parts[@]}
  if ((n == 2)); then T_ARTIST=${parts[0]}; fi   # Artist/Title.mp3
  if ((n >= 3)); then T_ALBUM=${parts[n-2]} T_ARTIST=${parts[n-3]}; fi
  if [[ $T_ALBUM =~ ^([0-9]{4})\ -\  ]]; then T_YEAR=${BASH_REMATCH[1]}; fi
}

# Copy mp3 $1 to $2 with tags from rel path $3. Audio is copied, not re-encoded;
# every old tag (YouTube description, lyrics, cover) is dropped.
write_tagged() {
  tags_for "$3"
  ffmpeg -nostdin -v error -y -i "$1" -map 0:a -c copy -map_metadata -1 -map_chapters -1 \
    -fflags +bitexact -id3v2_version 3 -write_id3v1 1 \
    -metadata "title=$T_TITLE" -metadata "track=$T_TRACK" -metadata "album=$T_ALBUM" \
    -metadata "artist=$T_ARTIST" -metadata "date=$T_YEAR" -f mp3 "$2"
}

need_ffmpeg() { command -v ffmpeg >/dev/null || die "ffmpeg not installed (brew install ffmpeg)"; }

is_mp3() { [[ $(tr '[:upper:]' '[:lower:]' <<<"${1##*.}") == mp3 ]]; }

cmd_tag() {
  local root=${1:-} file rel want have tmp n=0 kept=0
  [[ -n $root ]] || { need_volume; root=$VOLUME; }
  root=${root%/}
  check_dir "$root"; need_ffmpeg
  root=$(cd "$root" && pwd)   # absolute: "." would match -name ".*" below and be pruned
  say "This will rewrite the ID3 tags of every mp3 under $root, from its path."
  warn "Don't unplug mid-run: the file being written would be left broken (re-sync it)."
  confirm
  tmp=$(mktemp)
  while IFS= read -r -d '' file; do
    rel=${file#"$root"/}
    tags_for "$rel"
    want=$(printf '%s\n' "TAG:album=$T_ALBUM" "TAG:artist=$T_ARTIST" "TAG:date=$T_YEAR" \
             "TAG:title=$T_TITLE" "TAG:track=$T_TRACK" | grep -v '=$' | sort)
    have=$(ffprobe -v error -show_entries format_tags=title,track,album,artist,date \
             -of default=nw=1 "$file" | sort)
    if [[ $want == "$have" ]]; then kept=$((kept + 1)); continue; fi   # already right
    write_tagged "$file" "$tmp" "$rel" || { warn "failed: $rel"; continue; }
    # write back into the same file (not mv): keeps its place in the FAT folder table
    cat "$tmp" > "$file"
    say "tagged: $rel"
    n=$((n + 1))
  done < <(find "$root" -name '.*' -prune -o -type f -iname '*.mp3' -print0 | sort -z)
  rm -f "$tmp"
  clean_dotfiles "$root"
  done_msg "$n file(s) tagged, $kept already up to date."
}

# ---------- sync: copy what's missing, never overwrite ----------
# Like `rsync -r --ignore-existing`, but compares against the accent-free name
# so "Fito Páez" on the Mac matches "Fito Paez" already on the drive.
cmd_sync() {
  local src=${1:-.} dest=${2:-} file rel name out n=0 cp=(cp)
  src=${src%/}
  [[ -n $dest ]] || { need_volume; dest=$VOLUME; }
  dest=${dest%/}
  check_dir "$src"; check_dir "$dest"; need_ffmpeg
  say "Syncing $src → $dest"
  [[ $(uname) == Darwin ]] && cp+=(-X)   # -X: don't create ._ metadata files

  # sorted, so new folders are written to the drive in order
  while IFS= read -r -d '' file; do
    rel=${file#"$src"/}
    name=$(ascii "$rel")   # accent-free folder and file names
    out=$dest/$name
    [[ -e $out ]] && continue
    mkdir -p "${out%/*}"
    if is_mp3 "$out"; then
      write_tagged "$file" "$out" "$name" || { rm -f "$out"; die "couldn't copy $rel"; }
    else
      "${cp[@]}" "$file" "$out"
    fi
    say "copied: $name"
    n=$((n + 1))
  done < <(find "$src" -type f ! -path '*/.*' -print0 | sort -z)

  clean_dotfiles "$dest"
  done_msg "$n new file(s) copied."
  [[ $n -eq 0 ]] || say "Now run: pendrive fix-order $dest"
}

# ---------- fix-order: move out, move back in order ----------
# Moving a file to another dir on the same FS is a rename → it gets a new
# directory entry. Emptying a folder and moving items back one at a time
# makes the FAT driver write entries in the exact order we move them.
sort_dir() {
  local dir=$1 tmp entry old
  tmp=$(mktemp -d "$dir/.sorttmp.XXXXXX")   # same filesystem → mv is a cheap rename

  # 0) recover files stranded by an earlier interrupted run
  for old in "$dir"/.sorttmp.*/; do
    if [[ -d $old && ${old%/} != "$tmp" ]]; then
      for entry in "$old"*; do
        if [[ -e $entry ]]; then mv_into "$entry" "$tmp"; fi
      done
      rm -f "$old"._* && rmdir "$old"
    fi
  done

  # 1) move everything (except our temp dir and hidden junk) out
  for entry in "$dir"/*; do
    if [[ -e $entry && $entry != "$tmp" ]]; then mv_into "$entry" "$tmp"; fi
  done

  # 2) move back strictly in alphabetical order (glob is sorted under LC_ALL=C)
  for entry in "$tmp"/*; do
    if [[ -e $entry ]]; then mv_into "$entry" "$dir"; fi
  done
  rm -f "$tmp"/._*   # macOS metadata files created during the moves
  rmdir "$tmp"

  # 3) recurse into subfolders
  for entry in "$dir"/*/; do
    if [[ -d $entry ]]; then sort_dir "${entry%/}"; fi
  done
}

cmd_fix_order() {
  local root=${1:-}
  [[ -n $root ]] || { need_volume; root=$VOLUME; }
  root=${root%/}
  check_dir "$root"
  say "This will remove accents from every file/folder name under $root,"
  say "then move every file out and back in alphabetical order."
  warn "Back up the drive first if the files exist nowhere else."
  confirm
  strip_accents "$root"   # rename first: sorting must use the final names
  sort_dir "$root"
  clean_dotfiles "$root"
  sync
  done_msg "Done. Eject the drive properly before unplugging."
}

# ---------- fatsort: sort the FAT tables directly ----------
cmd_fatsort() {
  local dev=${1:-}
  if [[ -z $dev ]]; then
    need_volume
    dev=$(df -P "$VOLUME" | awk 'NR == 2 { print $1 }')
    say "Using $dev (mounted at $VOLUME)"
  fi
  command -v fatsort >/dev/null ||
    die "fatsort not installed. macOS: brew install fatsort | Debian/Ubuntu: sudo apt install fatsort"
  [[ -b $dev || -c $dev ]] || die "$dev is not a disk device (find it with: diskutil list / lsblk)"

  warn "$dev will be UNMOUNTED and fatsort will run with sudo."
  warn "Make sure this is the USB stick, not your system disk."
  say "(fatsort only sorts; it does not remove accents.)"
  confirm
  if [[ $(uname) == Darwin ]]; then
    diskutil unmount "$dev"
  else
    sudo umount "$dev" 2>/dev/null || true   # already unmounted is fine
  fi
  sudo fatsort "$dev"   # default: recursive, folders first, then files by name
  done_msg "Done. Re-plug the drive (or remount) to check."
}

# ---------- dl: yt-dlp -t mp3 with playlist track skipping ----------
cmd_dl() {
  local skips=() args=() s n i items=""
  while (($#)); do
    if [[ $1 == --skip ]]; then
      shift
      # take every following number: "4" "-1" "4," "4,-1"
      while (($#)) && [[ $1 =~ ^-?[0-9]+(,-?[0-9]*)*$ ]]; do
        skips+=(${1//,/ }); shift
      done
    elif [[ $1 == --strip || $1 == -X ]]; then
      (($# >= 2)) || die "--strip needs a text"
      # literal text (regex-escaped) plus the spaces before it, from the title
      args+=(--replace-in-metadata title "\\s*$(printf %s "$2" | perl -CS -pe '$_ = quotemeta')" "")
      shift 2
    else
      args+=("$1"); shift
    fi
  done
  ((${#args[@]})) || die "usage: pendrive dl [--skip N...] [-X|--strip TEXT]... URL [yt-dlp options]"
  command -v yt-dlp >/dev/null || die "yt-dlp not installed (brew install yt-dlp)"

  if ((${#skips[@]})); then
    say "Reading the playlist to apply --skip…"
    # skipping needs the playlist length to turn -1 into a track number
    # (count the entries: yt-dlp's playlist_count field is sometimes "NA")
    n=$(yt-dlp --flat-playlist --print 'pendrive-item:%(playlist_index)s' "${args[@]}" |
        grep -c '^pendrive-item:') || true
    ((n > 0)) || die "couldn't read the playlist (is it a playlist URL?)"
    for s in "${skips[@]}"; do
      ((s != 0 && s >= -n && s <= n)) || die "--skip $s is out of range (playlist has $n tracks)"
    done
    for ((i = 1; i <= n; i++)); do
      for s in "${skips[@]}"; do
        # N > 0: skip track N.  N < 0: skip the last |N| tracks.
        if ((s > 0 ? i == s : i > n + s)); then continue 2; fi
      done
      items+=${items:+,}$i
    done
    [[ -n $items ]] || die "every track is skipped"
    say "Playlist has $n tracks; downloading: $items"
    # number by download position, not playlist position, so skips leave no gaps
    # (an -o in the yt-dlp options still overrides this)
    args=(-I "$items" -o '%(playlist_autonumber&{:02d} - |)s%(title)s.%(ext)s' "${args[@]}")
  fi
  say "Handing over to yt-dlp ${C_DIM}(-t mp3)${C_OFF} ↓"
  local rc=0
  yt-dlp -t mp3 "${args[@]}" || rc=$?
  if ((rc == 0)); then done_msg "Download finished."; else die "yt-dlp failed (exit $rc)"; fi
}

# ---------- info: what's in the library, how much space it takes ----------
# Song length: Spotlight (mdls) knows it for indexed files, instantly; files it
# doesn't know (e.g. on the USB stick) are read with ffprobe, much slower.
durations() {   # $1 = file with NUL-separated paths → one length (s) per line, "?" = unknown
  local f d
  while IFS= read -r -d '' f; do
    IFS= read -r -d '' d <&3 || d='(null)'
    if [[ $d == '(null)' ]]; then
      d=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$f" 2>/dev/null) || d='?'
    fi
    echo "${d:-?}"
  done < "$1" 3< <(command -v mdls >/dev/null && xargs -0 mdls -raw -name kMDItemDurationSeconds < "$1")
}

cmd_info() {
  local dir=${1:-.} list count kb artists albums length
  check_dir "$dir"
  dir=$(cd "$dir" && pwd)
  list=$(mktemp)
  # -prune: don't even enter hidden folders (.Spotlight-V100 on the stick isn't readable)
  find "$dir" -name '.*' -prune -o -type f -iname '*.mp3' -print0 > "$list"

  # du -k = space actually used on disk, in KB (includes cluster slack on FAT)
  read -r count kb < <(xargs -0 du -k < "$list" |
                       awk '{ n++; k += $1 } END { print n + 0, k + 0 }')
  # layout Artist/Album/song.mp3: album = the song's folder, artist = the one above
  read -r artists albums < <(tr '\0' '\n' < "$list" | awk '
    { sub("/[^/]*$", ""); b[$0]; sub("/[^/]*$", ""); a[$0] }
    END { print length(a), length(b) }')
  length=$(durations "$list" | awk '
    $1 == "?" { u++; next } { s += $1 }
    END { printf "%d h %02d min", s / 3600, s % 3600 / 60; if (u) printf " (+%d songs of unknown length)", u }')
  rm -f "$list"

  say "$dir"
  say "  $artists artists, $albums albums, $count songs"
  say "  $length of music, using $(human "$kb")"

  local free total mnt vmnt=""
  read -r free total mnt < <(disk_info "$dir")
  say "Free here ($mnt): $(human "$free") of $(human "$total")"
  if [[ -d $VOLUME ]]; then
    read -r free total vmnt < <(disk_info "$VOLUME")
    [[ $vmnt == "$mnt" ]] ||   # same disk as above → already shown
      say "Free on $VOLUME: $(human "$free") of $(human "$total")"
  else
    warn "$VOLUME isn't mounted, so its free space is unknown."
  fi
  done_msg "Done."
}

cmd=${1:-help}
shift || true
[[ $cmd == help || $cmd == -h || $cmd == --help ]] || banner "$cmd"
case $cmd in
  sync)      cmd_sync "${1:-}" "${2:-}" ;;
  fix-order) cmd_fix_order "${1:-}" ;;
  rename)    cmd_rename "${1:-}" ;;
  fatsort)   cmd_fatsort "${1:-}" ;;
  dl)        cmd_dl "$@" ;;
  tag)       cmd_tag "${1:-}" ;;
  info)      cmd_info "${1:-}" ;;
  help|-h|--help) usage ;;
  *) usage >&2; die "unknown command: $cmd" ;;
esac
