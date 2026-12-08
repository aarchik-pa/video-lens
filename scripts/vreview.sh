#!/usr/bin/env bash
# vreview.sh — turn a video into things Claude can look at.
# Needs only ffmpeg + ffprobe (no Python, no drawtext).
#
# Usage:
#   vreview.sh info   <video>
#   vreview.sh sheets <video> [out_dir] [fps=2] [cols=4] [rows=3] [cell_w=270]
#   vreview.sh frames <video> [out_dir] [start_s=0] [end_s=end] [fps=native] [width=540]
#   vreview.sh at     <video> [out_dir] <t1> [t2 ...]          (seconds, full res)
#   vreview.sh scenes <video> [out_dir] [threshold=0.25]
#   vreview.sh checks <video>                                   (black / frozen / silence / loudness)
#   vreview.sh full   <video> [out_dir]                         (info + checks + sheets + scenes)
#   vreview.sh fetch  <url> [out_dir]                           (download video + any existing captions via yt-dlp)
#   vreview.sh words  <video> [out_dir] [lang=auto]             (speech -> words.srt with whisper.cpp)
#   vreview.sh audio  <video> [out_dir]                         (waveform + spectrogram picture)
#   vreview.sh music  <video> [out_dir] [extra music.py args]   (voice/music split, BPM, key, mood, genre, instruments)
#   vreview.sh vo     <out_dir>/music/vocals.wav [out_dir]      (exact start/end of each spoken phrase)
#
# Default out_dir: ./out/review/<video-basename>/
set -euo pipefail

SKILL="$(cd "$(dirname "$0")/.." && pwd)"
cmd="${1:-}"; vid="${2:-}"
[[ -z "$cmd" || -z "$vid" ]] && { sed -n '2,20p' "$0"; exit 1; }

