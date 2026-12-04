#!/usr/bin/env python3
"""
CHOOSE YOUR LIFE: makes the game's own sound effects, ambience and music.

Everything here is synthesised from scratch (no samples), so the files are
original and free to use. Run from the repository root:

    python3 tools/audio/make_audio.py

It needs Python 3 with numpy, and ffmpeg (with libvorbis) on the PATH. It writes:

    audio/cyl_sfx.ogg           every short sound effect, one after another
    audio/cyl_ambience.ogg      the Lifeville ambience loops and the busker's song
    audio/cyl_music_menu.ogg    menu music (loops)
    audio/cyl_music_game.ogg    music while making decisions (loops)
    audio/cyl_music_world.ogg   music while exploring Lifeville (loops)
    audio/cyl_music_reveal.ogg  music for the Life Reveals (loops)
    src/shared/Data/SoundSheet.luau   where each sound sits inside the two sheets

The sheets keep the number of uploads to six: Roblox limits how many audio
files an account can upload each month. The output is the same every run.
"""

import math
import os
import shutil
import subprocess
import sys
import tempfile
import wave

import numpy as np

SR = 44100
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
OUT_DIR = os.path.join(ROOT, "audio")
SHEET_LUAU = os.path.join(ROOT, "src", "shared", "Data", "SoundSheet.luau")

rng = np.random.default_rng(20261204)


# ===================================================================== basics
def n_of(seconds):
    return max(1, int(round(seconds * SR)))


def times(seconds):
    return np.arange(n_of(seconds)) / SR


def midi(m):
    return 440.0 * 2.0 ** ((m - 69) / 12.0)


def db(x):
    return 10.0 ** (x / 20.0)


def noise(seconds):
    return rng.standard_normal(n_of(seconds))


def fft_filter(x, response):
    """Filters x by a zero-phase magnitude response(freqs) -> gain."""
    n = len(x)
    size = 1 << int(math.ceil(math.log2(max(2, n))))
    spectrum = np.fft.rfft(x, size)
    freqs = np.fft.rfftfreq(size, 1.0 / SR)
    spectrum *= response(freqs)
    return np.fft.irfft(spectrum, size)[:n]


def lowpass(x, cutoff, order=2):
    return fft_filter(x, lambda f: 1.0 / np.sqrt(1.0 + (f / cutoff) ** (2 * order)))


def highpass(x, cutoff, order=2):
    def response(f):
        ratio = np.maximum(f, 1e-6) / cutoff
        return ratio ** order / np.sqrt(1.0 + ratio ** (2 * order))

    return fft_filter(x, response)


def bandpass(x, low, high, order=2):
    return highpass(lowpass(x, high, order), low, order)


def peak_band(x, centre, width):
    """A soft resonant band (a gaussian bump in the spectrum)."""
    return fft_filter(x, lambda f: np.exp(-0.5 * ((f - centre) / width) ** 2))


def brown(seconds):
    """Deep rumbling noise (integrated white noise with the drift removed)."""
    x = np.cumsum(noise(seconds))
    x = highpass(x, 20.0, 1)
    return x / (np.std(x) + 1e-9)


def pink(seconds):
    x = noise(seconds)
    y = fft_filter(x, lambda f: 1.0 / np.sqrt(np.maximum(f, 20.0) / 20.0))
    return y / (np.std(y) + 1e-9)


def fade(x, fade_in=0.003, fade_out=0.01):
    y = x.copy()
    a, b = min(len(y), n_of(fade_in)), min(len(y), n_of(fade_out))
    if a > 1:
        y[:a] *= np.linspace(0.0, 1.0, a)
    if b > 1:
        y[-b:] *= np.linspace(1.0, 0.0, b)
    return y


def envelope(n, attack, release, hold=None):
    """Attack / sustain / release (seconds) over n samples."""
    env = np.ones(n)
    a = min(n, n_of(attack))
    r = min(n - a, n_of(release))
    if a > 1:
        env[:a] = np.sin(np.linspace(0, math.pi / 2, a)) ** 2
    if r > 1:
        env[n - r:] *= np.cos(np.linspace(0, math.pi / 2, r)) ** 2
    return env


def place(buffer, sound, at_seconds, gain=1.0):
    """Adds a mono or stereo sound into buffer (same channel layout) at a time."""
    start = int(round(at_seconds * SR))
    if start >= len(buffer):
        return
    end = min(len(buffer), start + len(sound))
    if start < 0:
        sound = sound[-start:]
        start = 0
        end = min(len(buffer), len(sound))
    buffer[start:end] += sound[: end - start] * gain


def pan(mono, position):
    """Equal-power pan: -1 left, 0 centre, 1 right. Returns (n, 2)."""
    angle = (position + 1.0) * math.pi / 4.0
    return np.stack([mono * math.cos(angle), mono * math.sin(angle)], axis=1)


def convolve(x, ir):
    n = len(x) + len(ir) - 1
    size = 1 << int(math.ceil(math.log2(n)))
    return np.fft.irfft(np.fft.rfft(x, size) * np.fft.rfft(ir, size), size)[:n]


def reverb_ir(seconds, decay, brightness=5000.0, seed=1):
    """A smooth room / hall: decaying noise, darker as it fades."""
    local = np.random.default_rng(seed)
    t = np.arange(n_of(seconds)) / SR
    tail = local.standard_normal(len(t)) * np.exp(-t * 6.9 / decay)
    early = np.zeros_like(tail)
    for delay, gain in ((0.011, 0.5), (0.019, 0.35), (0.027, 0.3), (0.041, 0.22)):
        early[n_of(delay)] += gain * (1 if local.random() < 0.5 else -1)
    ir = lowpass(tail * 0.6, brightness, 1) + early
    ir[: n_of(0.008)] *= np.linspace(0, 1, n_of(0.008))  # pre-delay softness
    return ir / np.sqrt(np.sum(ir ** 2))


def add_reverb(x, mix=0.2, seconds=2.4, decay=2.0, brightness=5000.0):
    """Mono (n,) or stereo (n, 2). Output is longer by the reverb tail."""
    if x.ndim == 1:
        wet = convolve(x, reverb_ir(seconds, decay, brightness, 11))
        out = np.zeros(len(wet))
        out[: len(x)] += x * (1 - mix)
        return out + wet * mix
    left = convolve(x[:, 0], reverb_ir(seconds, decay, brightness, 21))
    right = convolve(x[:, 1], reverb_ir(seconds, decay, brightness, 37))
    out = np.zeros((len(left), 2))
    out[: len(x)] += x * (1 - mix)
    out[:, 0] += left * mix
    out[:, 1] += right * mix
    return out


def rms_db(x):
    return 20 * math.log10(np.sqrt(np.mean(np.square(x))) + 1e-12)


def limit(x, ceiling_db=-1.0, window=0.004):
    """A transparent peak limiter: turns the volume down smoothly around any
    peak that would pass the ceiling (never distorts quieter parts)."""
    ceiling = db(ceiling_db)
    level = np.max(np.abs(x), axis=1) if x.ndim == 2 else np.abs(x)
    need = np.minimum(1.0, ceiling / np.maximum(level, 1e-9))
    if need.min() >= 1.0:
        return x
    w = n_of(window)
    padded = np.pad(need, (w, w), constant_values=1.0)
    gain = np.lib.stride_tricks.sliding_window_view(padded, 2 * w + 1).min(axis=1)
    kernel = np.hanning(2 * w + 3)[1:-1]
    kernel /= kernel.sum()
    gain = np.convolve(np.pad(gain, (w, w), mode="edge"), kernel, mode="valid")
    y = x * (gain[:, None] if x.ndim == 2 else gain)
    return np.clip(y, -ceiling, ceiling)


