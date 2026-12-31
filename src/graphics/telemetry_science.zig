//! Pure-Zig L07 Computational Recording & ML Telemetry Engine.
//! ZERO graphics imports. Zero swallowed errors. Fully allocation-bounded.
//!
//! Features:
//!   - Streaming JSONL / NDJSON ingestion with --up-to-step & --max-records prefix slicing
//!   - Irregular/sparse evaluation cadence preserved verbatim (never interpolated)
//!   - Peak-preserving min–max envelope decimation (preserves every global & local spike)
//!   - Multi-seed median + IQR (Q1–Q3) + min/max aggregation with active-seed count k(t)
//!   - Explicit NaN / Inf / non-positive / duplicate / unsorted step accounting
//!   - Optional EMA reference curve (raw/enveloped trace retained underneath)
const std = @import("std");

pub const MetricSample = struct {
    step: i64,
    value: ?f64, // null for NaN / Inf / missing
    nonfinite: bool = false,
};

pub const EventMark = struct {
    step: i64,
    label: []const u8,
};

pub const EnvelopeBucket = struct {
    x_min: i64,
    x_max: i64,
    y_min: f64,
    y_max: f64,
    y_first: f64,
    y_last: f64,
    count: usize,
};

pub const SeriesSummary = struct {
    name: []const u8,
    raw_count: usize,
    valid_count: usize,
    nan_count: usize,
    non_positive_count: usize,
    first_nonfinite_step: ?i64 = null,
    min_val: ?f64 = null,
    max_val: ?f64 = null,
    best_step: ?i64 = null,
    latest_val: ?f64 = null,
    latest_step: ?i64 = null,
    decimated: bool = false,
    samples: []const MetricSample,
    buckets: []const EnvelopeBucket,
    ema: []const ?f64,
};

pub const GroupStepAgg = struct {
    step: i64,
    k_active: usize,
    median: f64,
    q1: f64,
    q3: f64,
    vmin: f64,
    vmax: f64,
};

pub const GroupSeries = struct {
    group: []const u8,
    total_seeds: usize,
    points: []const GroupStepAgg,
};

pub const TelemetryOptions = struct {
    up_to_step: ?i64 = null,
    max_records: usize = 50_000,
    max_buckets: usize = 240,
    ema_alpha: ?f64 = null,
};

pub const Record = struct {
    step: i64,
    run_id: []const u8,
    group: []const u8,
    event: ?[]const u8 = null,
    train_loss: ?f64 = null,
    train_loss_nf: bool = false,
    has_train_loss: bool = false,
    val_loss: ?f64 = null,
    val_loss_nf: bool = false,
    has_val_loss: bool = false,
    val_acc: ?f64 = null,
    has_val_acc: bool = false,
    lr: ?f64 = null,
    has_lr: bool = false,
    grad_norm: ?f64 = null,
    grad_norm_nf: bool = false,
    has_grad_norm: bool = false,
    residual_norm: ?f64 = null,
    residual_norm_nf: bool = false,
    has_residual_norm: bool = false,
    step_size: ?f64 = null,
    has_step_size: bool = false,
};

pub const TelemetryResult = struct {
    arena: std.heap.ArenaAllocator,
    raw_records: usize,
    duplicate_steps: usize,
    unsorted_steps: usize,
    step_min: i64,
    step_max: i64,
    run_count: usize,
    events: []const EventMark,
    train_loss: ?SeriesSummary = null,
    val_loss: ?SeriesSummary = null,
    lr: ?SeriesSummary = null,
    grad_norm: ?SeriesSummary = null,
    residual_norm: ?SeriesSummary = null,
    step_size: ?SeriesSummary = null,
    groups: []const GroupSeries = &.{},

    pub fn deinit(self: *TelemetryResult) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

fn parseMetric(v: std.json.Value) struct { val: ?f64, nf: bool } {
    return switch (v) {
        .float => |f| if (std.math.isFinite(f)) .{ .val = f, .nf = false } else .{ .val = null, .nf = true },
        .integer => |i| .{ .val = @as(f64, @floatFromInt(i)), .nf = false },
        .null => .{ .val = null, .nf = true },
        .string => |s| blk: {
            if (std.ascii.eqlIgnoreCase(s, "nan") or std.ascii.eqlIgnoreCase(s, "inf") or std.ascii.eqlIgnoreCase(s, "-inf") or std.ascii.eqlIgnoreCase(s, "infinity") or std.ascii.eqlIgnoreCase(s, "-infinity")) {
                break :blk .{ .val = null, .nf = true };
            }
            const parsed = std.fmt.parseFloat(f64, s) catch break :blk .{ .val = null, .nf = true };
            break :blk if (std.math.isFinite(parsed)) .{ .val = parsed, .nf = false } else .{ .val = null, .nf = true };
        },
        else => .{ .val = null, .nf = true },
    };
}

/// Peak-preserving min–max envelope decimation. Preserves every global & per-bucket extremum.
pub fn decimateEnvelope(a: std.mem.Allocator, samples: []const MetricSample, max_buckets: usize) ![]EnvelopeBucket {
    var valid_count: usize = 0;
    for (samples) |sm| if (sm.value != null) {
        valid_count += 1;
    };
    if (valid_count == 0 or max_buckets == 0) return &.{};
    const nb = @min(max_buckets, valid_count);
    var out: std.ArrayList(EnvelopeBucket) = .empty;
    errdefer out.deinit(a);

    var start: usize = 0;
    while (start < samples.len and out.items.len < nb) {
        const rem_buckets = nb - out.items.len;
        const rem_samples = samples.len - start;
        const take = @max(@as(usize, 1), (rem_samples + rem_buckets - 1) / rem_buckets);
        const end = @min(samples.len, start + take);
        var has_v = false;
        var xmin: i64 = 0;
        var xmax: i64 = 0;
        var ymin: f64 = std.math.inf(f64);
        var ymax: f64 = -std.math.inf(f64);
        var yfirst: f64 = 0;
        var ylast: f64 = 0;
        var cnt: usize = 0;
        for (samples[start..end]) |sm| {
            if (sm.value) |v| {
                if (!has_v) {
                    xmin = sm.step;
                    xmax = sm.step;
                    ymin = v;
                    ymax = v;
                    yfirst = v;
                    has_v = true;
                } else {
                    xmin = @min(xmin, sm.step);
                    xmax = @max(xmax, sm.step);
                    ymin = @min(ymin, v);
                    ymax = @max(ymax, v);
                }
                ylast = v;
                cnt += 1;
            }
        }
        if (has_v) {
            try out.append(a, .{ .x_min = xmin, .x_max = xmax, .y_min = ymin, .y_max = ymax, .y_first = yfirst, .y_last = ylast, .count = cnt });
        }
        start = end;
    }
    return out.toOwnedSlice(a);
}

fn summarize(a: std.mem.Allocator, name: []const u8, samples: []const MetricSample, max_buckets: usize, ema_alpha: ?f64) !?SeriesSummary {
    if (samples.len == 0) return null;
    var valid: usize = 0;
    var nans: usize = 0;
    var nonpos: usize = 0;
    var first_nf: ?i64 = null;
    var min_v: ?f64 = null;
    var max_v: ?f64 = null;
    var best_step: ?i64 = null;
    var latest_v: ?f64 = null;
    var latest_s: ?i64 = null;

    var ema_list: std.ArrayList(?f64) = .empty;
    var ema_state: ?f64 = null;

    for (samples) |sm| {
        if (sm.nonfinite or sm.value == null) {
            nans += 1;
            if (first_nf == null) first_nf = sm.step;
            try ema_list.append(a, null);
            ema_state = null;
            continue;
        }
        const v = sm.value.?;
        valid += 1;
        if (v <= 0) nonpos += 1;
        if (min_v == null or v < min_v.?) {
            min_v = v;
            best_step = sm.step;
        }
        if (max_v == null or v > max_v.?) max_v = v;
        latest_v = v;
        latest_s = sm.step;
        if (ema_alpha) |alpha| {
            const next = if (ema_state) |prev| alpha * v + (1.0 - alpha) * prev else v;
            ema_state = next;
            try ema_list.append(a, next);
        }
    }
    const dec = samples.len > max_buckets;
    const buckets = if (dec) try decimateEnvelope(a, samples, max_buckets) else &.{};
    return .{
        .name = name,
        .raw_count = samples.len,
        .valid_count = valid,
        .nan_count = nans,
        .non_positive_count = nonpos,
        .first_nonfinite_step = first_nf,
        .min_val = min_v,
        .max_val = max_v,
        .best_step = best_step,
        .latest_val = latest_v,
        .latest_step = latest_s,
        .decimated = dec,
        .samples = samples,
        .buckets = buckets,
        .ema = if (ema_alpha != null) try ema_list.toOwnedSlice(a) else &.{},
    };
}

fn quantile(sorted: []const f64, p: f64) f64 {
    if (sorted.len == 0) return 0;
    if (sorted.len == 1) return sorted[0];
    const pos = p * @as(f64, @floatFromInt(sorted.len - 1));
    const lo = @as(usize, @intFromFloat(@floor(pos)));
    const hi = @min(sorted.len - 1, lo + 1);
    const frac = pos - @as(f64, @floatFromInt(lo));
    return sorted[lo] * (1.0 - frac) + sorted[hi] * frac;
}

pub fn parseJsonl(backing: std.mem.Allocator, bytes: []const u8, opts: TelemetryOptions) !TelemetryResult {
    var arena = std.heap.ArenaAllocator.init(backing);
    errdefer arena.deinit();
    const a = arena.allocator();

    var records: std.ArrayList(Record) = .empty;
    var events: std.ArrayList(EventMark) = .empty;
    var run_ids: std.StringHashMap(void) = .init(a);
    var group_names: std.ArrayList([]const u8) = .empty;

    var tl_s: std.ArrayList(MetricSample) = .empty;
    var vl_s: std.ArrayList(MetricSample) = .empty;
    var lr_s: std.ArrayList(MetricSample) = .empty;
    var gn_s: std.ArrayList(MetricSample) = .empty;
    var rn_s: std.ArrayList(MetricSample) = .empty;
    var ss_s: std.ArrayList(MetricSample) = .empty;

    var dup_steps: usize = 0;
    var unsort_steps: usize = 0;
    var prev_step: ?i64 = null;
    var step_min: i64 = std.math.maxInt(i64);
    var step_max: i64 = std.math.minInt(i64);

    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0) continue;
        if (records.items.len >= opts.max_records) break;

        const val = std.json.parseFromSliceLeaky(std.json.Value, a, line, .{ .allocate = .alloc_always }) catch return error.InvalidMatrix;
        if (val != .object) return error.InvalidMatrix;
        const obj = val.object;
        const step_v = obj.get("step") orelse return error.InvalidMatrix;
        const step: i64 = switch (step_v) {
            .integer => |i| i,
            .float => |f| if (std.math.isFinite(f)) @intFromFloat(f) else return error.InvalidMatrix,
            else => return error.InvalidMatrix,
        };
        if (opts.up_to_step) |cap| {
            if (step > cap) continue;
        }
        const rid = if (obj.get("run_id")) |v| (if (v == .string) v.string else "default") else "default";
        const grp = if (obj.get("group")) |v| (if (v == .string) v.string else rid) else rid;

        if (prev_step) |ps| {
            if (step == ps) dup_steps += 1 else if (step < ps) unsort_steps += 1;
        }
        prev_step = step;
        step_min = @min(step_min, step);
        step_max = @max(step_max, step);

        try run_ids.put(rid, {});
        var gfound = false;
        for (group_names.items) |gn| if (std.mem.eql(u8, gn, grp)) {
            gfound = true;
            break;
        };
        if (!gfound and group_names.items.len < 6) try group_names.append(a, grp);

        var rec: Record = .{ .step = step, .run_id = rid, .group = grp };
        if (obj.get("event")) |ev| if (ev == .string and ev.string.len > 0) {
            rec.event = ev.string;
            try events.append(a, .{ .step = step, .label = ev.string });
        };
        if (obj.get("train_loss")) |v| {
            const m = parseMetric(v);
            rec.train_loss = m.val;
            rec.train_loss_nf = m.nf;
            rec.has_train_loss = true;
            try tl_s.append(a, .{ .step = step, .value = m.val, .nonfinite = m.nf });
        }
        if (obj.get("val_loss")) |v| {
            const m = parseMetric(v);
            rec.val_loss = m.val;
            rec.val_loss_nf = m.nf;
            rec.has_val_loss = true;
            try vl_s.append(a, .{ .step = step, .value = m.val, .nonfinite = m.nf });
        }
        if (obj.get("lr")) |v| {
            const m = parseMetric(v);
            rec.lr = m.val;
            rec.has_lr = true;
            try lr_s.append(a, .{ .step = step, .value = m.val, .nonfinite = m.nf });
        }
        if (obj.get("grad_norm")) |v| {
            const m = parseMetric(v);
            rec.grad_norm = m.val;
            rec.grad_norm_nf = m.nf;
            rec.has_grad_norm = true;
            try gn_s.append(a, .{ .step = step, .value = m.val, .nonfinite = m.nf });
        }
        if (obj.get("residual_norm")) |v| {
            const m = parseMetric(v);
            rec.residual_norm = m.val;
            rec.residual_norm_nf = m.nf;
            rec.has_residual_norm = true;
            try rn_s.append(a, .{ .step = step, .value = m.val, .nonfinite = m.nf });
        }
        if (obj.get("step_size")) |v| {
            const m = parseMetric(v);
            rec.step_size = m.val;
            rec.has_step_size = true;
            try ss_s.append(a, .{ .step = step, .value = m.val, .nonfinite = m.nf });
        }
        try records.append(a, rec);
    }

    // Multi-seed per-group aggregation (median + IQR + min/max + active-seed count k(t))
    var group_series: std.ArrayList(GroupSeries) = .empty;
    if (run_ids.count() > 1 and tl_s.items.len > 0) {
        for (group_names.items) |gname| {
            var seeds: std.StringHashMap(void) = .init(a);
            var step_vals = std.AutoHashMap(i64, std.ArrayList(f64)).init(a);
            for (records.items) |rec| {
                if (!std.mem.eql(u8, rec.group, gname)) continue;
                try seeds.put(rec.run_id, {});
                if (!rec.has_train_loss or rec.train_loss == null) continue;
                const gop = try step_vals.getOrPut(rec.step);
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                try gop.value_ptr.append(a, rec.train_loss.?);
            }
            var step_keys: std.ArrayList(i64) = .empty;
            var it = step_vals.keyIterator();
            while (it.next()) |kp| try step_keys.append(a, kp.*);
            std.mem.sort(i64, step_keys.items, {}, struct {
                fn less(_: void, lhs: i64, rhs: i64) bool {
                    return lhs < rhs;
                }
            }.less);
            var pts: std.ArrayList(GroupStepAgg) = .empty;
            for (step_keys.items) |st| {
                const list = step_vals.getPtr(st).?;
                std.mem.sort(f64, list.items, {}, struct {
                    fn less(_: void, lhs: f64, rhs: f64) bool {
                        return lhs < rhs;
                    }
                }.less);
                try pts.append(a, .{
                    .step = st,
                    .k_active = list.items.len,
                    .median = quantile(list.items, 0.5),
                    .q1 = quantile(list.items, 0.25),
                    .q3 = quantile(list.items, 0.75),
                    .vmin = list.items[0],
                    .vmax = list.items[list.items.len - 1],
                });
            }
            try group_series.append(a, .{ .group = gname, .total_seeds = seeds.count(), .points = pts.items });
        }
    }

    return .{
        .arena = arena,
        .raw_records = records.items.len,
        .duplicate_steps = dup_steps,
        .unsorted_steps = unsort_steps,
        .step_min = if (records.items.len > 0) step_min else 0,
        .step_max = if (records.items.len > 0) step_max else 0,
        .run_count = run_ids.count(),
        .events = events.items,
        .train_loss = try summarize(a, "train_loss", tl_s.items, opts.max_buckets, opts.ema_alpha),
        .val_loss = try summarize(a, "val_loss", vl_s.items, opts.max_buckets, null),
        .lr = try summarize(a, "lr", lr_s.items, opts.max_buckets, null),
        .grad_norm = try summarize(a, "grad_norm", gn_s.items, opts.max_buckets, null),
        .residual_norm = try summarize(a, "residual_norm", rn_s.items, opts.max_buckets, null),
        .step_size = try summarize(a, "step_size", ss_s.items, opts.max_buckets, null),
        .groups = group_series.items,
    };
}
