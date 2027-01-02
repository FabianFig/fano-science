//! Pure statistical computation layer for L05 figures (ZERO graphics imports).
//! Reuses qualified L01 CSV parsing & summary statistics; adds paired Pearson r,
//! Spearman rho (average-tie ranks), OLS regression, residuals, ECDF coordinates,
//! and pairwise correlation matrices with honest degenerate/missingness states.
const std = @import("std");
const csv = @import("../input/csv.zig");
const schema = @import("../input/schema.zig");
const stats = @import("../science/stats.zig");

pub const NumericColumn = struct {
    name: []const u8,
    unit: []const u8 = "unknown",
    col_index: usize,
    field: stats.FieldResult,
    values: []const ?f64, // length == n_rows; null for missing
    sorted: []const f64, // valid values ascending
};

pub const PairStats = struct {
    n_paired: usize,
    n_missing_pair: usize,
    pearson_r: ?f64 = null,
    spearman_rho: ?f64 = null,
    ols_slope: ?f64 = null,
    ols_intercept: ?f64 = null,
    r_squared: ?f64 = null,
    residual_sd: ?f64 = null,
    status: []const u8 = "ok",
};

pub const GroupInfo = struct {
    name: []const u8,
    labels: []const []const u8, // distinct ordered group labels (up to 6)
    row_group: []const ?usize, // per-row group index
    omitted_groups: usize = 0,
};

