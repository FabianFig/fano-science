//! Stable Versioned C ABI (v1) for external language integration (e.g. Python ctypes / NumPy).
//! Exposes zero Zig-specific layouts and zero C++ exceptions across the boundary.
//! All returned allocations use std.heap.c_allocator and MUST be released via the
//! matching fano_sci_free_* functions.
const std = @import("std");
const input = @import("matrix_input.zig");
const science = @import("matrix_science.zig");
const backend = @import("matrix_backend.zig");
const codec = @import("matrix_json.zig");
const csv = @import("input/csv.zig");
const stats_sci = @import("graphics/stats_science.zig");
const figure = @import("graphics/figure.zig");
const layout = @import("graphics/layout.zig");
const fonts = @import("graphics/fonts.zig");
const exporter = @import("graphics/export.zig");
const pdf = @import("graphics/pdf.zig");
const tproto = @import("graphics/terminal_proto.zig");

const alloc = std.heap.c_allocator;

pub const ABI_VERSION: u32 = 1;

pub const Status = struct {
    pub const ok: i32 = 0;
    pub const invalid_arg: i32 = 1;
    pub const limit_exceeded: i32 = 2;
    pub const numerical: i32 = 3;
    pub const oom: i32 = 4;
    pub const nonfinite: i32 = 5;
    pub const font: i32 = 6;
    pub const format: i32 = 7;
};

pub const MatrixSummary = extern struct {
    m: i32 = 0,
    n: i32 = 0,
    k: i32 = 0,
    numerical_rank: i32 = 0,
    zero_singular_values: i32 = 0,
    subthreshold_singular_values: i32 = 0,
    has_det: i32 = 0,
    det_sign: i32 = 0,
    det_representable: i32 = 0,
    has_trace: i32 = 0,
    has_eigen: i32 = 0,
    repeated_eigenvalues: i32 = 0,
    eigen_residual_warning: i32 = 0,
    _pad0: i32 = 0,
    min_value: f64 = 0,
    max_value: f64 = 0,
    frobenius_norm: f64 = 0,
    rank_threshold: f64 = 0,
    condition_value: f64 = 0,
    condition_log_value: f64 = 0,
    trace_value: f64 = 0,
    det_value: f64 = 0,
    det_log_abs: f64 = 0,
    singular_values: ?[*]f64 = null,
    u_left: ?[*]f64 = null,
    vt_right: ?[*]f64 = null,
    eigenvalues_re: ?[*]f64 = null,
    eigenvalues_im: ?[*]f64 = null,
    eigenvectors_re: ?[*]f64 = null,
    eigenvectors_im: ?[*]f64 = null,
    eigen_residuals: ?[*]f64 = null,
};

fn buildBorrowedSource(m: usize, n: usize, ptr: [*]align(1) const f64) !input.Source {
    const count = std.math.mul(usize, m, n) catch return error.OutOfMemory;
    const byte_len = std.math.mul(usize, count, @sizeOf(f64)) catch return error.OutOfMemory;
    var arena = std.heap.ArenaAllocator.init(alloc);
    errdefer arena.deinit();
    const a = arena.allocator();
    const vals = try a.alloc(f64, count);
    const toks = try a.alloc([]const u8, count);
    const raw_bytes: [*]const u8 = @ptrCast(ptr);
    @memcpy(std.mem.sliceAsBytes(vals), raw_bytes[0..byte_len]);
    for (0..count) |i| {
        if (!std.math.isFinite(vals[i])) return error.NonFiniteInput;
        toks[i] = "";
    }
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(std.mem.sliceAsBytes(vals), &digest, .{});
    return .{
        .arena = arena,
        .rows = m,
        .cols = n,
        .values = vals,
        .tokens = toks,
        .format = "binary64-c-abi",
        .bytes = byte_len,
        .sha256 = std.fmt.bytesToHex(digest, .lower),
        .parsed_underflows = 0,
    };
}

fn freeOptSlice(p: *?[*]f64, len: usize) void {
    if (p.*) |ptr| {
        if (len > 0) alloc.free(ptr[0..len]);
        p.* = null;
    }
}

export fn fano_sci_abi_version() callconv(.c) u32 {
    return ABI_VERSION;
}

export fn fano_sci_backend_name() callconv(.c) [*:0]const u8 {
    return backend.fano_backend_name();
}

