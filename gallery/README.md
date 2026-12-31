# Fano Science Figure Gallery

All 11 figures below are unmodified native `fanosci-figure` exports reproduced from the included fixtures in `v0.1.0-alpha`. Each entry lists the PNG preview, PDF original, input fixture, exact reproducing CLI command, and relevant scientific limitations.

Every reproduction command below was executed against the released `v0.1.0-alpha` Windows `fanosci-figure` binary and verified byte-exact against its committed PNG preview.

## 1. Undamped nonlinear pendulum phase portrait

![Undamped nonlinear pendulum phase portrait](pendulum-phase-paper180-color.png)

- **Originals:** [PNG](pendulum-phase-paper180-color.png) | [PDF](pendulum-phase-paper180-color.pdf)
- **Fixture:** `fixtures/l06-1/pendulum.json` (synthetic ODE system specification)
- **Command:**
  ```sh
  fanosci-figure field fixtures/l06-1/pendulum.json --figure phase --treatment color --font-dir assets/fonts --export out.png
  ```
- **Notes and limitations:** Discloses numerical Hamiltonian drift (`max |dH| = 2.23e-6`) from non-symplectic RK45 integration.

## 2. Orthogonal 90-degree linear transformation

![Orthogonal 90-degree rotation](rotation-paper180-color.png)

- **Originals:** [PNG](rotation-paper180-color.png) | [PDF](rotation-paper180-color.pdf)
- **Fixture:** `fixtures/l02-1/rotation.json`
- **Command:**
  ```sh
  fanosci-figure matrix fixtures/l02-1/rotation.json --figure transformation --eigen --treatment color --font-dir assets/fonts --export out.png
  ```
- **Notes and limitations:** Equal singular values have nonunique principal directions; complex eigenvalues have no real eigenvector directions.

## 3. Horizontal shear transformation (dark terminal composition)

![Shear transformation dark terminal](shear-terminal-dark.png)

- **Originals:** [PNG](shear-terminal-dark.png) | [PDF](shear-terminal-dark.pdf)
- **Fixture:** `fixtures/l02-1/shear.json`
- **Command:**
  ```sh
  fanosci-figure matrix fixtures/l02-1/shear.json --figure transformation --eigen --composition terminal --background dark --treatment color --font-dir assets/fonts --export out.png
  ```
- **Notes and limitations:** Defective shear matrix; algebraic and geometric multiplicities differ.

## 4. Ill-conditioned matrix transformation

![Ill-conditioned matrix transformation](ill-conditioned-paper180-color.png)

- **Originals:** [PNG](ill-conditioned-paper180-color.png) | [PDF](ill-conditioned-paper180-color.pdf)
- **Fixture:** `fixtures/l02-1/ill-conditioned.json`
- **Command:**
  ```sh
  fanosci-figure matrix fixtures/l02-1/ill-conditioned.json --figure transformation --eigen --treatment color --font-dir assets/fonts --export out.png
  ```
- **Notes and limitations:** Numerical rank depends on the tolerance policy; high conditioning amplifies floating-point rounding.

## 5. Bimodal distribution (histogram and ECDF)

![Bimodal distribution histogram and ECDF](bimodal-dist-paper180.png)

- **Originals:** [PNG](bimodal-dist-paper180.png) | [PDF](bimodal-dist-paper180.pdf)
- **Fixture:** `fixtures/l05-1/bimodal.csv` (synthetic 80-row dataset)
- **Command:**
  ```sh
  fanosci-figure stats fixtures/l05-1/bimodal.csv --figure distribution --x signal --treatment color --font-dir assets/fonts --export out.png
  ```
- **Notes and limitations:** Shows histogram counts (10 equal-width bins with rug ticks) and empirical cumulative distribution function (ECDF). Summary statistics alone obscure multimodality.

## 6. Correlation and missingness atlas

![Correlation and missingness atlas](integrated-atlas-paper180-color.png)

- **Originals:** [PNG](integrated-atlas-paper180-color.png) | [PDF](integrated-atlas-paper180-color.pdf)
- **Fixture:** `fixtures/l05-1/integrated.csv` (synthetic 60-row, 5-column dataset)
- **Command:**
  ```sh
  fanosci-figure stats fixtures/l05-1/integrated.csv --figure atlas --treatment color --font-dir assets/fonts --export out.png
  ```
- **Notes and limitations:** Displays pairwise Pearson correlation on a diverging OKLab scale alongside completeness and valid observation counts.

## 7. Double-well scalar potential contour field

![Double-well scalar potential contour](double-well-paper180-color.png)

- **Originals:** [PNG](double-well-paper180-color.png) | [PDF](double-well-paper180-color.pdf)
- **Fixture:** `fixtures/l06-1/double_well.json` (synthetic 2D potential field)
- **Command:**
  ```sh
  fanosci-figure field fixtures/l06-1/double_well.json --figure contour --treatment color --font-dir assets/fonts --export out.png
  ```
- **Notes and limitations:** Discrete contour placement reflects the grid sampling resolution of the input field.

## 8. Synthetic ML training telemetry

![Synthetic ML training telemetry](ml-training-paper180-color.png)

- **Originals:** [PNG](ml-training-paper180-color.png) | [PDF](ml-training-paper180-color.pdf)
- **Fixture:** `fixtures/l07-1/ml-training-run.jsonl` (synthetic training run log)
- **Command:**
  ```sh
  fanosci-figure telemetry fixtures/l07-1/ml-training-run.jsonl --figure training-curve --treatment color --font-dir assets/fonts --export out.png
  ```
- **Notes and limitations:** Visualizes logged metrics directly without inferring statistical significance across seeds.

## 9. Synthetic calibrated fluorescence microscopy atlas

![Synthetic calibrated fluorescence microscopy atlas](microscopy-atlas-paper180-color.png)

- **Originals:** [PNG](microscopy-atlas-paper180-color.png) | [PDF](microscopy-atlas-paper180-color.pdf)
- **Fixture:** `fixtures/l08-1/microscopy-cells.json` (synthetic calibrated fluorescence microscopy fixture)
- **Command:**
  ```sh
  fanosci-figure image fixtures/l08-1/microscopy-cells.json --figure image-atlas --stretch linear --colormap sequential --composition publication --width-mm 180 --treatment color --background light --font-dir assets/fonts --export out.png
  ```
- **Notes and limitations:** Masked pixels are excluded from summary statistics and shown as discontinuities along the A-B intensity transect.

## 10. Typography and mathematical notation specimen

![Typography specimen](typography-specimen-180mm.png)

- **Originals:** [PNG](typography-specimen-180mm.png) | [PDF](typography-specimen-180mm.pdf)
- **Fixture:** built-in `specimen` command (no external input file)
- **Command:**
  ```sh
  fanosci-figure specimen --width-mm 180 --treatment color --font-dir assets/fonts --export out.png
  ```
- **Notes and limitations:** Uses the five SHA-256-pinned SIL OFL 1.1 fonts with no silent fallback to system fonts.

## 11. Perceptually uniform colormap specimen

![Colormap specimen](colormap-specimen-180mm.png)

- **Originals:** [PNG](colormap-specimen-180mm.png) | [PDF](colormap-specimen-180mm.pdf)
- **Fixture:** built-in `colormap-specimen` command (no external input file)
- **Command:**
  ```sh
  fanosci-figure colormap-specimen --width-mm 180 --treatment color --font-dir assets/fonts --export out.png
  ```
- **Notes and limitations:** Displays OKLab sequential, diverging, cyclic, and monochrome scales; check monochrome readability for color-critical print figures.
