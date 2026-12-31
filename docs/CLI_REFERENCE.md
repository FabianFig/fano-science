# CLI command reference

All flags listed below match `src/matrix_cli.zig` and `src/figure_cli.zig`. Unsupported per-command options and invalid combinations exit with code `2` (`Usage`). Diagnostics and `--profile` JSON are written to `stderr` so `stdout` stays clean for JSON, receipts, and inline graphics streams.

## `fanosci`

`fanosci` provides CSV statistical inspection and matrix analysis.

- `fanosci --version`: prints `fanosci 0.1.0-alpha (Zig 0.17.1)`.
- `fanosci --help` or `-h`: prints usage text.
- `fanosci inspect <path|->`: inspects a CSV table and prints statistical summaries.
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

- `fanosci-figure --version`: prints `fanosci-figure 0.1.0-alpha (Zig 0.17.1)`.
- `fanosci-figure --help` or `-h`: prints usage text.
- Subcommands: `matrix`, `stats`, `field`, `telemetry`, `image`, `session` (interactive graphics JSON-RPC over stdin/stdout; distinct from persistent computational sessions), `colormap-specimen`, `specimen`, and `delete` (Kitty image cleanup).
- Common options:
  - `--export <path.pdf|path.svg|path.png>`: write figure output (when combined with `--inline`, the path must end in `.png`).
  - `--font-dir <DIR>`: directory containing the five SHA-256-pinned SIL OFL 1.1 fonts.
  - `--receipt <NEW.json>`: write a semantic receipt (`schema_version: "fano-artifact-receipt-1"`).
  - `--inline kitty|iterm2`: emit a framed inline terminal image payload on `stdout`.
  - `--cursor-mode legacy|preserve|reserve-before|wezterm-reserve|conpty-reserve`: cursor placement mode (`conpty-reserve` is experimental opt-in).
  - `--fit-viewport`: enable passive OS geometry sizing (with optional `--geometry COLSxROWS`, `--cell-px WxH`, `--max-cols`, `--max-rows`, `--margin-rows`, `--allow-upscale`).
