//! L08 Pure-Zig Scientific Image & Spatial Analysis Engine.
//! Strictly zero graphics imports, zero swallowed `catch {}`, allocation-bounded.
//! Handles calibrated 2D float64 intensity fields, optional second channel (B - A),
//! integer segmentation masks, region morphometry, vector boundary extraction,
//! 1D transect profiles, and intensity histograms.
const std = @import("std");

pub const StretchKind = enum { linear, percentile, log10, asinh };

pub const TransectSpec = struct {
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,
};

pub const RoiSpec = struct {
    x: f64,
    y: f64,
    w: f64,
    h: f64,
};

pub const StatsSummary = struct {
    total_pixels: usize,
    valid_count: usize,
    masked_count: usize,
    non_positive_count: usize,
    min_val: ?f64 = null,
    max_val: ?f64 = null,
    mean_val: ?f64 = null,
    median_val: ?f64 = null,
    sd_val: ?f64 = null,
    p02_val: ?f64 = null,
    p98_val: ?f64 = null,
    zero_contrast: bool = false,
};

pub const DiffSummary = struct {
    valid_count: usize,
    masked_count: usize,
    min_delta: ?f64 = null,
    max_delta: ?f64 = null,
    mean_delta: ?f64 = null,
    median_delta: ?f64 = null,
    rms_delta: ?f64 = null,
    max_abs_delta: ?f64 = null,
};

pub const Segment = struct {
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,
};

pub const RegionMorph = struct {
    label: i32,
    pixel_count: usize,
    masked_pixels: usize,
    physical_area: f64,
    centroid_x: f64,
    centroid_y: f64,
    bbox_x0: u32,
    bbox_y0: u32,
    bbox_x1: u32,
    bbox_y1: u32,
    perimeter_px: usize,
    mean_val: ?f64 = null,
    median_val: ?f64 = null,
    sd_val: ?f64 = null,
    min_val: ?f64 = null,
    max_val: ?f64 = null,
    boundary: []Segment,
};

pub const TransectSample = struct {
    s: f64, // physical arc length from A
    x: f64, // pixel x
    y: f64, // pixel y
    value: ?f64,
};

pub const Histogram = struct {
    lo: f64,
    hi: f64,
    counts: []usize,
    max_count: usize,
};

pub const StretchResult = struct {
    kind: StretchKind,
    lo: f64,
    hi: f64,
    clipped_low: usize,
    clipped_high: usize,
    non_positive: usize,
    masked: usize,
    asinh_scale: f64 = 1.0,
};

