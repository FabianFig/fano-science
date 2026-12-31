# Fano Science 0.1.0-alpha

Fano Science is a standalone native library and command-line toolkit for numerical computing, matrix analysis, and scientific figure generation. It uses Zig 0.17.1, serial Eigen 5.0.1, and static non-JIT Blend2D 0.21.2.

First-party code is licensed under the MIT License (`Copyright (c) 2026 Fabian Figueroa`; see [LICENSE](LICENSE)). All five bundled fonts match their official upstream sources byte-for-byte. Legal review for redistribution of the Linux GCC runtime objects remains open before public distribution.

## Relationship to Fano Terminal

Fano Science builds and runs independently of Fano Terminal. It supports terminal inline graphics protocols (Kitty APC and OSC 1337), passive terminal geometry discovery, and JSON-RPC graphics sessions over standard I/O, but it does not require a Fano Terminal checkout. Persistent computational sessions are out of scope for 0.1.0-alpha.

## Capabilities

- `fanosci` CLI: CSV statistical inspection (`inspect`) and JSON/CSV matrix analysis (`matrix`), covering SVD, numerical rank, trace, determinant, and optional symmetric or general eigenanalysis.
- `fanosci-figure` CLI: figure export to PDF 1.7, SVG, and PNG for `matrix`, `stats`, `field`, `telemetry`, `image`, `colormap-specimen`, and `specimen`, plus `session` (interactive graphics JSON-RPC) and `delete` (Kitty image cleanup).
- C ABI v1 shared library (`fano_sci.dll` / `libfano_sci.so` and `fano_sci_c.h`): versioned C interface (`FANO_SCI_C_ABI_VERSION = 1`, 192-byte `FanoSciMatrixSummary` on `x86_64`) for C and foreign-language callers. No long-term cross-version stability promise is made for 0.1.0-alpha.
- Python adapter (`python/fano_sci/`): stdlib `ctypes` wrapper with zero-copy NumPy `__array_interface__` support and `FANO_SCI_LIB` library path override (experimental).
- Zig module (`@import("fano_sci")`): scene, layout, export, and terminal protocol APIs (experimental; no stability guarantee).

## Supported platforms and dependencies

Qualified targets are `x86_64-windows-gnu` and `x86_64-linux-gnu` (Ubuntu 24.04). ARM64 and macOS are unsupported.

Required components:

- Zig 0.17.1 (build-time only; exact version checked in `build.zig`).
- Blend2D 0.21.2 (Zlib, static non-JIT; built from source via `scripts/build_blend2d.py`).
- Eigen 5.0.1 (MPL-2.0, header-only, `EIGEN_MPL2_ONLY`, `EIGEN_DONT_PARALLELIZE`).
- Linux `x86_64` GCC 13 runtime helpers (`_divxc3.o`, `_mulxc3.o`) for SysV `_Complex long double` compatibility under Zig.
- Five SHA-256-pinned SIL OFL 1.1 fonts under `assets/fonts/` (no silent fallback to system fonts).

## Basic usage

```sh
# Print software release version (0.1.0-alpha)
fanosci-figure --version
fanosci --version

# Analyze a matrix and write JSON to stdout
fanosci matrix fixtures/l02-1/rotation.json --output-format json
fanosci matrix fixtures/l02-1/rotation.json --output-format json --eigen

# Export a linear transformation figure to PDF 1.7
fanosci-figure matrix fixtures/l02-1/rotation.json --figure transformation --export out.pdf

# Print a telemetry register and inline Kitty image
fanosci-figure telemetry fixtures/l07-1/ml-training-run.jsonl --register --no-color
fanosci-figure telemetry fixtures/l07-1/ml-training-run.jsonl --figure training-curve \
  --register --no-color --inline kitty

# Start an interactive graphics JSON-RPC session over stdin/stdout
fanosci-figure session --font-dir ./assets/fonts
```

## Limitations

Matrices are bounded to 128x128 in IEEE 754 binary64 arithmetic. Determinant evaluation performs exact IEEE 754 round-to-nearest-even rounding over the computed `FullPivLU` factors. It does not guarantee a correctly rounded exact determinant for arbitrary ill-conditioned input matrices. Foreign C++ allocations (Eigen and Blend2D) are not tracked by Zig's allocator counter, and hard process memory ceilings or backend deadlines are not enforced. See [docs/LIMITATIONS.md](docs/LIMITATIONS.md) for the complete list.

## Documentation

- [Installation and build guide](docs/INSTALL_AND_BUILD.md)
- [CLI command reference](docs/CLI_REFERENCE.md)
- [Public Zig, C ABI v1, and Python API guide](docs/PUBLIC_API.md)
- [Limitations and numerical accuracy](docs/LIMITATIONS.md)
- [Reproducible build and verification commands](docs/REPRODUCE.md)
- [Release notes](docs/RELEASE_NOTES.md)
- [Licensing](docs/LICENSING.md) and [third-party notices](THIRD_PARTY_NOTICES.md)
- [Documentation style guide](docs/STYLE_GUIDE.md)
