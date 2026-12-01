"""DMC Style for Leon - DMC5 audio importer.

For players who own Devil May Cry 5: builds the optional announcer voice and Devil Trigger combat music for the
"DMC Style for Leon" Resident Evil Requiem mod from THEIR OWN installed copy of DMC5. No Capcom files are included
with this tool or downloaded; the tool never searches the drive. The player picks the Devil May Cry 5 folder and the
Resident Evil Requiem folder in file dialogs, and the tool reads only from the chosen DMC5 folder and writes only to
<RE9>/reframework/data/dmc_style/snd/.

Steps: read the needed files from DMC5's .pak archives (repak.py), decode the Wwise audio with vgmstream (bundled,
open source), then
  * announcer: 14 rank calls + 16 hype lines, 6 channels folded to stereo (FL + 0.5 SL, FR + 0.5 SR), peak -1 dBFS;
  * music: Devil Trigger's calm and intense playlists rebuilt as two seamless loops, segment by segment on the
    game's own cue points (timings taken from DMC5's music bank), plus their loop points.
"""
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import tkinter as tk
import wave
from tkinter import filedialog, messagebox, ttk

import numpy as np

import repak

APP = "DMC Style for Leon - DMC5 audio importer"
BNK_RANKS = "natives/x64/sound/wwise/ingame_cmn_v.bnk.2.x64.en"
BNK_HYPE = "natives/x64/sound/wwise/ingame_cmn_v_boost.bnk.2.x64.en"
PCK_BGM = "natives/x64/streaming/sound/wwise/bgm_ingame.pck.3.x64"

# announcer: rank -> the two subsong numbers (1-based) in ingame_cmn_v
RANK_SUBSONGS = {"D": (5, 2), "C": (10, 11), "B": (4, 8), "A": (1, 7), "S": (9, 14), "SS": (3, 13), "SSS": (6, 12)}
HYPE_SUBSONGS = {1: "do_better", 2: "showtime", 3: "so_fierce", 4: "bored", 5: "run_back", 6: "whats_the_matter",
                 7: "jackpot", 8: "come_on_ya", 9: "got_me", 10: "finish_him", 11: "hot_damn", 12: "have_fun",
                 13: "show_me", 14: "woohoo", 15: "not_slacking", 16: "nice_one"}

# Devil Trigger segments: wem id -> (segment duration, entry cue, exit cue) in ms, from bgm_ingame.bnk
SEGMENTS = {
    666241413: (4500.0, 0.0, 3000.0), 599830143: (16500.0, 1500.0, 13500.0), 627767797: (16500.0, 1500.0, 13500.0),
    14106102: (28500.0, 1500.0, 25500.0), 903131359: (28484.883, 1484.883, 25484.883),
    701360560: (28500.0, 1500.0, 25500.0), 432982860: (28500.0, 1500.0, 25500.0), 938611033: (15000.0, 0.0, 12000.0),
    1003021924: (28500.0, 1500.0, 25500.0), 281003680: (27000.0, 0.0, 24000.0), 1072778807: (27000.0, 0.0, 24000.0),
    959248293: (28500.0, 1500.0, 25500.0), 651525636: (27000.0, 0.0, 24000.0),
}
LOOPS = {  # name: (intro, cycle A, cycle B); random picks of the playlist are unrolled as A then B
    "dt_calm": (666241413, [599830143, 14106102, 903131359, 432982860], [627767797, 14106102, 701360560, 432982860]),
    "dt_intense": (938611033, [1003021924, 281003680, 959248293, 651525636],
                   [1003021924, 1072778807, 959248293, 651525636]),
}
SND_SUBDIR = os.path.join("reframework", "data", "dmc_style", "snd")  # inside the chosen RE9 folder
SHIFT_MS = 3500     # loop region starts after the intro's tail (segment tails are 3000 ms)
MUSIC_GAIN = 2.2175  # -1 dBFS on the stereo fold-down of the intense loop


def resource(name):
    base = getattr(sys, "_MEIPASS", os.path.dirname(os.path.abspath(__file__)))
    return os.path.join(base, name)