if [[ "$cmd" == "fetch" ]]; then
  out="${3:-out/review/fetched}"; mkdir -p "$out"
  yt-dlp --no-playlist -f "bv*[ext=mp4]+ba[ext=m4a]/b[ext=mp4]/b" --merge-output-format mp4 \
    --write-subs --write-auto-subs --sub-langs "en.*,hi.*" --convert-subs srt \
    -o "$out/%(id)s.%(ext)s" --print after_move:filepath "$vid"
  ls "$out"/*.srt 2>/dev/null | sed 's/^/captions: /' || echo "captions: none on the platform (use: vreview.sh words)"
  exit 0
fi
[[ -f "$vid" ]] || { echo "No such file: $vid" >&2; exit 1; }

base="$(basename "${vid%.*}")"
default_out="out/review/$base"

probe() { ffprobe -v error -select_streams v:0 -show_entries "$1" -of default=nw=1:nk=1 "$vid" | head -1; }
duration() { ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$vid"; }
native_fps() { probe stream=r_frame_rate | awk -F/ '{ if ($2>0) printf "%.4f", $1/$2; else print $1 }'; }

do_info() {
  echo "file:      $vid"
  echo "size:      $(probe stream=width)x$(probe stream=height)"
  echo "fps:       $(native_fps)  ($(probe stream=r_frame_rate))"
  echo "duration:  $(duration) s"
  local n; n=$(ffprobe -v error -select_streams v:0 -count_packets -show_entries stream=nb_read_packets -of default=nw=1:nk=1 "$vid")
  echo "frames:    $n"
  echo "codec:     $(probe stream=codec_name)  pix_fmt=$(probe stream=pix_fmt)"
  local a; a=$(ffprobe -v error -select_streams a:0 -show_entries stream=codec_name,sample_rate,channels -of csv=p=0 "$vid" || true)
  echo "audio:     ${a:-none}"
}

do_sheets() {
  local out="${1:-$default_out}" fps="${2:-2}" cols="${3:-4}" rows="${4:-3}" cw="${5:-270}"
  mkdir -p "$out"; rm -f "$out"/sheet_*.png
  local per=$((cols*rows))
  ffmpeg -v error -y -i "$vid" \
    -vf "fps=$fps,scale=$cw:-2,tile=${cols}x${rows}:padding=6:margin=6:color=0x202020" \
    -fps_mode vfr "$out/sheet_%03d.png"
  # index: which time is in which cell (no drawtext available, so we write a map)
  local dur; dur=$(duration)
  awk -v fps="$fps" -v per="$per" -v cols="$cols" -v dur="$dur" 'BEGIN{
    n=int(dur*fps+0.999);
    printf "Contact sheets: %d frames/sec sampled, %dx%d grid, read left->right, top->bottom.\n", fps, cols, per/cols;
    for(i=0;i<n;i++){ s=int(i/per)+1; c=i%per;
      if(c==0) printf "\nsheet_%03d.png\n", s;
      printf "  r%d c%d  t=%6.2fs\n", int(c/cols)+1, (c%cols)+1, i/fps }
  }' > "$out/sheets_index.txt"
  echo "Wrote $(ls "$out"/sheet_*.png | wc -l | tr -d ' ') sheets to $out (map: $out/sheets_index.txt)"
}

do_frames() {
  local out="${1:-$default_out}/frames" s="${2:-0}" e="${3:-}" fps="${4:-}" w="${5:-540}"
  mkdir -p "$out"; rm -f "$out"/f_*.png
  local nfps; nfps=$(native_fps); fps="${fps:-$nfps}"
  local range=(-ss "$s"); [[ -n "$e" && "$e" != "end" ]] && range+=(-to "$e")
  ffmpeg -v error -y "${range[@]}" -i "$vid" -copyts \
    -vf "fps=$fps,scale=$w:-2" -frame_pts 0 "$out/f_%05d.png"
  # rename to include timestamp
  local i=0
  for f in $(ls "$out"/f_*.png | sort); do
    local t; t=$(awk -v s="$s" -v i="$i" -v fps="$fps" 'BEGIN{printf "%07.3f", s+i/fps}')
    local fr; fr=$(awk -v t="$t" -v n="$nfps" 'BEGIN{printf "%05d", int(t*n+0.5)}')
    mv "$f" "$out/t${t}s_fr${fr}.png"; i=$((i+1))
  done
  echo "Wrote $i frames to $out (names = time + source frame number)"
}

do_at() {
  local out="$1"; shift; mkdir -p "$out/at"
  for t in "$@"; do
    ffmpeg -v error -y -ss "$t" -i "$vid" -frames:v 1 "$out/at/t${t}s.png"
    echo "$out/at/t${t}s.png"
  done
}

do_scenes() {
  local out="${1:-$default_out}" th="${2:-0.25}"
  mkdir -p "$out/scenes"; rm -f "$out"/scenes/*.png
  ffmpeg -v info -y -i "$vid" -vf "select='gt(scene,$th)',showinfo,scale=540:-2" -fps_mode vfr \
    "$out/scenes/cut_%03d.png" 2>&1 | grep -o 'pts_time:[0-9.]*' | cut -d: -f2 > "$out/scenes/times.txt" || true
  local i=1
  while read -r t; do
    f=$(printf "$out/scenes/cut_%03d.png" "$i"); [[ -f "$f" ]] && mv "$f" "$out/scenes/cut_$(printf %03d $i)_t${t}s.png"
    i=$((i+1))
  done < "$out/scenes/times.txt"
  echo "Scene changes (threshold $th): $(wc -l < "$out/scenes/times.txt" | tr -d ' ')"
  sed 's/^/  t=/' "$out/scenes/times.txt"
}

do_checks() {
  echo "== black frames (>=0.1s) =="
  ffmpeg -v info -i "$vid" -vf "blackdetect=d=0.1:pix_th=0.08" -an -f null - 2>&1 | grep -o 'black_start.*' || echo "  none"
  echo "== frozen video (>=0.5s, no change) =="
  ffmpeg -v info -i "$vid" -vf "freezedetect=n=0.002:d=0.5" -an -f null - 2>&1 | grep -oE 'freeze_(start|duration|end): [0-9.]+' || echo "  none"
  if ffprobe -v error -select_streams a:0 -show_entries stream=index -of csv=p=0 "$vid" | grep -q .; then
    echo "== silence (< -45 dB, >=0.5s) =="
    ffmpeg -v info -i "$vid" -af "silencedetect=n=-45dB:d=0.5" -vn -f null - 2>&1 | grep -oE 'silence_(start|end): [0-9.]+( \| silence_duration: [0-9.]+)?' || echo "  none"
    echo "== loudness (Instagram target ~ -14 LUFS, true peak <= -1 dBTP) =="
    ffmpeg -v info -i "$vid" -af ebur128=peak=true -vn -f null - 2>&1 | sed -n '/Summary:/,$p' | grep -E 'I:|LRA:|Peak:' | sed 's/^ */  /'
  else
    echo "== audio: none =="
  fi
}

