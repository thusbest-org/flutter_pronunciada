#!/usr/bin/env python3
"""Export Pronunciada English on-device scoring model assets.

Outputs:
  1. pronunciada.onnx               (~29.4 MB) universal speech model + add-on
  2. pronunciada-en.bin             (~13.6 MB) English calibration bundle
  3. pronunciada-en-lexicon.json.gz (~1.2 MB)  compact English phone lexicon

Usage:
  python3 tool/export_pronunciada_en.py [--out dist/pronunciada-en] [--extra-words-dir DIR ...]
"""
from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import os
import re
import subprocess
import sys
import tarfile
import urllib.request
from pathlib import Path

PRONUNCIADA_VERSION = "2.0.0"
PRONUNCIADA_TAG = f"v{PRONUNCIADA_VERSION}"
REPO_DIR = Path(__file__).resolve().parents[1]
DEFAULT_SRC = REPO_DIR / ".cache" / f"pronunciada-{PRONUNCIADA_VERSION}"
DEFAULT_OUT = REPO_DIR / "dist" / "pronunciada-en"
DEFAULT_VENV = REPO_DIR / ".cache" / "pronunciada-venv"


def ensure_release_src(src_dir: Path) -> None:
    if (src_dir / "pyproject.toml").is_file():
        return
    archive = REPO_DIR / ".cache" / f"pronunciada-{PRONUNCIADA_TAG}.tar.gz"
    archive.parent.mkdir(parents=True, exist_ok=True)
    if not archive.is_file():
        url = f"https://github.com/moglearn/pronunciada/archive/refs/tags/{PRONUNCIADA_TAG}.tar.gz"
        print(f"[export] downloading official release {PRONUNCIADA_TAG}: {url}")
        urllib.request.urlretrieve(url, str(archive) + ".part")
        Path(str(archive) + ".part").replace(archive)
    print(f"[export] extracting {archive} -> {src_dir}")
    src_dir.mkdir(parents=True, exist_ok=True)
    with tarfile.open(archive, "r:gz") as tf:
        prefix = tf.getnames()[0].split("/", 1)[0] + "/"
        for member in tf.getmembers():
            if not member.name.startswith(prefix):
                continue
            member.name = member.name[len(prefix):]
            if not member.name:
                continue
            tf.extract(member, src_dir)


def find_uv() -> str:
    from shutil import which

    found = which("uv")
    if found:
        return found
    for c in (
        Path.home() / ".local/share/mise/installs/uv/latest/uv-x86_64-apple-darwin/uv",
        Path.home() / ".local/share/mise/installs/uv/latest/uv-aarch64-apple-darwin/uv",
    ):
        if c.is_file() and os.access(c, os.X_OK):
            return str(c)
    raise SystemExit("uv not found; install uv or run inside a Python 3.12 venv")