export fn fano_sci_status_message(code: i32) callconv(.c) [*:0]const u8 {
    return switch (code) {
        Status.ok => "ok",
        Status.invalid_arg => "invalid argument",
        Status.limit_exceeded => "limit exceeded (max 128x128 matrix)",
        Status.numerical => "numerical failure or non-convergent solver",
        Status.oom => "out of memory",
        Status.nonfinite => "non-finite input (NaN or Inf rejected)",
        Status.font => "font directory missing or pin mismatch",
        Status.format => "invalid CSV, format, or encoding error",
        else => "unknown status",
    };
}

export fn fano_sci_init() callconv(.c) i32 {
    backend.check(backend.fano_backend_init()) catch |err| {
        return switch (err) {
            error.OutOfMemory => Status.oom,
            else => Status.numerical,
        };
    };
    return Status.ok;
}

export fn fano_sci_free_matrix_summary(summary: ?*MatrixSummary) callconv(.c) void {
    const s = summary orelse return;
    if (s.m > 0 and s.n > 0 and s.k > 0 and s.m <= 128 and s.n <= 128 and s.k <= @min(s.m, s.n)) {
        const m: usize = @intCast(s.m);
        const n: usize = @intCast(s.n);
        const k: usize = @intCast(s.k);
        freeOptSlice(&s.singular_values, k);
        freeOptSlice(&s.u_left, std.math.mul(usize, m, k) catch 0);
        freeOptSlice(&s.vt_right, std.math.mul(usize, k, n) catch 0);
        freeOptSlice(&s.eigenvalues_re, n);
        freeOptSlice(&s.eigenvalues_im, n);
        freeOptSlice(&s.eigenvectors_re, std.math.mul(usize, n, n) catch 0);
        freeOptSlice(&s.eigenvectors_im, std.math.mul(usize, n, n) catch 0);
        freeOptSlice(&s.eigen_residuals, n);
    }
    s.* = .{};
}

export fn fano_sci_free_bytes(ptr: ?[*]u8, len: usize) callconv(.c) void {
    if (ptr) |p| {
        if (len > 0) alloc.free(p[0..len]);
    }
}

