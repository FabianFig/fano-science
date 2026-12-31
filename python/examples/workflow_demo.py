#!/usr/bin/env python3
"""S07 executable workflow example: matrix -> Fano Science C ABI -> figure export."""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from fano_sci import FanoSci


def main() -> int:
    ap = argparse.ArgumentParser(description="Fano Science S07 Python workflow demo")
    ap.add_argument("--lib", default=None, help="Path to fano_sci.dll / libfano_sci.so")
    ap.add_argument("--font-dir", default=None, help="Directory with pinned OFL fonts")
    ap.add_argument("--out-png", default=None, help="Optional path to save exported PNG")
    ap.add_argument("--inline", choices=["kitty", "iterm2"], default=None, help="Emit inline protocol bytes")
    args = ap.parse_args()

    fs = FanoSci(args.lib)
    print(f"Loaded backend: {fs.backend_name}")

    # Optionally use real NumPy if installed; otherwise use a native Python 2D list.
    try:
        import numpy as np  # type: ignore

        mat = np.array([[1.2, 0.4], [-0.3, 0.9]], dtype=np.float64)
        source = "numpy.ndarray (float64)"
    except ImportError:
        mat = [[1.2, 0.4], [-0.3, 0.9]]
        source = "Python nested list (numpy not installed locally)"

    summary = fs.analyze_matrix(mat, eigen=True)
    print(f"Input source: {source}")
    print(f"Shape: {summary.shape}, rank: {summary.numerical_rank}, det: {summary.det_value:.6f}")
    print(f"Singular values: {[round(s, 6) for s in summary.singular_values]}")
    print(f"Eigen residuals: {summary.eigen_residuals}")

    png = fs.render_matrix_figure(mat, format="png", width_px=560, font_dir=args.font_dir)
    png_ok = png.startswith(b"\x89PNG\r\n\x1a\n")
    print(f"Rendered PNG bytes: {len(png)} (valid header={png_ok})")
    if args.out_png:
        out_path = Path(args.out_png)
        out_path.write_bytes(png)
        print(f"Saved independent artifact: {out_path}")

    if args.inline:
        proto = fs.render_matrix_figure(mat, format=args.inline, width_px=560, font_dir=args.font_dir)
        sys.stdout.buffer.write(proto)
        sys.stdout.buffer.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