def normalise_peak(x, peak_db):
    return x * (db(peak_db) / (np.max(np.abs(x)) + 1e-12))


def normalise_rms(x, target_db, ceiling_db=-1.0):
    return limit(x * db(target_db - rms_db(x)), ceiling_db)


def fold_loop(x, length_seconds):
    """Wraps everything after the loop end (ringing notes, reverb) back onto
    the start, so the loop plays seamlessly forever."""
    n = n_of(length_seconds)
    out = x[:n].copy()
    tail = x[n:]
    while len(tail) > 0:
        k = min(n, len(tail))
        out[:k] += tail[:k]
        tail = tail[k:]
    return out


def crossfade_loop(x, length_seconds, fade_seconds):
    """For noisy beds: blends the extra end over the start (equal power)."""
    n, f = n_of(length_seconds), n_of(fade_seconds)
    assert len(x) >= n + f
    out = x[:n].copy()
    w = np.linspace(0, math.pi / 2, f)
    out[:f] = x[:f] * np.sin(w) + x[n:n + f] * np.cos(w)
    return out


# ================================================================ instruments
def fm_tone(freq, seconds, ratio=1.0, index=1.0, index_decay=0.5, decay=0.6, attack=0.003, release=0.08):
    """Two-operator FM: bells (ratio 3.5), glass (2), electric piano (1)."""
    t = times(seconds)
    mod_index = index * np.exp(-t / index_decay)
    modulator = np.sin(2 * math.pi * freq * ratio * t)
    tone = np.sin(2 * math.pi * freq * t + mod_index * modulator)
    amp = np.exp(-t / decay) * envelope(len(t), attack, release)
    return tone * amp


def bell(freq, seconds=1.2, bright=1.0, decay=0.45):
    body = fm_tone(freq, seconds, ratio=2.0, index=1.3 * bright, index_decay=0.25, decay=decay)
    shimmer = fm_tone(freq * 4.0, seconds, ratio=3.5, index=0.6 * bright, index_decay=0.1, decay=decay * 0.35)
    return body + 0.12 * shimmer


def epiano(freq, seconds, velocity=0.8):
    t = times(seconds + 0.25)
    sustain = n_of(seconds)
    index = (0.6 + 1.4 * velocity) * np.exp(-t / 0.5) + 0.15
    tone = np.sin(2 * math.pi * freq * t + index * np.sin(2 * math.pi * freq * t))
    tine = np.sin(2 * math.pi * freq * 7.0 * t) * np.exp(-t / 0.02) * 0.15 * velocity
    amp = np.exp(-t / 1.6)
    release = np.ones(len(t))
    release[sustain:] = np.exp(-np.arange(len(t) - sustain) / (0.06 * SR))
    return (tone + tine) * amp * release * envelope(len(t), 0.002, 0.03) * velocity


def pluck(freq, seconds, brightness=1.0, pick=0.17, body_decay=1.1):
    """Plucked string (additive: upper harmonics fade faster)."""
    t = times(seconds)
    out = np.zeros(len(t))
    top = int(min(24, (SR * 0.45) / freq))
    for k in range(1, top + 1):
        amp = abs(math.sin(math.pi * k * pick)) / (k ** (1.25 - 0.2 * brightness))
        stretch = k * math.sqrt(1 + 0.00012 * k * k)
        tau = body_decay / (1 + 0.45 * (k - 1) / max(brightness, 0.2))
        out += amp * np.sin(2 * math.pi * freq * stretch * t + rng.random() * 0.3) * np.exp(-t / tau)
    click = bandpass(noise(0.012), 1500, 6000) * np.exp(-np.arange(n_of(0.012)) / (0.002 * SR)) * 0.05
    out[: len(click)] += click
    return out * envelope(len(t), 0.0015, 0.04) / 2.2


def soft_saw(freq, t, harmonics=12, darkness=4.0):
    out = np.zeros(len(t))
    top = int(min(harmonics, (SR * 0.45) / freq))
    for k in range(1, top + 1):
        out += np.sin(2 * math.pi * freq * k * t) * (1.0 / k) * math.exp(-(k - 1) / darkness)
    return out


def pad(freqs, seconds, attack=0.8, release=1.2, darkness=3.5, spread=0.6):
    """Warm chord pad, three slightly detuned voices per note, in stereo."""
    total = seconds + release
    t = times(total)
    env = envelope(len(t), attack, release)
    out = np.zeros((len(t), 2))
    for freq in freqs:
        for detune, position in ((-0.006, -spread), (0.0, 0.0), (0.006, spread)):
            voice = soft_saw(freq * (1 + detune), t + rng.random(), harmonics=10, darkness=darkness)
            out += pan(voice * env, position)
    return out / (len(freqs) * 3) * 2.2


def strings(freqs, seconds, attack=0.5, release=1.0):
    total = seconds + release
    t = times(total)
    vibrato = 1 + 0.003 * np.sin(2 * math.pi * 5.2 * t)
    env = envelope(len(t), attack, release)
    out = np.zeros((len(t), 2))
    for freq in freqs:
        for detune, position in ((-0.004, -0.5), (0.004, 0.5)):
            phase = 2 * math.pi * np.cumsum(np.full(len(t), freq * (1 + detune)) * vibrato) / SR
            voice = np.zeros(len(t))
            top = int(min(16, (SR * 0.45) / freq))
            for k in range(1, top + 1):
                voice += np.sin(k * phase) / k * math.exp(-(k - 1) / 5.0)
            out += pan(voice * env, position)
    return out / (len(freqs) * 2) * 1.8


def bass(freq, seconds, velocity=1.0):
    t = times(seconds + 0.1)
    sustain = n_of(seconds)
    tone = np.sin(2 * math.pi * freq * t) + 0.25 * np.sin(4 * math.pi * freq * t) + 0.08 * np.sin(6 * math.pi * freq * t)
    amp = 0.75 + 0.25 * np.exp(-t / 0.15)
    release = np.ones(len(t))
    release[sustain:] = np.exp(-np.arange(len(t) - sustain) / (0.02 * SR))
    return tone * amp * release * envelope(len(t), 0.004, 0.02) * velocity * 0.7


def whistle(freq, seconds, velocity=1.0):
    t = times(seconds + 0.08)
    vib = 1 + 0.006 * np.sin(2 * math.pi * 5.5 * t) * np.clip(t / 0.25, 0, 1)
    phase = 2 * math.pi * np.cumsum(freq * vib) / SR
    tone = np.sin(phase) + 0.08 * np.sin(2 * phase)
    breath = peak_band(noise(seconds + 0.08), freq, freq * 0.08) * 0.25
    return (tone + breath) * envelope(len(t), 0.035, 0.09) * velocity


def kick(velocity=1.0):
    t = times(0.45)
    freq = 48 + 72 * np.exp(-t / 0.035)
    phase = 2 * math.pi * np.cumsum(freq) / SR
    body = np.sin(phase) * np.exp(-t / 0.18)
    click = lowpass(noise(0.45), 3000) * np.exp(-t / 0.003) * 0.15
    return (body + click) * velocity


def hat(velocity=1.0, open_hat=False):
    t = times(0.35 if open_hat else 0.08)
    x = highpass(noise(len(t) / SR), 7000, 2)
    return x * np.exp(-t / (0.09 if open_hat else 0.018)) * velocity * 0.35


