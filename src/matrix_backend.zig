//! Caller owns every buffer. Foreign code retains no pointers. int32 LP64 ABI.
const std = @import("std");
pub const Complex = extern struct { real: f64, imag: f64 };
pub extern fn fano_backend_name() [*:0]const u8;
pub extern fn fano_backend_init() c_int;
pub extern fn fano_svd(m: c_int, n: c_int, a: [*]const f64, s: [*]f64, u: [*]f64, vt: [*]f64) c_int;
pub extern fn fano_lu(n: c_int, a: [*]const f64, sign: *c_int, logabs: *f64) c_int;
pub extern fn fano_lu_scaled(n: c_int, a: [*]const f64, sign: *c_int, logabs: *f64, value: *f64, det_status: *c_int) c_int;
pub extern fn fano_eigen(n: c_int, a: [*]const f64, symmetric: c_int, w: [*]Complex, v: [*]Complex) c_int;
pub fn check(status: c_int) !void {
    return switch (status) {
        0 => {},
        1 => error.OutOfMemory,
        2 => error.NumericalFailure,
        else => error.BackendContract,
    };
}
pub fn name() []const u8 {
    return std.mem.span(fano_backend_name());
}