pub const ImageData = struct {
    arena: std.heap.ArenaAllocator,
    name: []const u8,
    title: []const u8,
    unit: []const u8,
    intensity_unit: []const u8,
    label_a: []const u8,
    label_b: []const u8,
    width: u32,
    height: u32,
    pixel_size_x: f64,
    pixel_size_y: f64,
    values: []?f64,
    values_b: ?[]?f64 = null,
    delta: ?[]?f64 = null,
    mask: ?[]i32 = null,
    transect: ?TransectSpec = null,
    roi: ?RoiSpec = null,
    stats_a: StatsSummary,
    stats_b: ?StatsSummary = null,
    diff_stats: ?DiffSummary = null,
    regions: []RegionMorph = &.{},
    transect_samples: []TransectSample = &.{},
    histogram: ?Histogram = null,

    pub fn deinit(self: *ImageData) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

pub fn computeStats(a: std.mem.Allocator, vals: []const ?f64) !StatsSummary {
    var finite: std.ArrayList(f64) = .empty;
    defer finite.deinit(a);
    var masked: usize = 0;
    var non_pos: usize = 0;
    var sum: f64 = 0;
    for (vals) |ov| {
        const v = ov orelse {
            masked += 1;
            continue;
        };
        if (!std.math.isFinite(v)) {
            masked += 1;
            continue;
        }
        if (v <= 0) non_pos += 1;
        sum += v;
        try finite.append(a, v);
    }
    const n = finite.items.len;
    if (n == 0) {
        return .{
            .total_pixels = vals.len,
            .valid_count = 0,
            .masked_count = masked,
            .non_positive_count = non_pos,
            .zero_contrast = true,
        };
    }
    std.mem.sort(f64, finite.items, {}, struct {
        fn less(_: void, lhs: f64, rhs: f64) bool {
            return lhs < rhs;
        }
    }.less);
    const min_v = finite.items[0];
    const max_v = finite.items[n - 1];
    const mean_v = sum / @as(f64, @floatFromInt(n));
    const med_v = quantileSorted(finite.items, 0.5);
    var sd_v: ?f64 = 0.0;
    if (n >= 2) {
        var acc: f64 = 0;
        for (finite.items) |v| {
            const d = v - mean_v;
            acc += d * d;
        }
        sd_v = @sqrt(acc / @as(f64, @floatFromInt(n - 1)));
    } else {
        sd_v = null;
    }
    return .{
        .total_pixels = vals.len,
        .valid_count = n,
        .masked_count = masked,
        .non_positive_count = non_pos,
        .min_val = min_v,
        .max_val = max_v,
        .mean_val = mean_v,
        .median_val = med_v,
        .sd_val = sd_v,
        .p02_val = quantileSorted(finite.items, 0.02),
        .p98_val = quantileSorted(finite.items, 0.98),
        .zero_contrast = (max_v <= min_v),
    };
}

fn quantileSorted(sorted: []const f64, q: f64) f64 {
    if (sorted.len == 0) return 0;
    if (sorted.len == 1) return sorted[0];
    const pos = std.math.clamp(q, 0.0, 1.0) * @as(f64, @floatFromInt(sorted.len - 1));
    const lo: usize = @intFromFloat(@floor(pos));
    const hi: usize = @min(sorted.len - 1, lo + 1);
    const frac = pos - @as(f64, @floatFromInt(lo));
    return sorted[lo] * (1.0 - frac) + sorted[hi] * frac;
}

pub fn computeDiffStats(a: std.mem.Allocator, delta: []const ?f64) !DiffSummary {
    var finite: std.ArrayList(f64) = .empty;
    defer finite.deinit(a);
    var masked: usize = 0;
    var sum: f64 = 0;
    var sq_sum: f64 = 0;
    var max_abs: f64 = 0;
    for (delta) |ov| {
        const v = ov orelse {
            masked += 1;
            continue;
        };
        if (!std.math.isFinite(v)) {
            masked += 1;
            continue;
        }
        sum += v;
        sq_sum += v * v;
        max_abs = @max(max_abs, @abs(v));
        try finite.append(a, v);
    }
    if (finite.items.len == 0) return .{ .valid_count = 0, .masked_count = masked };
    std.mem.sort(f64, finite.items, {}, struct {
        fn less(_: void, lhs: f64, rhs: f64) bool {
            return lhs < rhs;
        }
    }.less);
    const n_f: f64 = @floatFromInt(finite.items.len);
    return .{
        .valid_count = finite.items.len,
        .masked_count = masked,
        .min_delta = finite.items[0],
        .max_delta = finite.items[finite.items.len - 1],
        .mean_delta = sum / n_f,
        .median_delta = quantileSorted(finite.items, 0.5),
        .rms_delta = @sqrt(sq_sum / n_f),
        .max_abs_delta = max_abs,
    };
}

pub fn resolveStretch(vals: []const ?f64, st: StatsSummary, kind: StretchKind) StretchResult {
    var res: StretchResult = .{
        .kind = kind,
        .lo = st.min_val orelse 0,
        .hi = st.max_val orelse 1,
        .clipped_low = 0,
        .clipped_high = 0,
        .non_positive = 0,
        .masked = st.masked_count,
    };
    if (st.valid_count == 0) return res;
    switch (kind) {
        .linear => {
            res.lo = st.min_val.?;
            res.hi = st.max_val.?;
        },
        .percentile => {
            res.lo = st.p02_val.?;
            res.hi = st.p98_val.?;
            if (res.hi <= res.lo) {
                res.lo = st.min_val.?;
                res.hi = st.max_val.?;
            }
            for (vals) |ov| {
                const v = ov orelse continue;
                if (!std.math.isFinite(v)) continue;
                if (v < res.lo) res.clipped_low += 1 else if (v > res.hi) res.clipped_high += 1;
            }
        },
        .log10 => {
            var lo_pos: f64 = std.math.inf(f64);
            var hi_pos: f64 = -std.math.inf(f64);
            for (vals) |ov| {
                const v = ov orelse continue;
                if (!std.math.isFinite(v)) continue;
                if (v <= 0) {
                    res.non_positive += 1;
                } else {
                    lo_pos = @min(lo_pos, v);
                    hi_pos = @max(hi_pos, v);
                }
            }
            if (std.math.isFinite(lo_pos) and std.math.isFinite(hi_pos)) {
                res.lo = lo_pos;
                res.hi = hi_pos;
            } else {
                res.lo = 1.0;
                res.hi = 10.0;
            }
        },
        .asinh => {
            res.lo = st.min_val.?;
            res.hi = st.max_val.?;
            const max_abs = @max(@abs(res.lo), @abs(res.hi));
            res.asinh_scale = @max(1e-9, @min(max_abs * 0.02, if (st.sd_val) |sd| @max(1e-9, sd * 0.25) else max_abs * 0.05));
        },
    }
    return res;
}

pub fn normalizeValue(v: f64, sr: StretchResult) ?f64 {
    if (!std.math.isFinite(v)) return null;
    switch (sr.kind) {
        .linear, .percentile => {
            if (sr.hi <= sr.lo) return 0.5;
            return std.math.clamp((v - sr.lo) / (sr.hi - sr.lo), 0.0, 1.0);
        },
        .log10 => {
            if (v <= 0 or sr.lo <= 0) return null;
            const llo = @log10(sr.lo);
            const lhi = @log10(sr.hi);
            if (lhi <= llo) return 0.5;
            return std.math.clamp((@log10(v) - llo) / (lhi - llo), 0.0, 1.0);
        },
        .asinh => {
            const sc = @max(1e-12, sr.asinh_scale);
            const lo = std.math.asinh(sr.lo / sc);
            const hi = std.math.asinh(sr.hi / sc);
            if (hi <= lo) return 0.5;
            return std.math.clamp((std.math.asinh(v / sc) - lo) / (hi - lo), 0.0, 1.0);
        },
    }
}

pub fn computeRegions(a: std.mem.Allocator, width: u32, height: u32, dx: f64, dy: f64, vals: []const ?f64, mask: []const i32) ![]RegionMorph {
    const w: usize = width;
    const h: usize = height;
    var labels: std.ArrayList(i32) = .empty;
    defer labels.deinit(a);
    for (mask) |lbl| {
        if (lbl <= 0) continue;
        var found = false;
        for (labels.items) |ex| {
            if (ex == lbl) {
                found = true;
                break;
            }
        }
        if (!found) try labels.append(a, lbl);
    }
    if (labels.items.len == 0) return &.{};
    std.mem.sort(i32, labels.items, {}, struct {
        fn less(_: void, lhs: i32, rhs: i32) bool {
            return lhs < rhs;
        }
    }.less);

    var out: std.ArrayList(RegionMorph) = .empty;
    errdefer {
        for (out.items) |r| a.free(r.boundary);
        out.deinit(a);
    }

    for (labels.items) |lbl| {
        var px_count: usize = 0;
        var masked_px: usize = 0;
        var sum_x: f64 = 0;
        var sum_y: f64 = 0;
        var bx0: u32 = width;
        var by0: u32 = height;
        var bx1: u32 = 0;
        var by1: u32 = 0;
        var perim: usize = 0;
        var sum_v: f64 = 0;
        var finite: std.ArrayList(f64) = .empty;
        defer finite.deinit(a);
        var segs: std.ArrayList(Segment) = .empty;
        errdefer segs.deinit(a);

        for (0..h) |y| {
            for (0..w) |x| {
                const idx = y * w + x;
                if (mask[idx] != lbl) continue;
                px_count += 1;
                const xf: f64 = @floatFromInt(x);
                const yf: f64 = @floatFromInt(y);
                sum_x += (xf + 0.5) * dx;
                sum_y += (yf + 0.5) * dy;
                const xu: u32 = @intCast(x);
                const yu: u32 = @intCast(y);
                bx0 = @min(bx0, xu);
                by0 = @min(by0, yu);
                bx1 = @max(bx1, xu);
                by1 = @max(by1, yu);
                if (vals[idx]) |v| {
                    if (std.math.isFinite(v)) {
                        sum_v += v;
                        try finite.append(a, v);
                    } else masked_px += 1;
                } else masked_px += 1;

                // Exact pixel-edge vector boundary segments (crisp at 400% zoom!)
                if (y == 0 or mask[(y - 1) * w + x] != lbl) {
                    perim += 1;
                    try segs.append(a, .{ .x0 = xf, .y0 = yf, .x1 = xf + 1.0, .y1 = yf });
                }
                if (y + 1 == h or mask[(y + 1) * w + x] != lbl) {
                    perim += 1;
                    try segs.append(a, .{ .x0 = xf, .y0 = yf + 1.0, .x1 = xf + 1.0, .y1 = yf + 1.0 });
                }
                if (x == 0 or mask[y * w + (x - 1)] != lbl) {
                    perim += 1;
                    try segs.append(a, .{ .x0 = xf, .y0 = yf, .x1 = xf, .y1 = yf + 1.0 });
                }
                if (x + 1 == w or mask[y * w + (x + 1)] != lbl) {
                    perim += 1;
                    try segs.append(a, .{ .x0 = xf + 1.0, .y0 = yf, .x1 = xf + 1.0, .y1 = yf + 1.0 });
                }
            }
        }
        var mean_v: ?f64 = null;
        var med_v: ?f64 = null;
        var sd_v: ?f64 = null;
        var min_v: ?f64 = null;
        var max_v: ?f64 = null;
        if (finite.items.len > 0) {
            std.mem.sort(f64, finite.items, {}, struct {
                fn less(_: void, lhs: f64, rhs: f64) bool {
                    return lhs < rhs;
                }
            }.less);
            min_v = finite.items[0];
            max_v = finite.items[finite.items.len - 1];
            mean_v = sum_v / @as(f64, @floatFromInt(finite.items.len));
            med_v = quantileSorted(finite.items, 0.5);
            if (finite.items.len >= 2) {
                var acc: f64 = 0;
                for (finite.items) |v| {
                    const d = v - mean_v.?;
                    acc += d * d;
                }
                sd_v = @sqrt(acc / @as(f64, @floatFromInt(finite.items.len - 1)));
            }
        }
        const px_f: f64 = @floatFromInt(px_count);
        try out.append(a, .{
            .label = lbl,
            .pixel_count = px_count,
            .masked_pixels = masked_px,
            .physical_area = px_f * dx * dy,
            .centroid_x = sum_x / px_f,
            .centroid_y = sum_y / px_f,
            .bbox_x0 = bx0,
            .bbox_y0 = by0,
            .bbox_x1 = bx1,
            .bbox_y1 = by1,
            .perimeter_px = perim,
            .mean_val = mean_v,
            .median_val = med_v,
            .sd_val = sd_v,
            .min_val = min_v,
            .max_val = max_v,
            .boundary = try segs.toOwnedSlice(a),
        });
    }
    return out.toOwnedSlice(a);
}

pub fn sampleTransect(a: std.mem.Allocator, width: u32, height: u32, dx: f64, dy: f64, vals: []const ?f64, t: TransectSpec) ![]TransectSample {
    const dpx = t.x1 - t.x0;
    const dpy = t.y1 - t.y0;
    const px_len = @sqrt(dpx * dpx + dpy * dpy);
    const phys_len = @sqrt((dpx * dx) * (dpx * dx) + (dpy * dy) * (dpy * dy));
    const n_steps: usize = @max(2, @min(512, @as(usize, @intFromFloat(@ceil(px_len))) + 1));
    const out = try a.alloc(TransectSample, n_steps);
    const w_i: isize = @intCast(width);
    const h_i: isize = @intCast(height);
    for (0..n_steps) |i| {
        const u: f64 = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n_steps - 1));
        const px = t.x0 + u * dpx;
        const py = t.y0 + u * dpy;
        const ix: isize = @intFromFloat(@round(px));
        const iy: isize = @intFromFloat(@round(py));
        const val: ?f64 = if (ix >= 0 and ix < w_i and iy >= 0 and iy < h_i)
            vals[@as(usize, @intCast(iy)) * @as(usize, width) + @as(usize, @intCast(ix))]
        else
            null;
        out[i] = .{ .s = u * phys_len, .x = px, .y = py, .value = val };
    }
    return out;
}

