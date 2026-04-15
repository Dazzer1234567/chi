@pythonw -x "%~f0" %* & goto :eof
#!/usr/bin/env python3
import sys, tkinter as tk
from tkinter import messagebox

def _check_deps():
    missing = []
    for pkg, imp in [("soundfile","soundfile"),("soxr","soxr"),("numpy","numpy")]:
        try: __import__(imp)
        except ImportError: missing.append(pkg)
    if missing:
        r = tk.Tk(); r.withdraw()
        messagebox.showerror("Missing packages",
            "Please open a Command Prompt and run:\n\n"
            f"  pip install {' '.join(missing)}\n\n"
            "Then double-click this file again.")
        sys.exit(1)

_check_deps()

import threading
import queue
from pathlib import Path

import numpy as np
import soundfile as sf
import soxr

try:
    from tkinterdnd2 import DND_FILES, TkinterDnD
    HAS_DND = True
except ImportError:
    HAS_DND = False

import tkinter as tk
from tkinter import filedialog

BG        = "#111214"
BG2       = "#1a1c1f"
BG3       = "#22252a"
BORDER    = "#2e3238"
ACCENT    = "#00c8a0"
ACCENT_DIM= "#008f72"
TEXT      = "#e8eaed"
TEXT_DIM  = "#6b7280"
RED       = "#f87171"
GREEN     = "#4ade80"

TARGET_SR    = 24_000
SOXR_QUALITY = "VHQ"
SUPPORTED    = {".wav", ".flac", ".aif", ".aiff", ".ogg", ".opus", ".mp3"}


def convert_file(src, dst):
    data, sr = sf.read(str(src), dtype="float64", always_2d=True)
    mono      = data.mean(axis=1)
    resampled = soxr.resample(mono, sr, TARGET_SR, quality=SOXR_QUALITY) if sr != TARGET_SR else mono
    scale     = 2 ** 15
    inv       = 1.0 / scale
    rng       = np.random.default_rng()
    dither    = (rng.random(len(resampled)) + rng.random(len(resampled)) - 1.0) * inv
    quantised = np.clip(np.round((resampled + dither) * scale) / scale, -1.0, 1.0)
    dst.parent.mkdir(parents=True, exist_ok=True)
    sf.write(str(dst), quantised, TARGET_SR, subtype="PCM_16")
    return len(quantised) / TARGET_SR, sr, data.shape[1]


def collect_sources(paths):
    sources = []
    for p in paths:
        p = Path(p)
        if p.is_file() and p.suffix.lower() in SUPPORTED:
            sources.append(p)
        elif p.is_dir():
            sources.extend(f for f in sorted(p.rglob("*")) if f.suffix.lower() in SUPPORTED)
    return sources


