"""Offline/build-time verification and extraction for Linux x86_64 GCC 13 runtime helpers.

Verifies the pinned Ubuntu 24.04 libgcc-13-dev objects (_divxc3.o, _mulxc3.o)
required by Eigen _Complex long double SysV ABI under Zig cross-compilation.
Never downloads automatically during runtime execution.
"""
from __future__ import annotations

import argparse
import hashlib
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
EXPECTED_DEB_SHA256 = "577669ab6c521d0b874575d0a680b716cbc8bbdcd03840551c61fe249a4b7b4c"
EXPECTED_OBJECTS = {
    "_divxc3.o": "0c4e4cadd4fd6d569e2f6003d997d524d15139df19d03ac6eefc558d6ad198c6",
    "_mulxc3.o": "084aa72a66d9e111a6bc6b06479618f848c3680301f7b70e462b4c7e42d86404",
}


def sha256_file(p: Path) -> str:
    h = hashlib.sha256()
    with p.open("rb") as f:
        for ch in iter(lambda: f.read(1 << 20), b""):
            h.update(ch)
    return h.hexdigest()


def verify_dir(target_dir: Path) -> int:
    ok = True
    for name, exp in EXPECTED_OBJECTS.items():
        fp = target_dir / name
        if not fp.is_file():
            print(f"MISSING: {fp}")
            ok = False
            continue
        actual = sha256_file(fp)
        if actual != exp:
            print(f"MISMATCH: {fp} expected={exp} actual={actual}")
            ok = False
        else:
            print(f"OK: {fp} ({fp.stat().st_size} B, sha256={actual})")
    return 0 if ok else 1


def extract_from_deb(deb_path: Path, out_dir: Path) -> int:
    if not deb_path.is_file():
        print(f"ERROR: .deb not found: {deb_path}")
        return 1
    actual_deb = sha256_file(deb_path)
    if actual_deb != EXPECTED_DEB_SHA256:
        print(f"ERROR: .deb SHA-256 mismatch: expected={EXPECTED_DEB_SHA256} actual={actual_deb}")
        return 1
    if not shutil.which("dpkg-deb") or not shutil.which("ar"):
        print("ERROR: dpkg-deb and ar are required on Linux to extract .deb objects.")
        return 1
    out_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        subprocess.run(["dpkg-deb", "-x", str(deb_path), str(tmp)], check=True)
        libgcc_matches = list(tmp.rglob("libgcc.a"))
        if not libgcc_matches:
            print("ERROR: libgcc.a not found inside .deb")
            return 1
        libgcc_a = libgcc_matches[0]
        for name in EXPECTED_OBJECTS:
            subprocess.run(["ar", "x", str(libgcc_a), name], cwd=str(out_dir), check=True)
    return verify_dir(out_dir)


def main() -> int:
    ap = argparse.ArgumentParser(description="Verify or extract pinned GCC 13 runtime objects.")
    ap.add_argument("--verify", action="store_true", help="Verify existing objects under --out-dir.")
    ap.add_argument("--from-deb", type=Path, default=None, help="Extract verified objects from local libgcc-13-dev .deb.")
    ap.add_argument("--out-dir", type=Path, default=ROOT / "third_party" / "gcc-runtime")
    args = ap.parse_args()
    if args.from_deb is not None:
        return extract_from_deb(args.from_deb, args.out_dir)
    return verify_dir(args.out_dir)


if __name__ == "__main__":
    raise SystemExit(main())
