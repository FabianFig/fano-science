# Fano Science 0.1.0-alpha release notes

Fano Science 0.1.0-alpha is a standalone alpha release for `x86_64` Windows and `x86_64` Linux (Ubuntu 24.04). First-party code is released under the MIT License (`Copyright (c) 2026 Fabian Figueroa`).

## Summary of capabilities

- Standalone CLI binaries (`fanosci`, `fanosci-figure`) and native scientific library.
- Matrix analysis (rank, singular values, condition estimates, trace, determinant, eigenvalues/eigenvectors) and statistical inspection.
- Native PDF, SVG, and PNG figure generation with pinned SIL OFL 1.1 fonts.
- Versioned C ABI (`FANO_SCI_C_ABI_VERSION = 1`, `sizeof(FanoSciMatrixSummary) = 192` bytes on `x86_64`), public Zig API, and Python adapter.
- Qualified targets: `x86_64-windows-gnu` and `x86_64-linux-gnu` (Ubuntu 24.04 WSL).

## Key changes in 0.1.0-alpha

- Unified version reporting to `0.1.0-alpha` across build metadata, CLI executables, Python adapter, and generated figure metadata.
- Corrected determinant classification and rounding in IEEE 754 binary64 arithmetic using exact scaled-product rounding on computed `FullPivLU` factors, eliminating overflow, subnormal underflow, and maximum-finite boundary misclassifications.
- Standardized compiled figure text labels (default transformation title: `Linear transformation`) and removed em/en dashes from user-facing text.
- Applied the MIT License to first-party source and included `LICENSE` and `THIRD_PARTY_NOTICES.md` in source and runtime packages.
- Documented local reconstruction of Linux GCC 13 runtime helper objects via `scripts/prepare_gcc_runtime.py --from-deb`.

## Known limitations and stability

- Supported platforms are `x86_64-windows-gnu` and `x86_64-linux-gnu` only.
- The public Zig module API, Python adapter, and `conpty-reserve` cursor mode are experimental and may change before `1.0`.
- Matrix dimensions are bounded by the engine contract; extreme conditioning, nonfinite inputs, and invalid flag combinations return structured errors rather than silent approximations.
- Runtime figure generation requires access to the five bundled SIL OFL 1.1 fonts (all five have verified byte-exact upstream provenance).
- Persistent computational sessions are excluded from `0.1.0-alpha`.

## Distribution notes

- This pre-release distributes the clean public source snapshot and the `x86_64` Windows runtime package.
- Linux `x86_64` (Ubuntu 24.04 WSL) has been technically qualified and can be built from source using the instructions in `docs/INSTALL_AND_BUILD.md`, but a precompiled Linux runtime is not currently distributed.
- The public source snapshot excludes precompiled Linux GCC runtime objects (`third_party/gcc-runtime/_divxc3.o`, `_mulxc3.o`), private research artifacts, and private Git history.
