"""Deterministic Windows/Linux runtime and developer/source bundle packager for fano-sci.

Supports explicit allowlists, strict forbidden-path checks, SHA-256 manifest
generation, executable bit preservation for Linux ELF binaries, and private
distribution status for release assets and local Linux builds.

Python 3 stdlib only.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import subprocess
import tarfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
VERSION = "0.2.0-alpha"

FORBIDDEN_SUBSTRINGS = (
    "verification/",
    ".zig-cache/",
    "zig-out/",
    "src/session/",
    "__pycache__/",
    ".git/",
    "third_party/gcc-runtime/",
)

SOURCE_ALLOWLIST = (
    ".github",
    ".gitignore",
    "CONTRIBUTING.md",
    "LICENSE",
    "ROADMAP.md",
    "gallery",
    "build.zig",
    "build.zig.zon",
    "README.md",
    "THIRD_PARTY_NOTICES.md",
    "src",
    "python",
    "examples",
    "scripts",
    "assets/fonts",
    "third_party/blend2d",
    "third_party/eigen-5.0.1",
    "third_party/licenses",
    "third_party/DEPENDENCIES.json",
    "docs",
    "fixtures",
)

USAGE_TEXT = (
    "fano-sci 0.2.0-alpha standalone runtime bundle\n"
    "==============================================\n\n"
    "First-party code: MIT License (Copyright (c) 2026 Fabian Figueroa; see LICENSE).\n"
    "All five bundled SIL OFL 1.1 fonts match official upstream releases byte-for-byte.\n\n"
    "Keep fonts/ adjacent to executables (SHA-256 verified at runtime).\n\n"
    "Examples:\n"
    "  ./fanosci-figure --version\n"
    "  ./fanosci --version\n"
    "  ./fanosci matrix examples/rotation.json --output-format json\n"
    "  ./fanosci-figure matrix examples/rotation.json --figure transformation --export out.pdf\n"
)


def sha256_file(p: Path) -> str:
    h = hashlib.sha256()
    with p.open("rb") as f:
        for ch in iter(lambda: f.read(1 << 20), b""):
            h.update(ch)
    return h.hexdigest()


def assert_no_forbidden(rel: str) -> None:
    norm = rel.replace("\\", "/")
    for bad in FORBIDDEN_SUBSTRINGS:
        if bad in norm:
            raise ValueError(f"Forbidden path detected in bundle: {norm}")
    if Path(norm).suffix.lower() in {".o", ".obj", ".a", ".pdb", ".pyc"}:
        raise ValueError(f"Forbidden build artifact: {norm}")


def copy_if_exists(src: Path, dst: Path) -> bool:
    if src.is_file():
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)
        return True
    return False


def stage_runtime(plat: str, bin_dir: Path, stage: Path, do_strip: bool, lib_dir: Path | None = None, include_dir: Path | None = None) -> dict[str, dict]:
    if stage.exists():
        raise FileExistsError(f"Stage directory already exists: {stage}")
    stage.mkdir(parents=True, exist_ok=True)
    ext = ".exe" if plat == "windows" else ""
    required_bins = [f"fanosci-figure{ext}", f"fanosci{ext}"]
    for name in required_bins:
        src = bin_dir / name
        if not src.is_file():
            raise FileNotFoundError(f"Missing required {plat} binary: {src}")
        dst = stage / name
        shutil.copy2(src, dst)
        if do_strip and plat == "linux":
            subprocess.run(["strip", str(dst)], check=True)

    # Shared library + public C header + optional import lib (shared library & header are MANDATORY)
    shared_name = "fano_sci.dll" if plat == "windows" else "libfano_sci.so"
    shared_src = (bin_dir / shared_name) if (bin_dir / shared_name).is_file() else ((lib_dir / shared_name) if lib_dir else None)
    if not shared_src or not shared_src.is_file():
        raise FileNotFoundError(f"Missing mandatory shared library: {shared_name}")
    shutil.copy2(shared_src, stage / shared_name)
    if plat == "windows":
        for cand_lib in [bin_dir / "fano_sci.lib", (lib_dir / "fano_sci.lib") if lib_dir else bin_dir / "fano_sci.lib"]:
            if cand_lib.is_file():
                shutil.copy2(cand_lib, stage / "fano_sci.lib")
                break
    hdr_src = (include_dir / "fano_sci_c.h") if (include_dir and (include_dir / "fano_sci_c.h").is_file()) else (ROOT / "src" / "backend" / "fano_sci_c.h")
    if not hdr_src.is_file():
        raise FileNotFoundError(f"Missing mandatory public C header: {hdr_src}")
    copy_if_exists(hdr_src, stage / "include" / "fano_sci_c.h")

    # Mandatory first-party LICENSE, Python adapter, fonts, notices, docs, example inputs
    lic_src = ROOT / "LICENSE"
    if not lic_src.is_file():
        raise FileNotFoundError(f"Missing mandatory first-party LICENSE: {lic_src}")
    shutil.copy2(lic_src, stage / "LICENSE")
    if (ROOT / "python").is_dir():
        shutil.copytree(ROOT / "python", stage / "python", ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
    else:
        raise FileNotFoundError("Missing mandatory python/ adapter directory")
    shutil.copytree(ROOT / "assets" / "fonts", stage / "fonts")
    shutil.copytree(ROOT / "third_party" / "licenses", stage / "licenses")
    if not (ROOT / "docs").is_dir():
        raise FileNotFoundError("Missing mandatory docs/ directory")
    shutil.copytree(ROOT / "docs", stage / "docs")
    if not (ROOT / "THIRD_PARTY_NOTICES.md").is_file():
        raise FileNotFoundError("Missing mandatory THIRD_PARTY_NOTICES.md")
    shutil.copy2(ROOT / "THIRD_PARTY_NOTICES.md", stage / "THIRD_PARTY_NOTICES.md")
    if not (ROOT / "third_party" / "DEPENDENCIES.json").is_file():
        raise FileNotFoundError("Missing mandatory third_party/DEPENDENCIES.json")
    shutil.copy2(ROOT / "third_party" / "DEPENDENCIES.json", stage / "DEPENDENCIES.json")
    copy_if_exists(ROOT / "fixtures" / "l02-1" / "rotation.json", stage / "examples" / "rotation.json")
    copy_if_exists(ROOT / "fixtures" / "l07-1" / "ml-training-run.jsonl", stage / "examples" / "ml-training-run.jsonl")
    copy_if_exists(ROOT / "fixtures" / "l05-1" / "integrated.csv", stage / "examples" / "integrated.csv")
    copy_if_exists(ROOT / "examples" / "integrated.schema.json", stage / "examples" / "integrated.schema.json")
    (stage / "USAGE.txt").write_text(USAGE_TEXT, encoding="utf-8")

    records: dict[str, dict] = {}
    for fp in sorted(p for p in stage.rglob("*") if p.is_file()):
        rel = fp.relative_to(stage).as_posix()
        assert_no_forbidden(rel)
        records[rel] = {"bytes": fp.stat().st_size, "sha256": sha256_file(fp)}
    return records


def build_source_bundle(out_dir: Path, stage_name: str = "source-dev") -> tuple[Path, dict[str, dict]]:
    stage = out_dir / stage_name
    if stage.exists():
        raise FileExistsError(f"Stage directory already exists: {stage}")
    stage.mkdir(parents=True, exist_ok=True)
    for rel in SOURCE_ALLOWLIST:
        src = ROOT / rel
        if not src.exists():
            raise FileNotFoundError(src)
        dst = stage / rel
        if src.is_dir():
            shutil.copytree(src, dst, ignore=shutil.ignore_patterns("__pycache__", "*.pyc", ".zig-cache", "zig-out", "build"))
        else:
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dst)
    records: dict[str, dict] = {}
    for fp in sorted(p for p in stage.rglob("*") if p.is_file()):
        rel = fp.relative_to(stage).as_posix()
        assert_no_forbidden(rel)
        records[rel] = {"bytes": fp.stat().st_size, "sha256": sha256_file(fp)}
    tar_path = out_dir / f"fano-sci-{VERSION}-public-source-snapshot.tar.gz"
    with tarfile.open(tar_path, "w:gz", compresslevel=6) as tf:
        for fp in sorted(p for p in stage.rglob("*") if p.is_file()):
            rel = fp.relative_to(stage).as_posix()
            ti = tf.gettarinfo(str(fp), arcname=rel)
            ti.mode = 0o755 if fp.suffix == ".sh" else 0o644
            with fp.open("rb") as f:
                tf.addfile(ti, f)
    return tar_path, records


def main() -> int:
    ap = argparse.ArgumentParser(description="Package Windows/Linux runtime and developer/source bundles.")
    ap.add_argument("--win-bin-dir", type=Path, default=None)
    ap.add_argument("--win-lib-dir", type=Path, default=None)
    ap.add_argument("--linux-bin-dir", type=Path, default=None)
    ap.add_argument("--linux-lib-dir", type=Path, default=None)
    ap.add_argument("--include-dir", type=Path, default=None)
    ap.add_argument("--source-bundle", action="store_true", help="Build developer/source tar.gz using explicit allowlist.")
    ap.add_argument("--out-dir", type=Path, default=ROOT / "dist")
    ap.add_argument("--strip", action="store_true")
    ap.add_argument("--baseline", default=VERSION)
    args = ap.parse_args()

    if not args.win_bin_dir and not args.linux_bin_dir and not args.source_bundle:
        raise SystemExit("Specify at least one of --win-bin-dir, --linux-bin-dir, or --source-bundle.")

    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    manifest: dict = {
        "schema_version": "fano-sci-bundle-manifest-2",
        "version": VERSION,
        "baseline": args.baseline,
        "distribution_status": "LOCAL_ONLY" if args.linux_bin_dir else "PENDING_PUBLICATION_APPROVAL",
        "archives": {},
        "files": {},
    }

    if args.win_bin_dir:
        stage = out_dir / "windows"
        manifest["files"]["windows"] = stage_runtime("windows", args.win_bin_dir.resolve(), stage, args.strip, args.win_lib_dir, args.include_dir)
        zip_path = out_dir / f"fano-sci-{VERSION}-x86_64-windows-runtime.zip"
        with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
            for fp in sorted(p for p in stage.rglob("*") if p.is_file()):
                zf.write(fp, arcname=fp.relative_to(stage).as_posix())
        manifest["archives"][zip_path.name] = {"bytes": zip_path.stat().st_size, "sha256": sha256_file(zip_path)}

    if args.linux_bin_dir:
        stage = out_dir / "linux"
        manifest["files"]["linux"] = stage_runtime("linux", args.linux_bin_dir.resolve(), stage, args.strip, args.linux_lib_dir, args.include_dir)
        tar_path = out_dir / f"fano-sci-{VERSION}-x86_64-linux-runtime.tar.gz"
        exec_names = {"fanosci-figure", "fanosci"}
        with tarfile.open(tar_path, "w:gz", compresslevel=6) as tf:
            for fp in sorted(p for p in stage.rglob("*") if p.is_file()):
                rel = fp.relative_to(stage).as_posix()
                ti = tf.gettarinfo(str(fp), arcname=rel)
                ti.mode = 0o755 if rel in exec_names else 0o644
                with fp.open("rb") as f:
                    tf.addfile(ti, f)
        manifest["archives"][tar_path.name] = {"bytes": tar_path.stat().st_size, "sha256": sha256_file(tar_path)}

    if args.source_bundle:
        tar_path, recs = build_source_bundle(out_dir)
        manifest["files"]["source-dev"] = recs
        manifest["archives"][tar_path.name] = {"bytes": tar_path.stat().st_size, "sha256": sha256_file(tar_path)}

    mf = out_dir / "manifest.json"
    mf.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(f"manifest: {mf} (archives={list(manifest['archives'].keys())})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