def vgmstream():
    for p in (resource(os.path.join("vgmstream", "vgmstream-cli.exe")), resource("vgmstream-cli.exe")):
        if os.path.exists(p):
            return p
    raise FileNotFoundError("vgmstream-cli.exe is missing next to the importer")


def run_vgm(args):
    flags = 0x08000000 if os.name == "nt" else 0  # CREATE_NO_WINDOW
    subprocess.run([vgmstream()] + args, check=True, capture_output=True, creationflags=flags)


def read_wav(path):
    with wave.open(path) as w:
        sr, ch, n = w.getframerate(), w.getnchannels(), w.getnframes()
        a = np.frombuffer(w.readframes(n), dtype=np.int16).reshape(-1, ch).astype(np.float32)
    return sr, a


def write_wav(path, sr, a):
    with wave.open(path, "wb") as w:
        w.setnchannels(a.shape[1])
        w.setsampwidth(2)
        w.setframerate(sr)
        w.writeframes(np.clip(a, -32768, 32767).astype(np.int16).tobytes())


def dmc5_paks(folder):
    import glob
    paks = [os.path.join(folder, "re_chunk_000.pak")]
    paks += sorted(glob.glob(os.path.join(folder, "re_chunk_000.pak.patch_*.pak")))
    return [repak.Pak(p) for p in paks if os.path.exists(p)]


def read_newest(paks, path):
    for p in reversed(paks):  # patches override the base archive
        if p.has(path):
            return p.read(path)
    raise FileNotFoundError(f"{path} not found in the Devil May Cry 5 archives")


def check_dmc5(folder):
    if not os.path.isfile(os.path.join(folder, "DevilMayCry5.exe")):
        return "DevilMayCry5.exe is not in that folder. Pick the folder Devil May Cry 5 is installed in."
    if not os.path.isfile(os.path.join(folder, "re_chunk_000.pak")):
        return "re_chunk_000.pak is not in that folder. Is the game fully installed?"
    return None


def check_re9(folder):
    exes = [f for f in os.listdir(folder) if f.lower() in ("re9.exe",)] if os.path.isdir(folder) else []
    if not exes:
        return "re9.exe is not in that folder. Pick the folder Resident Evil Requiem is installed in."
    if not os.path.isfile(os.path.join(folder, "reframework", "autorun", "dmc_style.lua")):
        return "The DMC Style for Leon mod isn't installed in that game folder yet (reframework/autorun/dmc_style.lua)."
    return None


def fold_stereo(a):
    """DMC5 announcer: 6 channels, the voice in front L/R and the surrounds"""
    if a.shape[1] >= 6:
        st = np.stack([a[:, 0] + 0.5 * a[:, 4], a[:, 1] + 0.5 * a[:, 5]], axis=1)
    elif a.shape[1] == 1:
        st = np.repeat(a, 2, axis=1)
    else:
        st = a[:, :2]
    peak = np.abs(st).max()
    return st * (0.89 * 32767 / peak) if peak > 0 else st


def akpk_entries(data):
    """Wwise AKPK: header, language map, bank LUT, stream LUT (+ external LUT); LUT entry = id, block size, size,
    offset in blocks, language"""
    assert data[:4] == b"AKPK"
    _, _, lang_sz, bank_sz, stm_sz, _ = struct.unpack_from("<6I", data, 4)
    out = {}
    pos = 28 + lang_sz
    for size in (bank_sz, stm_sz):
        n = struct.unpack_from("<I", data, pos)[0]
        for i in range(n):
            fid, block, length, offset, _ = struct.unpack_from("<IIIII", data, pos + 4 + i * 20)
            out[fid] = (offset * block, length)
        pos += size
    return out