def ensure_venv_python(src_dir: Path, venv_dir: Path) -> Path:
    py = venv_dir / "bin" / "python"
    uv = find_uv()
    if not py.is_file():
        print(f"[export] creating Python 3.12 venv at {venv_dir}")
        subprocess.check_call([uv, "venv", "--python", "3.12", str(venv_dir)])
    check = subprocess.run(
        [str(py), "-c", "import pronunciada, onnx, ciada, numpy"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    if check.returncode != 0:
        print("[export] installing pronunciada + onnx dependencies...")
        subprocess.check_call(
            [uv, "pip", "install", "--python", str(py), "-e", str(src_dir), "onnx"]
        )
    return py


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def compact_syllables(syllables: list[dict]) -> list[dict]:
    out: list[dict] = []
    for syl in syllables:
        phones_out: list[dict] = []
        for p in syl.get("phones", []):
            item: dict = {"ipa": p["ipa"]}
            if p.get("nucleus"):
                item["nucleus"] = True
            alts = p.get("alts")
            if alts:
                item["alts"] = alts
            phones_out.append(item)
        entry: dict = {"phones": phones_out}
        stress = syl.get("stress")
        if stress is not None and stress != 0:
            entry["stress"] = int(stress)
        out.append(entry)
    return out


def build_lexicon(src_dir: Path, out_path: Path, extra_dirs: list[Path]) -> None:
    sys.path.insert(0, str(src_dir))
    from pronunciada.core import phones_for

    lex_file = src_dir / "pronunciada" / "data" / "lex" / "en.tsv.gz"
    words: set[str] = set()
    with gzip.open(lex_file, "rt", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            token = line.split("\t", 1)[0].strip().lower()
            if token and re.fullmatch(r"[a-z]+(?:'[a-z]+)?", token):
                words.add(token)

    for candidate in extra_dirs:
        if not candidate.is_dir():
            continue
        for json_file in candidate.rglob("*.json"):
            try:
                if json_file.stat().st_size > 20 * 1024 * 1024:
                    continue
                text = json_file.read_text(encoding="utf-8", errors="ignore")
            except OSError:
                continue
            if '"word"' not in text:
                continue
            for m in re.finditer(r'"word"\s*:\s*"([A-Za-z][A-Za-z\'-]{0,40})"', text):
                words.add(m.group(1).lower())

    print(f"[export] building compact English lexicon ({len(words)} candidates)...")
    lexicon: dict[str, list[dict]] = {}
    errors = 0
    for w in sorted(words):
        try:
            target = phones_for(w, "en")
        except Exception:
            errors += 1
            continue
        twords = target.get("words") or []
        if len(twords) != 1:
            continue
        syls = twords[0].get("syllables") or []
        if not syls:
            continue
        if any(sum(1 for p in s.get("phones", []) if p.get("nucleus")) != 1 for s in syls):
            continue
        lexicon[w] = compact_syllables(syls)

    raw = json.dumps(lexicon, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with gzip.open(out_path, "wb", compresslevel=9) as gz:
        gz.write(raw)
    print(
        f"[export] lexicon ready: {out_path} "
        f"({len(lexicon)} words, skipped {errors}, raw {len(raw)/1048576:.2f} MB -> "
        f"gzip {out_path.stat().st_size/1048576:.2f} MB)"
    )


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--src", type=Path, default=DEFAULT_SRC)
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    parser.add_argument("--venv", type=Path, default=DEFAULT_VENV)
    parser.add_argument("--extra-words-dir", type=Path, action="append", default=[])
    parser.add_argument("--in-venv", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()

    ensure_release_src(args.src)

    if not args.in_venv:
        py = ensure_venv_python(args.src, args.venv)
        cmd = [
            str(py),
            str(Path(__file__).resolve()),
            "--src",
            str(args.src),
            "--out",
            str(args.out),
            "--venv",
            str(args.venv),
            "--in-venv",
        ]
        for d in args.extra_words_dir:
            cmd += ["--extra-words-dir", str(d)]
        subprocess.check_call(cmd)
        return

    args.out.mkdir(parents=True, exist_ok=True)

    print("[export] 1/3 exporting pronunciada.onnx...")
    subprocess.check_call(
        [sys.executable, str(args.src / "scripts" / "export_model.py"), "--out", str(args.out)],
        cwd=str(args.src),
    )

    print("[export] 2/3 exporting pronunciada-en.bin...")
    subprocess.check_call(
        [
            sys.executable,
            str(args.src / "scripts" / "export_cpp_bundle.py"),
            "--lang",
            "en",
            "--out",
            str(args.out),
        ],
        cwd=str(args.src),
    )

    print("[export] 3/3 exporting pronunciada-en-lexicon.json.gz...")
    build_lexicon(args.src, args.out / "pronunciada-en-lexicon.json.gz", args.extra_words_dir)

    print("\n[export] done:")
    for name in ("pronunciada.onnx", "pronunciada-en.bin", "pronunciada-en-lexicon.json.gz"):
        p = args.out / name
        size = p.stat().st_size
        print(f"  - {name}: {size} bytes ({size/1048576:.2f} MB) sha256={sha256_file(p)}")


if __name__ == "__main__":
    main()
