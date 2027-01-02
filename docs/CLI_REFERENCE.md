# CLI command reference

All flags listed below match `src/matrix_cli.zig` and `src/figure_cli.zig`. Unsupported per-command options and invalid combinations exit with code `2` (`Usage`). Diagnostics and `--profile` JSON are written to `stderr` so `stdout` stays clean for JSON, receipts, and inline graphics streams.

## `fanosci`

`fanosci` provides CSV statistical inspection and matrix analysis.

- `fanosci --version`: prints `fanosci 0.2.1-alpha (Zig 0.17.1)`.
- `fanosci --help` or `-h`: prints usage text.
- `fanosci inspect <path|-> [--delimiter comma|semicolon|tab] [--schema PATH] [--output-format text|json]`: inspects a CSV table and prints statistical summaries.
- `fanosci matrix <path|-> [options]`:
  - `--input-format json|csv`: input format (default `json`).
  - `--output-format json|text`: output format (default `text`).
  - `--eigen`: compute eigenvalues and eigenvectors (square matrices only).
  - `--symmetric`: use the symmetric eigensolver (requires `--eigen`).
  - `--rank-tol X`: explicit nonnegative finite rank tolerance.
  - `--element r,c`: 1-based element inspection.
  - `--width N`: terminal display width from 1 to 240.
  - `--render ascii|unicode|none`: text matrix rendering mode (cannot be combined with `--output-format json`).
  - `--profile`: emit JSON timing and allocation telemetry on `stderr`.

## `fanosci-figure`

`fanosci-figure` renders scientific figures and handles terminal inline graphics protocols.

- `fanosci-figure --version`: prints the release version, toolchain, renderer and supported inline protocols.
- `fanosci-figure --help` or `-h`: prints usage text.
- Subcommands: `matrix`, `stats`, `field`, `telemetry`, `image`, `session` (interactive graphics JSON-RPC over stdin/stdout; distinct from persistent computational sessions), `colormap-specimen`, `specimen`, and `delete` (Kitty image cleanup).
- Common options:
  - `--export <path.pdf|path.svg|path.png>`: write figure output (when combined with `--inline`, the path must end in `.png`).
  - `--font-dir <DIR>`: directory containing the five SHA-256-pinned SIL OFL 1.1 fonts.
  - `--receipt <NEW.json>`: write a semantic receipt (`schema_version: "fano-artifact-receipt-1"`).
  - `--inline kitty|iterm2`: emit a framed inline terminal image payload on `stdout`.
  - `--cursor-mode legacy|preserve|reserve-before|wezterm-reserve|conpty-reserve`: cursor placement mode (`conpty-reserve` is experimental opt-in).
  - `--fit-viewport`: enable passive OS geometry sizing (with optional `--geometry COLSxROWS`, `--cell-px WxH`, `--max-cols`, `--max-rows`, `--margin-rows`, `--allow-upscale`).

## Statistical figures

Use `fanosci-figure stats <path|-> --figure distribution|scatter|atlas --export <path>`.

- `--delimiter comma|semicolon|tab` selects an explicit separator. Comma is the default. Fields may be quoted, and doubled quotes escape a quote within a quoted field. LF and CRLF are accepted. Ragged records are rejected.
- `--schema PATH` supplies column kinds, units and missing tokens. Units label axes and describe columns. Values are used in the units supplied.
- `--title TEXT` sets the heading for a distribution, scatter plot or atlas.
- `--x COL` selects a numeric column for a distribution. Scatter plots take `--x COL --y COL` and optionally `--group COL`.
- `--no-fit` hides the dashed OLS reference line for a scatter plot. The fit statistics and residual summary still use all valid pairs. The default shows the reference on linear axes when a fit is defined. The existing `--no-ols` spelling is also accepted.
- `--max-points N` caps the number of plotted scatter markers. The sampler is deterministic for the same input and row order. Available slots first cover nonempty groups in group order, with missing values and unlisted groups in the last bucket. A cap below the number of nonempty groups can omit some groups. Extra slots are allocated by group size. The JSON summary reports eligible and rendered counts before and after sampling.
- Descriptive statistics use all valid values. Pairwise Pearson correlation and ordinary least squares use all valid pairs, including those whose markers are filtered by the scale or omitted by sampling. Correlation describes linear association and cannot establish causation.
- Dense atlases use abbreviated column identifiers and a full-name key. When a cell is too narrow for its annotation, the figure discloses the omission and the scene retains the correlation. Use `--width-mm 85|180` to select the physical width.

The first six distinct nonmissing group labels, in input order, receive separate shapes. The downward open triangle identifies the shared missing and unlisted bucket in both colour and monochrome.

The CSV limit is 32 MiB for files and stdin, with up to 100,000 data rows, 128 columns, 1,000,000 data cells, 65,536 Unicode characters per field and a 256 MiB parser allocation estimate. The optional schema has its own 1 MiB limit. The figure process admits up to 128 MiB of live Zig allocations across parsing, analysis and rendering. Excess input fails with exit code 4 and a named limit. The scene permits up to 4,096 paths, which includes axes, glyph outlines and markers. Some markers take two paths. For a large scatter, use `--max-points` to keep the figure within this limit.

```sh
fanosci-figure stats examples/integrated.csv --figure scatter --max-points 250 --no-fit --export scatter.svg
```

The packaged `examples/integrated.schema.json` shows the schema format and can
be used with `examples/integrated.csv`.


## Transformation summary tables

Human-readable values in the transformation register use up to eight significant digits, with trailing decimal zeroes removed. The formatter uses scientific notation below 0.001 and for rounded magnitudes of 10,000,000 or more. Both signs of zero display as `0`. Undefined and infinite diagnostics retain their status labels, or use `undefined` and signed infinity for raw non-finite values. The register increases precision for close comparisons between singular values and the rank threshold, for condition ratios close to one, and near the finite maximum. It keeps the sign and nonzero magnitude of representable determinants. Scene JSON and the numerical CLI retain full binary64 precision.
