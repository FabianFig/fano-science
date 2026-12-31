"""Stable C ABI v1 ctypes wrapper for libfano_sci / fano_sci.dll."""

from __future__ import annotations

import array
import ctypes
import json
import math
import os
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any, List, Optional, Sequence, Tuple

ABI_VERSION = 1


class StatusCode:
    OK = 0
    INVALID_ARG = 1
    LIMIT_EXCEEDED = 2
    NUMERICAL = 3
    OOM = 4
    NONFINITE = 5
    FONT = 6
    FORMAT = 7


class FanoSciError(RuntimeError):
    """Raised when the native fano_sci library returns a non-zero status."""

    def __init__(self, code: int, message: str) -> None:
        super().__init__(f"fano_sci error {code}: {message}")
        self.code = code
        self.message = message


class _CMatrixSummary(ctypes.Structure):
    _fields_ = [
        ("m", ctypes.c_int32),
        ("n", ctypes.c_int32),
        ("k", ctypes.c_int32),
        ("numerical_rank", ctypes.c_int32),
        ("zero_singular_values", ctypes.c_int32),
        ("subthreshold_singular_values", ctypes.c_int32),
        ("has_det", ctypes.c_int32),
        ("det_sign", ctypes.c_int32),
        ("det_representable", ctypes.c_int32),
        ("has_trace", ctypes.c_int32),
        ("has_eigen", ctypes.c_int32),
        ("repeated_eigenvalues", ctypes.c_int32),
        ("eigen_residual_warning", ctypes.c_int32),
        ("_pad0", ctypes.c_int32),
        ("min_value", ctypes.c_double),
        ("max_value", ctypes.c_double),
        ("frobenius_norm", ctypes.c_double),
        ("rank_threshold", ctypes.c_double),
        ("condition_value", ctypes.c_double),
        ("condition_log_value", ctypes.c_double),
        ("trace_value", ctypes.c_double),
        ("det_value", ctypes.c_double),
        ("det_log_abs", ctypes.c_double),
        ("singular_values", ctypes.POINTER(ctypes.c_double)),
        ("u_left", ctypes.POINTER(ctypes.c_double)),
        ("vt_right", ctypes.POINTER(ctypes.c_double)),
        ("eigenvalues_re", ctypes.POINTER(ctypes.c_double)),
        ("eigenvalues_im", ctypes.POINTER(ctypes.c_double)),
        ("eigenvectors_re", ctypes.POINTER(ctypes.c_double)),
        ("eigenvectors_im", ctypes.POINTER(ctypes.c_double)),
        ("eigen_residuals", ctypes.POINTER(ctypes.c_double)),
    ]


@dataclass(frozen=True)
class MatrixSummary:
    """Owned Python snapshot of a native matrix analysis (safe after native free)."""

    shape: Tuple[int, int]
    numerical_rank: int
    zero_singular_values: int
    subthreshold_singular_values: int
    min_value: float
    max_value: float
    frobenius_norm: float
    rank_threshold: float
    condition_value: Optional[float]
    condition_log_value: Optional[float]
    trace_value: Optional[float]
    det_sign: Optional[int]
    det_value: Optional[float]
    det_log_abs: Optional[float]
    det_representable: bool
    singular_values: List[float]
    u_left: List[List[float]]
    vt_right: List[List[float]]
    eigenvalues: Optional[List[complex]] = None
    eigenvectors: Optional[List[List[complex]]] = None
    eigen_residuals: Optional[List[float]] = None
    repeated_eigenvalues: bool = False
    eigen_residual_warning: bool = False


def _is_native_endian_f64_typestr(typestr: str) -> bool:
    if len(typestr) != 3 or typestr[1:] != "f8":
        return False
    endian = typestr[0]
    if endian in ("=", "|"):
        return True
    if endian == "<" and sys.byteorder == "little":
        return True
    if endian == ">" and sys.byteorder == "big":
        return True
    return False


