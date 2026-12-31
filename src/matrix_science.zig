//! Scientific model independent of backend and presentation. Result borrows only
//! Source tokens/entries; its arena owns all decomposition and diagnostic arrays.
const std = @import("std");
const input = @import("matrix_input.zig");
const backend = @import("matrix_backend.zig");
pub const Options = struct { rank_tol: ?f64 = null, eigen: bool = false, symmetric: bool = false, element: ?[2]usize = null };
pub const Condition = struct { value: ?f64 = null, status: []const u8, log_value: ?f64 = null, basis: []const u8 = "computed largest/smallest singular value; independent of rank threshold" };
pub const Determinant = struct { value: ?f64 = null, sign: c_int, log_abs: ?f64 = null, status: []const u8, representable: bool };
pub const Eigen = struct {
    solver: []const u8,
    dtype: []const u8 = "complex128 pairs; real binary64 input",
    ordering: []const u8,
    eigenvalues: []const backend.Complex,
    eigenvectors: []const []const backend.Complex,
    residuals: []const f64,
    residual_definition: []const u8 = "||A v - lambda v||_2 / (sigma_max(A) * ||v||_2); zero matrix uses scale 1; f128 products/accumulations before binary64 rounding",
    residual_underflows: usize = 0,
    sign_phase_note: []const u8 = "sign and phase arbitrary; individual vectors in repeated eigenspaces are nonunique",
    basis_note: []const u8 = "successful convergence does not establish diagonalizability; compare residuals and invariant subspaces",
    repeated_or_coincident: bool = false,
};
pub const Element = struct { row: usize, col: usize, token: []const u8, value: f64, status: []const u8 = "observed" };
pub const Result = struct {
    schema_version: []const u8 = "native-l02-1",
    tool: []const u8 = "matrix",
    inputs: struct { format: []const u8, sha256: []const u8, bytes: usize },
    analysis: struct {
        dtype: []const u8 = "float64",
        layout: []const u8 = "row-major",
        rank_definition: []const u8 = "count(s > absolute tolerance); default sigma_max * (max(m,n) * eps(float64))",
        limits: struct { rows: usize = 128, columns: usize = 128, elements: usize = 16384 } = .{},
    } = .{},
    results: struct {
        shape: [2]usize,
        element_range: struct { min: f64, max: f64 },
        frobenius_norm: f64,
        singular_values: []const f64,
        singular_vectors: struct { left: []const []const f64, right: []const []const f64 },
        numerical_rank: usize,
        rank_threshold: f64,
        rank_threshold_default: f64,
        rank_tolerance_source: []const u8,
        zero_singular_values: usize,
        subthreshold_nonzero_singular_values: usize,
        condition: Condition,
        entries: []const []const f64,
        tokens: []const []const []const u8,
        trace: ?f64 = null,
        determinant: ?Determinant = null,
        eigen: ?Eigen = null,
        element: ?Element = null,
    },
    diagnostics: struct {
        rank_deficient: bool,
        default_threshold_underflow: bool,
        input_rounds_to_zero: usize,
        computed_zeros_are_not_symbolic_proof: bool = true,
        determinant_is_not_a_rank_test: bool = true,
        eigen_residual_warning: bool = false,
    },
    provenance: struct { backend: []const u8, threads: usize = 1, compiler: []const u8 = "Zig 0.17.1", target: []const u8 = @tagName(@import("builtin").os.tag) ++ "-x86_64", strict_float: bool = true },
};
pub const Investigation = struct {
    arena: std.heap.ArenaAllocator,
    value: Result,
    backend_ns: i96 = 0,
    post_ns: i96 = 0,
    pub fn deinit(self: *Investigation) void {
        self.arena.deinit();
        self.* = undefined;
    }
};
fn now(io: ?std.Io) i96 {
    return if (io) |i| std.Io.Clock.awake.now(i).toNanoseconds() else 0;
}
fn rows(comptime T: type, a: std.mem.Allocator, flat: []const T, count: usize, width: usize) ![]const []const T {
    const out = try a.alloc([]const T, count);
    for (out, 0..) |*r, i| r.* = flat[i * width ..][0..width];
    return out;
}
fn trace(source: input.Source) !f64 {
    var sum: i2176 = 0;
    for (0..source.rows) |i| {
        const bits: u64 = @bitCast(source.values[i * source.cols + i]);
        const e = (bits >> 52) & 0x7ff;
        const f = bits & 0x000f_ffff_ffff_ffff;
        const sig = if (e == 0) f else f | 0x0010_0000_0000_0000;
        const term = @as(i2176, sig) << @as(u12, @intCast(if (e == 0) 0 else e - 1));
        sum += if (bits >> 63 == 0) term else -term;
    }
    const out: f64 = @floatCast(@as(f128, @floatFromInt(sum)) * @as(f128, 0x1p-1074));
    if (!std.math.isFinite(out)) return error.NumericalFailure;
    return out;
}
pub fn investigate(backing: std.mem.Allocator, source: input.Source, opts: Options, io: ?std.Io) !Investigation {
    @setFloatMode(.strict);
    const m = source.rows;
    const n = source.cols;
    const k = @min(m, n);
    if (opts.rank_tol) |t| {
        if (t < 0 or !std.math.isFinite(t)) return error.Usage;
    }
    if (opts.symmetric and !opts.eigen) return error.Usage;
    if (opts.eigen and m != n) return error.EigenRequiresSquare;
    if (opts.element) |e| {
        if (e[0] == 0 or e[1] == 0) return error.ElementOutOfRange;
        _ = try source.index(e[0] - 1, e[1] - 1);
    }
    if (opts.symmetric) for (0..n) |i| {
        for (0..i) |j| {
            if (source.values[i * n + j] != source.values[j * n + i]) return error.SymmetryNotValidated;
        }
    };
    var arena = std.heap.ArenaAllocator.init(backing);
    errdefer arena.deinit();
    const a = arena.allocator();
    const s = try a.alloc(f64, k);
    const u = try a.alloc(f64, m * k);
    const vt = try a.alloc(f64, k * n);
    const ew = try a.alloc(backend.Complex, if (opts.eigen) n else 0);
    const ev = try a.alloc(backend.Complex, if (opts.eigen) n * n else 0);
    var det_sign: c_int = 0;
    var det_log: f64 = 0;
    var det_val: f64 = 0;
    var det_code: c_int = 0;
    const started = now(io);
    try backend.check(backend.fano_svd(@intCast(m), @intCast(n), source.values.ptr, s.ptr, u.ptr, vt.ptr));
    if (m == n) try backend.check(backend.fano_lu_scaled(@intCast(n), source.values.ptr, &det_sign, &det_log, &det_val, &det_code));
    if (opts.eigen) try backend.check(backend.fano_eigen(@intCast(n), source.values.ptr, @intFromBool(opts.symmetric), ew.ptr, ev.ptr));
    const decomposed = now(io);
    for (s, 0..) |v, i| {
        if (!std.math.isFinite(v) or v < 0 or (i > 0 and v > s[i - 1])) return error.NumericalFailure;
    }
    for (u) |v| {
        if (!std.math.isFinite(v)) return error.NumericalFailure;
    }
    for (vt) |v| {
        if (!std.math.isFinite(v)) return error.NumericalFailure;
    }
    var mn = source.values[0];
    var mx = mn;
    var sumsq: f128 = 0;
    for (source.values) |v| {
        mn = @min(mn, v);
        mx = @max(mx, v);
        const w: f128 = v;
        sumsq += w * w;
    }
    const frobenius: f64 = @floatCast(@sqrt(sumsq));
    if (!std.math.isFinite(frobenius) or (s[0] == 0 and frobenius != 0)) return error.NumericalFailure;
    const default = s[0] * (@as(f64, @floatFromInt(@max(m, n))) * std.math.floatEps(f64));
    const tol = opts.rank_tol orelse default;
    var rank: usize = 0;
    var zeros: usize = 0;
    var below: usize = 0;
    for (s) |v| {
        if (v > tol) rank += 1;
        if (v == 0) zeros += 1 else if (v <= tol) below += 1;
    }
    var condition: Condition = undefined;
    if (s[0] == 0) condition = .{ .status = "undefined_condition" } else if (s[k - 1] == 0) condition = .{ .status = "infinite_condition" } else {
        const ratio = s[0] / s[k - 1];
        condition = .{ .status = if (std.math.isFinite(ratio)) "finite" else "condition_overflow", .value = if (std.math.isFinite(ratio)) ratio else null, .log_value = @log(s[0]) - @log(s[k - 1]) };
    }
    var det: ?Determinant = null;
    if (m == n) {
        det = switch (det_code) {
            0 => blk: {
                if (det_sign != 0 or det_val != 0) return error.NumericalFailure;
                break :blk .{ .sign = 0, .value = 0, .status = "computed_singular", .representable = true };
            },
            1 => blk: {
                if ((det_sign != -1 and det_sign != 1) or !std.math.isFinite(det_log) or !std.math.isFinite(det_val) or det_val == 0) return error.NumericalFailure;
                if ((det_val > 0) != (det_sign > 0)) return error.NumericalFailure;
                break :blk .{ .sign = det_sign, .log_abs = det_log, .value = det_val, .status = "finite", .representable = true };
            },
            2 => blk: {
                if ((det_sign != -1 and det_sign != 1) or !std.math.isFinite(det_log)) return error.NumericalFailure;
                break :blk .{ .sign = det_sign, .log_abs = det_log, .value = null, .status = "determinant_underflow", .representable = false };
            },
            3 => blk: {
                if ((det_sign != -1 and det_sign != 1) or !std.math.isFinite(det_log)) return error.NumericalFailure;
                break :blk .{ .sign = det_sign, .log_abs = det_log, .value = null, .status = "determinant_overflow", .representable = false };
            },
            else => return error.NumericalFailure,
        };
    }
    var eigen: ?Eigen = null;
    var residual_warning = false;
    if (opts.eigen) {
        const residuals = try a.alloc(f64, n);
        var under: usize = 0;
        var repeated = false;
        for (ew, 0..) |lambda, j| {
            if (!std.math.isFinite(lambda.real) or !std.math.isFinite(lambda.imag)) return error.NumericalFailure;
            var diff2: f128 = 0;
            var vn2: f128 = 0;
            for (0..n) |i| {
                const z = ev[j * n + i];
                if (!std.math.isFinite(z.real) or !std.math.isFinite(z.imag)) return error.NumericalFailure;
                var ar: f128 = 0;
                var ai: f128 = 0;
                for (0..n) |c| {
                    ar += @as(f128, source.values[i * n + c]) * @as(f128, ev[j * n + c].real);
                    ai += @as(f128, source.values[i * n + c]) * @as(f128, ev[j * n + c].imag);
                }
                const lr: f128 = lambda.real;
                const li: f128 = lambda.imag;
                const zr: f128 = z.real;
                const zi: f128 = z.imag;
                const dr = ar - (lr * zr - li * zi);
                const di = ai - (lr * zi + li * zr);
                diff2 += dr * dr + di * di;
                vn2 += zr * zr + zi * zi;
            }
            if (vn2 == 0) return error.NumericalFailure;
            const scale: f128 = if (s[0] > 0) s[0] else 1;
            const r = @sqrt(diff2) / (scale * @sqrt(vn2));
            residuals[j] = @floatCast(r);
            if (!std.math.isFinite(residuals[j])) return error.NumericalFailure;
            if (r > 0 and residuals[j] == 0) under += 1;
            if (r > 1e-9) residual_warning = true;
            for (ew[0..j]) |prev| {
                const dr = @as(f128, lambda.real) - @as(f128, prev.real);
                const di = @as(f128, lambda.imag) - @as(f128, prev.imag);
                const scale_ab = @max(@abs(@as(f128, lambda.real)) + @abs(@as(f128, lambda.imag)), @abs(@as(f128, prev.real)) + @abs(@as(f128, prev.imag)));
                if (@sqrt(dr * dr + di * di) <= 1e-9 * scale_ab) repeated = true;
            }
        }
        eigen = .{ .solver = if (opts.symmetric) "validated symmetric self-adjoint solver" else "general real right eigensolver", .ordering = if (opts.symmetric) "ascending" else "backend order; unsorted", .eigenvalues = ew, .eigenvectors = try rows(backend.Complex, a, ev, n, n), .residuals = residuals, .residual_underflows = under, .repeated_or_coincident = repeated };
    }
    const hash = try a.dupe(u8, &source.sha256);
    const value: Result = .{
        .inputs = .{ .format = source.format, .bytes = source.bytes, .sha256 = hash },
        .results = .{ .shape = .{ m, n }, .element_range = .{ .min = mn, .max = mx }, .frobenius_norm = frobenius, .singular_values = s, .singular_vectors = .{ .left = try rows(f64, a, u, m, k), .right = try rows(f64, a, vt, k, n) }, .numerical_rank = rank, .rank_threshold = tol, .rank_threshold_default = default, .rank_tolerance_source = if (opts.rank_tol == null) "default" else "explicit", .zero_singular_values = zeros, .subthreshold_nonzero_singular_values = below, .condition = condition, .entries = try rows(f64, a, source.values, m, n), .tokens = try rows([]const u8, a, source.tokens, m, n), .trace = if (m == n) try trace(source) else null, .determinant = det, .eigen = eigen, .element = if (opts.element) |e| .{ .row = e[0], .col = e[1], .token = source.tokens[(e[0] - 1) * n + e[1] - 1], .value = source.values[(e[0] - 1) * n + e[1] - 1] } else null },
        .diagnostics = .{ .rank_deficient = rank < k, .default_threshold_underflow = s[0] > 0 and default == 0, .input_rounds_to_zero = source.parsed_underflows, .eigen_residual_warning = residual_warning },
        .provenance = .{ .backend = backend.name() },
    };
    return .{ .arena = arena, .value = value, .backend_ns = decomposed - started, .post_ns = now(io) - decomposed };
}