def shaker(velocity=1.0):
    t = times(0.09)
    x = bandpass(noise(0.09), 4000, 11000)
    env = np.minimum(t / 0.012, 1.0) * np.exp(-np.maximum(t - 0.012, 0) / 0.03)
    return x * env * velocity * 0.3


def clap(velocity=1.0):
    t = times(0.3)
    x = bandpass(noise(0.3), 900, 5000)
    env = np.exp(-t / 0.06)
    for burst in (0.0, 0.011, 0.022):
        env += np.where((t >= burst) & (t < burst + 0.008), 1.0, 0.0) * 0.6
    tone = np.sin(2 * math.pi * 190 * t) * np.exp(-t / 0.04) * 0.3
    return (x * env * 0.4 + tone) * velocity


def brush(velocity=1.0):
    t = times(0.25)
    x = bandpass(noise(0.25), 1500, 8000)
    env = np.minimum(t / 0.01, 1.0) * np.exp(-t / 0.08)
    return x * env * velocity * 0.35


def timpani(freq, velocity=1.0):
    t = times(2.5)
    f = freq * (1 + 0.15 * np.exp(-t / 0.05))
    phase = 2 * math.pi * np.cumsum(f) / SR
    body = (np.sin(phase) + 0.3 * np.sin(1.5 * phase)) * np.exp(-t / 0.9)
    thump = lowpass(noise(2.5), 600) * np.exp(-t / 0.03) * 0.3
    return (body + thump) * velocity * 0.8


def swell(seconds, velocity=1.0):
    """A soft cymbal swell rising into the next section."""
    t = times(seconds + 0.6)
    x = highpass(noise(seconds + 0.6), 3000, 2) * 0.3 + bandpass(noise(seconds + 0.6), 6000, 14000) * 0.2
    rise = np.clip(t / seconds, 0, 1) ** 2.5
    fall = np.where(t > seconds, np.exp(-(t - seconds) / 0.15), 1.0)
    return x * rise * fall * velocity


# ================================================================ sequencing
class Track:
    """A stereo buffer with a tempo, for placing notes in beats. Each part
    (pad, bass, drums...) is kept separately so the balance can be checked."""

    def __init__(self, bpm, bars, tail=4.0, beats_per_bar=4):
        self.beat = 60.0 / bpm
        self.bars = bars
        self.beats_per_bar = beats_per_bar
        self.length = bars * beats_per_bar * self.beat
        self.frames = n_of(self.length + tail)
        self.stems = {}

    def at(self, bar, beat=0.0):
        return ((bar - 1) * self.beats_per_bar + beat) * self.beat

    def add(self, sound, bar, beat=0.0, gain=1.0, position=0.0, stem="other"):
        if sound.ndim == 1:
            sound = pan(sound, position)
        if stem not in self.stems:
            self.stems[stem] = np.zeros((self.frames, 2))
        place(self.stems[stem], sound, self.at(bar, beat), gain)

    def mix(self):
        return sum(self.stems.values())


CHORD_TONES = {
    "": (0, 4, 7), "m": (0, 3, 7), "7": (0, 4, 7, 10), "m7": (0, 3, 7, 10), "maj7": (0, 4, 7, 11),
    "6": (0, 4, 7, 9), "sus4": (0, 5, 7), "m9": (0, 3, 7, 10, 14),
}
NOTE = {"C": 0, "C#": 1, "Db": 1, "D": 2, "D#": 3, "Eb": 3, "E": 4, "F": 5, "F#": 6, "Gb": 6, "G": 7, "G#": 8, "Ab": 8, "A": 9, "A#": 10, "Bb": 10, "B": 11}


def chord(name, low=52):
    """Close voicing of a chord name ("F", "Am7", "C/E") from MIDI note `low` up."""
    symbol, _, over = name.partition("/")
    root = symbol[:2] if len(symbol) > 1 and symbol[1] in "#b" else symbol[:1]
    quality = symbol[len(root):]
    base = NOTE[root]
    notes = []
    for interval in CHORD_TONES[quality]:
        m = low + ((base + interval - low) % 12)
        notes.append(m)
    notes.sort()
    bass_pc = NOTE[over] if over else base
    return notes, bass_pc


def bass_note(pc, low=36):
    return low + ((pc - low) % 12)


def master(track, name, rms_target=-18.0, reverb_mix=0.18, reverb_decay=2.2):
    mix = track.mix()
    total = rms_db(mix[: n_of(track.length)])
    balance = "  ".join(f"{stem} {rms_db(buf[: n_of(track.length)]) - total:+.1f}" for stem, buf in sorted(track.stems.items()))
    wet = add_reverb(mix, mix=reverb_mix, seconds=reverb_decay + 0.6, decay=reverb_decay)
    loop = np.stack([fold_loop(wet[:, 0], track.length), fold_loop(wet[:, 1], track.length)], axis=1)
    loop -= np.mean(loop, axis=0)
    loop = normalise_rms(loop, rms_target, -1.0)
    write_ogg(name, loop, quality=5)
    print(f"      parts (dB against the mix): {balance}")
    return loop


# ===================================================================== output
def write_ogg(name, samples, quality=4):
    """Writes 16-bit PCM to a temporary WAV, then encodes to OGG Vorbis."""
    data = np.asarray(samples, dtype=np.float64)
    if data.ndim == 1:
        data = data[:, None]
    peak = float(np.max(np.abs(data)))
    assert peak <= 1.0, f"{name} clips ({peak:.3f})"
    pcm = (np.clip(data, -1, 1) * 32767).astype("<i2")
    os.makedirs(OUT_DIR, exist_ok=True)
    target = os.path.join(OUT_DIR, name + ".ogg")
    with tempfile.TemporaryDirectory() as tmp:
        wav_path = os.path.join(tmp, name + ".wav")
        with wave.open(wav_path, "wb") as w:
            w.setnchannels(data.shape[1])
            w.setsampwidth(2)
            w.setframerate(SR)
            w.writeframes(pcm.tobytes())
        subprocess.run(
            ["ffmpeg", "-loglevel", "error", "-y", "-i", wav_path, "-map_metadata", "-1", "-fflags", "+bitexact",
             "-flags:a", "+bitexact", "-c:a", "libvorbis", "-q:a", str(quality), target],
            check=True,
        )
    seconds = len(data) / SR
    print(f"  {name}.ogg  {seconds:6.2f} s  {data.shape[1]} ch  peak {20 * math.log10(peak + 1e-12):6.1f} dB  "
          f"rms {rms_db(data):6.1f} dB  {os.path.getsize(target) / 1024:7.1f} KB")
    return target


# ==================================================================== effects
def bell_safe(freq, seconds=1.0, bright=1.0, decay=0.45):
    """bell() with the brightness eased off for high notes (no aliasing)."""
    return bell(freq, seconds, bright * min(1.0, 1500.0 / freq), decay)


def mono_pad(freqs, seconds, attack=0.05, release=0.6):
    return pad(freqs, seconds, attack=attack, release=release).mean(axis=1)


def sfx_click():
    t = times(0.06)
    body = np.sin(2 * math.pi * 520 * t) * np.exp(-t / 0.014)
    tick = np.sin(2 * math.pi * 1250 * t) * np.exp(-t / 0.006) * 0.6
    snap = lowpass(noise(0.06), 6000) * np.exp(-t / 0.0015) * 0.15
    return fade(body + tick + snap, 0.0005, 0.012)


