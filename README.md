# Fano Science

Fano Science is a standalone native toolkit for matrix analysis, statistical inspection, and scientific figure generation written in Zig. It runs independently of Fano Terminal and exports PDF, SVG, and PNG figures from structured data.

Current pre-release: [v0.2.0-alpha](https://github.com/FabianFig/fano-science/releases/tag/v0.2.0-alpha) (MIT License).

![Undamped nonlinear pendulum phase portrait generated natively by Fano Science](gallery/pendulum-phase-paper180-color.png)

*Nonlinear pendulum phase portrait generated directly by `fanosci-figure` from `fixtures/l06-1/pendulum.json`, including RK45 trajectories, equilibria classification, and disclosed numerical Hamiltonian drift.*

## Getting started

### Option A: Windows runtime bundle (`x86_64`)

Download `fano-sci-0.2.0-alpha-x86_64-windows-runtime.zip` from the [v0.2.0-alpha release](https://github.com/FabianFig/fano-science/releases/tag/v0.2.0-alpha), verify its SHA-256 against `SHA256SUMS.txt`, and extract it to any directory. The packaged bundle includes `examples/` and `fonts/` adjacent to the executables.

```powershell
# Check versions
.\fanosci.exe --version
.\fanosci-figure.exe --version

# Analyze the bundled rotation matrix example
.\fanosci.exe matrix .\examples\rotation.json --output-format json --eigen

# Export a linear transformation figure using the bundled fonts
.\fanosci-figure.exe matrix .\examples\rotation.json `
  --figure transformation --eigen --treatment color `
  --font-dir .\fonts --export out-rotation.png
```

### Option B: Build from source (Windows or Linux `x86_64`)

Linux `x86_64` (Ubuntu 24.04) is qualified and buildable from source. A precompiled Linux runtime archive is not currently distributed in `v0.2.0-alpha`. See [docs/INSTALL_AND_BUILD.md](docs/INSTALL_AND_BUILD.md) for full build steps.

From a built source checkout:

```sh
./zig-out/bin/fanosci matrix fixtures/l02-1/rotation.json --output-format json --eigen

./zig-out/bin/fanosci-figure matrix fixtures/l02-1/rotation.json \
  --figure transformation --eigen --treatment color \
  --font-dir assets/fonts --export out-rotation.png
```

## Representative figures

All figures below are unmodified native `fanosci-figure` exports. See the [full figure gallery](gallery/README.md) for all 11 figures, exact reproducing CLI commands, scientific limitations, and PDF originals.

| Linear transformation | Statistical distribution |
| :---: | :---: |
| ![Linear transformation figure](gallery/rotation-paper180-color.png) | ![Bimodal histogram and ECDF](gallery/bimodal-dist-paper180.png) |
| *Orthogonal 90-degree rotation with SVD and eigenanalysis notes (`fixtures/l02-1/rotation.json`).* | *Histogram and empirical cumulative distribution function (`fixtures/l05-1/bimodal.csv`).* |
| **Correlation and missingness atlas** | **Synthetic microscopy inspection** |
| ![Correlation and missingness atlas](gallery/integrated-atlas-paper180-color.png) | ![Synthetic calibrated fluorescence microscopy atlas](gallery/microscopy-atlas-paper180-color.png) |
| *Correlation and missingness atlas over 60 rows and 5 columns (`fixtures/l05-1/integrated.csv`).* | *Synthetic calibrated fluorescence microscopy fixture with masked pixels and transect (`fixtures/l08-1/microscopy-cells.json`).* |

Additional gallery figures cover dark-terminal transformations, ill-conditioned matrices, scalar potential fields, synthetic ML training telemetry, typography specimens, and OKLab colormaps in [gallery/README.md](gallery/README.md).

## Capabilities and interfaces

- **`fanosci` CLI:** CSV statistical inspection (`inspect`) and JSON/CSV matrix analysis (`matrix`) reporting numerical rank, singular values, condition estimates, trace, determinant, and optional symmetric or general eigenanalysis.
- **`fanosci-figure` CLI:** Native PDF 1.7, SVG, and PNG export across matrix transformations, statistics, scalar fields, ODE phase portraits, telemetry streams, and scientific images, plus optional Kitty APC and OSC 1337 inline terminal graphics.
- **C ABI v1 (`fano_sci.dll` / `libfano_sci.so`):** Versioned C interface with explicit ownership and free functions.
- **Python adapter (`python/fano_sci/`):** Standard-library `ctypes` wrapper with optional zero-copy NumPy `__array_interface__` support (experimental).
- **Zig module (`@import("fano_sci")`):** Scene, layout, colormap, export, and terminal protocol APIs (experimental).

Example using the Python adapter against a runtime bundle:

```python
import json
from fano_sci import FanoSci

sci = FanoSci(library_path=r"C:\path\to\fano_sci.dll")
matrix = json.load(open(r"C:\path\to\examples\rotation.json"))
summary = sci.analyze_matrix(matrix, eigen=True)
print(summary.shape, summary.numerical_rank, summary.singular_values, summary.det_value)
```

## CSV statistics

```powershell
.\fanosci.exe inspect .\examples\integrated.csv --delimiter comma --output-format json
.\fanosci-figure.exe stats .\examples\integrated.csv --schema .\examples\integrated.schema.json `
  --figure scatter --x temp_c --y flux_mw --group group --max-points 30 `
  --title "Temperature and flux" --export out-scatter.svg
```

Use `--delimiter comma|semicolon|tab` to select the field separator. The optional
schema supplies column kinds, measurement units and missing tokens. Scatter
sampling changes marker selection only. See the [CLI reference](docs/CLI_REFERENCE.md)
for the sampling and statistical rules.

## Dependencies and technical limitations

Fano Science uses the following numerical and rendering dependencies.

- **Eigen 5.0.1** (MPL-2.0, header-only, serial) for matrix decompositions and eigenanalysis.
- **Blend2D 0.21.2** (Zlib, static non-JIT) for native vector/raster rendering.
- **Five pinned SIL OFL 1.1 fonts** (STIX Two Text/Math and IBM Plex Sans/Mono/Arabic) with no silent fallback to system fonts.

Key limitations:

- Supported platforms are `x86_64-windows-gnu` and `x86_64-linux-gnu` (Ubuntu 24.04). macOS and ARM64 are unsupported.
- Matrices are bounded to 128x128 in IEEE 754 binary64 arithmetic. Determinant rounding is exact over the computed `FullPivLU` factors, not a symbolic exact determinant for arbitrarily ill-conditioned inputs.
- Persistent computational sessions are excluded from `v0.2.0-alpha`.

Exact compiler version requirements, C ABI layout details, allocation tracking notes, and numerical edge cases are documented in [docs/INSTALL_AND_BUILD.md](docs/INSTALL_AND_BUILD.md), [docs/PUBLIC_API.md](docs/PUBLIC_API.md), and [docs/LIMITATIONS.md](docs/LIMITATIONS.md).

## Documentation and license

- [Figure gallery](gallery/README.md)
- [Installation and build guide](docs/INSTALL_AND_BUILD.md)
- [CLI reference](docs/CLI_REFERENCE.md)
- [Public API guide](docs/PUBLIC_API.md)
- [Limitations and numerical accuracy](docs/LIMITATIONS.md)
- [Reproducible commands](docs/REPRODUCE.md)
- [Release notes](docs/RELEASE_NOTES.md)
- [Roadmap](ROADMAP.md)
- [Contributing](CONTRIBUTING.md)
- [Licensing](docs/LICENSING.md) and [third-party notices](THIRD_PARTY_NOTICES.md)

First-party code is licensed under the MIT License (`Copyright (c) 2026 Fabian Figueroa`). See [LICENSE](LICENSE).