export fn fano_sci_matrix_analyze(
    m_i32: i32,
    n_i32: i32,
    row_major: ?[*]align(1) const f64,
    compute_eigen: i32,
    symmetric: i32,
    rank_tol: f64,
    use_default_rank_tol: i32,
    out_summary: ?*MatrixSummary,
) callconv(.c) i32 {
    const out = out_summary orelse return Status.invalid_arg;
    out.* = .{};
    const data = row_major orelse return Status.invalid_arg;
    if (m_i32 <= 0 or n_i32 <= 0) return Status.invalid_arg;
    if (m_i32 > 128 or n_i32 > 128) return Status.limit_exceeded;
    const m: usize = @intCast(m_i32);
    const n: usize = @intCast(n_i32);
    const k: usize = @min(m, n);
    if (use_default_rank_tol == 0 and (rank_tol < 0 or !std.math.isFinite(rank_tol))) {
        return Status.invalid_arg;
    }
    if (symmetric != 0 and compute_eigen == 0) return Status.invalid_arg;
    if (compute_eigen != 0 and m != n) return Status.invalid_arg;

    var source = buildBorrowedSource(m, n, data) catch |err| {
        return switch (err) {
            error.NonFiniteInput => Status.nonfinite,
            error.OutOfMemory => Status.oom,
        };
    };
    defer source.deinit();

    const opts: science.Options = .{
        .rank_tol = if (use_default_rank_tol != 0) null else rank_tol,
        .eigen = compute_eigen != 0,
        .symmetric = symmetric != 0,
    };
    var inv = science.investigate(alloc, source, opts, null) catch |err| {
        return switch (err) {
            error.OutOfMemory => Status.oom,
            error.SymmetryNotValidated, error.EigenRequiresSquare, error.Usage => Status.invalid_arg,
            else => Status.numerical,
        };
    };
    defer inv.deinit();
    const res = inv.value.results;

    var s_out: MatrixSummary = .{
        .m = m_i32,
        .n = n_i32,
        .k = @intCast(k),
        .numerical_rank = @intCast(res.numerical_rank),
        .zero_singular_values = @intCast(res.zero_singular_values),
        .subthreshold_singular_values = @intCast(res.subthreshold_nonzero_singular_values),
        .min_value = res.element_range.min,
        .max_value = res.element_range.max,
        .frobenius_norm = res.frobenius_norm,
        .rank_threshold = res.rank_threshold,
        .condition_value = res.condition.value orelse std.math.nan(f64),
        .condition_log_value = res.condition.log_value orelse std.math.nan(f64),
        .trace_value = res.trace orelse std.math.nan(f64),
        .has_trace = if (res.trace != null) 1 else 0,
        .det_value = std.math.nan(f64),
        .det_log_abs = std.math.nan(f64),
    };
    errdefer fano_sci_free_matrix_summary(&s_out);

    if (res.determinant) |det| {
        s_out.has_det = 1;
        s_out.det_sign = det.sign;
        s_out.det_representable = @intFromBool(det.representable);
        s_out.det_value = det.value orelse std.math.nan(f64);
        s_out.det_log_abs = det.log_abs orelse std.math.nan(f64);
    }

    const sv = alloc.alloc(f64, k) catch return Status.oom;
    @memcpy(sv, res.singular_values);
    s_out.singular_values = sv.ptr;

    const u_buf = alloc.alloc(f64, m * k) catch return Status.oom;
    for (res.singular_vectors.left, 0..) |row, i| @memcpy(u_buf[i * k ..][0..k], row);
    s_out.u_left = u_buf.ptr;

    const vt_buf = alloc.alloc(f64, k * n) catch return Status.oom;
    for (res.singular_vectors.right, 0..) |row, i| @memcpy(vt_buf[i * n ..][0..n], row);
    s_out.vt_right = vt_buf.ptr;

    if (res.eigen) |eg| {
        s_out.has_eigen = 1;
        s_out.repeated_eigenvalues = @intFromBool(eg.repeated_or_coincident);
        s_out.eigen_residual_warning = @intFromBool(inv.value.diagnostics.eigen_residual_warning);
        const ew_re = alloc.alloc(f64, n) catch return Status.oom;
        const ew_im = alloc.alloc(f64, n) catch return Status.oom;
        const ev_re = alloc.alloc(f64, n * n) catch return Status.oom;
        const ev_im = alloc.alloc(f64, n * n) catch return Status.oom;
        const resid = alloc.alloc(f64, n) catch return Status.oom;
        for (eg.eigenvalues, 0..) |z, j| {
            ew_re[j] = z.real;
            ew_im[j] = z.imag;
            resid[j] = eg.residuals[j];
            for (eg.eigenvectors[j], 0..) |v, i| {
                ev_re[j * n + i] = v.real;
                ev_im[j * n + i] = v.imag;
            }
        }
        s_out.eigenvalues_re = ew_re.ptr;
        s_out.eigenvalues_im = ew_im.ptr;
        s_out.eigenvectors_re = ev_re.ptr;
        s_out.eigenvectors_im = ev_im.ptr;
        s_out.eigen_residuals = resid.ptr;
    }

    out.* = s_out;
    return Status.ok;
}

export fn fano_sci_csv_summary_json(
    csv_bytes: ?[*]const u8,
    csv_len: usize,
    out_json: ?*?[*]u8,
    out_len: ?*usize,
) callconv(.c) i32 {
    const ojson = out_json orelse return Status.invalid_arg;
    const olen = out_len orelse return Status.invalid_arg;
    ojson.* = null;
    olen.* = 0;
    const ptr = csv_bytes orelse return Status.invalid_arg;
    if (csv_len == 0) return Status.invalid_arg;
    if (csv_len > 32 * 1024 * 1024) return Status.limit_exceeded;

    var table = csv.readTableFromBytes(alloc, ptr[0..csv_len], .{}) catch |err| {
        return switch (err) {
            error.OutOfMemory => Status.oom,
            else => Status.format,
        };
    };
    defer table.deinit();

    var analysis = stats_sci.analyze(alloc, table, null) catch |err| {
        return switch (err) {
            error.OutOfMemory => Status.oom,
            else => Status.numerical,
        };
    };
    defer analysis.deinit();

    const json = codec.encode(alloc, .{
        .schema_version = "fano-sci-c-csv-1",
        .rows = analysis.table_rows,
        .cols = analysis.table_cols,
        .numeric_columns = analysis.numeric.len,
        .source_sha256 = analysis.source_sha256,
        .fields = analysis.inspection.value.results.fields,
        .corr_pearson = analysis.corr_pearson,
        .corr_status = analysis.corr_status,
        .corr_paired = analysis.corr_paired,
    }, 64 * 1024 * 1024) catch |err| {
        return switch (err) {
            error.OutOfMemory => Status.oom,
            else => Status.format,
        };
    };
    ojson.* = json.ptr;
    olen.* = json.len;
    return Status.ok;
}

