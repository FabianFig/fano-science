# Limitations and numerical accuracy

## Scientific and numerical boundaries

- Binary64 linear algebra backend: matrix decompositions run in serial Eigen 5.0.1 (`-DEIGEN_DONT_PARALLELIZE -DEIGEN_MPL2_ONLY`) using IEEE 754 binary64 arithmetic (`-fno-fast-math -ffp-contract=off`). No symbolic guarantees are made for rank, determinant, or diagonalizability on ill-conditioned inputs.
- Matrix dimension limit: bounded to 128x128 across the CLI, Zig API, C ABI v1, and Python adapter.
- Determinant rounding: determinant value and representability use a bounded 260-limb unsigned significand accumulator with single-step IEEE 754 round-to-nearest-even (RNE) rounding over the computed `FullPivLU` factors. This eliminates premature intermediate rounding at binary64 boundaries for those computed factors, but it does not guarantee a correctly rounded exact determinant for arbitrary ill-conditioned input matrices.
- Determinant status strings and RNE overflow midpoint:
  - `computed_singular` (`sign = 0`, `value = 0`, `representable = true`): exact zero factor detected in `FullPivLU`.
  - `finite` (nonzero representable binary64 value with matching sign, `representable = true`): under IEEE 754 RNE, exact products strictly below the overflow midpoint `(2 - 2^-53) * 2^1023 = 2^1024 - 2^970` round to the maximum finite binary64 (`0x1.fffffffffffffp+1023`). Not every exact product above `DBL_MAX` overflows.
  - `determinant_overflow` (`representable = false`, `value = null` in JSON): magnitude at or above the overflow midpoint `(2 - 2^-53) * 2^1023`.
  - `determinant_underflow` (`representable = false`, `value = null` in JSON): mathematically nonzero factor product rounds to zero in binary64 (for example, the halfway tie `2^-1075` rounds to even zero).
- Allocator and deadline boundaries: foreign C++ allocations (Eigen and Blend2D) are not tracked by Zig's `Allocations` counter. Hard process memory ceilings and backend execution deadlines are not enforced.

## Statistical figure boundaries

- Figure CSV parsing uses a bounded, in-memory decoded table. Pairwise correlations use every valid observation and reuse the allocator for temporary pair data. Wide numeric tables still require work for every column pair. A low `--max-points` setting controls the drawing workload.
- Scatters group the first six distinct nonmissing labels in row order. Missing values and later labels share one marker and sampling bucket. Request a cap of at least seven to allow all seven nonempty buckets to receive a marker.
- See [CLI reference](CLI_REFERENCE.md) for input and scene limits.

## Output, console, and terminal protocol boundaries

- Independent file and terminal sinks: file creation (`--export`, `--receipt`, `--scene`) and stdout/terminal emission are independent sinks, not a transaction. If sidecar creation fails, a newly created export is removed; existing destinations are never replaced. After all requested files are written, a later stdout or `--profile` failure leaves those files in place and returns a failure status. Partially emitted profile JSON, register text, or graphics frames cannot be recalled.
- Non-destructive output semantics: `--receipt` sets `viewer_deletes_file: false` and `inline_placement_deletes_file: false`.
- Windows console output: `src/io_util.zig` (`writeText`) uses `WriteConsoleW` on interactive consoles without changing the global codepage. Legacy consoles without `ENABLE_VIRTUAL_TERMINAL_PROCESSING` may display ANSI SGR escapes literally unless `--no-color` is passed.
- Terminal geometry and cursor modes: discovery is passive only (`GetConsoleScreenBufferInfo` / `TIOCGWINSZ`; no active `CSI 14t`/`16t` probing). ConPTY (`dwFontSize.X == 0`) and nested multiplexers fall back to assumed `9x18` cells unless `--cell-px` is supplied. Cursor modes are `legacy` (default single `\n`), `preserve`, `reserve-before`, `wezterm-reserve`, and experimental `conpty-reserve` (requires `--fit-viewport` and `box_rows < viewport_rows`). Physical terminal visual acceptance remains outstanding.
- Inline image limits: Kitty APC chunks Base64 PNG payloads to at most 4,096 bytes per chunk. OSC 1337 emits single-frame PNG payloads (`inline=1;size=<bytes>;preserveAspectRatio=<0|1>...`). Maximum terminal inline image payload is capped at 8 MiB (`max_terminal_image_bytes`).
- Graphics JSON-RPC sessions vs. persistent computational sessions: `fanosci-figure session` provides graphics JSON-RPC sessions over stdin/stdout. Persistent computational sessions are unfinished and excluded from `0.2.1-alpha`.

## Typography and shaping

Five SHA-256-pinned SIL OFL 1.1 fonts are verified at load time with no silent fallback to system fonts. HarfBuzz Arabic contextual joining is out of scope.

## Python and NumPy qualification environments

- Windows `x86_64`: Python 3.12.12 with NumPy 2.3.5.
- Linux `x86_64` (isolated venv): Python 3.12.3 with NumPy 2.5.5.
- Linux `x86_64` (WSL qualification environment): Python 3.12.3 standard library only (`py_wrong_dtype_f32` marked not applicable).

## Inherited quirks and platform notes

- `telemetry_science.zig` and `fields_layout.zig` retain `error.InvalidMatrix` for certain malformed JSON/JSONL records (mapped to exit code `2`).
- Linux `x86_64` statically links `third_party/gcc-runtime/{_divxc3.o,_mulxc3.o}` (Ubuntu 24.04 `libgcc-13-dev 13.3.0-6ubuntu2~24.04.2`) for SysV `_Complex long double` ABI compatibility. Re-verify when upgrading Zig or targeting non-`x86_64` Linux.
- Software release version is `0.2.1-alpha`. `FANO_SCI_C_ABI_VERSION` remains `1` and `fano-artifact-receipt-1` schema versions remain unchanged.
