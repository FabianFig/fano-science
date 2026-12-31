#!/usr/bin/env python3
"""S07 unit, NumPy-protocol, ownership, numerical parity, and micro-benchmark tests."""

from __future__ import annotations

import array
import ctypes
import math
import os
import sys
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "python"))

from fano_sci import ABI_VERSION, FanoSci, FanoSciError, StatusCode, as_contiguous_f64_2d

try:
    import numpy as np  # type: ignore
except ImportError:
    np = None


class MockArrayInterface:
    """Minimal __array_interface__ provider to test NumPy-layout rules without numpy installed."""

    def __init__(self, values, shape, typestr="<f8", strides=None, readonly=False):
        self._buf = array.array("d", values) if typestr in ("<f8", "=f8", "|f8", ">f8") else bytearray(values)
        addr = self._buf.buffer_info()[0] if hasattr(self._buf, "buffer_info") else ctypes.addressof(
            (ctypes.c_char * len(self._buf)).from_buffer(self._buf)
        )
        self.__array_interface__ = {
            "version": 3,
            "shape": shape,
            "typestr": typestr,
            "strides": strides,
            "data": (addr, readonly),
        }


class TestFanoSciCAbi(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.lib_path = os.environ.get("FANO_SCI_LIB")
        cls.font_dir = os.environ.get("FANO_SCI_FONT_DIR") or str(ROOT / "assets" / "fonts")
        cls.fs = FanoSci(cls.lib_path)

    def test_abi_and_backend(self) -> None:
        self.assertEqual(self.fs._lib.fano_sci_abi_version(), ABI_VERSION)
        self.assertIn("Eigen", self.fs.backend_name)

    def test_diagonal_matrix_exact_parity(self) -> None:
        res = self.fs.analyze_matrix([[3.0, 0.0], [0.0, 4.0]], eigen=True, symmetric=True)
        self.assertEqual(res.shape, (2, 2))
        self.assertEqual(res.numerical_rank, 2)
        self.assertAlmostEqual(res.frobenius_norm, 5.0, places=12)
        self.assertAlmostEqual(res.trace_value, 7.0, places=12)
        self.assertAlmostEqual(res.det_value, 12.0, places=12)
        self.assertAlmostEqual(res.singular_values[0], 4.0, places=12)
        self.assertAlmostEqual(res.singular_values[1], 3.0, places=12)
        self.assertTrue(all(r < 1e-12 for r in res.eigen_residuals))

    def test_svd_reconstruction_rectangular(self) -> None:
        a = [[1.0, 2.0, 3.0], [4.0, 5.0, 6.0]]
        res = self.fs.analyze_matrix(a)
        self.assertEqual(res.shape, (2, 3))
        self.assertIsNone(res.trace_value)
        self.assertIsNone(res.det_value)
        # Reconstruct A = U * diag(S) * Vt
        max_err = 0.0
        for i in range(2):
            for j in range(3):
                recon = sum(res.u_left[i][k] * res.singular_values[k] * res.vt_right[k][j] for k in range(2))
                max_err = max(max_err, abs(recon - a[i][j]))
        self.assertLess(max_err, 1e-12)

    def test_array_interface_contiguous_and_fortran_and_rejection(self) -> None:
        # C-contiguous zero-copy borrow
        c_arr = MockArrayInterface([2.0, 0.0, 0.0, 5.0], (2, 2), "<f8", strides=None, readonly=True)
        m, n, _buf, copied = as_contiguous_f64_2d(c_arr)
        self.assertEqual((m, n, copied), (2, 2, False))
        res_c = self.fs.analyze_matrix(c_arr)
        self.assertAlmostEqual(res_c.det_value, 10.0, places=12)

        # Fortran-order (column-major) explicit copy: [[1, 2], [3, 4]] stored col-major [1, 3, 2, 4]
        f_arr = MockArrayInterface([1.0, 3.0, 2.0, 4.0], (2, 2), "<f8", strides=(8, 16))
        _m, _n, _fbuf, f_copied = as_contiguous_f64_2d(f_arr)
        self.assertTrue(f_copied)
        res_f = self.fs.analyze_matrix(f_arr)
        self.assertAlmostEqual(res_f.det_value, -2.0, places=12)

        # Rejected cases: empty, 1D, wrong dtype, wrong endian, nonfinite, bool
        with self.assertRaises(ValueError):
            as_contiguous_f64_2d([])
        with self.assertRaises(ValueError):
            as_contiguous_f64_2d(MockArrayInterface([1.0, 2.0], (2,), "<f8"))
        with self.assertRaises(TypeError):
            as_contiguous_f64_2d(MockArrayInterface(b"\x00" * 16, (2, 2), "<f4"))
        with self.assertRaises(TypeError):
            as_contiguous_f64_2d(MockArrayInterface(b"\x00" * 32, (2, 2), ">f8"))
        with self.assertRaises(TypeError):
            as_contiguous_f64_2d([[True, False], [False, True]])
        with self.assertRaises(FanoSciError) as ctx:
            self.fs.analyze_matrix([[1.0, math.nan], [0.0, 1.0]])
        self.assertEqual(ctx.exception.code, StatusCode.NONFINITE)
        with self.assertRaises(FanoSciError) as ctx_inf:
            self.fs.analyze_matrix([[1.0, math.inf], [0.0, 1.0]])
        self.assertEqual(ctx_inf.exception.code, StatusCode.NONFINITE)

    def test_limit_and_double_free_safety(self) -> None:
        # > 128 rejected cleanly
        big = [[0.0] * 129 for _ in range(1)]
        with self.assertRaises(FanoSciError) as ctx:
            self.fs.analyze_matrix(big)
        self.assertEqual(ctx.exception.code, StatusCode.LIMIT_EXCEEDED)

        # Double free of zeroed/freed struct and NULL byte buffer must be safe no-ops
        from fano_sci.core import _CMatrixSummary

        s = _CMatrixSummary()
        self.fs._lib.fano_sci_free_matrix_summary(ctypes.byref(s))
        self.fs._lib.fano_sci_free_matrix_summary(ctypes.byref(s))
        self.fs._lib.fano_sci_free_bytes(None, 0)

    def test_repeated_calls_no_crash(self) -> None:
        mat = [[1.0, 0.25], [-0.5, 2.0]]
        for _ in range(200):
            r = self.fs.analyze_matrix(mat, eigen=True)
            self.assertEqual(r.numerical_rank, 2)

    def test_csv_summary_and_correlation(self) -> None:
        raw = b"a,b\n1,2\n2,4\n3,6\n4,\n"
        out = self.fs.summarize_csv(raw)
        self.assertEqual(out["rows"], 4)
        self.assertEqual(out["numeric_columns"], 2)
        self.assertAlmostEqual(out["corr_pearson"][1], 1.0, places=12)

    def test_render_all_formats(self) -> None:
        mat = [[1.2, 0.3], [-0.2, 0.8]]
        png = self.fs.render_matrix_figure(mat, format="png", width_px=560, font_dir=self.font_dir)
        svg = self.fs.render_matrix_figure(mat, format="svg", width_px=560, font_dir=self.font_dir)
        pdf = self.fs.render_matrix_figure(mat, format="pdf", width_px=560, font_dir=self.font_dir)
        kitty = self.fs.render_matrix_figure(mat, format="kitty", width_px=560, font_dir=self.font_dir)
        iterm2 = self.fs.render_matrix_figure(mat, format="iterm2", width_px=560, font_dir=self.font_dir)
        self.assertTrue(png.startswith(b"\x89PNG\r\n\x1a\n"))
        self.assertIn(b"<svg", svg)
        self.assertTrue(pdf.startswith(b"%PDF-1.7"))
        self.assertTrue(kitty.startswith(b"\x1b_Ga=T,f=100,i=1,p=1"))
        self.assertTrue(iterm2.startswith(b"\x1b]1337;File=inline=1;"))

    def test_invalid_font_dir_rejected(self) -> None:
        with self.assertRaises(FanoSciError) as ctx:
            self.fs.render_matrix_figure([[1.0, 0.0], [0.0, 1.0]], format="png", font_dir="/nonexistent/fonts")
        self.assertEqual(ctx.exception.code, StatusCode.FONT)

    @unittest.skipIf(np is None, "numpy package not installed locally (documented S07 blocker)")
    def test_real_numpy_parity(self) -> None:
        rng = np.random.default_rng(42)
        a = rng.standard_normal((8, 8))
        res = self.fs.analyze_matrix(a)
        np_s = np.linalg.svd(a, compute_uv=False)
        for x, y in zip(res.singular_values, np_s):
            self.assertAlmostEqual(x, float(y), places=11)
        # Verify Fortran, transposed, negative-stride, read-only, and unaligned views.
        res_f = self.fs.analyze_matrix(np.asfortranarray(a))
        self.assertAlmostEqual(res_f.det_value, float(np.linalg.det(a)), places=10)
        res_t = self.fs.analyze_matrix(a.T)
        self.assertAlmostEqual(res_t.det_value, float(np.linalg.det(a.T)), places=10)
        neg = a[::-1, ::-1]
        res_neg = self.fs.analyze_matrix(neg)
        self.assertAlmostEqual(res_neg.det_value, float(np.linalg.det(neg)), places=10)
        ro = a.copy()
        ro.flags.writeable = False
        res_ro = self.fs.analyze_matrix(ro)
        self.assertAlmostEqual(res_ro.det_value, float(np.linalg.det(ro)), places=10)
        raw = bytearray(a.nbytes + 1)
        ua = np.ndarray(shape=a.shape, dtype="<f8", buffer=raw, offset=1)
        ua[:] = a
        res_ua = self.fs.analyze_matrix(ua)
        self.assertAlmostEqual(res_ua.det_value, float(np.linalg.det(a)), places=10)


if __name__ == "__main__":
    unittest.main(verbosity=2)