def sfx_select():
    t = times(0.16)
    freq = 660 + 330 * (1 - np.exp(-t / 0.025))
    phase = 2 * math.pi * np.cumsum(freq) / SR
    return fade((np.sin(phase) + 0.2 * np.sin(2 * phase)) * np.exp(-t / 0.05), 0.002, 0.03)


def sfx_confirm():
    out = np.zeros(n_of(0.8))
    place(out, bell_safe(midi(76), 0.75, 0.9, 0.25), 0.0, 0.8)
    place(out, bell_safe(midi(83), 0.72, 0.9, 0.3), 0.07, 0.9)
    place(out, pluck(midi(64), 0.75, brightness=0.8), 0.0, 0.6)
    return fade(out, 0.001, 0.06)


def sfx_locked():
    out = np.zeros(n_of(0.3))
    for i, freq in enumerate((311.1, 246.9)):
        t = times(0.12)
        tone = (np.sin(2 * math.pi * freq * t) + 0.3 * np.sin(4 * math.pi * freq * t) + 0.1 * np.sin(6 * math.pi * freq * t)) * np.exp(-t / 0.035)
        place(out, fade(tone, 0.002, 0.02), i * 0.09)
    thud = lowpass(noise(0.08), 400) * np.exp(-times(0.08) / 0.015) * 0.5
    place(out, thud, 0.0)
    return fade(out, 0.0005, 0.03)


def sfx_positive():
    out = np.zeros(n_of(1.0))
    for i, m in enumerate((79, 83, 86)):
        place(out, bell_safe(midi(m), 0.9 - i * 0.05, 1.0, 0.3), i * 0.065, 0.7)
    place(out, bell_safe(midi(91), 0.7, 0.6, 0.25), 0.2, 0.25)
    return fade(out, 0.001, 0.08)


def sfx_negative():
    out = np.zeros(n_of(0.8))
    for i, (m, length) in enumerate(((69, 0.22), (65, 0.5))):
        t = times(length)
        freq = midi(m) * (1 - 0.03 * (t / length) ** 2 if i == 1 else 1)
        phase = 2 * math.pi * np.cumsum(freq * np.ones(len(t))) / SR
        tone = np.sin(phase) + 0.2 * np.sin(2 * phase) + 0.08 * np.sin(3 * phase)
        place(out, tone * envelope(len(t), 0.01, 0.12) * np.exp(-t / 0.45), i * 0.2, 0.8)
    return fade(out, 0.001, 0.05)


def sfx_age_up():
    out = np.zeros(n_of(0.95))
    t = times(0.7)
    base = noise(0.7)
    whoosh = np.zeros(len(t))
    for k, centre in enumerate(np.geomspace(350, 4000, 7)):
        layer = peak_band(base, centre, centre * 0.25)
        layer /= np.std(layer) + 1e-9
        whoosh += layer * np.exp(-0.5 * ((t - (0.08 + k * 0.07)) / 0.09) ** 2)
    place(out, whoosh * envelope(len(t), 0.05, 0.25) * 0.25, 0.0)
    for i, m in enumerate((96, 100, 103)):
        place(out, bell_safe(midi(m), 0.4, 0.5, 0.12), 0.42 + i * 0.06, 0.25)
    return fade(out, 0.002, 0.06)


def sfx_stage_complete():
    out = np.zeros(n_of(2.3))
    for i, m in enumerate((72, 76, 79, 84)):
        place(out, bell_safe(midi(m), 1.2, 1.0, 0.35), i * 0.09, 0.55)
        place(out, pluck(midi(m - 12), 1.0, brightness=1.0), i * 0.09, 0.35)
    place(out, mono_pad([midi(m) for m in (60, 64, 67, 72)], 1.2, attack=0.08, release=0.7), 0.38, 0.6)
    place(out, timpani(midi(36)), 0.38, 0.6)
    for i, m in enumerate((88, 91, 96)):
        place(out, bell_safe(midi(m), 0.8, 0.6, 0.25), 0.62 + i * 0.1, 0.25)
    return fade(out, 0.001, 0.3)


def sfx_notify():
    out = np.zeros(n_of(0.8))
    place(out, bell_safe(midi(81), 0.75, 0.9, 0.28), 0.0, 0.8)
    place(out, bell_safe(midi(88), 0.7, 0.8, 0.3), 0.09, 0.7)
    return fade(out, 0.001, 0.06)


SFX = [
    # name, maker, peak level (dB): frequent sounds are quieter
    ("Click", sfx_click, -12.0),
    ("Select", sfx_select, -10.0),
    ("Confirm", sfx_confirm, -5.0),
    ("Locked", sfx_locked, -7.0),
    ("Positive", sfx_positive, -5.0),
    ("Negative", sfx_negative, -9.0),
    ("AgeUp", sfx_age_up, -6.0),
    ("StageComplete", sfx_stage_complete, -3.0),
    ("Notify", sfx_notify, -6.0),
]

GRID = 441  # 10 ms: every sound in a sheet starts and ends on this grid


def on_grid(samples):
    return int(math.ceil(samples / GRID)) * GRID


def build_sheet(name, items, gap_seconds, quality, channels=1):
    """Lays sounds out one after another with silence between them; returns
    each sound's (start, end) in seconds."""
    cursor = on_grid(n_of(0.25))
    placed, regions = [], {}
    for key, sound in items:
        length = on_grid(len(sound))
        regions[key] = (cursor / SR, (cursor + length) / SR)
        placed.append((cursor, sound))
        cursor = on_grid(cursor + length + n_of(gap_seconds))
    sheet = np.zeros(cursor + n_of(1.0)) if channels == 1 else np.zeros((cursor + n_of(1.0), channels))
    for start, sound in placed:
        sheet[start:start + len(sound)] += sound
    write_ogg(name, sheet, quality)
    return regions


def build_sfx():
    items = [(key, normalise_peak(make(), peak)) for key, make, peak in SFX]
    return build_sheet("cyl_sfx", items, 0.5, quality=6)


# ====================================================================== music
def arp_tones(notes, up=12):
    tones = sorted(set(notes + [notes[0] + 12]))[:4]
    return [m + up for m in tones]


def melody(track, notes, instrument, stem, gain, position=0.0, start_bar=1):
    """notes: list of (bar offset, beat, length in beats, midi), bar offset from start_bar."""
    for bar_offset, beat, length, m in notes:
        track.add(instrument(midi(m), length * track.beat), start_bar + bar_offset, beat, gain, position, stem)


