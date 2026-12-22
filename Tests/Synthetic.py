# SPDX-License-Identifier: Apache-2.0
"""Synthetic speech only, always written to a file; no audio input or speaker playback."""

import hashlib
import itertools
import json
import re
import subprocess
import sys
import wave
from pathlib import Path

voices = [
    "Samantha",
    "Daniel",
    "Karen",
    "Moira",
    "Tessa",
    "Aman",
    "Rishi",
    "Tara",
    "Tingting",
    "Reed (英语（美国）)",
    "Sandy (英语（英国）)",
    "Flo (英语（美国）)",
]
commands = [
    "Skydive, on me!",
    "Skydive, stand down.",
    "Skydiving, on me!",
    "Skydiving, stand down.",
    "To me, my Skydive!",
    "To me, my Skydiving!",
    "Skydive, bye-bye!",
    "Skydiving, bye-bye!",
    "Skydive, stop!",
    "Skydiving, stop!",
    "Skydive, start!",
    "Skydiving, start!",
    "Hi, Skydive!",
    "Hi, Skydiving!",
    "Skydive on me",
    "Skydiving on me",
    "Skydive stand down",
    "Skydiving stand down",
    "To me my Skydive",
    "To me my Skydiving",
    "Skydive bye bye",
    "Skydiving bye bye",
    "Skydive stop",
    "Skydiving stop",
    "Skydive start",
    "Skydiving start",
    "Hi Skydive",
    "Hi Skydiving",
    "Goodbye, Skydive!",
    "Goodbye, Skydiving!",
    "Goodbye Skydive",
    "Goodbye Skydiving",
]
controls = [
    "Skydive, stand by.",
    "Skydive, stock.",
    "Skydive is on my Mac.",
    "Skydive, show me.",
    "Skydive, call me.",
    "Skydive, help me.",
    "Skydive, start the timer.",
    "Skydive, stop the music.",
    "I want to go skydiving.",
    "Stop skydiving.",
    "I am skydiving.",
    "Try skydiving.",
    "The sky is falling on me.",
    "Skydiving is fun.",
    "Skydiving all day.",
    "Skydive, are you there?",
    "Skydiving, can you stop?",
    "Skydiving, step down.",
    "Skydive, tell me.",
    "See you later.",
    "Bye-bye.",
    "Stop.",
    "Start.",
    "Stand down.",
    "Goodbye.",
    "Goodbye, Skype.",
    "Skydive, only.",
    "Skydiving, follow me.",
    "Skydive, on my way.",
    "I skydive.",
    "Skydive, goodbye.",
]


def batch(prefix, v, s, words, root):
    spec = json.dumps([v, s, words], ensure_ascii=False).encode()
    prefix += "_" + hashlib.sha256(spec).hexdigest()[:10]
    name = root / f"{prefix}_batch"

    def wavpath(i):
        return root / f"{prefix}_{i:02}.wav"

    result = [[str(wavpath(i)), v, str(s), w] for i, w in enumerate(words)]
    if all(wavpath(i).exists() for i in range(len(words))):
        return result
    phrase = " [[slnc 1140]] ".join(words)
    tmp = name.with_suffix(".aiff")
    audio = name.with_suffix(".wav")
    subprocess.run(
        ["/usr/bin/say", "-o", str(tmp), "-v", v, "-r", str(s), phrase],
        timeout=100,
        capture_output=True,
        check=True,
    )
    subprocess.run(
        [
            "ffmpeg",
            "-nostdin",
            "-v",
            "error",
            "-y",
            "-i",
            str(tmp),
            "-ac",
            "1",
            "-ar",
            "16000",
            "-acodec",
            "pcm_s16le",
            str(audio),
        ],
        timeout=45,
        capture_output=True,
        check=True,
    )
    probe = subprocess.run(
        [
            "ffmpeg",
            "-nostdin",
            "-hide_banner",
            "-i",
            str(audio),
            "-af",
            "silencedetect=noise=-51dB:d=0.78",
            "-f",
            "null",
            "-",
        ],
        timeout=30,
        capture_output=True,
        text=True,
        check=True,
    )
    starts = [float(p) for p in re.findall("silence_start: ([0-9.]+)", probe.stderr)]
    ends = [float(p) for p in re.findall("silence_end: ([0-9.]+)", probe.stderr)]
    with wave.open(str(audio)) as w:
        pcm = w.readframes(w.getnframes())
    length = len(pcm) // 2
    boundaries = (
        [0]
        + [round((a + b) * 8000) for a, b in zip(starts, ends) if a > 0.15 and b < length / 16000 - 0.05]
        + [length]
    )
    if len(boundaries) != len(words) + 1:
        if len(words) <= 1:
            raise RuntimeError((prefix, len(words), len(boundaries)))
        print("splitting", prefix, len(words), len(boundaries), flush=True)
        n = len(words) // 2
        return batch(prefix + "a", v, s, words[:n], root) + batch(prefix + "b", v, s, words[n:], root)
    for i, (a, b) in enumerate(itertools.pairwise(boundaries)):
        with wave.open(str(wavpath(i)), "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(16000)
            w.writeframes(pcm[a * 2 : b * 2])
    tmp.unlink()
    audio.unlink()
    return result


if __name__ == "__main__":
    root = Path(sys.argv[1] if len(sys.argv) > 1 else "fixtures").resolve()
    root.mkdir(parents=True, exist_ok=True)
    allrows = []
    for kind, words, speed, vs in [
        ("core", commands, 164, voices[:8]),
        ("quick", commands, 198, voices[:5]),
        ("control", controls, 172, voices[:8]),
        ("test", commands + controls, 172, voices[8:]),
    ]:
        for v in vs:
            tag = f"{kind}_{voices.index(v)}"
            try:
                rows = batch(tag, v, speed, words, root)
                allrows.extend(rows)
                (root / "data.json").write_text(json.dumps(allrows))
                print(tag, len(allrows), flush=True)
            except (OSError, subprocess.SubprocessError, RuntimeError, wave.Error) as e:
                print(tag, "error", str(e)[:130], flush=True)

    if not allrows:
        raise SystemExit("No local synthesizer voices available")