case "$cmd" in
  info)   do_info ;;
  sheets) do_sheets "${3:-}" "${4:-}" "${5:-}" "${6:-}" "${7:-}" ;;
  frames) do_frames "${3:-}" "${4:-}" "${5:-}" "${6:-}" "${7:-}" ;;
  at)     out="${3:-$default_out}"; shift 3; do_at "$out" "$@" ;;
  scenes) do_scenes "${3:-}" "${4:-}" ;;
  checks) do_checks ;;
  words)  o="${3:-$default_out}"; mkdir -p "$o"; lang="${4:-auto}"
          ffmpeg -v error -y -i "$vid" -vn -ar 16000 -ac 1 "$o/speech16k.wav"
          whisper-cli -m "$SKILL/models/ggml-small.bin" -f "$o/speech16k.wav" -l "$lang" \
            -ml 42 -sow -osrt -of "$o/words" -np 2>/dev/null >/dev/null
          echo "Transcript ($o/words.srt)  [mm:ss,cc]:"
          awk 'BEGIN{RS="";FS="\n"}{split($2,a," --> "); printf "  %s-%s  %s\n", substr(a[1],4,8), substr(a[2],4,8), $3}' "$o/words.srt"
          if [[ -f "$o/music/vocals.wav" && "$vid" != *vocals.wav ]]; then
            echo "  (tip: timings are rough under music — for exact timing run: vreview.sh words $o/music/vocals.wav $o/vo)"; fi ;;
  vo)     o="${3:-$default_out}"; mkdir -p "$o"   # exact voice phrase start/end (run on vocals.wav)
          ffmpeg -v info -i "$vid" -af "silencedetect=n=-38dB:d=0.25" -vn -f null - 2>&1 \
            | grep -oE 'silence_(start|end): [0-9.]+' | awk '
              BEGIN{s="0"} /end/  {s=$2} /start/ {if (s!="" && $2-s>0.05) printf "  voice %6.2f–%6.2fs\n", s, $2; s=""}
              END{ if (s!="") printf "  voice %6.2f–end\n", s }' | tee "$o/vo_phrases.txt" ;;
  audio)  o="${3:-$default_out}"; mkdir -p "$o"
          ffmpeg -v error -y -i "$vid" -filter_complex \
            "[0:a]aresample=48000,asplit[a1][a2];[a1]aformat=channel_layouts=mono,showwavespic=s=1500x260:colors=0xF2A93B[w];[a2]showspectrumpic=s=1500x400:legend=1:scale=log:fscale=log[s];[w]pad=1784:ih:142:0:color=black[w2];[w2][s]vstack" \
            -frames:v 1 "$o/audio.png" && echo "$o/audio.png" ;;
  music)  o="${3:-$default_out}"; shift 3 2>/dev/null || shift $#
          "$SKILL/.venv/bin/python" "$SKILL/scripts/music.py" "$vid" "$o/music" "$@" ;;
  full)   o="${3:-$default_out}"; mkdir -p "$o"
          { do_info; echo; do_checks; } | tee "$o/report.txt"
          echo; do_sheets "$o"; echo; do_scenes "$o" ;;
  *) echo "Unknown command: $cmd"; sed -n '2,15p' "$0"; exit 1 ;;
esac