pub fn computeHistogram(a: std.mem.Allocator, vals: []const ?f64, st: StatsSummary, n_bins: usize) !Histogram {
    const bins = @max(4, n_bins);
    const counts = try a.alloc(usize, bins);
    @memset(counts, 0);
    if (st.valid_count == 0 or st.min_val == null or st.max_val == null) {
        return .{ .lo = 0, .hi = 1, .counts = counts, .max_count = 0 };
    }
    const lo = st.min_val.?;
    const hi = st.max_val.?;
    const span = if (hi > lo) hi - lo else 1.0;
    var max_c: usize = 0;
    for (vals) |ov| {
        const v = ov orelse continue;
        if (!std.math.isFinite(v)) continue;
        const u = if (hi > lo) std.math.clamp((v - lo) / span, 0.0, 0.999999) else 0.5;
        const bi: usize = @intFromFloat(@floor(u * @as(f64, @floatFromInt(bins))));
        counts[bi] += 1;
        max_c = @max(max_c, counts[bi]);
    }
    return .{ .lo = lo, .hi = hi, .counts = counts, .max_count = max_c };
}

fn parseOptFloat(v: std.json.Value) ?f64 {
    return switch (v) {
        .null => null,
        .float => |f| if (std.math.isFinite(f)) f else null,
        .integer => |i| @floatFromInt(i),
        .number_string => |ns| blk: {
            const f = std.fmt.parseFloat(f64, ns) catch break :blk null;
            break :blk if (std.math.isFinite(f)) f else null;
        },
        else => null,
    };
}

