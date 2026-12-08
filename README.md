# video-lens — a Claude Code skill that watches, reads and listens to videos

Lets Claude **watch, read and "listen to" a video** and give a timed review.
Claude can't play video or hear sound, so this skill turns a video into images
(frame grids, stills, an audio picture) and text (transcript, music report,
measurements) that Claude reads. Everything runs locally and for free.

## What it does
- **Picture:** contact sheets, every frame in a range, stills at exact seconds, cut detection
- **Checks:** black frames, frozen stretches, silences, loudness (LUFS / true peak)
- **Words:** download a video + captions from a link (yt-dlp), transcribe speech with whisper.cpp (English, Hindi and more), exact voice-phrase timings
- **Music:** split voice and music (Demucs), tempo, beats, key, loudness curve, sudden jumps, cuts-vs-beats, genre/mood/instrument guesses (CLAP), audio fingerprint

## Install (macOS)
```bash
git clone https://github.com/aarchik-pa/video-lens ~/.claude/skills/video-lens
bash ~/.claude/skills/video-lens/setup.sh
```
Needs Homebrew. Downloads about 2 GB (Python libraries + speech model).

## Use
In Claude Code just ask: "review out/reel.mp4", "get the captions from this link",
"what's the music in this video?" — Claude picks up the skill from `SKILL.md`.

You can also run the tool directly:
```bash
V=~/.claude/skills/video-lens/scripts/vreview.sh
$V full  video.mp4 review/        # report + contact sheets
$V music video.mp4 review/        # voice/music split + music report
$V words review/music/vocals.wav review/ en
```

## Limits
Mood/genre labels are a model's guess; key and BPM are approximate; whisper can
misspell names. Only download videos you're allowed to.

## License
MIT
