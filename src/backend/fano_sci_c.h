#ifndef FANO_SCI_C_H
#define FANO_SCI_C_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32) && defined(FANO_SCI_BUILD_SHARED)
#define FANO_SCI_API __declspec(dllexport)
#elif defined(_WIN32)
#define FANO_SCI_API __declspec(dllimport)
#else
#define FANO_SCI_API __attribute__((visibility("default")))
#endif

#define FANO_SCI_C_ABI_VERSION 1

typedef enum FanoSciStatus {
    FANO_SCI_OK = 0,
    FANO_SCI_ERR_INVALID_ARG = 1,
    FANO_SCI_ERR_LIMIT_EXCEEDED = 2,
    FANO_SCI_ERR_NUMERICAL = 3,
    FANO_SCI_ERR_OOM = 4,
    FANO_SCI_ERR_NONFINITE = 5,
    FANO_SCI_ERR_FONT = 6,
    FANO_SCI_ERR_FORMAT = 7
} FanoSciStatus;

/* All output pointers are allocated by the library and MUST be released via
 * fano_sci_free_matrix_summary(). Calling free() directly is undefined behavior.
 * Input buffers are strictly borrowed for the duration of the call and never mutated.
 * Note: internally the library copies borrowed inputs into an analysis buffer to
 * compute finite-value validation and SHA-256 provenance. */
typedef struct FanoSciMatrixSummary {
    int32_t m;
    int32_t n;
    int32_t k;
    int32_t numerical_rank;
    int32_t zero_singular_values;
    int32_t subthreshold_singular_values;
    int32_t has_det;
    int32_t det_sign;
    int32_t det_representable;
    int32_t has_trace;
    int32_t has_eigen;
    int32_t repeated_eigenvalues;
    int32_t eigen_residual_warning;
    int32_t _pad0;
    double min_value;
    double max_value;
    double frobenius_norm;
    double rank_threshold;
    double condition_value;      /* NaN when undefined or infinite */
    double condition_log_value;  /* NaN when undefined or infinite */
    double trace_value;          /* NaN when non-square */
    double det_value;            /* NaN when non-square or unrepresentable */
    double det_log_abs;          /* NaN when non-square or singular */
    double *singular_values;     /* length k */
    double *u_left;              /* length m * k, row-major */
    double *vt_right;            /* length k * n, row-major */
    double *eigenvalues_re;      /* length n if has_eigen else NULL */
    double *eigenvalues_im;      /* length n if has_eigen else NULL */
    double *eigenvectors_re;     /* length n * n if has_eigen else NULL; row j = eigenvector j */
    double *eigenvectors_im;     /* length n * n if has_eigen else NULL; row j = eigenvector j */
    double *eigen_residuals;     /* length n if has_eigen else NULL */
} FanoSciMatrixSummary;

FANO_SCI_API uint32_t fano_sci_abi_version(void);
FANO_SCI_API const char *fano_sci_backend_name(void);
FANO_SCI_API const char *fano_sci_status_message(int32_t code);
FANO_SCI_API int32_t fano_sci_init(void);

/* Analyze a contiguous row-major binary64 matrix (1 <= m, n <= 128).
 * Returns FANO_SCI_ERR_NONFINITE if any entry is NaN or +/-Inf. */
FANO_SCI_API int32_t fano_sci_matrix_analyze(
    int32_t m,
    int32_t n,
    const double *row_major,
    int32_t compute_eigen,
    int32_t symmetric,
    double rank_tol,
    int32_t use_default_rank_tol,
    FanoSciMatrixSummary *out_summary
);

/* Safe to call repeatedly on the same struct (clears pointers and dimensions to zero
 * on first call). Do NOT pass a freed raw field pointer directly to free(). */
FANO_SCI_API void fano_sci_free_matrix_summary(FanoSciMatrixSummary *summary);

/* Inspect a UTF-8 CSV buffer (summary statistics, missingness, Pearson correlation matrix).
 * Output is UTF-8 JSON allocated by the library; release with fano_sci_free_bytes(). */
FANO_SCI_API int32_t fano_sci_csv_summary_json(
    const uint8_t *csv_bytes,
    size_t csv_len,
    uint8_t **out_json,
    size_t *out_len
);

/* Render a 2x2 row-major matrix transformation figure.
 * format must be one of: "png", "svg", "pdf", "kitty", "iterm2".
 * font_dir may be NULL/empty to use executable-adjacent fonts/ or FANO_SCI_FONT_DIR.
 * Release output buffer with fano_sci_free_bytes(). */
FANO_SCI_API int32_t fano_sci_render_matrix_figure(
    int32_t m,
    int32_t n,
    const double *row_major,
    const char *font_dir,
    const char *format,
    uint32_t width_px,
    uint8_t **out_bytes,
    size_t *out_len
);

/* Release a byte buffer previously returned by fano_sci_csv_summary_json() or
 * fano_sci_render_matrix_figure(). Safe to call with (NULL, 0).
 * Passing a previously freed non-NULL pointer again is undefined behavior. */
FANO_SCI_API void fano_sci_free_bytes(uint8_t *ptr, size_t len);

#ifdef __cplusplus
}
#endif

#endif /* FANO_SCI_C_H */
