---
name: video-frame-review
description: Watch, read and "listen to" a video — frame by frame, spoken words, and music — then critique it. Use whenever the user asks to watch, check, review, analyse or QA a video/reel/clip/render (mp4, mov, webm, gif) or a video LINK (Instagram, YouTube, etc.); asks to get/extract captions or a transcript; asks about the music, song, BPM, mood or beat sync of a video; asks "how does it look/sound", "check frame N / second X"; or after rendering a video (e.g. Remotion) before showing it to the user.
---

# Video review — picture, words, music

Claude can't play video or hear sound. This skill turns a video into **images** (frames, contact sheets, audio pictures) and **text** (transcript, music description, measurements) that Claude reads with the Read tool. Everything runs locally and free; nothing is uploaded.

Tool: `~/.claude/skills/video-frame-review/scripts/vreview.sh` — call it as `V=~/.claude/skills/video-frame-review/scripts/vreview.sh`.
Installed: ffmpeg (no drawtext — timestamps live in file names / `sheets_index.txt`), yt-dlp, whisper.cpp (`models/ggml-small.bin`, multilingual incl. Hindi/Hinglish), chromaprint, and a Python 3.12 env in `.venv/` (librosa, Demucs, transformers CLAP). The CLAP model downloads to `~/.cache/huggingface` on first use (~600 MB).

Write output to the session scratchpad, or `out/review/<name>/` if the user wants to keep it. Never write review files into a project's `public/`.

## Commands

**Get the video**
| `$V fetch <url> <out>` | Downloads the video (mp4) + any captions the platform already has (`.srt`, en/hi). Prints the file path. |

**Picture**
| `$V full <video> <out>` | `report.txt` (info + checks), contact sheets, hard cuts. **Start here.** |
| `$V info <video>` | resolution, fps, duration, frames, codecs |
| `$V checks <video>` | black frames, frozen stretches, silences, loudness (LUFS / peak) |
| `$V sheets <video> <out> [fps=2] [cols=4] [rows=3] [cell_w=270]` | frame grids, left→right, top→bottom; map in `sheets_index.txt` |
| `$V frames <video> <out> <start_s> <end_s> [fps=native] [width=540]` | every frame in a range → `frames/t025.033s_fr00751.png` |
| `$V at <video> <out> 3.5 12 27.9` | full-res stills at exact seconds |
| `$V scenes <video> <out> [threshold=0.25]` | frame at each hard cut. Slow dissolves usually give **0 cuts** — find them in the sheets |

**Words**
| `$V words <video_or_wav> <out> [lang=auto\|en\|hi]` | whisper transcript → `words.srt`. Timings are rough under music. |
| `$V vo <out>/music/vocals.wav <out>` | exact start/end of every spoken phrase (from the voice-only stem) |

**Sound & music**
| `$V audio <video> <out>` | `audio.png`: waveform + spectrogram picture. Read it. |
| `$V music <video> <out> [--cuts 3.2,8.0] [--windows 5] [--no-separate] [--no-clap]` | Demucs splits **vocals.wav / music.wav**, then on the music: tempo (BPM), beats, key, loudness every 0.5s, sudden level jumps, strong onsets, CLAP words for **genre / mood / instruments / energy** (whole + every 5s), cuts-vs-beats, fingerprint. → `music/music_report.txt`, `music/music.json`. ~1–2 min for 30s. |

## How to read the audio picture (`audio.png`)
- Top waveform: height = loudness. Flat = silence or steady pad.
- Spectrogram: time →, low notes at the bottom. **Curvy, wobbly stacked bands in short bursts = speech.** Straight horizontal lines = sustained notes (piano, chimes, pads). Vertical stripes = drum hits/clicks. **A sharp vertical edge across the low end = the music jumping, restarting or a hard audio cut** — check it against `music_report.txt` jumps/onsets.

## Review method

1. **Get it**: local file, or `fetch` for a link (check whether captions came with it).
2. **Picture**: `full`, then Read every contact sheet → beat-by-beat timeline (time → what's on screen → on-screen text). Zoom with `frames` on transitions, flagged moments, first/last second; `at` for text, logo, end card.
3. **Words**: `music` first (it makes the voice stem), then `words <out>/music/vocals.wav` + `vo` for exact phrase timing. No music in the video → `words <video>` directly. Compare the transcript with the script and the on-screen text: wrong words, names, VO that starts before/after its matching text or scene.
4. **Music**: Read `music_report.txt` and `audio.png`. Check:
   - mood/genre/energy vs the brand tone (e.g. "calm, premium" → flag "energetic", "epic", drums);
   - **jumps / restarts** in the bed (sudden level jumps, strong onsets at non-beat times, vertical edges) — usually a missing crossfade;
   - cuts / text appearances vs beats: pass scene-change times with `--cuts` (≤80 ms = on beat);
   - music fighting the voice (music loud while VO plays — compare loudness curve with `vo` phrases);
   - ending: music should resolve or fade, not cut off.
5. **Audio levels** from `checks`: Instagram ≈ -14 LUFS integrated, true peak ≤ -1 dBTP; < -18 sounds weak; peak ≥ 0 = clipping.
6. **Report** (below). Back every claim with a time. Say "intended" vs "bug" only when known.

### Honest limits — say these when relevant
- Claude doesn't *hear*: mood/genre labels are a model's guess (~70–80% right; read the % and the per-window labels together). The user's ears are the final judge of feeling and quality.
- Key detection is approximate; BPM can come out at half/double the felt tempo.
- whisper can mis-spell names or Hinglish slang — check against the script.
- Song identification: `fpcalc` makes a fingerprint, but an AcoustID lookup needs a free API key the user registers; without it, say the song is unidentified.
- Downloading: use `fetch` for the user's own posts or for studying public videos; never re-post others' content. Private/login-only links may need the user to sign in (yt-dlp `--cookies-from-browser`) — ask first.

## What to look for (picture)
- **Motion**: jumps/pops between frames, stutter, abrupt easing, camera revealing plane edges.
- **Transitions**: flash frames, dips to black/grey, ghost double-images in dissolves.
- **Text**: typos, mismatch with script/VO, too short to read (≥0.4s per word + 1s), overlaps, outside safe zones (1080×1920: ≥150px top, ≥170px bottom, ≥60px sides), low contrast.
- **Composition / continuity / technical**: cut-off subjects, letterboxing, blurry stills, inconsistent characters, black/frozen frames.
- **Project rules**: if the repo has a CLAUDE.md (brand colours, required opening line, disclosures, prices, tone), check against it.

## Report format

```
VIDEO  out/x.mp4 — 1080×1920, 30fps, 30.0s · audio -16.2 LUFS
MUSIC  soft piano / lofi · calm, romantic · ~72 BPM · C major · voice 60% of the time

TIMELINE
 0.0–3.2s  Picture: logo on stars | Text: "A story by Brand" | VO: — | Music: chime, quiet pad
 3.4–5.1s  Picture: hilltop | Text: "Summer, 2019." | VO: "It started on a train…" | Music: piano enters

ISSUES (most important first)
 1. [bug] 3.2s: music bed jumps +9 dB with no crossfade (audio.png edge, music_report jump) …
 2. [polish] …

LOOKS / SOUNDS GOOD
FIXES
```

Send the user the 1–3 most telling images (sheet, frame, `audio.png`) with SendUserFile. When re-checking a fix, re-run only that moment (`frames`/`at`, or `music --cuts`) and compare before/after.
