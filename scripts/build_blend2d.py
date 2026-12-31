"""Reproducible Blend2D 0.21.2 portable static-pipeline source build.

Uses Zig 0.17.1 as the C++ compiler and archiver. Preserves the exact L03-L09.2
numerical and SIMD configuration: static, no JIT/AsmJit, no fast-math,
floating-point contraction disabled, baseline SSE2 with runtime-dispatched
SIMD kernels.
"""
from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BLEND_ROOT = ROOT / "third_party" / "blend2d"

SIMD_FLAGS = {
    "sse2": [],
    "sse3": ["-msse3"],
    "ssse3": ["-mssse3"],
    "sse4_1": ["-msse4.1"],
    "sse4_2": ["-mpopcnt", "-mpclmul", "-msse4.2"],
    "avx": ["-mpopcnt", "-mpclmul", "-mavx"],
    "avx2": ["-mpopcnt", "-mpclmul", "-mbmi", "-mbmi2", "-mavx2", "-DBL_TARGET_OPT_POPCNT", "-DBL_TARGET_OPT_BMI2"],
    "avx2fma": ["-mpopcnt", "-mpclmul", "-mbmi", "-mbmi2", "-mavx2", "-mfma", "-DBL_TARGET_OPT_POPCNT", "-DBL_TARGET_OPT_BMI2", "-DBL_TARGET_OPT_FMA"],
    "avx512": ["-mpopcnt", "-mpclmul", "-mbmi", "-mbmi2", "-mavx512f", "-mavx512bw", "-mavx512dq", "-mavx512cd", "-mavx512vl", "-DBL_TARGET_OPT_POPCNT", "-DBL_TARGET_OPT_BMI2"],
}


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser(description="Build Blend2D 0.21.2 static archive from source.")
    parser.add_argument("target", choices=["windows", "linux"], help="Target platform (x86_64).")
    parser.add_argument("--zig", default=os.environ.get("ZIG", "zig"), help="Path to Zig 0.17.1 executable.")
    parser.add_argument("--jobs", type=int, default=max(1, min(os.cpu_count() or 4, 8)), help="Parallel compile jobs.")
    parser.add_argument("--manifest-out", default=None, help="Optional JSON build metadata output path.")
    args = parser.parse_args()

    triple = "x86_64-windows-gnu" if args.target == "windows" else "x86_64-linux-gnu"
    out = BLEND_ROOT / "build" / args.target
    out.mkdir(parents=True, exist_ok=True)

    ver = subprocess.run([args.zig, "version"], capture_output=True, text=True, check=True).stdout.strip()
    if ver != "0.17.1":
        raise SystemExit(f"Expected Zig 0.17.1, got {ver}")

    cm = (BLEND_ROOT / "CMakeLists.txt").read_text(encoding="utf-8")
    section = cm.split("set(BLEND2D_SRC_LIST", 1)[1].split("\n)", 1)[0]
    files = [
        BLEND_ROOT / p
        for p in re.findall(r"^\s+(blend2d/[^\s]+\.cpp)\s*$", section, re.M)
        if not re.search(r"_test(?:_\w+)?\.cpp$", p)
    ]

    start = time.perf_counter()

    def compile_one(p: Path) -> tuple[Path, list[str]]:
        obj = out / (str(p.relative_to(BLEND_ROOT)).replace("/", "_").replace("\\", "_") + ".o")
        suffix = next((k for k in SIMD_FLAGS if p.stem.endswith("_" + k)), None)
        cmd = [
            args.zig, "c++", "-target", triple,
            "-std=c++17", "-O2", "-DNDEBUG",
            "-DBL_STATIC", "-DBL_BUILD_NO_JIT", "-DBL_BUILD_OPT_AVX512",
            "-fno-fast-math", "-ffp-contract=off", "-fvisibility=hidden",
            *(SIMD_FLAGS[suffix] if suffix else []),
            "-I", str(BLEND_ROOT),
            "-c", str(p), "-o", str(obj),
        ]
        key = hashlib.sha256(("\0".join(cmd)).encode("utf-8") + p.read_bytes()).hexdigest()
        stamp = obj.with_suffix(".stamp")
        if not obj.exists() or not stamp.exists() or stamp.read_text(encoding="utf-8") != key:
            res = subprocess.run(cmd, capture_output=True)
            if res.returncode != 0:
                raise RuntimeError(f"{p}\n{res.stderr.decode(errors='replace')}")
            stamp.write_text(key, encoding="utf-8")
        return obj, cmd

    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        results = list(pool.map(compile_one, files))

    archive = out / "blend2d.a"
    ar_cmd = [args.zig, "ar", "rcs", str(archive), *[str(o) for o, _ in results]]
    subprocess.run(ar_cmd, check=True)
    elapsed = time.perf_counter() - start
    digest = sha256_file(archive)
    size = archive.stat().st_size

    meta = {
        "component": "blend2d",
        "version": "0.21.2",
        "target": triple,
        "zig_version": ver,
        "mode": "portable static pipelines; JIT disabled; no fast-math; fp-contract=off",
        "source_count": len(files),
        "seconds": round(elapsed, 2),
        "archive": str(archive.relative_to(ROOT)).replace("\\", "/"),
        "archive_bytes": size,
        "archive_sha256": digest,
    }
    if args.manifest_out:
        mp = Path(args.manifest_out)
        mp.parent.mkdir(parents=True, exist_ok=True)
        mp.write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")

    print(f"{args.target}: Blend2D 0.21.2 ({len(files)} sources) -> {archive} ({size} bytes, sha256={digest}) in {elapsed:.2f}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
