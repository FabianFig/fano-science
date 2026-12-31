# Contributing to Fano Science

Contributions, bug reports, and numerical accuracy findings are welcome. Keep changes focused and preserve cross-platform reproducibility between `x86_64` Windows and `x86_64` Linux (Ubuntu 24.04).

## Reporting issues

Use the issue templates under `.github/ISSUE_TEMPLATE/`:

- **Bug report:** CLI failures, crashes, packaging problems, or unexpected rendering behavior.
- **Numerical correctness report:** Wrong outputs, boundary misclassifications, or tolerance discrepancies. Include reproducible inputs, expected reference results, observed results, platform, and software version.
- **Feature request:** Narrow, concrete proposals with a clear scientific or visualization use case.

## Development setup

1. Install pinned **Zig 0.17.1** and **Python 3** (build scripts use the Python standard library only).
2. Build static Blend2D 0.21.2 and, on Linux, reconstruct the pinned GCC 13 runtime helper objects as documented in [docs/INSTALL_AND_BUILD.md](docs/INSTALL_AND_BUILD.md).
3. Run the relevant regression suites before opening a pull request:

```sh
zig build test          -Doptimize=ReleaseSafe
zig build test-matrix   -Doptimize=ReleaseSafe
zig build test-graphics -Doptimize=ReleaseSafe
```

## Pull request guidelines

- Explain what changed and why.
- Do not silently relax numerical tolerances or remove error checks.
- Do not commit build artifacts, runtime packages, compiled GCC runtime objects, or private data.
- Preserve existing third-party license notices and copyright headers.

By contributing, you agree that your contributions will be licensed under the repository's [MIT License](LICENSE).
