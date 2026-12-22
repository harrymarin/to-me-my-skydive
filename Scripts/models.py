# SPDX-License-Identifier: Apache-2.0
"""Acquire public model files and attribution. Check every digest before extracting."""

import hashlib
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

RELEASES = "https://github.com/k2-fsa/sherpa-onnx/releases/download/"
KWS = "sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01"
CTC = "sherpa-onnx-nemo-parakeet_tdt_ctc_110m-en-36000-int8"
ASSETS = {
    f"{RELEASES}kws-models/{KWS}.tar.bz2": "f170013b4716e41b62b9bfd809687c207cef798ef9bc6534d524e17af9b6561a",
    f"{RELEASES}asr-models/silero_vad.onnx": "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6",
    f"{RELEASES}asr-models/{CTC}.tar.bz2": "17f945007b52ccd8b7200ffc7c5652e9e8e961dfdf479cefcabd06cf5703630b",
    "https://raw.githubusercontent.com/microsoft/onnxruntime/v1.28.2/ThirdPartyNotices.txt": "0e07b95f3a8d6230037707c5c4a2b554d12c4cb67369669ac255635528ffcee2",
}
STEM = "epoch-12-avg-2-chunk-16-left-64"


def validate(path: Path, expected: str) -> None:
    with path.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != expected:
            raise SystemExit(
                f"SHA-256 mismatch for {path.name}. Remove the invalid cache entry and retry."
            )


def download(cache: Path) -> None:
    cache.mkdir(parents=True, exist_ok=True)
    for url, digest in ASSETS.items():
        path = cache / Path(url).name
        if path.exists():
            validate(path, digest)
        else:
            with tempfile.TemporaryDirectory(dir=cache) as temp:
                partial = Path(temp) / path.name
                print(f"Downloading {path.name}", flush=True)
                subprocess.run(
                    [
                        "/usr/bin/curl",
                        "-q",
                        "-fsSL",
                        "--proto",
                        "=https",
                        "--retry",
                        "3",
                        "--connect-timeout",
                        "20",
                        "-o",
                        str(partial),
                        url,
                    ],
                    check=True,
                )
                validate(partial, digest)
                partial.replace(path)
        print(f"Verified {path.name}")


def unpack(cache: Path, dest: Path, folder: str, names: dict[str, str]) -> None:
    remaining = {f"{folder}/{key}": val for key, val in names.items()}
    with tarfile.open(cache / f"{folder}.tar.bz2", "r|bz2") as archive:
        for item in archive:
            name = item.name.removeprefix("./")
            if name not in remaining:
                continue
            if not item.isfile():
                raise SystemExit(f"Expected a regular file for {name}")
            output = remaining.pop(name)
            with archive.extractfile(item) as source, (dest / output).open("wb") as out:
                shutil.copyfileobj(source, out)
            if not remaining:
                break
    if remaining:
        raise SystemExit(f"Missing model files in {folder}")


def install(cache: Path, dest: Path) -> None:
    dest.mkdir(parents=True, exist_ok=True)
    download(cache)
    names = {f"{kind}-{STEM}.onnx": f"{kind}.onnx" for kind in ("encoder", "decoder", "joiner")}
    names["tokens.txt"] = "tokens.txt"
    unpack(cache, dest, KWS, names)
    unpack(
        cache, dest, CTC, {"model.int8.onnx": "parakeet.int8.onnx", "tokens.txt": "parakeet-tokens.txt"}
    )
    shutil.copyfile(cache / "silero_vad.onnx", dest / "silero_vad.onnx")
    tables = Path(__file__).resolve().parents[1] / "Resources" / "Keywords"
    for name in ("keywords.txt", "actions.txt", "stop-guard.txt"):
        shutil.copyfile(tables / name, dest / name)
    # sherpa-onnx requires a regular keywords file. Each stream gets its actual table at runtime.
    (dest / "stream.txt").write_text(chr(10))


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("Usage: python Scripts/models.py CACHE DESTINATION")
    install(Path(sys.argv[1]), Path(sys.argv[2]))
