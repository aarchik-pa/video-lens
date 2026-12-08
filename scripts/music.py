#!/usr/bin/env python3
"""music.py — describe the music in a video/audio file so Claude can "hear" it.

Run with the skill's own env:
  ~/.claude/skills/video-frame-review/.venv/bin/python music.py <video_or_audio> <out_dir> [--no-separate] [--cuts 3.2,8.0,...] [--windows 5]

Steps
  1. ffmpeg -> 44.1k stereo wav
  2. Demucs (htdemucs, two stems) -> vocals.wav + music.wav, so the voice doesn't confuse the music analysis
  3. librosa on music.wav -> tempo, beats, key, loudness curve, sudden jumps
  4. CLAP (laion/clap-htsat-unfused) zero-shot -> genre / mood / instruments in words, whole track + per window
  5. Optional: cut times -> distance to nearest beat
Writes <out_dir>/music_report.txt and music.json.
"""
import argparse, json, os, subprocess, sys, warnings
import numpy as np

warnings.filterwarnings("ignore")
HERE = os.path.dirname(os.path.abspath(__file__))

LABELS = {
    "genre": ["lofi hip hop", "soft piano solo", "acoustic guitar folk", "cinematic orchestral",
              "ambient pad", "bollywood romantic song", "indian classical", "pop", "electronic dance",
              "hip hop beat", "rock", "jazz", "music box lullaby", "sufi qawwali", "corporate upbeat"],
    "mood": ["calm and peaceful", "romantic and tender", "sad and melancholic", "nostalgic",
             "happy and cheerful", "energetic and exciting", "dreamy", "dark and tense",
             "epic and triumphant", "playful and cute", "warm and hopeful"],
    "instruments": ["piano", "acoustic guitar", "electric guitar", "strings", "synth pad",
                    "drums", "tabla", "sitar", "flute", "bells and chimes", "bass", "violin", "vocals singing"],
    "energy": ["very slow and quiet", "slow and soft", "medium pace", "fast and loud"],
}

KEYS = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
MAJ = np.array([6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88])
MIN = np.array([6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17])


def sh(cmd):
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def extract(src, out):
    wav = os.path.join(out, "audio.wav")
    sh(["ffmpeg", "-y", "-i", src, "-vn", "-ac", "2", "-ar", "44100", wav])
    return wav


def separate(wav, out):
    sh([sys.executable, "-m", "demucs.separate", "-n", "htdemucs", "--two-stems", "vocals",
        "-o", os.path.join(out, "stems"), wav])
    d = os.path.join(out, "stems", "htdemucs", "audio")
    music = os.path.join(out, "music.wav"); vocals = os.path.join(out, "vocals.wav")
    os.replace(os.path.join(d, "no_vocals.wav"), music)
    os.replace(os.path.join(d, "vocals.wav"), vocals)
    return music, vocals


def key_of(y, sr):
    import librosa
    chroma = librosa.feature.chroma_cqt(y=y, sr=sr).mean(axis=1)
    best = (-2, None)
    for i in range(12):
        for prof, name in ((MAJ, "major"), (MIN, "minor")):
            r = np.corrcoef(chroma, np.roll(prof, i))[0, 1]
            if r > best[0]:
                best = (r, f"{KEYS[i]} {name}")
    return best[1], round(float(best[0]), 2)