def music_menu():
    """Warm and hopeful: the title theme (84 BPM, F major, 16 bars)."""
    tr = Track(bpm=84, bars=16, tail=5.0)
    prog = ["F", "C/E", "Dm", "Bb", "F", "C/E", "Bb", "C", "Dm", "Bb", "F", "C", "Dm", "Bb", "Gm7", "C"]
    pattern = [0, 2, 1, 3, 2, 1, 3, 2]
    for bar, name in enumerate(prog, start=1):
        notes, root = chord(name, low=53)
        tr.add(pad([midi(m) for m in notes], tr.beat * 4, attack=0.7, release=1.2), bar, 0, 0.27, stem="pad")
        tones = arp_tones(notes)
        for i, idx in enumerate(pattern):
            tr.add(epiano(midi(tones[idx % len(tones)]), tr.beat * 0.9, 0.45 + 0.1 * (i % 2 == 0)), bar, i * 0.5, 0.36, -0.25 if i % 2 else 0.25, "keys")
        if bar >= 5:
            b = bass_note(root, 34)
            tr.add(bass(midi(b), tr.beat * 1.9), bar, 0, 0.5, stem="bass")
            tr.add(bass(midi(b + (7 if b + 7 <= 50 else -5)), tr.beat * 1.9), bar, 2, 0.4, stem="bass")
            tr.add(kick(0.5), bar, 0, 0.5, stem="drums")
            tr.add(kick(0.4), bar, 2, 0.5, stem="drums")
            for i in range(8):
                tr.add(shaker(0.9 if i % 2 else 0.55), bar, i * 0.5, 0.35, 0.3, "drums")
        if bar >= 9:
            tr.add(brush(0.6), bar, 1, 0.4, -0.1, "drums")
            tr.add(brush(0.6), bar, 3, 0.4, -0.1, "drums")
    tune = [
        (0, 0, 2, 81), (0, 2, 1, 79), (0, 3, 1, 77),
        (1, 0, 3, 74), (1, 3, 1, 77),
        (2, 0, 1.5, 81), (2, 1.5, 0.5, 84), (2, 2, 1, 81), (2, 3, 1, 79),
        (3, 0, 3, 79),
        (4, 0, 2, 81), (4, 2, 1, 84), (4, 3, 1, 86),
        (5, 0, 1.5, 86), (5, 1.5, 0.5, 84), (5, 2, 2, 81),
        (6, 0, 1, 79), (6, 1, 1, 77), (6, 2, 1, 74), (6, 3, 1, 77),
        (7, 0, 2, 79), (7, 2, 1, 76), (7, 3, 1, 72),
    ]
    melody(tr, tune, lambda f, s: bell_safe(f, s + 0.9, 0.8, 0.6), "melody", 0.55, 0.1, start_bar=9)
    return master(tr, "cyl_music_menu", rms_target=-19.0, reverb_mix=0.22, reverb_decay=2.6)


def music_game():
    """Calm and thoughtful while you decide (78 BPM, A minor, 16 bars)."""
    tr = Track(bpm=78, bars=16, tail=5.0)
    prog = ["Am7", "Fmaj7", "Cmaj7", "G6"] * 3 + ["Dm7", "Fmaj7", "G", "G"]
    swing = 0.06
    for bar, name in enumerate(prog, start=1):
        notes, root = chord(name, low=55)
        for i, m in enumerate(notes):
            tr.add(epiano(midi(m), tr.beat * 2.3, 0.55), bar, i * 0.016 / tr.beat, 0.36, -0.3 + 0.2 * i, "keys")
            tr.add(epiano(midi(m), tr.beat * 1.3, 0.4), bar, 2.5 + i * 0.014 / tr.beat, 0.28, -0.3 + 0.2 * i, "keys")
        b = bass_note(root, 33)
        tr.add(bass(midi(b), tr.beat * 1.4), bar, 0, 0.3, stem="bass")
        tr.add(bass(midi(b + 12 if b + 12 <= 52 else b), tr.beat * 0.4), bar, 1.5, 0.17, stem="bass")
        tr.add(bass(midi(b), tr.beat * 1.3), bar, 2.5, 0.25, stem="bass")
        if bar >= 3:
            tr.add(kick(0.55), bar, 0, 0.45, stem="drums")
            tr.add(kick(0.4), bar, 2.5, 0.45, stem="drums")
            tr.add(brush(0.8), bar, 1, 0.45, 0.1, "drums")
            tr.add(brush(0.8), bar, 3, 0.45, 0.1, "drums")
        for i in range(8):
            tr.add(hat(0.7 if i % 2 == 0 else 0.5), bar, i * 0.5 + (swing if i % 2 else 0), 0.28, 0.35, "drums")
    phrase_a = [
        (0, 0, 1, 76), (0, 1, 0.5, 79), (0, 1.5, 0.5, 76), (0, 2, 2, 74),
        (1, 0, 1.5, 72), (1, 1.5, 0.5, 69), (1, 2, 2, 72),
        (2, 0, 1, 76), (2, 1, 1, 74), (2, 2, 1, 76), (2, 3, 1, 79),
        (3, 0, 3, 74),
    ]
    phrase_b = [
        (0, 0, 1, 74), (0, 1, 1, 76), (0, 2, 1, 79), (0, 3, 1, 81),
        (1, 0, 1.5, 79), (1, 1.5, 0.5, 76), (1, 2, 2, 72),
        (2, 0, 2, 74), (2, 2, 1, 71), (2, 3, 1, 74),
        (3, 0, 2, 76),
    ]
    melody(tr, phrase_a, lambda f, s: pluck(f, s + 0.8, brightness=0.9), "melody", 0.7, -0.1, start_bar=5)
    melody(tr, phrase_b, lambda f, s: pluck(f, s + 0.8, brightness=0.9), "melody", 0.7, -0.1, start_bar=13)
    return master(tr, "cyl_music_game", rms_target=-21.0, reverb_mix=0.2, reverb_decay=2.0)


def music_world():
    """Cheerful and bouncy for walking around Lifeville (112 BPM, G major)."""
    tr = Track(bpm=112, bars=16, tail=4.0)
    prog = ["G", "D/F#", "Em", "C", "G", "D", "C", "D", "G", "Bm", "C", "G", "Am", "D", "C", "D"]
    pattern = [0, 1, 2, 3, 2, 1, 2, 3]
    for bar, name in enumerate(prog, start=1):
        notes, root = chord(name, low=52)
        tones = arp_tones(notes)
        for i, idx in enumerate(pattern):
            tr.add(pluck(midi(tones[idx % len(tones)]), tr.beat * 1.2, brightness=1.1), bar, i * 0.5, 0.42, 0.35 if i % 2 else -0.2, "guitar")
        for beat in (0, 2):
            for i, m in enumerate(notes):
                tr.add(pluck(midi(m), tr.beat * 1.6, brightness=0.8, pick=0.3), bar, beat + i * 0.01 / tr.beat, 0.32, -0.35, "strum")
        b = bass_note(root, 33)
        for beat, length, step, gain in ((0, 0.75, 0, 0.6), (1.5, 0.45, 12, 0.4), (2, 0.75, 0, 0.55), (3.5, 0.45, 7, 0.4)):
            note = b + step
            if note > 55:
                note -= 12
            tr.add(bass(midi(note), tr.beat * length), bar, beat, gain, stem="bass")
        tr.add(kick(0.8), bar, 0, 0.5, stem="drums")
        tr.add(kick(0.7), bar, 2, 0.5, stem="drums")
        tr.add(clap(0.7), bar, 1, 0.4, 0.05, "drums")
        tr.add(clap(0.7), bar, 3, 0.4, 0.05, "drums")
        for i in range(4):
            tr.add(hat(0.8, open_hat=(i == 3)), bar, i + 0.5, 0.3, 0.3, "drums")
        for i in range(16):
            tr.add(shaker(0.6 if i % 4 == 2 else 0.35), bar, i * 0.25, 0.25, -0.3, "drums")
    tune_a = [
        (0, 0, 0.5, 83), (0, 0.5, 0.5, 86), (0, 1, 1, 83), (0, 2, 1, 79), (0, 3, 1, 81),
        (1, 0, 1.5, 81), (1, 1.5, 0.5, 78), (1, 2, 1, 81), (1, 3, 1, 86),
        (2, 0, 1.5, 83), (2, 1.5, 0.5, 81), (2, 2, 1, 79), (2, 3, 1, 76),
        (3, 0, 2, 79), (3, 2, 1, 76), (3, 3, 1, 79),
        (4, 0, 0.5, 83), (4, 0.5, 0.5, 86), (4, 1, 1, 83), (4, 2, 1, 79), (4, 3, 1, 83),
        (5, 0, 1, 81), (5, 1, 0.5, 78), (5, 1.5, 0.5, 81), (5, 2, 2, 86),
        (6, 0, 1, 88), (6, 1, 1, 86), (6, 2, 1, 83), (6, 3, 1, 79),
        (7, 0, 3, 81),
    ]
    tune_b = [
        (0, 0, 1, 86), (0, 1, 1, 83), (0, 2, 1, 79), (0, 3, 1, 83),
        (1, 0, 1.5, 86), (1, 1.5, 0.5, 83), (1, 2, 2, 78),
        (2, 0, 1, 76), (2, 1, 1, 79), (2, 2, 1, 84), (2, 3, 1, 79),
        (3, 0, 2, 83), (3, 2, 2, 79),
        (4, 0, 1, 81), (4, 1, 1, 84), (4, 2, 1, 88), (4, 3, 1, 84),
        (5, 0, 1.5, 86), (5, 1.5, 0.5, 84), (5, 2, 1, 81), (5, 3, 1, 78),
        (6, 0, 1, 79), (6, 1, 1, 76), (6, 2, 1, 79), (6, 3, 1, 84),
        (7, 0, 2, 81), (7, 2, 1, 78), (7, 3, 1, 81),
    ]
    melody(tr, tune_a, whistle, "melody", 0.26, 0.1, start_bar=1)
    melody(tr, tune_b, lambda f, s: bell_safe(f, s + 0.5, 0.7, 0.4), "melody", 0.4, 0.15, start_bar=9)
    melody(tr, tune_b, lambda f, s: pluck(f, s + 0.4, brightness=1.2), "melody", 0.25, -0.15, start_bar=9)
    return master(tr, "cyl_music_world", rms_target=-19.0, reverb_mix=0.15, reverb_decay=1.6)