pub const DatasetAnalysis = struct {
    arena: std.heap.ArenaAllocator,
    inspection: stats.Inspection,
    table_rows: usize,
    table_cols: usize,
    source_sha256: []const u8,
    numeric: []const NumericColumn,
    group: ?GroupInfo = null,
    corr_pearson: []const ?f64, // num x num row-major
    corr_status: []const []const u8, // num x num row-major
    corr_paired: []const usize, // num x num row-major

    pub fn deinit(self: *DatasetAnalysis) void {
        self.inspection.deinit();
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn findNumeric(self: DatasetAnalysis, name: []const u8) ?usize {
        for (self.numeric, 0..) |c, i| {
            if (std.mem.eql(u8, c.name, name)) return i;
        }
        return null;
    }
};

fn computeRanks(a: std.mem.Allocator, xs: []const f64) ![]f64 {
    const n = xs.len;
    const order = try a.alloc(usize, n);
    defer a.free(order);
    for (0..n) |i| order[i] = i;
    const Ctx = struct {
        vals: []const f64,
        fn less(ctx: @This(), i: usize, j: usize) bool {
            return ctx.vals[i] < ctx.vals[j];
        }
    };
    std.mem.sort(usize, order, Ctx{ .vals = xs }, Ctx.less);
    const ranks = try a.alloc(f64, n);
    var i: usize = 0;
    while (i < n) {
        var j = i + 1;
        while (j < n and xs[order[j]] == xs[order[i]]) : (j += 1) {}
        const avg_rank = (@as(f64, @floatFromInt(i + 1)) + @as(f64, @floatFromInt(j))) * 0.5;
        for (i..j) |k| ranks[order[k]] = avg_rank;
        i = j;
    }
    return ranks;
}

fn meanAndVar(xs: []const f64) struct { mean: f64, ss: f64 } {
    if (xs.len == 0) return .{ .mean = 0, .ss = 0 };
    var sum: f128 = 0;
    for (xs) |v| sum += @as(f128, v);
    const mean: f64 = @floatCast(sum / @as(f128, @floatFromInt(xs.len)));
    var ss: f128 = 0;
    for (xs) |v| {
        const d = @as(f128, v) - @as(f128, mean);
        ss += d * d;
    }
    return .{ .mean = mean, .ss = @floatCast(ss) };
}

fn pearsonFromSlices(xs: []const f64, ys: []const f64) ?f64 {
    if (xs.len < 2 or xs.len != ys.len) return null;
    const mx = meanAndVar(xs);
    const my = meanAndVar(ys);
    if (mx.ss == 0 or my.ss == 0) return null;
    var cov: f128 = 0;
    for (xs, ys) |x, y| cov += (@as(f128, x) - @as(f128, mx.mean)) * (@as(f128, y) - @as(f128, my.mean));
    const denom = std.math.sqrt(@as(f128, mx.ss) * @as(f128, my.ss));
    if (denom == 0) return null;
    const r: f64 = @floatCast(cov / denom);
    if (!std.math.isFinite(r)) return null;
    return std.math.clamp(r, -1.0, 1.0);
}

pub fn computePair(a: std.mem.Allocator, xc: NumericColumn, yc: NumericColumn) !PairStats {
    const n_total = xc.values.len;
    var xs: std.ArrayList(f64) = .empty;
    defer xs.deinit(a);
    var ys: std.ArrayList(f64) = .empty;
    defer ys.deinit(a);
    for (xc.values, yc.values) |ovx, ovy| {
        if (ovx) |vx| {
            if (ovy) |vy| {
                if (std.math.isFinite(vx) and std.math.isFinite(vy)) {
                    try xs.append(a, vx);
                    try ys.append(a, vy);
                }
            }
        }
    }
    const n_p = xs.items.len;
    const n_miss = n_total - n_p;
    if (n_p < 2) return .{ .n_paired = n_p, .n_missing_pair = n_miss, .status = "undefined (insufficient pairs)" };

    const mx = meanAndVar(xs.items);
    const my = meanAndVar(ys.items);
    if (mx.ss == 0 and my.ss == 0) return .{ .n_paired = n_p, .n_missing_pair = n_miss, .status = "undefined (zero variance)" };
    if (mx.ss == 0 or my.ss == 0) return .{ .n_paired = n_p, .n_missing_pair = n_miss, .status = "undefined (zero variance)" };

    var cov: f128 = 0;
    for (xs.items, ys.items) |x, y| cov += (@as(f128, x) - @as(f128, mx.mean)) * (@as(f128, y) - @as(f128, my.mean));
    const slope: f64 = @floatCast(cov / @as(f128, mx.ss));
    const intercept: f64 = my.mean - slope * mx.mean;
    const r = pearsonFromSlices(xs.items, ys.items);
    const rx = try computeRanks(a, xs.items);
    defer a.free(rx);
    const ry = try computeRanks(a, ys.items);
    defer a.free(ry);
    const rho = pearsonFromSlices(rx, ry);
    var res_ss: f128 = 0;
    for (xs.items, ys.items) |x, y| {
        const res = @as(f128, y) - (@as(f128, slope) * @as(f128, x) + @as(f128, intercept));
        res_ss += res * res;
    }
    const r2: ?f64 = if (r) |rv| rv * rv else null;
    const res_sd: ?f64 = if (n_p > 2) @floatCast(std.math.sqrt(res_ss / @as(f128, @floatFromInt(n_p - 2)))) else null;
    return .{
        .n_paired = n_p,
        .n_missing_pair = n_miss,
        .pearson_r = r,
        .spearman_rho = rho,
        .ols_slope = if (std.math.isFinite(slope)) slope else null,
        .ols_intercept = if (std.math.isFinite(intercept)) intercept else null,
        .r_squared = r2,
        .residual_sd = res_sd,
        .status = "ok",
    };
}

fn symlogFwd(x: f64, linthresh: f64) f64 {
    const sign: f64 = if (x < 0) -1.0 else 1.0;
    const ax = @abs(x);
    if (ax <= linthresh) return x / linthresh;
    return sign * (1.0 + @log10(ax / linthresh));
}

fn symlogInv(u: f64, linthresh: f64) f64 {
    const sign: f64 = if (u < 0) -1.0 else 1.0;
    const au = @abs(u);
    if (au <= 1.0) return u * linthresh;
    return sign * linthresh * std.math.pow(f64, 10.0, au - 1.0);
}

pub const TransformedHistogram = struct {
    kind: []const u8,
    bin_count: usize,
    peak_count: usize,
    edges: []f64,
    counts: []usize,

    pub fn deinit(self: *TransformedHistogram, a: std.mem.Allocator) void {
        a.free(self.edges);
        a.free(self.counts);
        self.* = undefined;
    }
};

/// Compute equal-width histogram bins in the active transformed coordinate space
/// (`linear`, `log10`, or `symlog`) so nonlinear distributions show real structure.
pub const HistScale = enum { linear, log10, symlog };

pub fn computeTransformedHistogram(a: std.mem.Allocator, sorted: []const f64, kind: HistScale, linthresh: f64, num_bins: usize) !TransformedHistogram {
    var usable: std.ArrayList(f64) = .empty;
    defer usable.deinit(a);
    for (sorted) |v| {
        if (!std.math.isFinite(v)) continue;
        if (kind == .log10 and v <= 0) continue;
        try usable.append(a, v);
    }
    if (usable.items.len == 0) {
        return .{ .kind = "none", .bin_count = 0, .peak_count = 0, .edges = try a.alloc(f64, 0), .counts = try a.alloc(usize, 0) };
    }
    const min_v = usable.items[0];
    const max_v = usable.items[usable.items.len - 1];
    if (min_v == max_v or num_bins == 0) {
        return .{ .kind = "constant", .bin_count = 0, .peak_count = usable.items.len, .edges = try a.alloc(f64, 0), .counts = try a.alloc(usize, 0) };
    }
    const lt = if (std.math.isFinite(linthresh) and linthresh > 0) linthresh else 1.0;
    const t_lo: f64 = switch (kind) {
        .linear => min_v,
        .log10 => @log10(min_v),
        .symlog => symlogFwd(min_v, lt),
    };
    const t_hi: f64 = switch (kind) {
        .linear => max_v,
        .log10 => @log10(max_v),
        .symlog => symlogFwd(max_v, lt),
    };
    if (t_hi <= t_lo) {
        return .{ .kind = "constant", .bin_count = 0, .peak_count = usable.items.len, .edges = try a.alloc(f64, 0), .counts = try a.alloc(usize, 0) };
    }
    const edges = try a.alloc(f64, num_bins + 1);
    errdefer a.free(edges);
    const counts = try a.alloc(usize, num_bins);
    errdefer a.free(counts);
    @memset(counts, 0);
    const span = t_hi - t_lo;
    for (0..num_bins + 1) |i| {
        const u = t_lo + span * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(num_bins));
        edges[i] = switch (kind) {
            .linear => u,
            .log10 => std.math.pow(f64, 10.0, u),
            .symlog => symlogInv(u, lt),
        };
    }
    edges[0] = min_v;
    edges[num_bins] = max_v;
    var peak: usize = 0;
    for (usable.items) |v| {
        const tv: f64 = switch (kind) {
            .linear => v,
            .log10 => @log10(v),
            .symlog => symlogFwd(v, lt),
        };
        const raw_idx = ((tv - t_lo) / span) * @as(f64, @floatFromInt(num_bins));
        const idx: usize = if (raw_idx <= 0) 0 else @min(num_bins - 1, @as(usize, @intFromFloat(@floor(raw_idx))));
        counts[idx] += 1;
        if (counts[idx] > peak) peak = counts[idx];
    }
    return .{
        .kind = @tagName(kind),
        .bin_count = num_bins,
        .peak_count = peak,
        .edges = edges,
        .counts = counts,
    };
}