fn parseGridValues(a: std.mem.Allocator, arr: std.json.Value, width: u32, height: u32) ![]?f64 {
    if (arr != .array or arr.array.items.len != height) return error.InvalidImage;
    const total = std.math.mul(usize, width, height) catch return error.LimitImage;
    const out = try a.alloc(?f64, total);
    errdefer a.free(out);
    for (arr.array.items, 0..) |row, y| {
        if (row != .array or row.array.items.len != width) return error.InvalidImage;
        for (row.array.items, 0..) |cell, x| {
            out[y * width + x] = parseOptFloat(cell);
        }
    }
    return out;
}

fn parseGridMask(a: std.mem.Allocator, arr: std.json.Value, width: u32, height: u32) ![]i32 {
    if (arr != .array or arr.array.items.len != height) return error.InvalidImage;
    const total = std.math.mul(usize, width, height) catch return error.LimitImage;
    const out = try a.alloc(i32, total);
    errdefer a.free(out);
    for (arr.array.items, 0..) |row, y| {
        if (row != .array or row.array.items.len != width) return error.InvalidImage;
        for (row.array.items, 0..) |cell, x| {
            out[y * width + x] = switch (cell) {
                .integer => |i| @intCast(std.math.clamp(i, 0, 1000)),
                else => 0,
            };
        }
    }
    return out;
}