def render_loop(name, intro, cycle_a, cycle_b, wav_of, out_dir, log):
    seq = [intro] + cycle_a + cycle_b + cycle_a[:1]
    unit = len(cycle_a) + len(cycle_b)
    t_cue, placed, unit_starts = 0.0, [], []
    for i, w in enumerate(seq):
        dur, entry, exit_ = SEGMENTS[w]
        if i >= 1 and (i - 1) % unit == 0:
            unit_starts.append(t_cue)
        placed.append((w, t_cue - entry, dur))
        t_cue += exit_ - entry
    unit_starts.append(t_cue)
    sr = 48000
    lead = -min(0.0, min(p[1] for p in placed))
    total = max(p[1] + p[2] for p in placed) + lead
    out = np.zeros((int(total / 1000 * sr) + 1, 4), dtype=np.float32)
    for w, start, dur in placed:
        _, a = wav_of(w)
        if a.shape[1] == 2:
            a = np.concatenate([a, np.zeros_like(a)], axis=1)
        a = a[: int(dur / 1000 * sr), :4]
        o = int((start + lead) / 1000 * sr)
        out[o:o + len(a)] += a
    lb = int((unit_starts[0] + SHIFT_MS + lead) / 1000 * sr)
    le = int((unit_starts[1] + SHIFT_MS + lead) / 1000 * sr)
    out = out[:le] * MUSIC_GAIN
    peak = np.abs(out).max()
    if peak > 32767:
        out *= 32767 / peak
    write_wav(os.path.join(out_dir, name + ".wav"), sr, out)
    with open(os.path.join(out_dir, name + ".json"), "w") as f:
        json.dump({"rate": sr, "loop_begin": lb, "loop_length": le - lb, "seconds": len(out) / sr}, f, indent=1)
    log(f"  {name}.wav ({len(out) / sr:.0f} s)")


def do_import(dmc5_dir, re9_dir, want_voice, want_music, log):
    out_dir = os.path.join(re9_dir, SND_SUBDIR) if SND_SUBDIR else re9_dir
    os.makedirs(out_dir, exist_ok=True)
    log("Reading the Devil May Cry 5 archives...")
    paks = dmc5_paks(dmc5_dir)
    tmp = tempfile.mkdtemp(prefix="dmcstyle_")
    try:
        if want_voice:
            for bnk_path, label, jobs in (
                    (BNK_RANKS, "rank calls", [(n, f"rank_{r}_{k + 1}") for r, s in RANK_SUBSONGS.items()
                                               for k, n in enumerate(s)]),
                    (BNK_HYPE, "hype lines", [(n, f"hype_{h}") for n, h in HYPE_SUBSONGS.items()])):
                bnk = os.path.join(tmp, label.replace(" ", "_") + ".bnk")
                with open(bnk, "wb") as f:
                    f.write(read_newest(paks, bnk_path))
                log(f"Announcer: {label}...")
                for n, out_name in jobs:
                    raw = os.path.join(tmp, f"{out_name}_raw.wav")
                    run_vgm(["-s", str(n), "-o", raw, bnk])
                    sr, a = read_wav(raw)
                    write_wav(os.path.join(out_dir, out_name + ".wav"), sr, fold_stereo(a))
            log("  announcer done (30 clips)")
        if want_music:
            log("Music: reading Devil Trigger (about 135 MB)...")
            data = read_newest(paks, PCK_BGM)
            entries = akpk_entries(data)
            cache = {}

            def wav_of(wem):
                if wem not in cache:
                    off, length = entries[wem]
                    src = os.path.join(tmp, f"{wem}.wem")
                    with open(src, "wb") as f:
                        f.write(data[off:off + length])
                    dst = os.path.join(tmp, f"{wem}.wav")
                    run_vgm(["-o", dst, src])
                    cache[wem] = read_wav(dst)
                return cache[wem]

            for name, (intro, a, b) in LOOPS.items():
                log(f"Music: building {name}...")
                render_loop(name, intro, a, b, wav_of, out_dir, log)
            log("  music done")
        log(f"Finished. Files written to {out_dir}")
        log("Restart the game (or reset scripts in REFramework) to hear them.")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