/// Analyze a parsed L01 CSV table once for L05 statistical figures.
pub fn analyze(backing: std.mem.Allocator, table: csv.Table, group_col_name: ?[]const u8) !DatasetAnalysis {
    return analyzeWithSchema(backing, table, group_col_name, .{});
}

/// Analyze a parsed L01 CSV table using an explicit draft-1 schema for types, units, and missing tokens.
pub fn analyzeWithSchema(backing: std.mem.Allocator, table: csv.Table, group_col_name: ?[]const u8, supplied: schema.Schema) !DatasetAnalysis {
    var arena = std.heap.ArenaAllocator.init(backing);
    errdefer arena.deinit();
    const a = arena.allocator();

    var insp = try stats.inspectWithSchema(backing, table, null, .{}, supplied);
    errdefer insp.deinit();

    var num_cols: std.ArrayList(NumericColumn) = .empty;
    for (insp.value.results.fields, 0..) |field, ci| {
        const col_def = supplied.find(field.name);
        if (!std.mem.eql(u8, field.type, "float64") and field.n_valid > 0) continue;
        // Include all-missing columns if their name/field type is not obviously text with values
        if (std.mem.eql(u8, field.type, "string") and field.n_valid > 0) continue;
        const vals = try a.alloc(?f64, table.n_rows);
        const valid = try a.alloc(f64, field.n_valid);
        var valid_count: usize = 0;
        for (0..table.n_rows) |ri| {
            const tok = try table.at(ri, ci);
            if (tok.len == 0 or schema.isMissing(tok, col_def.missing)) {
                vals[ri] = null;
            } else {
                const info = csv.classifyToken(tok) catch {
                    vals[ri] = null;
                    continue;
                };
                if (info.class == .numeric or info.class == .underflow) {
                    if (std.math.isFinite(info.value)) {
                        vals[ri] = info.value;
                        valid[valid_count] = info.value;
                        valid_count += 1;
                    } else vals[ri] = null;
                } else vals[ri] = null;
            }
        }
        const sorted = valid[0..valid_count];
        std.mem.sort(f64, sorted, {}, struct {
            fn less(_: void, x: f64, y: f64) bool {
                return x < y;
            }
        }.less);
        try num_cols.append(a, .{
            .name = field.name,
            .unit = try a.dupe(u8, col_def.unit),
            .col_index = ci,
            .field = field,
            .values = vals,
            .sorted = sorted,
        });
    }

    // Optional categorical grouping column
    var grp_info: ?GroupInfo = null;
    if (group_col_name) |gname| {
        for (table.names, 0..) |name, ci| {
            if (!std.mem.eql(u8, name, gname)) continue;
            const gdef = supplied.find(name);
            var labels: std.ArrayList([]const u8) = .empty;
            const row_grp = try a.alloc(?usize, table.n_rows);
            var omitted: usize = 0;
            for (0..table.n_rows) |ri| {
                const tok = try table.at(ri, ci);
                if (tok.len == 0 or schema.isMissing(tok, gdef.missing)) {
                    row_grp[ri] = null;
                    continue;
                }
                var found: ?usize = null;
                for (labels.items, 0..) |lbl, li| {
                    if (std.mem.eql(u8, lbl, tok)) {
                        found = li;
                        break;
                    }
                }
                if (found) |li| {
                    row_grp[ri] = li;
                } else if (labels.items.len < 6) {
                    const idx = labels.items.len;
                    try labels.append(a, tok);
                    row_grp[ri] = idx;
                } else {
                    row_grp[ri] = null;
                    omitted += 1;
                }
            }
            grp_info = .{ .name = name, .labels = labels.items, .row_group = row_grp, .omitted_groups = omitted };
            break;
        }
    }

    const m = num_cols.items.len;
    const corr = try a.alloc(?f64, m * m);
    const corr_status = try a.alloc([]const u8, m * m);
    const corr_paired = try a.alloc(usize, m * m);
    for (0..m) |i| {
        for (0..m) |j| {
            if (i == j) {
                const c = num_cols.items[i];
                if (c.sorted.len < 2) {
                    corr[i * m + j] = null;
                    corr_status[i * m + j] = "undefined (insufficient pairs)";
                } else if (c.field.statistics.sample_std == null or c.field.statistics.sample_std.? == 0) {
                    corr[i * m + j] = null;
                    corr_status[i * m + j] = "undefined (zero variance)";
                } else {
                    corr[i * m + j] = 1.0;
                    corr_status[i * m + j] = "ok";
                }
                corr_paired[i * m + j] = c.sorted.len;
            } else {
                // PairStats retains only scalar values and a static status string.
                // Release temporary observation and rank buffers after each pair.
                const ps = try computePair(backing, num_cols.items[i], num_cols.items[j]);
                corr[i * m + j] = ps.pearson_r;
                corr_status[i * m + j] = ps.status;
                corr_paired[i * m + j] = ps.n_paired;
            }
        }
    }

    return .{
        .arena = arena,
        .inspection = insp,
        .table_rows = table.n_rows,
        .table_cols = table.names.len,
        .source_sha256 = table.source.sha256,
        .numeric = num_cols.items,
        .group = grp_info,
        .corr_pearson = corr,
        .corr_status = corr_status,
        .corr_paired = corr_paired,
    };
}
