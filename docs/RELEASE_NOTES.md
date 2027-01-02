# Fano Science 0.2.1-alpha

This maintenance candidate is based on the public v0.2.0-alpha source.

- Statistical figures release temporary correlation buffers between column pairs. The complete valid dataset still determines the statistics. The scatter marker cap continues to use deterministic stratified sampling.
- Matrix transformation summary tables display concise scientific numbers. Close rank and conditioning comparisons retain additional precision, and machine-readable values retain full binary64 precision.
- Scatter plots reserve a distinct open downward triangle for missing and unlisted groups, including in monochrome.
- `--no-fit` hides the OLS reference line on scatter plots. Fit and residual statistics remain available. The existing `--no-ols` spelling is supported.
- C ABI v1 and the public Python and Zig interfaces retain their existing contracts.

## Installation

See the [installation and build guide](INSTALL_AND_BUILD.md) for checksum verification, Windows installation, and the private Ubuntu 24.04 x86_64 candidate. See the [CLI reference](CLI_REFERENCE.md) for CSV and scene limits. Independent acceptance is pending. Linux public redistribution requires the existing distribution compliance review.
