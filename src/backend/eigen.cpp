#include "api.h"
#include <Eigen/Dense>
#include <Eigen/Eigenvalues>
#include <cfloat>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <new>
using RM=Eigen::Matrix<double,Eigen::Dynamic,Eigen::Dynamic,Eigen::RowMajor>;
template<class T> using Mat=Eigen::Matrix<T,Eigen::Dynamic,Eigen::Dynamic>;
extern "C" const char *fano_backend_name(){return "Eigen 5.0.1; JacobiSVD/FullPivLU/EigenSolver; serial";}
extern "C" int fano_backend_init(){Eigen::setNbThreads(1);return 0;}
template<class T> int svd(int m,int n,const double *a,double *s,double *u,double *vt){
 Mat<T> x=Eigen::Map<const RM>(a,m,n).template cast<T>();
 Eigen::JacobiSVD<Mat<T>> d(x,Eigen::ComputeThinU|Eigen::ComputeThinV);
 if(d.info()!=Eigen::Success)return 2;
 int k=m<n?m:n;
 for(int j=0;j<k;j++){
  s[j]=double(d.singularValues()(j));if(!std::isfinite(s[j]))return 2;
  for(int i=0;i<m;i++)u[i*k+j]=double(d.matrixU()(i,j));
  for(int i=0;i<n;i++)vt[j*n+i]=double(d.matrixV()(i,j));
 }
 return 0;
}
extern "C" int fano_svd(int m,int n,const double *a,double *s,double *u,double *vt){
 if(m<1||n<1||m>128||n>128)return 3;
 try{
  double hi=0,lo=1.7976931348623157e308;
  for(int i=0;i<m*n;i++){double z=std::abs(a[i]);if(z>hi)hi=z;if(z>0&&z<lo)lo=z;}
  // Established Eigen solver in extended precision only when global binary64
  // normalization can destroy input magnitudes. No custom decomposition.
  if(hi>0 && (hi<1e-290 || (long double)lo/(long double)hi<1e-290L))
   return svd<long double>(m,n,a,s,u,vt);
  return svd<double>(m,n,a,s,u,vt);
 }catch(const std::bad_alloc&){return 1;}catch(...){return 2;}
}
extern "C" int fano_lu(int n,const double *a,int *sign,double *logabs){
 if(n<1||n>128)return 3;
 try{
  Mat<long double> x=Eigen::Map<const RM>(a,n,n).cast<long double>();
  Eigen::FullPivLU<Mat<long double>> lu(x);
  int sg=lu.permutationP().determinant()*lu.permutationQ().determinant();long double lg=0;
  for(int i=0;i<n;i++){long double d=lu.matrixLU()(i,i);if(d==0){*sign=0;*logabs=0;return 0;}if(d<0)sg=-sg;lg+=std::log(std::abs(d));}
  *sign=sg;*logabs=double(lg);return std::isfinite(*logabs)?0:2;
 }catch(const std::bad_alloc&){return 1;}catch(...){return 2;}
}
namespace {
struct BigUint {
 static constexpr int MAX_LIMBS = 260;
 uint32_t l[MAX_LIMBS] = {};
 int len = 1;
 BigUint() { l[0] = 1; }
 bool mul_u64(uint64_t m) {
  uint32_t lo = static_cast<uint32_t>(m);
  uint32_t hi = static_cast<uint32_t>(m >> 32);
  if (len + (hi ? 2 : 1) >= MAX_LIMBS) return false;
  uint32_t out[MAX_LIMBS] = {};
  uint64_t carry = 0;
  for (int i = 0; i < len; ++i) {
   uint64_t cur = static_cast<uint64_t>(l[i]) * lo + carry;
   out[i] = static_cast<uint32_t>(cur);
   carry = cur >> 32;
  }
  if (carry) out[len] = static_cast<uint32_t>(carry);
  int new_len = carry ? len + 1 : len;
  if (hi) {
   uint64_t carry2 = 0;
   for (int i = 0; i < len; ++i) {
    uint64_t cur = static_cast<uint64_t>(l[i]) * hi + out[i + 1] + carry2;
    out[i + 1] = static_cast<uint32_t>(cur);
    carry2 = cur >> 32;
   }
   int top = len + 1;
   while (carry2) {
    uint64_t cur = static_cast<uint64_t>(out[top]) + carry2;
    out[top] = static_cast<uint32_t>(cur);
    carry2 = cur >> 32;
    ++top;
   }
   if (top > new_len) new_len = top;
  }
  while (new_len > 1 && out[new_len - 1] == 0) --new_len;
  std::memcpy(l, out, sizeof(l));
  len = new_len;
  return true;
 }
 int bit_length() const {
  uint32_t top = l[len - 1];
  if (top == 0) return 0;
  int b = 0;
  while (top) { ++b; top >>= 1; }
  return (len - 1) * 32 + b;
 }
 bool get_bit(int pos) const {
  if (pos < 0) return false;
  int wi = pos / 32;
  if (wi >= len) return false;
  return ((l[wi] >> (pos % 32)) & 1u) != 0;
 }
 bool any_below(int pos) const {
  if (pos <= 0) return false;
  int wi = pos / 32;
  int bi = pos % 32;
  for (int i = 0; i < wi && i < len; ++i) {
   if (l[i] != 0) return true;
  }
  if (wi < len && bi > 0) {
   uint32_t mask = (1u << bi) - 1u;
   if ((l[wi] & mask) != 0) return true;
  }
  return false;
 }
 uint64_t shift_right_u64(int shift) const {
  uint64_t res = 0;
  for (int b = 0; b < 64; ++b) {
   if (get_bit(shift + b)) res |= (1ULL << b);
  }
  return res;
 }
};
} // namespace
extern "C" int fano_lu_scaled(int n,const double *a,int *sign,double *logabs,double *value,int *det_status){
 static_assert(LDBL_MANT_DIG <= 64, "BigUint requires LDBL_MANT_DIG <= 64");
 if(n<1||n>128||!a||!sign||!logabs||!value||!det_status)return 3;
 try{
  Mat<long double> x=Eigen::Map<const RM>(a,n,n).cast<long double>();
  Eigen::FullPivLU<Mat<long double>> lu(x);
  int sg=lu.permutationP().determinant()*lu.permutationQ().determinant();
  long double lg=0.0L;
  BigUint prod;
  long long exp2=0;
  for(int i=0;i<n;i++){
   long double d=lu.matrixLU()(i,i);
   if(d==0.0L){*sign=0;*logabs=0.0;*value=0.0;*det_status=0;return 0;}
   if(d<0.0L)sg=-sg;
   long double ad=std::abs(d);
   if(!std::isfinite(ad))return 2;
   lg+=std::log(ad);
   int e_i=0;
   long double frac=std::frexp(ad,&e_i);
   uint64_t mant=static_cast<uint64_t>(std::ldexp(frac,LDBL_MANT_DIG));
   if(!prod.mul_u64(mant))return 2;
   exp2+=static_cast<long long>(e_i)-LDBL_MANT_DIG;
  }
  *sign=sg;
  *logabs=double(lg);
  if(!std::isfinite(*logabs))return 2;
  // Exact single-step IEEE 754 binary64 round-to-nearest-even conversion of prod * 2^exp2.
  const int bits=prod.bit_length();
  const long long msb_exp=exp2+(bits-1);
  if(msb_exp>1023){*value=0.0;*det_status=3;return 0;}
  const long long shift_norm=static_cast<long long>(bits-1)-52;
  const long long shift_sub=-1074-exp2;
  const long long shift=(shift_norm>shift_sub)?shift_norm:shift_sub;
  uint64_t kept=0;
  long long final_exp=exp2+shift;
  if(shift<=0){
   kept=prod.l[0]|(prod.len>1?(static_cast<uint64_t>(prod.l[1])<<32):0ULL);
   kept<<=static_cast<int>(-shift);
  }else{
   kept=prod.shift_right_u64(static_cast<int>(shift));
   const bool round_bit=prod.get_bit(static_cast<int>(shift-1));
   const bool sticky=prod.any_below(static_cast<int>(shift-1));
   if(round_bit&&(sticky||((kept&1ULL)!=0ULL)))kept+=1ULL;
  }
  if(kept==0ULL){*value=0.0;*det_status=2;return 0;}
  if(msb_exp>=-1022&&kept==(1ULL<<53)){kept>>=1;final_exp+=1;}
  if(final_exp>971){*value=0.0;*det_status=3;return 0;}
  double mag=std::ldexp(static_cast<double>(kept),static_cast<int>(final_exp));
  if(!std::isfinite(mag)){*value=0.0;*det_status=3;return 0;}
  if(mag==0.0){*value=0.0;*det_status=2;return 0;}
  *value=(sg<0)?-mag:mag;
  *det_status=1;
  return 0;
 }catch(const std::bad_alloc&){return 1;}catch(...){return 2;}
}
extern "C" int fano_eigen(int n,const double *a,int symmetric,fano_complex *w,fano_complex *v){
 if(n<1||n>128)return 3;
 try{
  Mat<long double> x=Eigen::Map<const RM>(a,n,n).cast<long double>();
  if(symmetric){
   Eigen::SelfAdjointEigenSolver<Mat<long double>> e(x);
   if(e.info()!=Eigen::Success)return 2;
   for(int j=0;j<n;j++){w[j]={double(e.eigenvalues()(j)),0};for(int i=0;i<n;i++)v[j*n+i]={double(e.eigenvectors()(i,j)),0};}
  }else{
   Eigen::EigenSolver<Mat<long double>> e(x,true);
   if(e.info()!=Eigen::Success)return 2;
   const auto vectors=e.eigenvectors();
   for(int j=0;j<n;j++){auto z=e.eigenvalues()(j);w[j]={double(z.real()),double(z.imag())};for(int i=0;i<n;i++){auto q=vectors(i,j);v[j*n+i]={double(q.real()),double(q.imag())};}}
  }
  for(int i=0;i<n;i++)if(!std::isfinite(w[i].real)||!std::isfinite(w[i].imag))return 2;
  for(int i=0;i<n*n;i++)if(!std::isfinite(v[i].real)||!std::isfinite(v[i].imag))return 2;
  return 0;
 }catch(const std::bad_alloc&){return 1;}catch(...){return 2;}
}
