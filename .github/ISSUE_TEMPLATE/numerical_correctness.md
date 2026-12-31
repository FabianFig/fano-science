---
name: Numerical correctness
about: Report an inaccurate numerical result, rank/condition issue, or boundary misclassification
title: "[Numerical]: "
labels: numerical-correctness
---

## Summary

Describe the numerical discrepancy and why it matters.

## Environment

- Fano Science version (`fanosci --version`):
- Platform (e.g., Windows 11 x86_64, Ubuntu 24.04 x86_64):
- Interface used (CLI / C ABI / Python / Zig):

## Reproducible input

Provide the exact matrix, CSV, JSON, or command (use exact hex floats or decimal strings where rounding matters):

```text
<command or minimal fixture>
```

## Expected reference result

State the expected mathematical or reference-oracle result (including how it was computed, e.g., exact rational arithmetic, NumPy, SciPy):

## Observed result

Paste the exact JSON output, return code, or diagnostic message returned by Fano Science:
