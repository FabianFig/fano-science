# Installation and build guide

## Prerequisites

- Build-time only: pinned Zig 0.17.1 and Python 3 (standard library only for build and packaging scripts).
- Supported targets: `x86_64-windows-gnu` and `x86_64-linux-gnu` (Ubuntu 24.04).
- Runtime assets: the five SHA-256-pinned SIL OFL 1.1 fonts placed in `fonts/` next to the executable (or supplied via `--font-dir` or `FANO_SCI_FONT_DIR`).
- On Linux, `dpkg-deb` and `ar` are required for local reconstruction of the pinned GCC 13 runtime helper objects.

## Build static Blend2D 0.21.2

```powershell
python scripts/build_blend2d.py windows --zig path\to\zig.exe
```

```sh
python3 scripts/build_blend2d.py linux --zig /path/to/zig
```

## Prepare Linux GCC runtime helpers (local reconstruction)

The public source snapshot intentionally omits precompiled Linux GCC runtime objects (`third_party/gcc-runtime/_divxc3.o` and `_mulxc3.o`). Reconstruct them locally from the pinned Ubuntu 24.04 `libgcc-13-dev` package before building Linux targets.

1. Acquire `libgcc-13-dev_13.3.0-6ubuntu2~24.04.2_amd64.deb` from Ubuntu 24.04 package repositories (for example, `apt-get download libgcc-13-dev=13.3.0-6ubuntu2~24.04.2` on Ubuntu 24.04). If that revision has rotated out of the active index, retrieve the same revision from the Ubuntu archive and verify the digest below.
2. Verify the package SHA-256:
   `577669ab6c521d0b874575d0a680b716cbc8bbdcd03840551c61fe249a4b7b4c`
3. Extract and verify `_divxc3.o` and `_mulxc3.o`:

```sh
python3 scripts/prepare_gcc_runtime.py --from-deb /path/to/libgcc-13-dev_13.3.0-6ubuntu2~24.04.2_amd64.deb
```

4. Confirm the verified object SHA-256 digests:
   - `_divxc3.o`: `0c4e4cadd4fd6d569e2f6003d997d524d15139df19d03ac6eefc558d6ad198c6`
   - `_mulxc3.o`: `084aa72a66d9e111a6bc6b06479618f848c3680301f7b70e462b4c7e42d86404`

To re-verify already extracted objects:

```sh
python3 scripts/prepare_gcc_runtime.py --verify
```

Local reconstruction for your own build is distinct from redistributing precompiled Linux runtime binaries. Public redistribution of Linux binaries linked against these objects remains subject to separate distribution compliance review.

## Build executables and the shared library

With Zig 0.17.1 and the prepared dependencies in place:

```sh
zig build all fanosci shared-lib -Doptimize=ReleaseFast
```

## Run regression suites

```sh
zig build test          -Doptimize=ReleaseSafe
zig build test-matrix   -Doptimize=ReleaseSafe
zig build test-graphics -Doptimize=ReleaseSafe
```

## Install a runtime bundle

Compare the runtime archive's SHA-256 with `SHA256SUMS.txt` before extracting. On Windows, run `Get-FileHash -Algorithm SHA256 fano-sci-0.2.1-alpha-x86_64-windows-runtime.zip`. For the private Linux runtime candidate, run `sha256sum fano-sci-0.2.1-alpha-x86_64-linux-runtime.tar.gz`.

Extract into a new directory and keep the supplied `fonts/` adjacent to the executables. From the extracted root, run `./fanosci --version`, `./fanosci-figure --version`, and `./fanosci-figure matrix examples/rotation.json --figure transformation --export smoke.svg`. Use `.exe` on Windows. The Linux bundle remains restricted to local verification pending the distribution compliance review described above.

For a local Linux source build, point the Python adapter at the source checkout and installed shared library.

```sh
export PYTHONPATH=/path/to/source/python
export FANO_SCI_LIB=/path/to/source/zig-out/lib/libfano_sci.so
python3 -c "import fano_sci; print(fano_sci.__version__, fano_sci.ABI_VERSION)"
```

On Windows PowerShell:

```powershell
$env:PYTHONPATH = "C:\path\to\bundle\python"
$env:FANO_SCI_LIB = "C:\path\to\bundle\fano_sci.dll"
python -c "import fano_sci; print(fano_sci.__version__, fano_sci.ABI_VERSION)"
```