def music_reveal():
    """Wonder and a little emotion for the Life Reveals (70 BPM, A minor)."""
    tr = Track(bpm=70, bars=16, tail=6.0)
    prog = ["Am", "F", "C", "G", "Am", "F", "C", "E", "F", "G", "Em", "Am", "F", "G", "Esus4", "E"]
    for bar, name in enumerate(prog, start=1):
        notes, root = chord(name, low=55)
        tr.add(strings([midi(m) for m in notes], tr.beat * 4, attack=0.9, release=1.4), bar, 0, 0.45, stem="strings")
        b = bass_note(root, 33)
        tr.add(strings([midi(b), midi(b + 12)], tr.beat * 4, attack=0.6, release=1.2), bar, 0, 0.3, stem="low")
        tones = arp_tones(notes, up=12)
        if bar >= 5:
            steps = 8 if bar < 9 else 16
            for i in range(steps):
                idx = [0, 1, 2, 3, 2, 1, 2, 3][i % 8]
                tr.add(bell_safe(midi(tones[idx % len(tones)] + (12 if bar >= 9 and i % 4 == 3 else 0)), tr.beat * 1.2, 0.6, 0.35), bar, i * 4 / steps, 0.3 if steps == 8 else 0.22, 0.4 if i % 2 else -0.4, "bells")
        if bar in (1, 5, 9, 13):
            tr.add(timpani(midi(bass_note(root, 33))), bar, 0, 0.6, stem="drums")
        if bar >= 9:
            tr.add(kick(0.45), bar, 0, 0.45, stem="drums")
            tr.add(kick(0.3), bar, 0.75, 0.45, stem="drums")
            tr.add(kick(0.4), bar, 2, 0.45, stem="drums")
        if bar in (8, 12):
            tr.add(swell(tr.beat * 4), bar, 0, 0.35, stem="drums")
    lead = [
        (0, 0, 2, 81), (0, 2, 1, 79), (0, 3, 1, 77),
        (1, 0, 2, 79), (1, 2, 1, 81), (1, 3, 1, 83),
        (2, 0, 3, 83), (2, 3, 1, 76),
        (3, 0, 2, 81), (3, 2, 1, 84), (3, 3, 1, 88),
        (4, 0, 2, 84), (4, 2, 1, 81), (4, 3, 1, 77),
        (5, 0, 2, 86), (5, 2, 1, 83), (5, 3, 1, 79),
        (6, 0, 2, 81), (6, 2, 2, 83),
        (7, 0, 2, 80), (7, 2, 1, 83), (7, 3, 1, 76),
    ]
    melody(tr, lead, lambda f, s: strings([f], s, attack=0.12, release=0.5), "melody", 0.42, 0.0, start_bar=9)
    return master(tr, "cyl_music_reveal", rms_target=-19.0, reverb_mix=0.3, reverb_decay=3.2)


# =================================================================== ambience
LOOP = 12.0  # seconds per ambience loop
XFADE = 1.5  # seconds blended across the loop point

VOWELS = [(700, 1200), (500, 1800), (300, 2200), (500, 900), (350, 800), (600, 1600)]


def syllable(f0, vowel, seconds, child=False):
    t = times(seconds)
    f1, f2 = vowel
    if child:
        f1, f2 = f1 * 1.2, f2 * 1.2
    contour = f0 * (1 + 0.06 * (rng.random() - 0.5) + 0.04 * np.sin(2 * math.pi * rng.uniform(2, 5) * t))
    phase = 2 * math.pi * np.cumsum(contour) / SR
    voice = np.zeros(len(t))
    for k in range(1, 31):
        fk = k * f0
        if fk > (6000 if child else 4000):
            break
        weight = np.exp(-0.5 * ((fk - f1) / 130) ** 2) + 0.6 * np.exp(-0.5 * ((fk - f2) / 190) ** 2) + 0.04
        voice += weight / k ** 0.3 * np.sin(k * phase)
    breath = peak_band(noise(seconds), f2, 300) * 0.05
    return (voice + breath) * np.sin(np.linspace(0, math.pi, len(t))) ** 1.5


def talker(seconds, child=False, lively=1.0):
    out = np.zeros(n_of(seconds))
    f0 = rng.uniform(220, 330) if child else rng.uniform(95, 210)
    at = rng.uniform(0, 1.0)
    while at < seconds:
        for _ in range(int(rng.integers(3, 12))):
            length = rng.uniform(0.09, 0.22) / lively
            place(out, syllable(f0 * rng.uniform(0.92, 1.1), VOWELS[int(rng.integers(len(VOWELS)))], length, child), at)
            at += length + rng.uniform(0.02, 0.08)
        if child and rng.random() < 0.25:  # a laugh
            for i in range(int(rng.integers(3, 6))):
                place(out, syllable(f0 * 1.4 * (1 - 0.04 * i), VOWELS[0], 0.08, child), at, 0.9)
                at += 0.13
        at += rng.uniform(0.3, 1.2) / lively
    return out


def crowd(seconds, people, child=False, distance=2600.0, lively=1.0):
    out = np.zeros(n_of(seconds))
    for _ in range(people):
        out += talker(seconds, child, lively) * rng.uniform(0.3, 1.0)
    out = lowpass(out, distance, 2)
    return out / (np.std(out) + 1e-9)


def wind(seconds, cutoff=450.0):
    t = times(seconds)
    gust = 0.65 + 0.2 * np.sin(2 * math.pi * 0.07 * t + rng.random() * 6) + 0.15 * np.sin(2 * math.pi * 0.13 * t + rng.random() * 6)
    return lowpass(brown(seconds), cutoff, 2) * gust


