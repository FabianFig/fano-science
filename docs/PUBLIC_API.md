# Public API and consumer integration

The public Zig module API (`@import("fano_sci")`) and the Python adapter are experimental in `0.2.0-alpha` and carry no permanent semver stability guarantee. The C ABI (`FANO_SCI_C_ABI_VERSION = 1`) is versioned independently of the software release version.

## Build graph separation

| Target or module | Kind | Purpose |
| --- | --- | --- |
| `fano_sci` (`src/fano_sci.zig`) | Public Zig module | Reusable scientific, layout, export, graphics session, and protocol APIs. No CLI `build_options` or C++ headers leak into Zig consumers. |
| `fano_sci` (`src/fano_sci_c.zig` + `src/backend/fano_sci_c.h`) | Shared C ABI v1 (`shared-lib`) | Versioned C interface (`fano_sci.dll` / `libfano_sci.so`; `sizeof(FanoSciMatrixSummary) = 192` on `x86_64`) for C and foreign-language callers. |
| `fanosci-figure` / `fanosci` | CLI executables | Command-line wrappers; not imported by library consumers. |
| `examples/external_consumer` | External Zig package | Consumes `@import("fano_sci")` exclusively via a `build.zig.zon` path dependency. |

## Public Zig module surface (`@import("fano_sci")`)

- Data and analysis: `csv`, `stats`, `stats_science`, `matrix_input`, `matrix_science`, `matrix_backend`, `image_science`, `telemetry_science`, `fields_science`.
- Scene and layout: `scene`, `color`, `colormap`, `scales`, `fonts`, `figure`, `layout`, `stats_layout`, `image_layout`, `telemetry_layout`, `fields_layout`.
- Export and terminal transport: `exportPng`, `exportSvg`, `exportPdf`, `exporter`, `pdf`, `terminal_proto`, `terminal_geom`, `terminal_size`, `session` (graphics `Session`).

## Ownership, lifetime, alignment, and thread safety

- Zig allocator ownership: functions returning slices (`exportPng`, `exportSvg`, `exportPdf`, `Session.renderKittyApc`, `discoverFontDir`) allocate from the caller's `std.mem.Allocator` and must be freed with the same allocator.
- Composite structs and `Fonts` lifetime: `csv.Table`, `stats_science.DatasetAnalysis`, `matrix_science.Investigation`, `matrix_input.Source`, `fonts.Fonts`, and `Session` own internal arenas or handles and must be released with `.deinit()`. `Fonts` must outlive every graphics `Session` that borrows `*const Fonts`.
- Input borrowing and alignment: input byte slices and `row_major` arrays are strictly borrowed for the duration of the call and never mutated. Across the C ABI boundary, `buildBorrowedSource` copies safely from `[*]align(1) const f64` (no undefined behavior on unaligned C pointers) into an internal analysis buffer for finite-value validation and SHA-256 provenance.
- C ABI v1 ownership and repeated-free rules: uses `std.heap.c_allocator` internally. Release all returned pointers exclusively via `fano_sci_free_matrix_summary()` or `fano_sci_free_bytes()`, never raw `free()`. Calling `fano_sci_free_matrix_summary()` repeatedly on the same struct is safe because the first call zeroes pointers and dimensions; `fano_sci_free_bytes(NULL, 0)` is a safe no-op. Passing a previously freed non-NULL raw pointer again is undefined behavior. `fano_sci_free_matrix_summary()` checks `1 <= m, n <= 128` and `k <= min(m, n)` with checked multiplication before freeing slices.
- Thread safety: Eigen (`EIGEN_DONT_PARALLELIZE`) and Blend2D (non-JIT static) are configured serial. Synchronize externally before sharing mutable handles across threads.

## Python adapter (`python/fano_sci/`)

- Exported symbols in `fano_sci`: `__version__` (`"0.2.0-alpha"`), `ABI_VERSION` (`1`), `FanoSci`, `FanoSciError`, `MatrixSummary` (owned frozen Python dataclass), `StatusCode`, `as_contiguous_f64_2d`, `load_library`.
- Internal C structure: `fano_sci.core._CMatrixSummary` (`ctypes.sizeof(_CMatrixSummary) == 192` bytes on `x86_64`).
- Library discovery: `load_library(path)` checks explicit `path`, then the `FANO_SCI_LIB` environment variable, then standard build locations under `zig-out/`.
- NumPy interoperability: Python borrows aligned native-endian C-contiguous `<f8` `__array_interface__` storage without a Python-side copy (callers must keep the source object alive during direct `as_contiguous_f64_2d` calls). Inside the native C ABI boundary, `buildBorrowedSource` still copies the borrowed input bytes into an internal analysis buffer for finite-value validation and SHA-256 provenance., rejects `numpy.ma.MaskedArray` (`_mask` check), rejects non-`f64` dtypes, and enforces `max_dim=128` before copying non-contiguous views.
- Qualified Python environments:
  - Windows `x86_64`: Python 3.12.12 with NumPy 2.3.5.
  - Linux `x86_64` (isolated venv): Python 3.12.3 with NumPy 2.5.5.
  - Linux `x86_64` (WSL qualification environment): Python 3.12.3 standard library only (`py_wrong_dtype_f32` marked not applicable).

## Runtime font resolution (`discoverFontDir`)

1. Explicit caller argument (`--font-dir`).
2. `<executable_dir>/fonts/` if `STIXTwoText-VF.ttf` is accessible there.
3. `FANO_SCI_FONT_DIR` environment variable.
4. Otherwise fails closed with `error.FontDirNotFound`.
