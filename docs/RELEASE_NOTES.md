# Fano Science 0.2.0-alpha

Fano Science 0.2.0-alpha provides a Windows x86_64 runtime ZIP and source
builds for Windows x86_64 and Ubuntu 24.04 x86_64.

## Changes

- CSV inspection and statistical figures accept explicit comma, semicolon and tab delimiters.
- Statistical figures accept column schemas, measurement units, missing tokens and custom titles.
- Scatter plots can use a deterministic stratified marker cap. Missing group values have a separate bucket. Statistics still use the complete valid data.
- Dense correlation atlases use short column identifiers and a full-name key. Narrow cells disclose omitted annotations while retaining correlation values in scene data.
- The CLIs, Python adapter and generated metadata report `0.2.0-alpha`. C ABI v1 and the existing schema identifiers are unchanged.

## Distribution

Extract the Windows ZIP and keep the `fonts/` directory beside the executables.
See the [installation and build guide](INSTALL_AND_BUILD.md) for local Linux builds.
Linux runtime binaries and persistent computational sessions are outside this release.