def as_contiguous_f64_2d(
    obj: Any,
    *,
    max_dim: Optional[int] = None,
) -> Tuple[int, int, ctypes.Array[ctypes.c_double], bool]:
    """Validate and convert a 2D array-like or NumPy array into a contiguous f64 buffer.

    Returns ``(m, n, c_buffer, copied)``.
    Strict rules:
    - Accepts objects exposing ``__array_interface__`` (e.g. ``numpy.ndarray``)
      with exact dtype ``f8`` in native endianness, no mask, and 2D shape.
    - Rejects non-f64 dtypes, non-2D shapes, empty arrays, wrong endianness,
      masked arrays, and dimensions exceeding ``max_dim`` before allocating copies.
    - When ``copied`` is False, the returned ctypes buffer borrows ``obj``'s storage
      without holding a strong reference to ``obj``; callers must keep ``obj`` alive
      for the entire duration of any native call.
    - Note: the native library still copies borrowed input bytes internally for
      finite-value validation and SHA-256 provenance.
    - For plain Python nested sequences, converts every element strictly to ``float``.
    - Does NOT silently reinterpret arbitrary raw bytes.
    """
    ai = getattr(obj, "__array_interface__", None)
    if ai is not None:
        if ai.get("mask") is not None:
            raise TypeError("Masked arrays are not supported")
        # numpy.ma.MaskedArray does not always populate __array_interface__["mask"].
        ma_mask = getattr(obj, "_mask", None)
        if ma_mask is not None and ma_mask is not False:
            if type(ma_mask).__name__ != "bool_" or bool(ma_mask):
                raise TypeError("Masked arrays are not supported")
        shape = ai.get("shape")
        typestr = ai.get("typestr", "")
        if not isinstance(shape, tuple) or len(shape) != 2:
            raise ValueError(f"Expected 2D array, got shape={shape!r}")
        m, n = int(shape[0]), int(shape[1])
        if m <= 0 or n <= 0:
            raise ValueError(f"Empty matrix rejected: shape=({m}, {n})")
        if max_dim is not None and (m > max_dim or n > max_dim):
            raise FanoSciError(
                StatusCode.LIMIT_EXCEEDED,
                f"limit exceeded: shape=({m}, {n}) exceeds max_dim={max_dim}",
            )
        if not _is_native_endian_f64_typestr(typestr):
            raise TypeError(
                f"Unsupported array dtype/endianness {typestr!r}; expected native float64 ('<f8'/'=f8')"
            )
        strides = ai.get("strides")
        if strides is not None and (not isinstance(strides, tuple) or len(strides) != 2):
            raise ValueError(f"Invalid __array_interface__ strides: {strides!r}")
        data_info = ai.get("data")
        if not isinstance(data_info, tuple) or len(data_info) != 2:
            raise ValueError("Invalid __array_interface__ data descriptor")
        addr, _readonly = int(data_info[0]), bool(data_info[1])
        if addr == 0:
            raise ValueError("NULL array data pointer")
        is_c_contig = (strides is None) or (strides == (n * 8, 8))
        if is_c_contig and (addr % 8 == 0):
            # Borrow aligned, native-endian, C-contiguous float64 storage without a Python-side copy.
            buf_type = ctypes.c_double * (m * n)
            borrowed = buf_type.from_address(addr)
            return m, n, borrowed, False
        # Non-contiguous (e.g. Fortran-order, transposed, strided, negative-stride) or unaligned: explicit copy.
        if strides is None:
            row_stride, col_stride = n * 8, 8
        else:
            row_stride, col_stride = int(strides[0]), int(strides[1])
        buf_type = ctypes.c_double * (m * n)
        out = buf_type()
        raw_base = addr
        for i in range(m):
            row_base = raw_base + i * row_stride
            out_row = i * n
            for j in range(n):
                cell_addr = row_base + j * col_stride
                out[out_row + j] = ctypes.c_double.from_address(cell_addr).value
        return m, n, out, True

    # Fallback: sequence of sequences (e.g. list[list[float]]).
    if not isinstance(obj, Sequence) or isinstance(obj, (str, bytes, bytearray)):
        raise TypeError(f"Expected 2D NumPy-compatible array or sequence, got {type(obj).__name__}")
    m = len(obj)
    if m == 0:
        raise ValueError("Empty matrix rejected")
    first = obj[0]
    if not isinstance(first, Sequence) or isinstance(first, (str, bytes, bytearray)):
        raise ValueError("Expected 2D nested sequence")
    n = len(first)
    if n == 0:
        raise ValueError("Empty matrix rejected")
    if max_dim is not None and (m > max_dim or n > max_dim):
        raise FanoSciError(
            StatusCode.LIMIT_EXCEEDED,
            f"limit exceeded: shape=({m}, {n}) exceeds max_dim={max_dim}",
        )
    vals = array.array("d")
    for row in obj:
        if not isinstance(row, Sequence) or len(row) != n:
            raise ValueError("Ragged matrix rows rejected")
        for x in row:
            if isinstance(x, bool):
                raise TypeError("Boolean values are not accepted as float64 matrix entries")
            vals.append(float(x))
    buf_type = ctypes.c_double * (m * n)
    out = buf_type.from_buffer_copy(vals)
    return m, n, out, True


def _opt_float(v: float) -> Optional[float]:
    return None if math.isnan(v) else v


