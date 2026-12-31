# Reproducible Build, Test, and Packaging Commands

All commands below assume you are at the repository root and have pinned Zig 0.17.1 and Python 3 (build-time only; Python is not a runtime dependency for native executables).

Set `$ZIG` (PowerShell) or `ZIG` (POSIX shell) to your Zig 0.17.1 executable:

```powershell
# PowerShell
$ZIG = "C:\path\to\zig.exe"
$PY  = "python"
```

```sh
# Linux / WSL
ZIG=/path/to/zig
PY=python3
```

## 1. Prepare Native Dependencies

### Blend2D 0.21.2

`scripts/build_blend2d.py` builds the static, non-JIT Blend2D 0.21.2 archive with `-fno-fast-math -ffp-contract=off` and runtime-dispatched SIMD kernels. Pre-built `third_party/blend2d/build/<platform>/blend2d.a` is required before running `zig build`.

```powershell
& $PY scripts/build_blend2d.py windows --zig $ZIG
& $PY scripts/build_blend2d.py linux   --zig $ZIG
```

```sh
$PY scripts/build_blend2d.py linux --zig "$ZIG"
```

### Linux GCC 13 runtime helper objects

The public source snapshot excludes precompiled `third_party/gcc-runtime/_divxc3.o` and `_mulxc3.o`. On Ubuntu 24.04 x86_64, reconstruct them locally before building Linux targets:

1. Acquire `libgcc-13-dev_13.3.0-6ubuntu2~24.04.2_amd64.deb` via your authenticated Ubuntu 24.04 package source (for example, `apt-get download libgcc-13-dev=13.3.0-6ubuntu2~24.04.2`).
2. Verify its SHA-256 equals `577669ab6c521d0b874575d0a680b716cbc8bbdcd03840551c61fe249a4b7b4c`.
3. Extract and verify both objects using `dpkg-deb`, `ar`, and Python 3:

```sh
$PY scripts/prepare_gcc_runtime.py --from-deb /path/to/libgcc-13-dev_13.3.0-6ubuntu2~24.04.2_amd64.deb
```

4. Confirm the verified digests printed by the script:
   - `_divxc3.o`: `0c4e4cadd4fd6d569e2f6003d997d524d15139df19d03ac6eefc558d6ad198c6`
   - `_mulxc3.o`: `084aa72a66d9e111a6bc6b06479618f848c3680301f7b70e462b4c7e42d86404`

Local reconstruction applies to building from source. Public redistribution of compiled Linux runtime binaries linked against these objects is tracked separately under distribution compliance review.

## 2. Build and Run Regression Suites

### Windows (`x86_64-windows-gnu`)

```powershell
& $ZIG build all fanosci shared-lib -Doptimize=ReleaseFast

& $ZIG build test          -Doptimize=ReleaseSafe
& $ZIG build test-matrix   -Doptimize=ReleaseSafe
& $ZIG build test-graphics -Doptimize=ReleaseSafe
```

### Linux x86_64 (`x86_64-linux-gnu`)

Build natively on Linux or cross-compile from Windows and execute on Ubuntu 24.04:

```sh
$ZIG build all fanosci shared-lib -Dtarget=x86_64-linux-gnu -Doptimize=ReleaseFast -p zig-out/linux-fast

$ZIG build test          -Dtarget=x86_64-linux-gnu -Doptimize=ReleaseSafe
$ZIG build test-matrix   -Dtarget=x86_64-linux-gnu -Doptimize=ReleaseSafe
$ZIG build test-graphics -Dtarget=x86_64-linux-gnu -Doptimize=ReleaseSafe
```

## 3. Build and Verify External Zig Consumer

Copy `examples/external_consumer/` outside the repository and point its `build.zig.zon` dependency path at the prepared source tree:

```powershell
& $ZIG build -Doptimize=Debug       -p zig-out/win-debug
& $ZIG build -Doptimize=ReleaseFast -p zig-out/win-fast

New-Item -ItemType Directory -Force -Path zig-out/win-debug/bin/fonts, zig-out/win-fast/bin/fonts | Out-Null
Copy-Item assets/fonts/* zig-out/win-debug/bin/fonts/ -Force
Copy-Item assets/fonts/* zig-out/win-fast/bin/fonts/ -Force

& zig-out/win-debug/bin/external-consumer.exe
& zig-out/win-fast/bin/external-consumer.exe
```

For Linux, pass `-Dtarget=x86_64-linux-gnu`, copy `assets/fonts/*` next to the executable, and run on Ubuntu 24.04.

## 4. Verify Figure Generation from Included Fixtures

The internal cross-platform parity runner script is not included in the public source snapshot. To check PDF, SVG, and PNG generation from the public source tree, invoke `fanosci-figure` directly against the included fixtures under `fixtures/` (for example, `fixtures/l02-1/rotation.json` and `fixtures/l05-1/bimodal.csv`), passing `--font-dir assets/fonts` and comparing outputs across builds or platforms as needed.

```sh
./zig-out/bin/fanosci-figure matrix fixtures/l02-1/rotation.json --figure transformation --font-dir assets/fonts --export out-rotation.pdf
./zig-out/bin/fanosci-figure matrix fixtures/l02-1/rotation.json --figure transformation --font-dir assets/fonts --export out-rotation.svg
./zig-out/bin/fanosci-figure matrix fixtures/l02-1/rotation.json --figure transformation --font-dir assets/fonts --export out-rotation.png
```

## 5. Package Runtime Bundles

`scripts/package_bundles.py` (Python 3 stdlib only) stages executables, `assets/fonts/`, `third_party/licenses/`, `third_party/DEPENDENCIES.json`, `LICENSE`, and usage notes, preserves `0755` executable bits on Linux ELF binaries, and writes runtime archives plus `manifest.json` with SHA-256 digests.

```powershell
& $PY scripts/package_bundles.py `
  --win-bin-dir   zig-out/bin `
  --linux-bin-dir zig-out/linux-fast/bin `
  --out-dir       dist
```