export fn fano_sci_render_matrix_figure(
    m_i32: i32,
    n_i32: i32,
    row_major: ?[*]align(1) const f64,
    font_dir_c: ?[*:0]const u8,
    format_c: ?[*:0]const u8,
    width_px: u32,
    out_bytes: ?*?[*]u8,
    out_len: ?*usize,
) callconv(.c) i32 {
    const ob = out_bytes orelse return Status.invalid_arg;
    const ol = out_len orelse return Status.invalid_arg;
    ob.* = null;
    ol.* = 0;
    const data = row_major orelse return Status.invalid_arg;
    const fmt_z = format_c orelse return Status.invalid_arg;
    const fmt = std.mem.span(fmt_z);
    if (m_i32 != 2 or n_i32 != 2) return Status.invalid_arg;
    const px: usize = if (width_px == 0) 960 else width_px;
    if (px < 240 or px > 4096) return Status.limit_exceeded;

    const is_png = std.mem.eql(u8, fmt, "png");
    const is_svg = std.mem.eql(u8, fmt, "svg");
    const is_pdf = std.mem.eql(u8, fmt, "pdf");
    const is_kitty = std.mem.eql(u8, fmt, "kitty");
    const is_iterm2 = std.mem.eql(u8, fmt, "iterm2");
    if (!is_png and !is_svg and !is_pdf and !is_kitty and !is_iterm2) return Status.format;

    var threaded_io = std.Io.Threaded.init(alloc, .{});
    defer threaded_io.deinit();
    const io = threaded_io.io();

    const explicit_dir: ?[]const u8 = if (font_dir_c) |fd| blk: {
        const s = std.mem.span(fd);
        break :blk if (s.len > 0) s else null;
    } else null;
    const env_dir: ?[]const u8 = if (std.c.getenv("FANO_SCI_FONT_DIR")) |p| blk: {
        const s = std.mem.span(p);
        break :blk if (s.len > 0) s else null;
    } else null;
    const fdir = fonts.discoverDir(alloc, io, explicit_dir orelse env_dir, null) catch return Status.font;
    defer alloc.free(fdir);

    var fs = fonts.Fonts.init(alloc, io, fdir) catch return Status.font;
    defer fs.deinit();

    var source = buildBorrowedSource(2, 2, data) catch |err| {
        return switch (err) {
            error.NonFiniteInput => Status.nonfinite,
            error.OutOfMemory => Status.oom,
        };
    };
    defer source.deinit();

    backend.check(backend.fano_backend_init()) catch return Status.numerical;
    var inv = science.investigate(alloc, source, .{}, null) catch |err| {
        return switch (err) {
            error.OutOfMemory => Status.oom,
            else => Status.numerical,
        };
    };
    defer inv.deinit();

    const model = figure.make(inv.value) catch return Status.numerical;
    const view: layout.Options = .{
        .composition = if (px <= 640) .narrow else .terminal,
        .pixels = px,
    };
    var resolved = layout.resolve(alloc, &fs, model, inv.value, view) catch |err| {
        return switch (err) {
            error.OutOfMemory => Status.oom,
            else => Status.format,
        };
    };
    defer resolved.deinit();

    const scene = resolved.builder.value(if (is_png or is_kitty or is_iterm2)
        @as(f64, @floatFromInt(px)) / resolved.builder.width
    else
        null);

    const rendered = if (is_pdf)
        pdf.exportPdf(alloc, scene, &fs, .{ .title = "Linear transformation", .subject = "Fano matrix transformation" }, 64 * 1024 * 1024) catch return Status.format
    else if (is_svg)
        exporter.svgModeFonts(alloc, scene, &fs, "Linear transformation", 32 * 1024 * 1024, .hybrid) catch return Status.format
    else
        exporter.png(alloc, scene, px, 64 * 1024 * 1024) catch return Status.format;

    if (is_kitty) {
        defer alloc.free(rendered);
        const apc = tproto.emitKittyPng(alloc, rendered, .{ .image_id = 1, .placement_id = 1, .quiet = 2 }) catch return Status.oom;
        ob.* = apc.ptr;
        ol.* = apc.len;
        return Status.ok;
    }
    if (is_iterm2) {
        defer alloc.free(rendered);
        const osc = tproto.emitIterm2Png(alloc, rendered, .{ .width_px = @intCast(px) }) catch return Status.oom;
        ob.* = osc.ptr;
        ol.* = osc.len;
        return Status.ok;
    }
    ob.* = rendered.ptr;
    ol.* = rendered.len;
    return Status.ok;
}
