# Fano Science Roadmap

This roadmap distinguishes what is available today in `v0.1.0-alpha` from planned future work. No release dates are promised, and Fano Science remains usable independently of Fano Terminal.

## Available in v0.1.0-alpha

- Standalone `fanosci` and `fanosci-figure` CLIs for `x86_64` Windows (runtime bundle available) and `x86_64` Linux (Ubuntu 24.04, build from source).
- Matrix analysis (SVD, numerical rank, condition estimates, trace, determinant, optional eigenanalysis) via serial Eigen 5.0.1 wrapped in Zig.
- Exact IEEE 754 binary64 round-to-nearest-even rounding over computed `FullPivLU` determinant factors.
- Native PDF 1.7, SVG, and PNG export via static non-JIT Blend2D 0.21.2 with five SHA-256-pinned SIL OFL 1.1 fonts.
- Figure modules for linear transformations, statistical distributions and correlation/missingness atlases, scalar potential fields, ODE phase portraits, telemetry streams, synthetic/calibrated scientific images, typography specimens, and OKLab colormaps.
- Versioned C ABI v1, experimental Zig module API, and experimental Python `ctypes` adapter.

## Planned (not yet implemented)

### Near-term standalone improvements

- Complete redistribution compliance review for precompiled Linux runtime binaries.
- Expand public CLI and API examples across additional figure domains.
- Improve diagnostics and documentation for ill-conditioned inputs and resource limits.
- Evaluate ARM64 and macOS targets once deterministic cross-platform verification tooling is ready.

### Future native numerical algorithms

- Evaluate additional matrix decompositions (QR, Cholesky, generalized eigenproblems) with independent reference verification.
- Explore reducing external C++ backend coupling where native Zig implementations match accuracy, conditioning diagnostics, and performance.

### Future scientific visualization workflows

- Refine multi-panel layout ergonomics and annotation placement.
- Expand automated structural and visual regression coverage for new figure types.

### Optional persistent computational sessions

- Define an optional persistent session protocol allowing external hosts (including Fano Terminal) to reuse the same standalone engine over structured IPC without changing standalone CLI or library semantics.
