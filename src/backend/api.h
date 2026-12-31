#ifndef FANO_L02_BACKEND_H
#define FANO_L02_BACKEND_H
#ifdef __cplusplus
extern "C" {
#endif
/* Internal ABI, not a public library. int is 32 bits; dimensions 1..128.
 * All buffers are caller-owned, contiguous row-major. Input is const.
 * SVD outputs s[k], U[m*k], Vt[k*n], k=min(m,n).
 * Eigen output vectors[j*n+i] is component i of right eigenvector j.
 * No retained pointers. Return 0 success, 1 allocation, 2 convergence/finite
 * failure, 3 invalid ABI arguments. C++ exceptions never cross this boundary. */
typedef struct { double real, imag; } fano_complex;
const char *fano_backend_name(void);
int fano_backend_init(void);
int fano_svd(int m,int n,const double *a,double *s,double *u,double *vt);
int fano_lu(int n,const double *a,int *sign,double *logabs);
int fano_lu_scaled(int n,const double *a,int *sign,double *logabs,double *value,int *det_status);
int fano_eigen(int n,const double *a,int symmetric,fano_complex *w,fano_complex *v);
#ifdef __cplusplus
}
#endif
#endif