class App:
    def __init__(self, root):
        self.root = root
        root.title(APP)
        root.resizable(False, False)
        pad = {"padx": 8, "pady": 4}
        tk.Label(root, text="Builds the optional announcer and Devil Trigger music from YOUR OWN copy of "
                            "Devil May Cry 5.\nNothing is downloaded; only the folders you choose are read.",
                 justify="left").grid(row=0, column=0, columnspan=3, sticky="w", **pad)
        self.dmc5 = tk.StringVar()
        self.re9 = tk.StringVar()
        for row, (label, var, cmd) in enumerate((("Devil May Cry 5 folder:", self.dmc5, self.pick_dmc5),
                                                  ("Resident Evil Requiem folder:", self.re9, self.pick_re9)), 1):
            tk.Label(root, text=label).grid(row=row, column=0, sticky="w", **pad)
            tk.Entry(root, textvariable=var, width=60).grid(row=row, column=1, **pad)
            tk.Button(root, text="Browse...", command=cmd).grid(row=row, column=2, **pad)
        self.voice = tk.BooleanVar(value=True)
        self.music = tk.BooleanVar(value=True)
        tk.Checkbutton(root, text="Announcer voice (rank calls)", variable=self.voice).grid(row=3, column=1, sticky="w")
        tk.Checkbutton(root, text="Devil Trigger combat music", variable=self.music).grid(row=4, column=1, sticky="w")
        self.go = tk.Button(root, text="Import", width=16, command=self.start)
        self.go.grid(row=5, column=1, **pad)
        self.bar = ttk.Progressbar(root, mode="indeterminate", length=420)
        self.bar.grid(row=6, column=0, columnspan=3, **pad)
        self.text = tk.Text(root, width=90, height=12, state="disabled")
        self.text.grid(row=7, column=0, columnspan=3, **pad)
        tk.Label(root, text="Personal use only. Devil May Cry 5 and its audio belong to Capcom and the artists; "
                            "never share the generated files.", fg="#555").grid(row=8, column=0, columnspan=3, **pad)

    def log(self, s):
        def add():
            self.text.configure(state="normal")
            self.text.insert("end", s + "\n")
            self.text.see("end")
            self.text.configure(state="disabled")
        self.root.after(0, add)

    def pick_dmc5(self):
        d = filedialog.askdirectory(title="Select the folder Devil May Cry 5 is installed in (with DevilMayCry5.exe)")
        if d:
            self.dmc5.set(d)

    def pick_re9(self):
        d = filedialog.askdirectory(title="Select the folder Resident Evil Requiem is installed in (with re9.exe)")
        if d:
            self.re9.set(d)

    def start(self):
        d, r = self.dmc5.get().strip(), self.re9.get().strip()
        err = check_dmc5(d) or check_re9(r)
        if err:
            messagebox.showerror(APP, err)
            return
        if not (self.voice.get() or self.music.get()):
            messagebox.showerror(APP, "Tick at least one of the two options.")
            return
        self.go.configure(state="disabled")
        self.bar.start(12)

        def work():
            try:
                do_import(d, r, self.voice.get(), self.music.get(), self.log)
            except Exception as e:  # report, never crash silently
                self.log(f"ERROR: {e}")
            finally:
                self.root.after(0, lambda: (self.bar.stop(), self.go.configure(state="normal")))

        threading.Thread(target=work, daemon=True).start()


def cli(argv):
    """Test/review mode without the window: --dmc5 <folder> --out <folder> [--log <file>] [--no-voice] [--no-music].
    Same checks on the DMC5 folder and the same import as the window; --out is the folder the snd files go to."""
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("--dmc5", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--log")
    ap.add_argument("--no-voice", action="store_true")
    ap.add_argument("--no-music", action="store_true")
    a = ap.parse_args(argv)
    lines = []

    def log(s):
        lines.append(s)
        if a.log:
            with open(a.log, "a", encoding="utf-8") as f:
                f.write(s + "\n")
    err = check_dmc5(a.dmc5)
    if err:
        log("ERROR: " + err)
        return 1
    out = os.path.abspath(a.out)
    os.makedirs(out, exist_ok=True)
    # do_import writes to <RE9>/reframework/data/dmc_style/snd; point it at --out directly
    global SND_SUBDIR
    SND_SUBDIR = ""
    do_import(a.dmc5, out, not a.no_voice, not a.no_music, log)
    return 0


if __name__ == "__main__":
    if len(sys.argv) > 1:
        sys.exit(cli(sys.argv[1:]))
    root = tk.Tk()
    App(root)
    root.mainloop()
