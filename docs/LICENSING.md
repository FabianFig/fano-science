# Licensing and redistribution

## First-party license

Fano Science is licensed under the MIT License (`Copyright (c) 2026 Fabian Figueroa`). See the root [LICENSE](../LICENSE) file for the full text. This matches the MIT licensing used by Fano Terminal (`fano`) and Fano Integration (`fano-integration`).

First-party MIT licensing does not resolve third-party redistribution obligations. Linux GCC runtime object redistribution and direct upstream font download URLs remain open before public distribution.

## Third-party components

Machine-readable provenance, SHA-256 digests, build flags, and target scope are recorded in `third_party/DEPENDENCIES.json`.

| Component | Version | License | Notice file |
| --- | --- | --- | --- |
| Blend2D | 0.21.2 | Zlib | `third_party/licenses/Blend2D-Zlib.txt` |
| Eigen | 5.0.1 | MPL-2.0 (`EIGEN_MPL2_ONLY`) | `third_party/licenses/Eigen-MPL-2.0.txt` |
| GCC 13 runtime objects (`_divxc3.o`, `_mulxc3.o`, Linux `x86_64` only) | 13.3.0-6ubuntu2~24.04.2 | GPL-3.0-or-later WITH GCC-exception-3.1 | `third_party/licenses/libgcc-13-dev-copyright.txt`, `gcc-13-base-copyright.txt`, `GPL-3.txt` (`GPL-2.txt`, `LGPL-2.1.txt`) |
| Zig bundled `libc++` / `libc++abi` / `libunwind` | Zig 0.17.1 | Apache-2.0 WITH LLVM-exception | `third_party/licenses/libcxx-LICENSE.txt`, `libcxxabi-LICENSE.txt`, `libunwind-LICENSE.txt` |
| MinGW CRT notices (Windows target) | Zig 0.17.1 | MinGW/ZPL notices | `third_party/licenses/mingw-COPYING.txt` |
| STIX Two Text / STIX Two Math | OFL-1.1 | SIL Open Font License 1.1 | `assets/fonts/OFL-STIX.txt` |
| IBM Plex Sans / Mono / Sans Arabic | OFL-1.1 | SIL Open Font License 1.1 | `assets/fonts/OFL-IBM-Plex.txt` |

## GCC runtime objects on Linux `x86_64`

`third_party/gcc-runtime/_divxc3.o` and `_mulxc3.o` are precompiled ELF objects from Ubuntu 24.04 `libgcc-13-dev_13.3.0-6ubuntu2~24.04.2_amd64.deb` (SHA-256 `577669ab6c521d0b874575d0a680b716cbc8bbdcd03840551c61fe249a4b7b4c`), present since the initial repository commit.

- Linked executables and `libfano_sci.so`: legal review is required before declaring GCC Runtime Library Exception 3.1 eligibility conclusively, although Zig/LLVM is not based on GCC.
- Standalone `.o` files in source archives or repository history: subject to GPL-3.0 corresponding-source review before public publication. Use `scripts/prepare_gcc_runtime.py` for offline verification and extraction.

## Font provenance

All five fonts under `assets/fonts/` are SIL OFL 1.1, verified by SHA-256 at load time, and matched byte-for-byte to their official upstream sources:

- `STIXTwoText-VF.ttf` (`Version 2.13 b171`): `stipub/stixfonts` tag `v2.13b171` (commit `744a22a4dd626cd14d75728aef34fc8ad7c85db0`).
- `STIXTwoMath-Regular.ttf` (`Version 2.12 b168a`): `stipub/stixfonts` commit `8365f8a99dc24d7e34542f8d008678a0cd92adff` (`fonts/static_ttf/STIXTwoMath-Regular.ttf`).
- `IBMPlexSans-Regular.ttf` (`Version 3.006`): `IBM/plex` release `@ibm/plex-sans@1.3.6`.
- `IBMPlexMono-Regular.ttf` (`Version 2.005`): `IBM/plex` release `@ibm/plex-mono@2.5.0`.
- `IBMPlexSansArabic-Regular.ttf` (`Version 1.005`): `IBM/plex` release `@ibm/plex-sans-arabic@1.1.0`.