class App:
    def __init__(self, root):
        self.root    = root
        self.root.title("24k / 16-bit / Mono Converter")
        self.root.configure(bg=BG)
        self.root.minsize(640, 520)
        self.root.geometry("700x580")
        self.files     = []
        self.out_dir   = tk.StringVar(value="")
        self.log_queue = queue.Queue()
        self.running   = False
        self._build_ui()
        self._poll_log()

    def _build_ui(self):
        root = self.root

        hdr = tk.Frame(root, bg=BG, pady=18)
        hdr.pack(fill="x", padx=24)
        tk.Label(hdr, text="CONVERT", bg=BG, fg=ACCENT,
                 font=("Courier New", 22, "bold")).pack(side="left")
        tk.Label(hdr, text="  24 kHz · 16-bit · Mono  (soxr VHQ)", bg=BG, fg=TEXT_DIM,
                 font=("Courier New", 10)).pack(side="left", pady=6)

        tk.Frame(root, bg=BORDER, height=1).pack(fill="x", padx=24)

        drop_outer = tk.Frame(root, bg=BG, pady=16, padx=24)
        drop_outer.pack(fill="x")
        self.drop_frame = tk.Frame(drop_outer, bg=BG2, bd=0,
                                   highlightthickness=2,
                                   highlightbackground=BORDER,
                                   highlightcolor=ACCENT,
                                   cursor="hand2")
        self.drop_frame.pack(fill="x", ipady=22)
        self.drop_label = tk.Label(self.drop_frame,
                                   text="⟱  Drop files or folders here",
                                   bg=BG2, fg=TEXT_DIM,
                                   font=("Courier New", 12))
        self.drop_label.pack(pady=4)
        tk.Label(self.drop_frame, text="WAV · FLAC · AIFF · OGG · OPUS · MP3",
                 bg=BG2, fg=TEXT_DIM, font=("Courier New", 8)).pack()
        tk.Button(self.drop_frame, text="Browse…", bg=BG3, fg=TEXT, relief="flat",
                  activebackground=BORDER, activeforeground=TEXT,
                  font=("Courier New", 9), padx=12, pady=4,
                  cursor="hand2", command=self._browse_files).pack(pady=(10, 4))

        if HAS_DND:
            for w in (self.drop_frame, self.drop_label):
                w.drop_target_register(DND_FILES)
                w.dnd_bind("<<Drop>>", self._on_drop)

        list_frame = tk.Frame(root, bg=BG, padx=24, pady=6)
        list_frame.pack(fill="x")
        self.file_count_label = tk.Label(list_frame, text="No files selected",
                                          bg=BG, fg=TEXT_DIM, font=("Courier New", 9))
        self.file_count_label.pack(side="left")
        self.progress_label = tk.Label(list_frame, text="", bg=BG, fg=TEXT_DIM,
                                        font=("Courier New", 9))
        self.progress_label.pack(side="left", padx=(12, 0))
        tk.Button(list_frame, text="Clear", bg=BG, fg=TEXT_DIM, relief="flat",
                  font=("Courier New", 8), activebackground=BG, activeforeground=TEXT,
                  cursor="hand2", command=self._clear_files).pack(side="right", padx=(8, 0))
        self.convert_btn = tk.Button(list_frame, text="▶  CONVERT", bg=ACCENT, fg=BG,
                                      font=("Courier New", 11, "bold"), relief="flat",
                                      padx=16, pady=6, activebackground=ACCENT_DIM,
                                      activeforeground=BG, cursor="hand2",
                                      command=self._start_convert)
        self.convert_btn.pack(side="right")

        tk.Frame(root, bg=BORDER, height=1).pack(fill="x", padx=24, pady=(6, 0))

        out_frame = tk.Frame(root, bg=BG, padx=24, pady=10)
        out_frame.pack(fill="x")
        tk.Label(out_frame, text="OUTPUT FOLDER", bg=BG, fg=TEXT_DIM,
                 font=("Courier New", 8)).pack(anchor="w")
        row = tk.Frame(out_frame, bg=BG)
        row.pack(fill="x", pady=(4, 0))
        self.out_entry = tk.Entry(row, textvariable=self.out_dir, bg=BG2, fg=TEXT,
                                   relief="flat", insertbackground=ACCENT,
                                   font=("Courier New", 9), highlightthickness=1,
                                   highlightbackground=BORDER, highlightcolor=ACCENT)
        self.out_entry.pack(side="left", fill="x", expand=True, ipady=5, padx=(0, 8))
        tk.Label(row, text="(blank = save alongside originals)",
                 bg=BG, fg=TEXT_DIM, font=("Courier New", 8)).pack(side="left", padx=(0, 8))
        tk.Button(row, text="Browse…", bg=BG3, fg=TEXT, relief="flat",
                  activebackground=BORDER, activeforeground=TEXT,
                  font=("Courier New", 9), padx=10, pady=3,
                  cursor="hand2", command=self._browse_output).pack(side="left")

        tk.Frame(root, bg=BORDER, height=1).pack(fill="x", padx=24, pady=(6, 0))

        log_frame = tk.Frame(root, bg=BG, padx=24, pady=8)
        log_frame.pack(fill="both", expand=True)
        tk.Label(log_frame, text="LOG", bg=BG, fg=TEXT_DIM,
                 font=("Courier New", 8)).pack(anchor="w")
        log_inner = tk.Frame(log_frame, bg=BG2, highlightthickness=1,
                              highlightbackground=BORDER)
        log_inner.pack(fill="both", expand=True, pady=(4, 0))
        self.log_text = tk.Text(log_inner, bg=BG2, fg=TEXT_DIM,
                                 font=("Courier New", 9), relief="flat",
                                 state="disabled", wrap="none", cursor="arrow",
                                 selectbackground=BG3)
        sb = tk.Scrollbar(log_inner, orient="vertical", command=self.log_text.yview,
                          bg=BG3, troughcolor=BG2, activebackground=BORDER)
        self.log_text.configure(yscrollcommand=sb.set)
        sb.pack(side="right", fill="y")
        self.log_text.pack(fill="both", expand=True, padx=4, pady=4)
        self.log_text.tag_configure("ok",  foreground=GREEN)
        self.log_text.tag_configure("err", foreground=RED)
        self.log_text.tag_configure("dim", foreground=TEXT_DIM)
        self.log_text.tag_configure("hdr", foreground=ACCENT)



    def _on_drop(self, event):
        self._add_paths([Path(p) for p in self.root.tk.splitlist(event.data)])

    def _browse_files(self):
        paths = filedialog.askopenfilenames(
            title="Select audio files",
            filetypes=[("Audio files", "*.wav *.flac *.aif *.aiff *.ogg *.opus *.mp3"),
                       ("All files", "*.*")])
        if paths:
            self._add_paths([Path(p) for p in paths])

    def _add_paths(self, paths):
        new = collect_sources(paths)
        existing = set(self.files)
        for f in new:
            if f not in existing:
                self.files.append(f)
                existing.add(f)
        self._update_file_label()
        self.drop_frame.configure(highlightbackground=ACCENT)
        self.root.after(400, lambda: self.drop_frame.configure(highlightbackground=BORDER))

    def _clear_files(self):
        self.files.clear()
        self._update_file_label()

    def _update_file_label(self):
        n = len(self.files)
        self.file_count_label.configure(
            text=f"{n} file{'s' if n != 1 else ''} queued" if n else "No files selected",
            fg=ACCENT if n else TEXT_DIM)

    def _browse_output(self):
        d = filedialog.askdirectory(title="Select output folder")
        if d:
            self.out_dir.set(d)

    def _log(self, text, tag=""):
        self.log_queue.put((text, tag))

    def _poll_log(self):
        try:
            while True:
                text, tag = self.log_queue.get_nowait()
                self.log_text.configure(state="normal")
                self.log_text.insert("end", text + "\n", tag)
                self.log_text.see("end")
                self.log_text.configure(state="disabled")
        except queue.Empty:
            pass
        self.root.after(50, self._poll_log)

    def _start_convert(self):
        if self.running or not self.files:
            if not self.files:
                self._log("⚠  No files queued. Drop some files first.", "err")
            return
        out_str = self.out_dir.get().strip()
        out_dir = Path(out_str) if out_str else None
        self.running = True
        self.convert_btn.configure(state="disabled", text="converting…", bg=ACCENT_DIM)
        threading.Thread(target=self._convert_thread,
                         args=(list(self.files), out_dir), daemon=True).start()

    def _build_dst(self, src, base_dir, out_dir):
        if out_dir:
            try:
                rel = src.relative_to(base_dir)
            except ValueError:
                rel = Path(src.name)
            return (out_dir / rel).with_suffix(".wav")
        return src.with_name(src.stem + "_24k_16bit_mono").with_suffix(".wav")

    def _convert_thread(self, sources, out_dir):
        total    = len(sources)
        ok       = 0
        errors   = 0
        base_dir = sources[0].parent
        self._log(f"{'─'*54}", "dim")
        self._log(f"  {total} file{'s' if total != 1 else ''}  →  24 kHz / 16-bit / Mono  (soxr VHQ)", "hdr")
        self._log(f"{'─'*54}", "dim")
        for i, src in enumerate(sources, 1):
            self.root.after(0, lambda i=i: self.progress_label.configure(text=f"{i}/{total}"))
            dst = self._build_dst(src, base_dir, out_dir)
            try:
                dur, orig_sr, orig_ch = convert_file(src, dst)
                ch_str = "mono" if orig_ch == 1 else f"{orig_ch}ch"
                self._log(f"  ✓  {src.name}  [{orig_sr} Hz {ch_str}  →  {dur:.1f}s]", "ok")
                ok += 1
            except Exception as e:
                self._log(f"  ✗  {src.name}  →  {e}", "err")
                errors += 1
        self._log(f"{'─'*54}", "dim")
        self._log(f"  Done.  {ok} converted" +
                  (f"  ·  {errors} error{'s' if errors != 1 else ''}" if errors else ""), 
                  "ok" if not errors else "err")
        self.root.after(0, self._finish)

    def _finish(self):
        self.running = False
        self.convert_btn.configure(state="normal", text="▶  CONVERT", bg=ACCENT)
        self.progress_label.configure(text="")


def main():
    if HAS_DND:
        root = TkinterDnD.Tk()
    else:
        root = tk.Tk()
    App(root)
    root.mainloop()


main()
