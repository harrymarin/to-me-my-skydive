# SPDX-License-Identifier: Apache-2.0
"""Render seven UI cues from oscillators and seeded noise. No samples, files or mic input."""

import sys
import wave
from pathlib import Path

import numpy as np

RATE = 48_000
BEAT = 60 / 120
TAU = 2 * np.pi
RNG = np.random.default_rng(418)
GLASS = [(1, 1, 1), (2.001, 0.19, 0.84), (3.006, 0.094, 0.60), (4.018, 0.039, 0.40), (6.46, 0.017, 0.18)]
FELT = [(1, 1, 1), (2, 0.23, 0.66), (3, 0.126, 0.46), (4, 0.033, 0.33), (5, 0.013, 0.33)]


def frames(beats):
    return round(beats * BEAT * RATE)


def stereo(beats):
    return np.zeros((2, frames(beats)))


def peak(x, db):
    return x * 10 ** (db / 20) / max(1e-9, abs(x).max())


def place(mix, layer, beat, level, pan=0):
    at = frames(beat)
    n = min(layer.shape[-1], mix.shape[-1] - at)
    if n <= 0:
        return
    if layer.ndim == 1:
        angle = (1 + pan) * np.pi / 4
        layer = np.stack((np.cos(angle) * layer, np.sin(angle) * layer))
    mix[:, at : at + n] += peak(layer, level)[:, :n]


def air(beats, low, high):
    n = frames(beats)
    white = RNG.standard_normal(n)
    freq = np.fft.rfftfreq(n, 1 / RATE)
    band = (freq > low) & (freq < high)
    return np.fft.irfft(np.fft.rfft(white) * band, n=n)


def chime(note, decay, spectrum=GLASS, attack=0.007, bend=0.019):
    time = np.arange(frames(1.6)) / RATE
    frequency = 440 * 2 ** ((note - 69) / 12)
    phase = TAU * frequency * (time + bend * 0.008 * (1 - np.exp(-time / 0.008)))
    body = sum(
        gain * np.sin(ratio * phase + 0.28 * i) * np.exp(-time / (BEAT * decay * sustain))
        for i, (ratio, gain, sustain) in enumerate(spectrum)
    )
    return body * (1 - np.exp(-time / (BEAT * attack))) ** 1.4


def room(mix, amount):
    # Several short reflections in slightly different positions for each ear.
    out = mix.copy()
    for offset, gain in [
        (0.021, 0.78),
        (0.036, 0.48),
        (0.059, 0.38),
        (0.096, 0.22),
        (0.139, 0.14),
        (0.221, 0.08),
    ]:
        for ch in range(2):
            delay = frames(offset + 0.003 * ch)
            if delay < mix.shape[1]:
                out[ch, delay:] += amount * gain * mix[1 - ch, :-delay]
    return out


def write(path, signal, db, fade=0.06):
    signal[:, :32] *= np.linspace(0, 1, 32)
    n = frames(fade)
    signal[:, -n:] *= np.cos(np.linspace(0, np.pi / 2, n)) ** 2
    signal = peak(signal, db)
    if not np.isfinite(signal).all() or abs(signal).max() >= 1:
        raise ValueError("invalid waveform")
    values = np.rint(signal.T * 8388607).astype("<i4")
    raw = np.ascontiguousarray(values).view(np.uint8).reshape(-1, 4)[:, :3]
    with wave.open(str(path), "wb") as w:
        w.setparams((2, 3, RATE, 0, "NONE", ""))
        w.writeframes(raw.tobytes())
    return signal


def click(i):
    # Ceramic attack, damped key travel and a quieter return.
    mix = stereo(0.18)
    time = np.arange(mix.shape[1]) / RATE
    shift = (1, 0.943, 1.052)[i]
    contact = (0.031, 0.026, 0.034)[i]
    for j, (freq, gain, life) in enumerate(
        [
            (385, 0.74, 0.009),
            (735, 0.93, 0.0058),
            (1225, 0.49, 0.0053),
            (2260, 0.37, 0.0039),
            (4310, 0.10, 0.002),
        ]
    ):
        tone = np.sin(TAU * freq * shift * time + 0.27 * j) * np.exp(-time / life)
        place(mix, tone * (1 - np.exp(-time / 0.00026)), 0.0015, -6 + 20 * np.log10(gain))
    place(mix, air(0.18, 1150, 7800) * np.exp(-time / 0.00195), 0.001, -5.1)
    place(mix, air(0.18, 750, 5100) * np.exp(-time / 0.0022), contact, -11.9, 0.09)
    place(mix, np.sin(TAU * time * shift * 596) * np.exp(-time / 0.0065), contact, -13.2)
    return room(mix, 0.05)


def render(out):
    out.mkdir(parents=True, exist_ok=True)
    clicks = [
        write(out / f"Click{i + 1}.wav", click(i), level, 0.03)
        for i, level in enumerate((-10.6, -11.2, -11.0))
    ]

    # A rising fifth at beat 1/4 (125 ms). Skydive plays its own ready sound later.
    mix = stereo(1.37)
    place(mix, clicks[0], 0, -15.4)
    breath = air(0.38, 1400, 6500)
    place(mix, breath * np.sin(np.linspace(0, np.pi, len(breath))) ** 1.55, 0.001, -30, 0.13)
    place(mix, chime(50, 0.126, FELT, 0.023, 0.10), 0.002, -6)
    place(mix, chime(62, 0.182, FELT, 0.010), 0.006, -4.6, -0.06)
    place(mix, chime(74, 0.186), 0.007, -3.4, -0.15)
    place(mix, chime(81, 0.208), 0.25, -2.35, 0.14)
    place(mix, chime(86, 0.143), 0.267, -14.6, 0.24)
    place(mix, chime(93, 0.042, GLASS, 0.002), 0.246, -21, 0.18)
    up = write(out / "Acquire.wav", room(mix, 0.19), -5.4, 0.236)

    mix = stereo(1.15)
    place(mix, chime(76, 0.126), 0.003, -10.2, 0.12)
    place(mix, chime(69, 0.13), 0.012, -3, 0.06)
    place(mix, chime(62, 0.164, FELT, 0.011), 0.209, -1.4, -0.04)
    place(mix, chime(50, 0.109, FELT, 0.016), 0.210, -4.9)
    place(mix, clicks[1], 0.202, -11.9)
    down = write(out / "Release.wav", room(mix, 0.133), -7, 0.24)

    mix = stereo(0.68)
    place(mix, chime(69, 0.102, FELT, 0.013), 0.001, -4)
    place(mix, chime(74, 0.115, GLASS, 0.01), 0.09, -7.7)
    done = write(out / "Done.wav", room(mix, 0.12), -11, 0.14)

    mix = stereo(0.73)
    place(mix, chime(60, 0.09, FELT), 0.003, -2.5)
    place(mix, chime(57, 0.088, FELT), 0.206, -4.5)
    write(out / "Wait.wav", room(mix, 0.09), -10)

    if len(sys.argv) > 2:
        preview = stereo(9.1)
        for time, cue in zip((0.18, 2.49, 3.37, 4.17, 5.22, 7), (up, *clicks, done, down)):
            offset = frames(time)
            preview[:, offset : offset + cue.shape[1]] += cue
        write(Path(sys.argv[2]), preview, -2)


if __name__ == "__main__":
    render(Path(sys.argv[1]))
