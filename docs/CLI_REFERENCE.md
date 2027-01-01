# CLI command reference

All flags listed below match `src/matrix_cli.zig` and `src/figure_cli.zig`. Unsupported per-command options and invalid combinations exit with code `2` (`Usage`). Diagnostics and `--profile` JSON are written to `stderr` so `stdout` stays clean for JSON, receipts, and inline graphics streams.

## `fanosci`

`fanosci` provides CSV statistical inspection and matrix analysis.

- `fanosci --version`: prints `fanosci 0.2.0-alpha (Zig 0.17.1)`.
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
- `--max-points N` caps the number of plotted scatter markers. The sampler is deterministic for the same input and row order. Available slots first cover nonempty groups in group order, with missing values and unlisted groups in the last bucket. A cap below the number of nonempty groups can omit some groups. Extra slots are allocated by group size. The JSON summary reports eligible and rendered counts before and after sampling.
- Descriptive statistics use all valid values. Pairwise Pearson correlation and ordinary least squares use all valid pairs, including those whose markers are filtered by the scale or omitted by sampling. Correlation describes linear association and cannot establish causation.
- Dense atlases use abbreviated column identifiers and a full-name key. When a cell is too narrow for its annotation, the figure discloses the omission and the scene retains the correlation. Use `--width-mm 85|180` to select the physical width.

The packaged `examples/integrated.schema.json` shows the schema format and can
be used with `examples/integrated.csv`.