def analyse(music_wav, cuts):
    import librosa
    y, sr = librosa.load(music_wav, sr=22050, mono=True)
    dur = len(y) / sr
    tempo, beats = librosa.beat.beat_track(y=y, sr=sr)
    beat_t = librosa.frames_to_time(beats, sr=sr)
    tempo = float(np.atleast_1d(tempo)[0])
    key, conf = key_of(y, sr)

    hop = 512
    rms = librosa.feature.rms(y=y, hop_length=hop)[0]
    t = librosa.frames_to_time(np.arange(len(rms)), sr=sr, hop_length=hop)
    db = 20 * np.log10(rms + 1e-6)
    # loudness per half second
    curve = []
    for s in np.arange(0, dur, 0.5):
        m = (t >= s) & (t < s + 0.5)
        curve.append(round(float(db[m].mean()), 1) if m.any() else None)
    # sudden jumps: >6 dB change within ~50 ms, not explained by a beat onset alone
    jumps = []
    w = max(1, int(0.05 * sr / hop))
    sm = np.convolve(db, np.ones(w) / w, mode="same")
    diff = sm[w:] - sm[:-w]
    for i in np.where(np.abs(diff) > 6)[0]:
        tt = float(t[i + w // 2])
        if tt < 0.2 or tt > dur - 0.2:  # file start/end, not a real jump
            continue
        if not jumps or tt - jumps[-1]["t"] > 0.4:
            jumps.append({"t": round(tt, 2), "change_db": round(float(diff[i]), 1)})
    # spectral flux based discontinuity (music restarting / hard splice)
    on = librosa.onset.onset_strength(y=y, sr=sr)
    on_t = librosa.times_like(on, sr=sr)
    thr = on.mean() + 4 * on.std()
    hard = [round(float(on_t[i]), 2) for i in np.where(on > thr)[0]]
    hard = [h for k, h in enumerate(hard) if k == 0 or h - hard[k - 1] > 0.4]

    res = {
        "duration_s": round(dur, 2), "tempo_bpm": round(tempo, 1),
        "beats": [round(float(b), 2) for b in beat_t], "key": key, "key_confidence": conf,
        "loudness_db_per_0_5s": curve, "sudden_level_jumps": jumps, "strong_onsets": hard,
    }
    if cuts:
        res["cuts_vs_beats"] = []
        for c in cuts:
            if len(beat_t):
                nb = float(beat_t[np.argmin(np.abs(beat_t - c))])
                res["cuts_vs_beats"].append({"cut": c, "nearest_beat": round(nb, 2),
                                             "off_by_ms": int(round((c - nb) * 1000))})
    return res


def clap_describe(wav, window):
    import librosa, torch
    from transformers import ClapModel, ClapProcessor
    name = "laion/clap-htsat-unfused"
    model = ClapModel.from_pretrained(name).eval()
    proc = ClapProcessor.from_pretrained(name)
    y, sr = librosa.load(wav, sr=48000, mono=True)

    def vec(o):  # transformers 4 returns a tensor, 5 returns an output object
        if torch.is_tensor(o): return o
        for k in ("text_embeds", "audio_embeds", "pooler_output"):
            v = getattr(o, k, None)
            if v is not None: return v
        raise TypeError(type(o))

    def audio_inputs(seg):
        try: return proc(audio=[seg], sampling_rate=48000, return_tensors="pt")
        except TypeError: return proc(audios=[seg], sampling_rate=48000, return_tensors="pt")

    text_emb = {}
    with torch.no_grad():
        for g, labels in LABELS.items():
            ti = proc(text=[f"{l} music" if g != "instruments" else f"music with {l}" for l in labels],
                      return_tensors="pt", padding=True)
            e = vec(model.get_text_features(**ti))
            text_emb[g] = torch.nn.functional.normalize(e, dim=-1)

    def score(seg):
        with torch.no_grad():
            a = torch.nn.functional.normalize(vec(model.get_audio_features(**audio_inputs(seg))), dim=-1)
        out = {}
        for g, te in text_emb.items():
            p = (100 * a @ te.T).softmax(-1)[0].numpy()
            idx = np.argsort(-p)[:3]
            out[g] = [(LABELS[g][i], round(float(p[i]), 2)) for i in idx]
        return out

    whole = score(y)
    wins = []
    if window:
        step = int(window * sr)
        for s in range(0, len(y), step):
            seg = y[s:s + step]
            if len(seg) < sr: break
            sc = score(seg)
            wins.append({"start": round(s / sr, 1), "end": round(min(len(y), s + step) / sr, 1),
                         "genre": sc["genre"][0][0], "mood": sc["mood"][0][0],
                         "instruments": [x[0] for x in sc["instruments"][:2]]})
    return whole, wins


def fingerprint(wav):
    try:
        r = subprocess.run(["fpcalc", "-json", wav], capture_output=True, text=True, check=True)
        j = json.loads(r.stdout)
        return {"duration": j.get("duration"), "fingerprint": j.get("fingerprint", "")[:40] + "…"}
    except Exception as e:
        return {"error": str(e)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("src"); ap.add_argument("out")
    ap.add_argument("--no-separate", action="store_true", help="skip Demucs (music only, no voice)")
    ap.add_argument("--cuts", default="", help="comma-separated cut times in seconds")
    ap.add_argument("--windows", type=float, default=5.0, help="CLAP window length in s (0 = whole only)")
    ap.add_argument("--no-clap", action="store_true")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    cuts = [float(x) for x in a.cuts.split(",") if x.strip()]

    print("· extracting audio"); wav = extract(a.src, a.out)
    music = wav; vocals = None
    if not a.no_separate:
        print("· separating voice / music (Demucs)"); music, vocals = separate(wav, a.out)
    print("· tempo / beats / key / loudness (librosa)"); res = analyse(music, cuts)
    if vocals:
        import librosa
        v, sr = librosa.load(vocals, sr=16000, mono=True)
        vr = librosa.feature.rms(y=v, hop_length=1600)[0]
        res["voice_present_ratio"] = round(float((20 * np.log10(vr + 1e-6) > -40).mean()), 2)
    if not a.no_clap:
        print("· describing sound in words (CLAP)")
        res["clap_whole"], res["clap_windows"] = clap_describe(music, a.windows)
    res["fingerprint"] = fingerprint(music)

    json.dump(res, open(os.path.join(a.out, "music.json"), "w"), indent=1)

    L = []
    L.append(f"MUSIC  {a.src}")
    L.append(f"  length {res['duration_s']}s · tempo ≈ {res['tempo_bpm']} BPM · key ≈ {res['key']} (conf {res['key_confidence']})")
    if "voice_present_ratio" in res:
        L.append(f"  voice present ≈ {int(res['voice_present_ratio']*100)}% of the time (stems: music.wav, vocals.wav)")
    if "clap_whole" in res:
        for g, v in res["clap_whole"].items():
            L.append(f"  {g:<11} " + ", ".join(f"{n} ({p:.0%})" for n, p in v))
        L.append("  per window:")
        for w in res["clap_windows"]:
            L.append(f"    {w['start']:>5}-{w['end']:<5}s  {w['genre']} · {w['mood']} · {', '.join(w['instruments'])}")
    L.append("  loudness (dB, every 0.5s): " + " ".join("—" if x is None else str(int(x)) for x in res["loudness_db_per_0_5s"]))
    L.append("  sudden level jumps (>6 dB in 50 ms): " + (", ".join(f"{j['t']}s ({j['change_db']:+} dB)" for j in res["sudden_level_jumps"]) or "none"))
    L.append("  strongest onsets (hits / restarts): " + (", ".join(f"{x}s" for x in res["strong_onsets"]) or "none"))
    L.append("  first beats: " + ", ".join(f"{b}" for b in res["beats"][:12]) + (" …" if len(res["beats"]) > 12 else ""))
    if cuts:
        L.append("  cuts vs beats:")
        for c in res["cuts_vs_beats"]:
            ok = "on beat" if abs(c["off_by_ms"]) <= 80 else "off beat"
            L.append(f"    cut {c['cut']}s → beat {c['nearest_beat']}s ({c['off_by_ms']:+} ms, {ok})")
    rep = "\n".join(L)
    open(os.path.join(a.out, "music_report.txt"), "w").write(rep + "\n")
    print(rep)


if __name__ == "__main__":
    main()
