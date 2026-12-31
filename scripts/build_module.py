#!/usr/bin/env python3
"""Build a flashable Magisk zip for the TProxy Meta module.

The ARM64 mihomo binary is NOT stored in this repository. Either pass an
existing binary with --mihomo PATH or let this script download the pinned
official release and verify its SHA-256.
"""
from __future__ import annotations

import argparse
import gzip
import hashlib
import os
import re
import shutil
import sys
import tempfile
import time
import urllib.request
import zipfile
from pathlib import Path

DEFAULT_VERSION = "v1.19.36"
DEFAULT_URL = (
    "https://github.com/MetaCubeX/mihomo/releases/download/"
    "{version}/mihomo-android-arm64-v8-{version}.gz"
)
# SHA-256 of the uncompressed official mihomo v1.19.36 android arm64-v8 binary.
EXPECTED_SHA256 = "c6ed981640f62fe43befc6c455558c1b594869ee152199764465ef9b660f0f40"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def fetch_mihomo(url: str, dest: Path) -> None:
    req = urllib.request.Request(url, headers={"User-Agent": "mihomo-tproxy-builder"})
    with urllib.request.urlopen(req, timeout=180) as resp, dest.open("wb") as out:
        shutil.copyfileobj(resp, out)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--mihomo", help="path to an already decompressed android arm64 mihomo binary")
    ap.add_argument("--version", default=DEFAULT_VERSION)
    ap.add_argument(
        "--sha256",
        help="expected SHA-256 of the uncompressed binary; required for any version other than %s" % DEFAULT_VERSION,
    )
    ap.add_argument("--output", help="output zip path (default: dist/TProxyMeta-mihomo-<version>-arm64.zip)")
    args = ap.parse_args()

    root = Path(__file__).resolve().parent.parent
    module_dir = root / "module"
    if not (module_dir / "module.prop").is_file():
        sys.exit("module/module.prop is missing")

    version = args.version
    out = Path(args.output) if args.output else root / "dist" / f"TProxyMeta-mihomo-{version}-arm64.zip"
    out = out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="tproxy-build-") as td:
        tmp = Path(td)
        if args.mihomo:
            binary = Path(args.mihomo).resolve()
            if not binary.is_file():
                sys.exit(f"mihomo binary not found: {binary}")
        else:
            binary = tmp / "mihomo"
            url = DEFAULT_URL.format(version=version)
            gz = tmp / "mihomo.gz"
            print(f"Downloading {url}")
            fetch_mihomo(url, gz)
            with gzip.open(gz, "rb") as src, binary.open("wb") as dst:
                shutil.copyfileobj(src, dst)

        actual = sha256_file(binary)
        print(f"mihomo sha256: {actual}")
        if args.sha256:
            expected = args.sha256.strip().lower()
            if not re.fullmatch(r"[0-9a-f]{64}", expected):
                sys.exit("--sha256 must be exactly 64 hexadecimal characters")
        elif version == DEFAULT_VERSION:
            expected = EXPECTED_SHA256
        else:
            sys.exit(
                f"--sha256 is required for mihomo {version}; only {DEFAULT_VERSION} has a built-in pinned digest"
            )
        if actual.lower() != expected:
            sys.exit("SHA-256 mismatch for mihomo binary; refusing to build")
        if binary.stat().st_size < 10 * 1024 * 1024:
            sys.exit("mihomo binary looks too small")

        entries: list[tuple[str, Path, int]] = []
        for path in sorted(module_dir.rglob("*")):
            if not path.is_file():
                continue
            rel = path.relative_to(module_dir).as_posix()
            if path.name.startswith("."):
                continue
            mode = 0o755 if (rel.endswith(".sh") or rel in ("META-INF/com/google/android/update-binary",)) else 0o644
            entries.append((rel, path, mode))
        entries.append(("bin/mihomo", binary, 0o755))

        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
            for rel, path, mode in entries:
                zi = zipfile.ZipInfo(rel, date_time=time.localtime(path.stat().st_mtime)[:6])
                zi.compress_type = zipfile.ZIP_DEFLATED
                zi.external_attr = mode << 16
                with path.open("rb") as fh:
                    z.writestr(zi, fh.read(), compresslevel=9)

    with zipfile.ZipFile(out) as z:
        bad = z.testzip()
        if bad:
            sys.exit(f"zip integrity failure at {bad}")
        print(f"Built {out} ({out.stat().st_size} bytes, {len(z.namelist())} entries)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