def leaves(seconds):
    t = times(seconds)
    gust = lowpass(np.abs(noise(seconds)), 0.6, 1)
    gust = np.clip((gust - gust.mean()) / (gust.std() + 1e-9) * 0.5 + 0.5, 0.05, 1.5)
    return bandpass(noise(seconds), 2500, 7000) * gust * (0.8 + 0.2 * np.sin(2 * math.pi * 0.21 * t))


def tone_sweep(f_start, f_end, seconds, harmonics=(1.0, 0.1)):
    t = times(seconds)
    freq = f_start * (f_end / f_start) ** (t / seconds)
    phase = 2 * math.pi * np.cumsum(freq) / SR
    out = sum(a * np.sin((k + 1) * phase) for k, a in enumerate(harmonics))
    return out * np.sin(math.pi * t / seconds) ** 2


def bird(kind):
    if kind == "warble":
        parts = []
        for _ in range(int(rng.integers(4, 8))):
            f = rng.uniform(2600, 4800)
            parts.append(tone_sweep(f, f * rng.uniform(0.75, 1.3), rng.uniform(0.05, 0.11)))
            parts.append(np.zeros(n_of(rng.uniform(0.02, 0.06))))
        return np.concatenate(parts)
    if kind == "two-note":
        a = tone_sweep(3950, 3900, 0.28)
        b = tone_sweep(3350, 3300, 0.32)
        return np.concatenate([a, np.zeros(n_of(0.1)), b])
    t = times(rng.uniform(0.5, 0.8))  # trill
    freq = 4600 * (1 - 0.08 * t / t[-1])
    phase = 2 * math.pi * np.cumsum(freq) / SR
    return np.sin(phase) * (0.5 + 0.5 * np.sin(2 * math.pi * 18 * t)) ** 2 * np.sin(math.pi * t / t[-1])


def birds(seconds, count):
    out = np.zeros(n_of(seconds))
    for _ in range(count):
        kind = ["warble", "two-note", "trill"][int(rng.integers(3))]
        place(out, bird(kind), rng.uniform(0, seconds - 1.0), rng.uniform(0.15, 0.5))
    return add_reverb(out, mix=0.3, seconds=1.5, decay=1.2)[: len(out)]


def chimes(seconds, count):
    out = np.zeros(n_of(seconds))
    scale = [84, 86, 88, 91, 93, 96]
    at = rng.uniform(0, 1.5)
    for _ in range(count):
        place(out, fm_tone(midi(scale[int(rng.integers(len(scale)))]), 2.0, ratio=3.5, index=0.8, index_decay=0.3, decay=0.9), at, rng.uniform(0.3, 0.7))
        at += rng.uniform(0.15, 2.5)
        if at > seconds - 1:
            break
    return out


def fountain(seconds):
    t = times(seconds)
    water = bandpass(noise(seconds), 900, 9000) * (0.85 + 0.15 * lowpass(noise(seconds), 2.0, 1) / 0.02)
    water = water / (np.std(water) + 1e-9)
    drops = np.zeros(len(t))
    for _ in range(int(seconds * 25)):
        f = rng.uniform(500, 2000)
        length = 0.03
        u = times(length)
        drop = np.sin(2 * math.pi * np.cumsum(f * (1 + 0.3 * u / length)) / SR) * np.exp(-u / 0.008)
        place(drops, drop, rng.uniform(0, seconds - 0.05), rng.uniform(0.1, 0.4))
    return water * 0.5 + drops


def ball_bounces():
    out = np.zeros(n_of(1.8))
    at, gain = 0.0, 1.0
    for gap in (0.55, 0.4, 0.3, 0.2, 0.14):
        u = times(0.12)
        thump = np.sin(2 * math.pi * 120 * u) * np.exp(-u / 0.03) + lowpass(noise(0.12), 900) * np.exp(-u / 0.01) * 0.4
        place(out, thump, at, gain)
        at += gap
        gain *= 0.7
    return out


def sports_whistle():
    t = times(0.45)
    trill = 0.6 + 0.4 * np.sin(2 * math.pi * 32 * t)
    return np.sin(2 * math.pi * 2800 * t) * trill * envelope(len(t), 0.02, 0.08)


def car_pass(seconds=3.6):
    t = times(seconds)
    centre = seconds / 2
    loud = np.exp(-0.5 * ((t - centre) / (seconds / 5)) ** 2)
    f0 = rng.uniform(55, 80) * (1 + 0.05 * np.tanh((centre - t) / 0.5))
    phase = 2 * math.pi * np.cumsum(f0) / SR
    engine = sum(np.sin(k * phase) / k for k in range(1, 12))
    engine = lowpass(engine, 900, 2)
    tyres = bandpass(noise(seconds), 250, 2200)
    return (engine * 0.5 + tyres * 0.6) * loud


def horn():
    t = times(0.28)
    out = np.zeros(len(t))
    for f in (415.3, 523.3):
        for k in (1, 3, 5, 7, 9):
            out += np.sin(2 * math.pi * f * k * t) / k
    return lowpass(out, 2500, 2) * envelope(len(t), 0.01, 0.05)


def gull():
    parts = []
    for i in range(int(rng.integers(2, 4))):
        t = times(0.26)
        freq = 1750 * (1100 / 1750) ** (t / t[-1]) * (1 + 0.01 * np.sin(2 * math.pi * 30 * t))
        phase = 2 * math.pi * np.cumsum(freq) / SR
        call = sum(a * np.sin(k * phase) for k, a in ((1, 1.0), (2, 0.7), (3, 0.45), (4, 0.25), (5, 0.12)))
        parts.append(call * envelope(len(t), 0.02, 0.08) * np.exp(-t / 0.3))
        parts.append(np.zeros(n_of(0.12 + 0.05 * i)))
    return np.concatenate(parts)


def waves(seconds, period=6.0):
    t = times(seconds)
    cycle = (t % period) / period
    swell = np.where(cycle < 0.4, (cycle / 0.4) ** 2, np.exp(-(cycle - 0.4) * 4.5))
    surf = lowpass(pink(seconds), 700, 2) * (0.25 + 0.75 * swell)
    foam_cycle = ((t - 0.4) % period) / period
    foam_env = np.where(foam_cycle < 0.4, (foam_cycle / 0.4) ** 3, np.exp(-(foam_cycle - 0.4) * 6))
    foam = highpass(noise(seconds), 2500, 2) * foam_env * 0.35
    return surf + foam


def cricket(seconds, carrier, period, pulses):
    out = np.zeros(n_of(seconds))
    at = rng.uniform(0, period)
    u = times(0.018)
    pulse = np.sin(2 * math.pi * carrier * u) * np.sin(math.pi * u / u[-1]) ** 2
    while at < seconds - 0.2:
        for p in range(pulses):
            place(out, pulse, at + p * 0.028)
        at += period * (1 + 0.04 * (rng.random() - 0.5))
    return out


def owl():
    out = np.zeros(n_of(1.4))
    for i, start in enumerate((0.0, 0.55)):
        t = times(0.38)
        freq = 395 * (1 - 0.05 * t / t[-1])
        phase = 2 * math.pi * np.cumsum(freq) / SR
        hoot = (np.sin(phase) + 0.15 * np.sin(2 * phase)) * envelope(len(t), 0.06, 0.15)
        place(out, hoot, start, 1.0 if i == 0 else 0.8)
    return out