pub fn loadJson(backing: std.mem.Allocator, bytes: []const u8) !ImageData {
    var arena = std.heap.ArenaAllocator.init(backing);
    errdefer arena.deinit();
    const a = arena.allocator();

    const parsed = try std.json.parseFromSlice(std.json.Value, a, bytes, .{});
    const root = parsed.value;
    if (root != .object) return error.InvalidImage;
    const obj = root.object;

    const w_val = obj.get("width") orelse return error.InvalidImage;
    const h_val = obj.get("height") orelse return error.InvalidImage;
    if (w_val != .integer or h_val != .integer) return error.InvalidImage;
    if (w_val.integer < 1 or h_val.integer < 1 or w_val.integer > 2048 or h_val.integer > 2048) return error.LimitImage;
    const width: u32 = @intCast(w_val.integer);
    const height: u32 = @intCast(h_val.integer);
    const total = std.math.mul(usize, width, height) catch return error.LimitImage;
    if (total > 1_000_000) return error.LimitImage;

    const dx = if (obj.get("pixel_size_x")) |v| parseOptFloat(v) orelse 1.0 else 1.0;
    const dy = if (obj.get("pixel_size_y")) |v| parseOptFloat(v) orelse 1.0 else 1.0;
    if (!std.math.isFinite(dx) or !std.math.isFinite(dy) or dx <= 0 or dy <= 0) return error.InvalidImage;

    const name = if (obj.get("name")) |v| (if (v == .string) try a.dupe(u8, v.string) else "image") else "image";
    const title = if (obj.get("title")) |v| (if (v == .string) try a.dupe(u8, v.string) else name) else name;
    const unit = if (obj.get("unit")) |v| (if (v == .string) try a.dupe(u8, v.string) else "px") else "px";
    const i_unit = if (obj.get("intensity_unit")) |v| (if (v == .string) try a.dupe(u8, v.string) else "a.u.") else "a.u.";
    const lbl_a = if (obj.get("label_a")) |v| (if (v == .string) try a.dupe(u8, v.string) else "Channel A") else "Channel A";
    const lbl_b = if (obj.get("label_b")) |v| (if (v == .string) try a.dupe(u8, v.string) else "Channel B") else "Channel B";

    const vals_node = obj.get("values") orelse return error.InvalidImage;
    const values = try parseGridValues(a, vals_node, width, height);

    var values_b: ?[]?f64 = null;
    var delta: ?[]?f64 = null;
    var stats_b: ?StatsSummary = null;
    var diff_stats: ?DiffSummary = null;
    if (obj.get("values_b")) |vb_node| {
        const vb = try parseGridValues(a, vb_node, width, height);
        values_b = vb;
        stats_b = try computeStats(a, vb);
        const d_arr = try a.alloc(?f64, total);
        for (0..total) |i| {
            if (values[i]) |va| {
                if (vb[i]) |bv| {
                    const df = bv - va;
                    d_arr[i] = if (std.math.isFinite(df)) df else null;
                } else d_arr[i] = null;
            } else d_arr[i] = null;
        }
        delta = d_arr;
        diff_stats = try computeDiffStats(a, d_arr);
    }

    var mask: ?[]i32 = null;
    var regions: []RegionMorph = &.{};
    if (obj.get("mask")) |m_node| {
        const m = try parseGridMask(a, m_node, width, height);
        mask = m;
        regions = try computeRegions(a, width, height, dx, dy, values, m);
    }

    var transect: ?TransectSpec = null;
    var transect_samples: []TransectSample = &.{};
    if (obj.get("transect")) |t_node| {
        if (t_node == .object) {
            const to = t_node.object;
            const x0 = if (to.get("x0")) |v| parseOptFloat(v) else null;
            const y0 = if (to.get("y0")) |v| parseOptFloat(v) else null;
            const x1 = if (to.get("x1")) |v| parseOptFloat(v) else null;
            const y1 = if (to.get("y1")) |v| parseOptFloat(v) else null;
            if (x0 != null and y0 != null and x1 != null and y1 != null) {
                const ts: TransectSpec = .{ .x0 = x0.?, .y0 = y0.?, .x1 = x1.?, .y1 = y1.? };
                transect = ts;
                transect_samples = try sampleTransect(a, width, height, dx, dy, values, ts);
            }
        }
    }

    var roi: ?RoiSpec = null;
    if (obj.get("roi")) |r_node| {
        if (r_node == .object) {
            const ro = r_node.object;
            const rx = if (ro.get("x")) |v| parseOptFloat(v) else null;
            const ry = if (ro.get("y")) |v| parseOptFloat(v) else null;
            const rw = if (ro.get("w")) |v| parseOptFloat(v) else null;
            const rh = if (ro.get("h")) |v| parseOptFloat(v) else null;
            if (rx != null and ry != null and rw != null and rh != null and rw.? > 0 and rh.? > 0) {
                roi = .{ .x = rx.?, .y = ry.?, .w = rw.?, .h = rh.? };
            }
        }
    }

    const stats_a = try computeStats(a, values);
    const hist = try computeHistogram(a, values, stats_a, 24);

    return .{
        .arena = arena,
        .name = name,
        .title = title,
        .unit = unit,
        .intensity_unit = i_unit,
        .label_a = lbl_a,
        .label_b = lbl_b,
        .width = width,
        .height = height,
        .pixel_size_x = dx,
        .pixel_size_y = dy,
        .values = values,
        .values_b = values_b,
        .delta = delta,
        .mask = mask,
        .transect = transect,
        .roi = roi,
        .stats_a = stats_a,
        .stats_b = stats_b,
        .diff_stats = diff_stats,
        .regions = regions,
        .transect_samples = transect_samples,
        .histogram = hist,
    };
}
