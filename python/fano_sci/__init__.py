"""Python ctypes + optional NumPy adapter for the native Fano Science C ABI (v1).

Local package (0.2.0-alpha); not published to PyPI or wheel-packaged.
Works with Python 3 stdlib alone; interoperates cleanly with NumPy arrays via
``__array_interface__`` when NumPy is installed, without importing NumPy eagerly.
"""

__version__ = "0.2.0-alpha"

from .core import (
    ABI_VERSION,
    FanoSci,
    FanoSciError,
    MatrixSummary,
    StatusCode,
    as_contiguous_f64_2d,
    load_library,
)

__all__ = [
    "__version__",
    "ABI_VERSION",
    "FanoSci",
    "FanoSciError",
    "MatrixSummary",
    "StatusCode",
    "as_contiguous_f64_2d",
    "load_library",
]