def ambience_bed(make, rms):
    """Makes LOOP + XFADE seconds, blends it into a seamless LOOP, sets level."""
    x = highpass(make(LOOP + XFADE), 70.0, 2)  # rumble nobody hears on a phone
    loop = crossfade_loop(x, LOOP, XFADE)
    return normalise_rms(loop, rms, -6.0)


def amb_plaza(seconds):
    return crowd(seconds, 9) * 0.8 + fountain(seconds) * 0.35 + pink(seconds) * 0.05


def amb_school(seconds):
    out = crowd(seconds, 9, child=True, distance=3800, lively=1.3) * 0.85 + leaves(seconds) * 0.05
    place(out, ball_bounces(), 2.5, 0.5)
    place(out, ball_bounces(), 8.2, 0.35)
    place(out, add_reverb(sports_whistle(), 0.5, 1.5, 1.2), 5.4, 0.12)
    return out + wind(seconds) * 0.1


def amb_park(seconds):
    return wind(seconds) * 0.2 + leaves(seconds) * 0.15 + birds(seconds, 8) * 1.4


def amb_residential(seconds):
    return wind(seconds, 350) * 0.15 + leaves(seconds) * 0.06 + birds(seconds, 4) * 1.0 + chimes(seconds, 6) * 0.15


def amb_hospital(seconds):
    t = times(seconds)
    room = lowpass(pink(seconds), 1200, 2) * 0.1 + lowpass(brown(seconds), 300, 2) * 0.05
    hum = (np.sin(2 * math.pi * 120 * t) + 0.3 * np.sin(2 * math.pi * 240 * t)) * 0.015
    out = room + hum
    u = times(0.09)
    beep = np.sin(2 * math.pi * 960 * u) * envelope(len(u), 0.005, 0.01)
    for i in range(int(seconds)):
        place(out, beep, i * 1.0 + 0.3, 0.35)
    chime = np.zeros(n_of(2.5))
    place(chime, bell_safe(midi(76), 1.4, 0.7, 0.5), 0.0)
    place(chime, bell_safe(midi(72), 1.4, 0.7, 0.5), 0.5)
    place(out, add_reverb(chime, 0.4, 2.0, 1.8), 6.0, 0.15)
    return out


def amb_city(seconds):
    out = lowpass(brown(seconds), 250, 2) * 0.35
    for at in (0.3, 4.4, 8.1):
        place(out, car_pass(rng.uniform(3.2, 4.2)), at, rng.uniform(0.35, 0.6))
    place(out, add_reverb(horn(), 0.5, 1.6, 1.4), 7.1, 0.08)
    return out + crowd(seconds, 4, distance=1800) * 0.35


def amb_harbour(seconds):
    out = waves(seconds) * 0.9
    for at in (1.8, 7.6):
        place(out, add_reverb(gull(), 0.35, 1.5, 1.2), at, rng.uniform(0.1, 0.15))
    buoy = fm_tone(midi(64), 3.0, ratio=1.4, index=2.0, index_decay=0.6, decay=1.2)
    place(out, add_reverb(buoy, 0.4, 2.0, 2.0), 9.5, 0.06)
    return out + wind(seconds) * 0.1


def amb_night(seconds):
    out = wind(seconds, 300) * 0.08
    out += cricket(seconds, 4600, 0.45, 3) * 0.12 + cricket(seconds, 4100, 0.62, 4) * 0.1 + cricket(seconds, 5200, 0.37, 2) * 0.06
    place(out, add_reverb(owl(), 0.45, 2.0, 1.8), 6.8, 0.12)
    return out


AMBIENCE = [
    # key in SoundIds, maker, loudness (dB RMS)
    ("AmbientPlaza", amb_plaza, -25.0),
    ("AmbientSchool", amb_school, -25.0),
    ("AmbientPark", amb_park, -27.0),
    ("AmbientResidential", amb_residential, -28.0),
    ("AmbientHospital", amb_hospital, -30.0),
    ("AmbientCity", amb_city, -25.0),
    ("AmbientHarbour", amb_harbour, -24.0),
    ("AmbientNight", amb_night, -28.0),
]


def busker_song():
    """Jay the busker's guitar song in the Plaza (96 BPM, 8 bars, mono)."""
    tr = Track(bpm=96, bars=8, tail=3.0)
    prog = ["C", "Am", "F", "G", "C", "Am", "Dm", "G"]
    shapes = {"C": [48, 52, 55, 60, 64], "Am": [45, 52, 57, 60, 64], "F": [41, 48, 53, 57, 60, 65], "G": [43, 47, 50, 55, 59, 67], "Dm": [50, 57, 62, 65]}
    strums = [(0.0, "down", 1.0), (1.0, "down", 0.8), (1.5, "up", 0.6), (2.5, "up", 0.6), (3.0, "down", 0.8), (3.5, "up", 0.55)]
    for bar, name in enumerate(prog, start=1):
        shape = shapes[name]
        for beat, direction, velocity in strums:
            strings_hit = shape if direction == "down" else list(reversed(shape))[:4]
            for i, m in enumerate(strings_hit):
                tr.add(pluck(midi(m), tr.beat * 1.4, brightness=0.9 * velocity + 0.3, pick=0.2), bar, beat + i * 0.011 / tr.beat, 0.3 * velocity, stem="guitar")
        tr.add(pluck(midi(shape[0] - 12 if shape[0] > 47 else shape[0]), tr.beat * 2, brightness=0.6), bar, 0, 0.35, stem="bass")
    mono_mix = tr.mix().mean(axis=1)
    wet = add_reverb(mono_mix, mix=0.18, seconds=1.8, decay=1.4)
    loop = fold_loop(wet, tr.length)
    return normalise_rms(loop - np.mean(loop), -20.0, -3.0), tr.length


def build_ambience():
    items = []
    for key, make, rms in AMBIENCE:
        items.append((key, ambience_bed(make, rms)))
    song, _ = busker_song()
    items.append(("BuskerMusic", song))
    return build_sheet("cyl_ambience", items, 1.0, quality=4)


# ======================================================================= main
def write_sheet_luau(sfx, ambience):
    def table(regions, indent="\t\t"):
        return "\n".join(f"{indent}{key} = {{ {start:.2f}, {stop:.2f} }}," for key, (start, stop) in regions.items())

    text = f"""--[[
	SoundSheet  (ReplicatedStorage.Shared.Data.SoundSheet)
	Made by tools/audio/make_audio.py, so edit that rather than this file.
	Where each sound sits inside the two audio sheets, as {{ start, end }} in
	seconds from the start of the file:
	  Sfx       short effects in audio/cyl_sfx.ogg (SoundIds.SfxSheet)
	  Ambience  looping ambience and the busker's song in
	            audio/cyl_ambience.ogg (SoundIds.AmbienceSheet)
	AudioController and AmbienceController play these parts of the sheets.
]]

return {{
	Sfx = {{
{table(sfx)}
	}},
	Ambience = {{
{table(ambience)}
	}},
}}
"""
    with open(SHEET_LUAU, "w", encoding="utf-8") as f:
        f.write(text)
    print(f"  wrote {os.path.relpath(SHEET_LUAU, ROOT)}")


def main():
    if shutil.which("ffmpeg") is None:
        sys.exit("ffmpeg is needed (with libvorbis): https://ffmpeg.org/download.html")
    print("Sound effects")
    sfx = build_sfx()
    print("Ambience and the busker")
    ambience = build_ambience()
    print("Music")
    music_menu()
    music_game()
    music_world()
    music_reveal()
    write_sheet_luau(sfx, ambience)


if __name__ == "__main__":
    main()