def load_library(path: Optional[os.PathLike[str] | str] = None) -> ctypes.CDLL:
    """Locate and load the native fano_sci shared library."""
    candidates: List[Path] = []
    if path is not None:
        candidates.append(Path(path))
    env = os.environ.get("FANO_SCI_LIB")
    if env:
        candidates.append(Path(env))
    lib_name = "fano_sci.dll" if os.name == "nt" else "libfano_sci.so"
    repo_root = Path(__file__).resolve().parents[2]
    candidates.extend([
        repo_root / "zig-out" / "bin" / lib_name,
        repo_root / "zig-out" / "lib" / lib_name,
        repo_root / "zig-out" / "linux-fast" / "lib" / lib_name,
        repo_root / "zig-out" / "batch-b-shared-win" / "bin" / lib_name,
        repo_root / "zig-out" / "batch-b-shared-linux" / "lib" / lib_name,
    ])
    for cand in candidates:
        if cand.is_file():
            return ctypes.CDLL(str(cand))
    raise FileNotFoundError(
        f"Could not locate {lib_name}. Searched: {[str(c) for c in candidates]}"
    )


class FanoSci:
    """Thread-neutral (serial backend) handle to the native Fano Science C ABI v1."""

    def __init__(self, library_path: Optional[os.PathLike[str] | str] = None) -> None:
        lib = load_library(library_path)
        self._lib = lib

        lib.fano_sci_abi_version.restype = ctypes.c_uint32
        lib.fano_sci_abi_version.argtypes = []

        lib.fano_sci_backend_name.restype = ctypes.c_char_p
        lib.fano_sci_backend_name.argtypes = []

        lib.fano_sci_status_message.restype = ctypes.c_char_p
        lib.fano_sci_status_message.argtypes = [ctypes.c_int32]

        lib.fano_sci_init.restype = ctypes.c_int32
        lib.fano_sci_init.argtypes = []

        lib.fano_sci_matrix_analyze.restype = ctypes.c_int32
        lib.fano_sci_matrix_analyze.argtypes = [
            ctypes.c_int32,
            ctypes.c_int32,
            ctypes.POINTER(ctypes.c_double),
            ctypes.c_int32,
            ctypes.c_int32,
            ctypes.c_double,
            ctypes.c_int32,
            ctypes.POINTER(_CMatrixSummary),
        ]

        lib.fano_sci_free_matrix_summary.restype = None
        lib.fano_sci_free_matrix_summary.argtypes = [ctypes.POINTER(_CMatrixSummary)]

        lib.fano_sci_csv_summary_json.restype = ctypes.c_int32
        lib.fano_sci_csv_summary_json.argtypes = [
            ctypes.POINTER(ctypes.c_uint8),
            ctypes.c_size_t,
            ctypes.POINTER(ctypes.POINTER(ctypes.c_uint8)),
            ctypes.POINTER(ctypes.c_size_t),
        ]

        lib.fano_sci_render_matrix_figure.restype = ctypes.c_int32
        lib.fano_sci_render_matrix_figure.argtypes = [
            ctypes.c_int32,
            ctypes.c_int32,
            ctypes.POINTER(ctypes.c_double),
            ctypes.c_char_p,
            ctypes.c_char_p,
            ctypes.c_uint32,
            ctypes.POINTER(ctypes.POINTER(ctypes.c_uint8)),
            ctypes.POINTER(ctypes.c_size_t),
        ]

        lib.fano_sci_free_bytes.restype = None
        lib.fano_sci_free_bytes.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]

        ver = int(lib.fano_sci_abi_version())
        if ver != ABI_VERSION:
            raise FanoSciError(StatusCode.INVALID_ARG, f"ABI mismatch: got {ver}, expected {ABI_VERSION}")
        self._check(int(lib.fano_sci_init()))

    def _check(self, code: int) -> None:
        if code != StatusCode.OK:
            raw = self._lib.fano_sci_status_message(code)
            msg = raw.decode("utf-8", errors="replace") if raw else "unknown"
            raise FanoSciError(code, msg)

    @property
    def backend_name(self) -> str:
        raw = self._lib.fano_sci_backend_name()
        return raw.decode("utf-8", errors="replace") if raw else ""

    def analyze_matrix(
        self,
        matrix: Any,
        *,
        eigen: bool = False,
        symmetric: bool = False,
        rank_tol: Optional[float] = None,
    ) -> MatrixSummary:
        """Analyze a 2D float64 matrix via Eigen 5.0.1 (SVD, LU, rank, condition, optional eigen).

        The input buffer is strictly borrowed during the call; the returned
        ``MatrixSummary`` owns Python copies so native memory is always released
        before this method returns (even on exceptions).
        """
        m, n, c_buf, _copied = as_contiguous_f64_2d(matrix, max_dim=128)
        use_default = 1 if rank_tol is None else 0
        tol_val = 0.0 if rank_tol is None else float(rank_tol)
        c_sum = _CMatrixSummary()
        ptr = ctypes.cast(c_buf, ctypes.POINTER(ctypes.c_double))
        code = int(
            self._lib.fano_sci_matrix_analyze(
                m,
                n,
                ptr,
                1 if eigen else 0,
                1 if symmetric else 0,
                tol_val,
                use_default,
                ctypes.byref(c_sum),
            )
        )
        try:
            self._check(code)
            k = int(c_sum.k)
            sv = [c_sum.singular_values[i] for i in range(k)]
            u = [[c_sum.u_left[i * k + j] for j in range(k)] for i in range(m)]
            vt = [[c_sum.vt_right[i * n + j] for j in range(n)] for i in range(k)]
            eigs = None
            evecs = None
            eresid = None
            if c_sum.has_eigen:
                eigs = [complex(c_sum.eigenvalues_re[j], c_sum.eigenvalues_im[j]) for j in range(n)]
                evecs = [
                    [complex(c_sum.eigenvectors_re[j * n + i], c_sum.eigenvectors_im[j * n + i]) for i in range(n)]
                    for j in range(n)
                ]
                eresid = [c_sum.eigen_residuals[j] for j in range(n)]
            return MatrixSummary(
                shape=(m, n),
                numerical_rank=int(c_sum.numerical_rank),
                zero_singular_values=int(c_sum.zero_singular_values),
                subthreshold_singular_values=int(c_sum.subthreshold_singular_values),
                min_value=float(c_sum.min_value),
                max_value=float(c_sum.max_value),
                frobenius_norm=float(c_sum.frobenius_norm),
                rank_threshold=float(c_sum.rank_threshold),
                condition_value=_opt_float(float(c_sum.condition_value)),
                condition_log_value=_opt_float(float(c_sum.condition_log_value)),
                trace_value=_opt_float(float(c_sum.trace_value)) if c_sum.has_trace else None,
                det_sign=int(c_sum.det_sign) if c_sum.has_det else None,
                det_value=_opt_float(float(c_sum.det_value)) if c_sum.has_det else None,
                det_log_abs=_opt_float(float(c_sum.det_log_abs)) if c_sum.has_det else None,
                det_representable=bool(c_sum.det_representable),
                singular_values=sv,
                u_left=u,
                vt_right=vt,
                eigenvalues=eigs,
                eigenvectors=evecs,
                eigen_residuals=eresid,
                repeated_eigenvalues=bool(c_sum.repeated_eigenvalues),
                eigen_residual_warning=bool(c_sum.eigen_residual_warning),
            )
        finally:
            self._lib.fano_sci_free_matrix_summary(ctypes.byref(c_sum))

    def summarize_csv(self, csv_bytes: bytes) -> dict[str, Any]:
        """Inspect UTF-8 CSV bytes and return parsed summary + Pearson correlation JSON."""
        if not isinstance(csv_bytes, (bytes, bytearray)):
            raise TypeError("csv_bytes must be bytes or bytearray")
        n = len(csv_bytes)
        if n == 0:
            raise FanoSciError(StatusCode.INVALID_ARG, "empty CSV input")
        buf = (ctypes.c_uint8 * n).from_buffer_copy(csv_bytes)
        out_ptr = ctypes.POINTER(ctypes.c_uint8)()
        out_len = ctypes.c_size_t(0)
        code = int(
            self._lib.fano_sci_csv_summary_json(buf, n, ctypes.byref(out_ptr), ctypes.byref(out_len))
        )
        try:
            self._check(code)
            raw = ctypes.string_at(out_ptr, out_len.value)
            return json.loads(raw.decode("utf-8"))
        finally:
            if out_ptr:
                self._lib.fano_sci_free_bytes(out_ptr, out_len.value)

    def render_matrix_figure(
        self,
        matrix: Any,
        *,
        format: str = "png",
        width_px: int = 560,
        font_dir: Optional[os.PathLike[str] | str] = None,
    ) -> bytes:
        """Render a 2x2 transformation figure as png, svg, pdf, kitty, or iterm2 bytes."""
        m, n, c_buf, _copied = as_contiguous_f64_2d(matrix, max_dim=128)
        ptr = ctypes.cast(c_buf, ctypes.POINTER(ctypes.c_double))
        effective_font_dir = font_dir or os.environ.get("FANO_SCI_FONT_DIR")
        fd_bytes = str(effective_font_dir).encode("utf-8") if effective_font_dir else None
        fmt_bytes = format.encode("utf-8")
        out_ptr = ctypes.POINTER(ctypes.c_uint8)()
        out_len = ctypes.c_size_t(0)
        code = int(
            self._lib.fano_sci_render_matrix_figure(
                m,
                n,
                ptr,
                fd_bytes,
                fmt_bytes,
                int(width_px),
                ctypes.byref(out_ptr),
                ctypes.byref(out_len),
            )
        )
        try:
            self._check(code)
            return ctypes.string_at(out_ptr, out_len.value)
        finally:
            if out_ptr:
                self._lib.fano_sci_free_bytes(out_ptr, out_len.value)
