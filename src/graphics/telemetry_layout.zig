//! L07 Computational Recording & ML Telemetry Layout Engine + ANSI Truecolor Terminal Register.
//! Three cohesive figure families sharing the single resolved RGBA scene.Value:
//!   1. training-curve — shared-x train/sparse val + optional EMA + peak-preserving min–max envelope + lr/grad_norm
//!   2. sweep-atlas    — multi-seed median + IQR ribbon + min/max envelope + synchronised active-seed strip k(t)
//!   3. solver-trace   — log10 residual norm ‖rₖ‖₂ + restart markers + step size diagnostic panel
//! Plus:
//!   - emitRegister()  — lightweight selectable Unicode block sparkline register (ANSI 24-bit or --no-color)
const std = @import("std");
const s = @import("scene.zig");
const fonts = @import("fonts.zig");
const color = @import("color.zig");
const cmap = @import("colormap.zig");
const scales = @import("scales.zig");
const math = @import("math/layout.zig");
const tsci = @import("telemetry_science.zig");

pub const Composition = enum { publication, engraving, terminal, narrow };
pub const FigureKind = enum { @"training-curve", @"sweep-atlas", @"solver-trace" };

pub const Options = struct {
    composition: Composition = .publication,
    width_mm: f64 = 180,
    pixels: usize = 1000,
    policy: color.Policy = .{ .treatment = .color, .ground = .light },
    y_scale: cmap.ScaleKind = .linear,
    ema_alpha: ?f64 = null,
};

pub const PanelRole = enum { train_loss, val_loss, aux, residual_norm, aggregate_only };

/// Authoritative panel geometry produced directly from layout construction so
/// rendering and semantic metadata consume the exact same rects, clips, scales, and domains.
pub const PanelMeta = struct {
    id: []const u8,
    role: PanelRole,
    rect: s.Rect,
    clip: s.Rect,
    x_scale: cmap.ScaleKind = .linear,
    y_scale: cmap.ScaleKind = .linear,
    x_domain: [2]f64,
    y_domain: [2]f64,
    aggregated: bool = false,
};

pub const Resolved = struct {
    builder: s.Builder,
    figure: []const u8,
    panels: []const PanelMeta = &.{},
    pub fn deinit(r: *Resolved) void {
        r.builder.deinit();
        r.* = undefined;
    }
};

fn displayMinus(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    var count: usize = 0;
    for (text) |ch| if (ch == '-') {
        count += 1;
    };
    if (count == 0) return text;
    var out = try a.alloc(u8, text.len + count * 2);
    var j: usize = 0;
    for (text) |ch| {
        if (ch == '-') {
            out[j] = 0xE2;
            out[j + 1] = 0x88;
            out[j + 2] = 0x92;
            j += 3;
        } else {
            out[j] = ch;
            j += 1;
        }
    }
    return out;
}

fn fmtNum(a: std.mem.Allocator, val: f64) ![]const u8 {
    if (!std.math.isFinite(val)) return a.dupe(u8, "undefined");
    const c = if (@abs(val) < 1e-18) @as(f64, 0) else val;
    const av = @abs(c);
    const raw = if (av != 0 and (av < 1e-3 or av >= 1e5))
        try std.fmt.allocPrint(a, "{e:.2}", .{c})
    else if (av < 10.0)
        try std.fmt.allocPrint(a, "{d:.3}", .{c})
    else
        try std.fmt.allocPrint(a, "{d:.1}", .{c});
    errdefer a.free(raw);
    const formatted = try displayMinus(a, raw);
    if (formatted.ptr != raw.ptr) a.free(raw);
    return formatted;
}

fn fmtTick(a: std.mem.Allocator, val: f64) ![]const u8 {
    if (val == 0) return "0";
    const av = @abs(val);
    const raw = if (av < 1e-3 or av >= 1e5)
        try std.fmt.allocPrint(a, "{e:.0}", .{val})
    else if (@abs(val - @round(val)) < 1e-9 * @max(1.0, av))
        try std.fmt.allocPrint(a, "{d:.0}", .{val})
    else if (av < 0.1)
        try std.fmt.allocPrint(a, "{d:.3}", .{val})
    else if (av < 10.0)
        try std.fmt.allocPrint(a, "{d:.2}", .{val})
    else
        try std.fmt.allocPrint(a, "{d:.1}", .{val});
    return displayMinus(a, raw);
}

/// Emit compact, selectable ANSI truecolor (or monochrome --no-color) Unicode block telemetry register.
pub fn emitRegister(a: std.mem.Allocator, tr: tsci.TelemetryResult, use_color: bool, width: usize) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(a);
    defer aw.deinit();
    const w = &aw.writer;
    const blocks = [_][]const u8{ "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" };
    const spark_w: usize = @min(36, if (width > 42) width - 42 else 18);

    try w.print("Fano Telemetry Register  |  records: {d}  |  steps: {d}..{d}  |  runs: {d}\n", .{ tr.raw_records, tr.step_min, tr.step_max, tr.run_count });
    if (tr.duplicate_steps > 0 or tr.unsorted_steps > 0) {
        try w.print("  data quality: {d} duplicate step(s), {d} out-of-order step(s)\n", .{ tr.duplicate_steps, tr.unsorted_steps });
    }
    const series_list = [_]?tsci.SeriesSummary{ tr.train_loss, tr.val_loss, tr.grad_norm, tr.residual_norm, tr.lr, tr.step_size };
    for (series_list) |os| {
        const ser = os orelse continue;
        try w.print("  {s:<13} ", .{ser.name});
        if (ser.valid_count == 0 or ser.min_val == null or ser.max_val == null) {
            try w.print("(all NaN/missing: {d} invalid)\n", .{ser.nan_count});
            continue;
        }
        const lo = ser.min_val.?;
        const hi = ser.max_val.?;
        const span = if (hi > lo) hi - lo else 1.0;
        if (use_color) try w.writeAll("\x1b[38;2;75;140;163m");
        for (0..spark_w) |bi| {
            const start = (bi * ser.samples.len) / spark_w;
            const end_raw = ((bi + 1) * ser.samples.len) / spark_w;
            const end = @min(ser.samples.len, @max(start + 1, end_raw));
            var bucket_max: ?f64 = null;
            for (ser.samples[start..end]) |sm| {
                if (sm.value) |v| {
                    bucket_max = if (bucket_max) |bm| @max(bm, v) else v;
                }
            }
            if (bucket_max) |v| {
                const t = std.math.clamp((v - lo) / span, 0.0, 0.999);
                const level = @as(usize, @intFromFloat(@floor(t * 8.0)));
                try w.writeAll(blocks[level]);
            } else {
                try w.writeAll("×");
            }
        }
        if (use_color) try w.writeAll("\x1b[0m");
        const latest_s = if (ser.latest_val) |lv| try fmtNum(a, lv) else "n/a";
        defer if (ser.latest_val != null) a.free(latest_s);
        const min_s = try fmtNum(a, lo);
        defer a.free(min_s);
        const max_s = try fmtNum(a, hi);
        defer a.free(max_s);
        try w.print("  last={s}  [{s}..{s}]", .{ latest_s, min_s, max_s });
        if (ser.nan_count > 0) try w.print("  NaN={d}(@{d})", .{ ser.nan_count, ser.first_nonfinite_step orelse 0 });
        if (ser.decimated) try w.print("  env={d}", .{ser.buckets.len});
        try w.writeByte('\n');
    }
    return aw.toOwnedSlice();
}

fn drawText(fs: *const fonts.Fonts, b: *s.Builder, p: color.Policy, id: []const u8, t: []const u8, x: f64, y: f64, font: usize, size: f64, role: color.Role) !s.Rect {
    return fs.drawText(b, id, t, font, size, .{ .x = x, .y = y }, p.get(role));
}

fn drawRect(b: *s.Builder, id: []const u8, r: s.Rect, style: s.Style, clip: ?s.Rect) !void {
    try b.poly(id, &.{
        .{ .x = r.x, .y = r.y },
        .{ .x = r.x + r.w, .y = r.y },
        .{ .x = r.x + r.w, .y = r.y + r.h },
        .{ .x = r.x, .y = r.y + r.h },
    }, true, style, clip);
}

fn wrapText(fs: *const fonts.Fonts, b: *s.Builder, p: color.Policy, t: []const u8, x: f64, y: *f64, width: f64, size: f64, role: color.Role) !void {
    const a = b.allocator();
    var words = std.mem.tokenizeScalar(u8, t, ' ');
    var line: std.ArrayList(u8) = .empty;
    while (words.next()) |word| {
        const proposed = if (line.items.len > 0) try std.fmt.allocPrint(a, "{s} {s}", .{ line.items, word }) else word;
        const tm = try fs.measure(1, proposed, size);
        if (tm.advance > width and line.items.len > 0) {
            _ = try drawText(fs, b, p, "note", line.items, x, y.*, 1, size, role);
            y.* += size * 1.42;
            line.clearRetainingCapacity();
        }
        if (line.items.len > 0) try line.append(a, ' ');
        try line.appendSlice(a, word);
    }
    if (line.items.len > 0) {
        _ = try drawText(fs, b, p, "note", line.items, x, y.*, 1, size, role);
        y.* += size * 1.42;
    }
}

fn drawAxes(fs: *const fonts.Fonts, b: *s.Builder, p: color.Policy, rect: s.Rect, xsc: scales.ContinuousScale, ysc: scales.ContinuousScale, xl: []const u8, yl: []const u8, tick_sz: f64, show_x_lbls: bool) !void {
    const a = b.allocator();
    try b.line("x axis", .{ .x = rect.x, .y = rect.y + rect.h }, .{ .x = rect.x + rect.w, .y = rect.y + rect.h }, .{ .stroke = p.get(.muted), .width = 0.6 }, null);
    try b.line("y axis", .{ .x = rect.x, .y = rect.y }, .{ .x = rect.x, .y = rect.y + rect.h }, .{ .stroke = p.get(.muted), .width = 0.6 }, null);
    const xts = try xsc.ticks(a, 5);
    for (xts) |tv| {
        const px = xsc.map(tv) orelse continue;
        if (px < rect.x - 0.5 or px > rect.x + rect.w + 0.5) continue;
        try b.line("x grid", .{ .x = px, .y = rect.y }, .{ .x = px, .y = rect.y + rect.h }, .{ .stroke = p.get(.grid), .width = 0.3 }, rect);
        try b.line("x tick", .{ .x = px, .y = rect.y + rect.h }, .{ .x = px, .y = rect.y + rect.h + 2.5 }, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
        if (show_x_lbls) {
            const tl = try fmtTick(a, tv);
            const tm = try fs.measure(2, tl, tick_sz);
            _ = try drawText(fs, b, p, "x tick label", tl, @max(1, @min(b.width - tm.advance - 1, px - tm.advance * 0.5)), rect.y + rect.h + tick_sz + 3.0, 2, tick_sz, .muted);
        }
    }
    const yts = try ysc.ticks(a, 4);
    for (yts) |tv| {
        const py = ysc.map(tv) orelse continue;
        if (py < rect.y - 0.5 or py > rect.y + rect.h + 0.5) continue;
        try b.line("y grid", .{ .x = rect.x, .y = py }, .{ .x = rect.x + rect.w, .y = py }, .{ .stroke = p.get(.grid), .width = 0.3 }, rect);
        try b.line("y tick", .{ .x = rect.x - 2.5, .y = py }, .{ .x = rect.x, .y = py }, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
        const tl = try fmtTick(a, tv);
        const tm = try fs.measure(2, tl, tick_sz);
        _ = try drawText(fs, b, p, "y tick label", tl, @max(2, rect.x - 4.5 - tm.advance), py + tick_sz * 0.32, 2, tick_sz, .muted);
    }
    if (show_x_lbls and xl.len > 0) {
        const em = try fs.measure(1, xl, tick_sz + 0.6);
        _ = try drawText(fs, b, p, "x label", xl, rect.x + (rect.w - em.advance) * 0.5, rect.y + rect.h + tick_sz * 2.5 + 4.5, 1, tick_sz + 0.6, .ink);
    }
    if (yl.len > 0) _ = try drawText(fs, b, p, "y label", yl, rect.x, rect.y - 4.5, 1, tick_sz + 0.5, .ink);
}

fn drawSeries(b: *s.Builder, ser: tsci.SeriesSummary, xsc: scales.ContinuousScale, ysc: scales.ContinuousScale, rect: s.Rect, rgba: s.Rgba, env_rgba: s.Rgba, width: f64, dash: []const f64) !void {
    const z = b.allocator();
    if (ser.decimated and ser.buckets.len > 0) {
        // Peak-preserving min–max envelope band (guarantees every needle spike stays visible!)
        var top: std.ArrayList(s.Point) = .empty;
        var bot: std.ArrayList(s.Point) = .empty;
        var mid: std.ArrayList(s.Point) = .empty;
        for (ser.buckets) |bk| {
            const x = xsc.map(@as(f64, @floatFromInt(bk.x_min)) * 0.5 + @as(f64, @floatFromInt(bk.x_max)) * 0.5) orelse continue;
            const y_lo = ysc.map(bk.y_min) orelse continue;
            const y_hi = ysc.map(bk.y_max) orelse continue;
            const y_last = ysc.map(bk.y_last) orelse continue;
            try top.append(z, .{ .x = x, .y = y_hi });
            try bot.append(z, .{ .x = x, .y = y_lo });
            try mid.append(z, .{ .x = x, .y = y_last });
            try b.line("env spike", .{ .x = x, .y = y_lo }, .{ .x = x, .y = y_hi }, .{ .stroke = env_rgba, .width = 0.7 }, rect);
        }
        if (mid.items.len >= 2) try b.poly("series line", mid.items, false, .{ .stroke = rgba, .width = width, .dash = dash }, rect);
    } else {
        // Exact un-decimated polyline, breaking cleanly at NaN/Inf/non-positive gaps
        var seg: std.ArrayList(s.Point) = .empty;
        for (ser.samples) |sm| {
            const v = sm.value orelse {
                if (seg.items.len >= 2) try b.poly("series line", seg.items, false, .{ .stroke = rgba, .width = width, .dash = dash }, rect);
                seg.clearRetainingCapacity();
                continue;
            };
            const px = xsc.map(@as(f64, @floatFromInt(sm.step))) orelse continue;
            const py = ysc.map(v) orelse {
                if (seg.items.len >= 2) try b.poly("series line", seg.items, false, .{ .stroke = rgba, .width = width, .dash = dash }, rect);
                seg.clearRetainingCapacity();
                continue;
            };
            try seg.append(z, .{ .x = px, .y = py });
        }
        if (seg.items.len >= 2) try b.poly("series line", seg.items, false, .{ .stroke = rgba, .width = width, .dash = dash }, rect);
        // Always draw explicit point markers for small/sparse/unsorted/duplicate traces
        // so single-step extremes (e.g. step 1 max=2.300) remain clearly visible.
        if (ser.samples.len <= 20) {
            for (ser.samples) |sm| {
                const v = sm.value orelse continue;
                const px = xsc.map(@as(f64, @floatFromInt(sm.step))) orelse continue;
                const py = ysc.map(v) orelse continue;
                try drawRect(b, "sample marker", .{ .x = px - 1.8, .y = py - 1.8, .w = 3.6, .h = 3.6 }, .{ .fill = rgba }, rect);
            }
        }
    }
}

fn seriesDomain(ser: tsci.SeriesSummary, scale: cmap.ScaleKind) struct { lo: f64, hi: f64 } {
    var lo: f64 = std.math.inf(f64);
    var hi: f64 = -std.math.inf(f64);
    for (ser.samples) |sm| {
        const v = sm.value orelse continue;
        if (scale == .log10 and v <= 0) continue;
        lo = @min(lo, v);
        hi = @max(hi, v);
    }
    if (!std.math.isFinite(lo) or !std.math.isFinite(hi)) return .{ .lo = if (scale == .log10) 0.1 else 0, .hi = 1 };
    if (scale == .log10) return .{ .lo = lo * 0.6, .hi = hi * 1.5 };
    const nd = scales.niceLinearDomain(lo, hi, 0.08);
    return .{ .lo = nd.lo, .hi = nd.hi };
}

pub fn resolveTrainingCurve(a: std.mem.Allocator, fs: *const fonts.Fonts, tr: tsci.TelemetryResult, o: Options) !Resolved {
    const screen = o.composition == .terminal or o.composition == .narrow;
    const narrow = o.composition == .narrow or (!screen and o.width_mm <= 90);
    const w: f64 = if (screen) (if (narrow) 420.0 else 750.0) else o.width_mm * 72.0 / 25.4;
    const margin: f64 = if (screen) 20 else if (narrow) 14 else 18;
    const head_sz: f64 = if (screen) 16 else if (narrow) 12.0 else 15.5;
    const body_sz: f64 = if (screen) 8.8 else if (narrow) 6.6 else 7.6;
    const tick_sz: f64 = if (screen) 7.4 else if (narrow) 5.8 else 6.4;
    const p = o.policy;

    var b = try s.Builder.init(a, w, 1500, p.background(), .{});
    errdefer b.deinit();
    const z = b.allocator();

    var y: f64 = margin + head_sz;
    _ = try drawText(fs, &b, p, "heading", "Training & diagnostic trajectory", margin, y, 0, head_sz, .ink);
    y += body_sz * 1.45;
    _ = try drawText(fs, &b, p, "subtitle", try std.fmt.allocPrint(z, "{d} records · steps {d}..{d} · {d} run(s) · {s} scale", .{ tr.raw_records, tr.step_min, tr.step_max, tr.run_count, @tagName(o.y_scale) }), margin, y, 1, body_sz, .muted);
    y += 8;
    try b.line("header rule", .{ .x = margin, .y = y }, .{ .x = w - margin, .y = y }, .{ .stroke = p.get(.reference), .width = 0.55 }, null);
    y += 18;

    const left_pad: f64 = if (narrow) 34 else 42;
    const plot_w = w - 2 * margin - left_pad - 6;
    const raw_x_lo = @as(f64, @floatFromInt(tr.step_min));
    const raw_x_hi = @max(raw_x_lo + 1.0, @as(f64, @floatFromInt(tr.step_max)));
    const x_pad = if (tr.raw_records <= 24 or tr.duplicate_steps > 0 or tr.unsorted_steps > 0) @max(0.5, (raw_x_hi - raw_x_lo) * 0.06) else 0.0;
    const x_lo = raw_x_lo - x_pad;
    const x_hi = raw_x_hi + x_pad;

    var panels_list: std.ArrayList(PanelMeta) = .empty;
    const top_h: f64 = if (narrow) 98 else 120;
    const top_rect: s.Rect = .{ .x = margin + left_pad, .y = y, .w = plot_w, .h = top_h };
    const xsc_top: scales.ContinuousScale = .{ .domain_min = x_lo, .domain_max = x_hi, .range_min = top_rect.x, .range_max = top_rect.x + top_rect.w };

    if (tr.train_loss) |tl| {
        const yd = seriesDomain(tl, o.y_scale);
        const ysc: scales.ContinuousScale = .{ .kind = o.y_scale, .domain_min = yd.lo, .domain_max = yd.hi, .range_min = top_rect.y + top_rect.h, .range_max = top_rect.y };
        try drawAxes(fs, &b, p, top_rect, xsc_top, ysc, "step", if (tr.val_loss != null) "train_loss (solid) · val_loss (markers)" else "train_loss", tick_sz, tr.grad_norm == null and tr.lr == null);
        // Checkpoint vertical lines
        for (tr.events) |ev| {
            const ex = xsc_top.map(@as(f64, @floatFromInt(ev.step))) orelse continue;
            try b.line("event line", .{ .x = ex, .y = top_rect.y }, .{ .x = ex, .y = top_rect.y + top_rect.h }, .{ .stroke = p.get(.reference), .width = 0.5, .dash = &.{ 2, 2 } }, top_rect);
        }
        const env_col: color.Rgba = if (p.treatment == .mono) .{ .r = 0.65, .g = 0.65, .b = 0.65, .a = 0.7 } else .{ .r = 0.35, .g = 0.62, .b = 0.75, .a = 0.55 };
        try drawSeries(&b, tl, xsc_top, ysc, top_rect, p.get(.image), env_col, 0.9, &.{});
        try panels_list.append(z, .{
            .id = "train_loss",
            .role = .train_loss,
            .rect = top_rect,
            .clip = top_rect,
            .x_scale = .linear,
            .y_scale = o.y_scale,
            .x_domain = .{ x_lo, x_hi },
            .y_domain = .{ yd.lo, yd.hi },
            .aggregated = tl.decimated,
        });
        if (tr.val_loss) |vl| {
            try drawSeries(&b, vl, xsc_top, ysc, top_rect, p.get(.eigen), env_col, 0.8, &.{ 3, 2 });
            for (vl.samples) |sm| {
                const v = sm.value orelse continue;
                const px = xsc_top.map(@as(f64, @floatFromInt(sm.step))) orelse continue;
                const py = ysc.map(v) orelse continue;
                try drawRect(&b, "val marker", .{ .x = px - 1.6, .y = py - 1.6, .w = 3.2, .h = 3.2 }, .{ .fill = p.get(.eigen) }, top_rect);
            }
            try panels_list.append(z, .{
                .id = "val_loss",
                .role = .val_loss,
                .rect = top_rect,
                .clip = top_rect,
                .x_scale = .linear,
                .y_scale = o.y_scale,
                .x_domain = .{ x_lo, x_hi },
                .y_domain = .{ yd.lo, yd.hi },
                .aggregated = vl.decimated,
            });
        }
        if (tl.first_nonfinite_step) |nf_step| {
            if (xsc_top.map(@as(f64, @floatFromInt(nf_step)))) |nx| {
                try b.line("divergence mark", .{ .x = nx, .y = top_rect.y }, .{ .x = nx, .y = top_rect.y + top_rect.h }, .{ .stroke = p.get(.eigen), .width = 1.1 }, top_rect);
            }
        }
    } else {
        try drawRect(&b, "empty frame", top_rect, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
    }

    y = top_rect.y + top_rect.h + (if (tr.grad_norm != null or tr.lr != null) @as(f64, 24) else 38);

    // Synchronised lower diagnostic panel (grad_norm or lr)
    if (tr.grad_norm orelse tr.lr) |aux| {
        const aux_h: f64 = if (narrow) 64 else 72;
        const aux_rect: s.Rect = .{ .x = margin + left_pad, .y = y, .w = plot_w, .h = aux_h };
        const xsc_a: scales.ContinuousScale = .{ .domain_min = x_lo, .domain_max = x_hi, .range_min = aux_rect.x, .range_max = aux_rect.x + aux_rect.w };
        const aux_scale: cmap.ScaleKind = if (aux.non_positive_count == 0 and aux.valid_count > 0) .log10 else .linear;
        const yd = seriesDomain(aux, aux_scale);
        const ysc_a: scales.ContinuousScale = .{ .kind = aux_scale, .domain_min = yd.lo, .domain_max = yd.hi, .range_min = aux_rect.y + aux_rect.h, .range_max = aux_rect.y };
        try drawAxes(fs, &b, p, aux_rect, xsc_a, ysc_a, "step", if (aux_scale == .log10) try std.fmt.allocPrint(z, "{s} (log10)", .{aux.name}) else aux.name, tick_sz, true);
        const env_col: color.Rgba = if (p.treatment == .mono) .{ .r = 0.65, .g = 0.65, .b = 0.65, .a = 0.7 } else .{ .r = 0.75, .g = 0.55, .b = 0.35, .a = 0.55 };
        try drawSeries(&b, aux, xsc_a, ysc_a, aux_rect, p.get(.ink), env_col, 0.8, &.{});
        try panels_list.append(z, .{
            .id = aux.name,
            .role = .aux,
            .rect = aux_rect,
            .clip = aux_rect,
            .x_scale = .linear,
            .y_scale = aux_scale,
            .x_domain = .{ x_lo, x_hi },
            .y_domain = .{ yd.lo, yd.hi },
            .aggregated = aux.decimated,
        });
        y = aux_rect.y + aux_rect.h + 38;
    }

    try b.line("reg rule", .{ .x = margin, .y = y - 8 }, .{ .x = w - margin, .y = y - 8 }, .{ .stroke = p.get(.reference), .width = 0.45 }, null);
    if (tr.train_loss) |tl| {
        const min_s = if (tl.min_val) |mv| try fmtNum(z, mv) else "undefined";
        const max_s = if (tl.max_val) |mv| try fmtNum(z, mv) else "undefined";
        try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "train_loss: min = {s} (step {d}) · max = {s} · NaN/Inf = {d} · decimation: {s}.", .{ min_s, tl.best_step orelse 0, max_s, tl.nan_count, if (tl.decimated) "min-max envelope" else "none (exact)" }), margin, &y, w - 2 * margin, body_sz, .ink);
        if (tl.first_nonfinite_step) |ns| {
            try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "Divergence disclosed: first nonfinite sample at step {d}; polyline broken cleanly.", .{ns}), margin, &y, w - 2 * margin, body_sz - 0.3, .ink);
        }
    }
    if (tr.duplicate_steps > 0 or tr.unsorted_steps > 0) {
        try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "Data quality: {d} duplicate, {d} out-of-order step(s) disclosed.", .{ tr.duplicate_steps, tr.unsorted_steps }), margin, &y, w - 2 * margin, body_sz - 0.3, .muted);
    }
    if (o.ema_alpha) |alpha| {
        try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "EMA smoothing factor α = {s} (raw/enveloped trace retained underneath).", .{try fmtNum(z, alpha)}), margin, &y, w - 2 * margin, body_sz - 0.3, .muted);
    }
    b.height = y + margin;
    return .{ .builder = b, .figure = "training-curve", .panels = try panels_list.toOwnedSlice(z) };
}

pub fn resolveSweepAtlas(a: std.mem.Allocator, fs: *const fonts.Fonts, tr: tsci.TelemetryResult, o: Options) !Resolved {
    const screen = o.composition == .terminal or o.composition == .narrow;
    const narrow = o.composition == .narrow or (!screen and o.width_mm <= 90);
    const w: f64 = if (screen) (if (narrow) 420.0 else 750.0) else o.width_mm * 72.0 / 25.4;
    const margin: f64 = if (screen) 20 else if (narrow) 14 else 18;
    const head_sz: f64 = if (screen) 16 else if (narrow) 12.0 else 15.5;
    const body_sz: f64 = if (screen) 8.8 else if (narrow) 6.6 else 7.6;
    const tick_sz: f64 = if (screen) 7.4 else if (narrow) 5.8 else 6.4;
    const p = o.policy;

    var b = try s.Builder.init(a, w, 1500, p.background(), .{});
    errdefer b.deinit();
    const z = b.allocator();

    var y: f64 = margin + head_sz;
    _ = try drawText(fs, &b, p, "heading", "Multi-seed configuration sweep", margin, y, 0, head_sz, .ink);
    y += body_sz * 1.45;
    _ = try drawText(fs, &b, p, "subtitle", try std.fmt.allocPrint(z, "{d} groups · {d} total runs · median + IQR (Q1-Q3) + active seeds k(t)", .{ tr.groups.len, tr.run_count }), margin, y, 1, body_sz, .muted);
    y += 8;
    try b.line("header rule", .{ .x = margin, .y = y }, .{ .x = w - margin, .y = y }, .{ .stroke = p.get(.reference), .width = 0.55 }, null);
    y += 18;

    const left_pad: f64 = if (narrow) 34 else 42;
    const plot_w = w - 2 * margin - left_pad - 6;
    const top_rect: s.Rect = .{ .x = margin + left_pad, .y = y, .w = plot_w, .h = if (narrow) 115 else 140 };
    const x_lo = @as(f64, @floatFromInt(tr.step_min));
    const x_hi = @max(x_lo + 1.0, @as(f64, @floatFromInt(tr.step_max)));
    var y_lo: f64 = std.math.inf(f64);
    var y_hi: f64 = -std.math.inf(f64);
    var max_k: usize = 1;
    for (tr.groups) |g| {
        max_k = @max(max_k, g.total_seeds);
        for (g.points) |pt| {
            y_lo = @min(y_lo, pt.q1);
            y_hi = @max(y_hi, pt.q3);
        }
    }
    const yd = scales.niceLinearDomain(if (std.math.isFinite(y_lo)) y_lo else 0, if (std.math.isFinite(y_hi)) y_hi else 1, 0.1);
    const xsc: scales.ContinuousScale = .{ .domain_min = x_lo, .domain_max = x_hi, .range_min = top_rect.x, .range_max = top_rect.x + top_rect.w };
    const ysc: scales.ContinuousScale = .{ .domain_min = yd.lo, .domain_max = yd.hi, .range_min = top_rect.y + top_rect.h, .range_max = top_rect.y };
    try drawAxes(fs, &b, p, top_rect, xsc, ysc, "step", "train_loss (median & IQR)", tick_sz, false);

    // Synchronised active-seed count strip k(t)
    const k_rect: s.Rect = .{ .x = top_rect.x, .y = top_rect.y + top_rect.h + 18, .w = plot_w, .h = 38 };
    const xsc_k: scales.ContinuousScale = .{ .domain_min = x_lo, .domain_max = x_hi, .range_min = k_rect.x, .range_max = k_rect.x + k_rect.w };
    const ysc_k: scales.ContinuousScale = .{ .domain_min = 0, .domain_max = @as(f64, @floatFromInt(max_k)) + 0.5, .range_min = k_rect.y + k_rect.h, .range_max = k_rect.y };
    try drawAxes(fs, &b, p, k_rect, xsc_k, ysc_k, "step", "active seeds k(t)", tick_sz, true);

    const dashes = [_][]const f64{ &.{}, &.{ 4, 2 }, &.{ 1.5, 2 }, &.{ 5, 2, 1, 2 } };
    for (tr.groups, 0..) |g, gi| {
        if (g.points.len < 2) continue;
        const gc = cmap.categoricalColor(gi, p.treatment);
        var ribbon: std.ArrayList(s.Point) = .empty;
        var med_pts: std.ArrayList(s.Point) = .empty;
        var k_pts: std.ArrayList(s.Point) = .empty;
        for (g.points) |pt| {
            const px = xsc.map(@as(f64, @floatFromInt(pt.step))) orelse continue;
            const py_q3 = ysc.map(pt.q3) orelse continue;
            const py_med = ysc.map(pt.median) orelse continue;
            const py_k = ysc_k.map(@as(f64, @floatFromInt(pt.k_active))) orelse continue;
            try ribbon.append(z, .{ .x = px, .y = py_q3 });
            try med_pts.append(z, .{ .x = px, .y = py_med });
            try k_pts.append(z, .{ .x = px, .y = py_k });
        }
        var ri: usize = g.points.len;
        while (ri > 0) {
            ri -= 1;
            const pt = g.points[ri];
            const px = xsc.map(@as(f64, @floatFromInt(pt.step))) orelse continue;
            const py_q1 = ysc.map(pt.q1) orelse continue;
            try ribbon.append(z, .{ .x = px, .y = py_q1 });
        }
        var fill_c = gc;
        fill_c.a = 0.22;
        if (ribbon.items.len >= 4) try b.poly("iqr band", ribbon.items, true, .{ .fill = fill_c }, top_rect);
        if (med_pts.items.len >= 2) try b.poly("median curve", med_pts.items, false, .{ .stroke = gc, .width = 1.25, .dash = dashes[gi % dashes.len] }, top_rect);
        if (k_pts.items.len >= 2) try b.poly("active seeds", k_pts.items, false, .{ .stroke = gc, .width = 1.0, .dash = dashes[gi % dashes.len] }, k_rect);
    }

    // Unambiguous inline series key (colour swatch + solid/dashed line sample + group name)
    if (tr.groups.len > 0) {
        var max_lbl_w: f64 = 0;
        for (tr.groups) |g| {
            const lm = try fs.measure(1, g.group, tick_sz);
            max_lbl_w = @max(max_lbl_w, lm.advance);
        }
        const leg_w = 24.0 + max_lbl_w + 10.0;
        const row_h = tick_sz * 1.65;
        const leg_h = @as(f64, @floatFromInt(tr.groups.len)) * row_h + 7.0;
        const leg_r: s.Rect = .{ .x = top_rect.x + top_rect.w - leg_w - 6.0, .y = top_rect.y + 6.0, .w = leg_w, .h = leg_h };
        const leg_bg: color.Rgba = if (p.ground == .light) .{ .r = 1.0, .g = 1.0, .b = 1.0, .a = 0.88 } else .{ .r = 0.08, .g = 0.10, .b = 0.12, .a = 0.0 };
        try drawRect(&b, "legend box", leg_r, .{ .fill = leg_bg, .stroke = p.get(.grid), .width = 0.45 }, null);
        for (tr.groups, 0..) |g, gi| {
            const gc = cmap.categoricalColor(gi, p.treatment);
            const ly = leg_r.y + 4.0 + (@as(f64, @floatFromInt(gi)) + 0.5) * row_h;
            try b.line("legend swatch", .{ .x = leg_r.x + 5.0, .y = ly }, .{ .x = leg_r.x + 21.0, .y = ly }, .{ .stroke = gc, .width = 1.35, .dash = dashes[gi % dashes.len] }, null);
            _ = try drawText(fs, &b, p, "legend label", g.group, leg_r.x + 25.0, ly + tick_sz * 0.34, 1, tick_sz, .ink);
        }
    }

    y = k_rect.y + k_rect.h + 38;
    try b.line("reg rule", .{ .x = margin, .y = y - 8 }, .{ .x = w - margin, .y = y - 8 }, .{ .stroke = p.get(.reference), .width = 0.45 }, null);
    for (tr.groups) |g| {
        if (g.points.len == 0) continue;
        const last = g.points[g.points.len - 1];
        try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "{s}: {d} seeds · final median = {s} [IQR {s}..{s}] · final k = {d}.", .{ g.group, g.total_seeds, try fmtNum(z, last.median), try fmtNum(z, last.q1), try fmtNum(z, last.q3), last.k_active }), margin, &y, w - 2 * margin, body_sz, .ink);
    }
    b.height = y + margin;
    const sweep_panels = try z.alloc(PanelMeta, 2);
    sweep_panels[0] = .{
        .id = "sweep_median_iqr",
        .role = .aggregate_only,
        .rect = top_rect,
        .clip = top_rect,
        .x_scale = .linear,
        .y_scale = .linear,
        .x_domain = .{ x_lo, x_hi },
        .y_domain = .{ yd.lo, yd.hi },
        .aggregated = true,
    };
    sweep_panels[1] = .{
        .id = "active_seeds_k",
        .role = .aggregate_only,
        .rect = k_rect,
        .clip = k_rect,
        .x_scale = .linear,
        .y_scale = .linear,
        .x_domain = .{ x_lo, x_hi },
        .y_domain = .{ 0.0, @as(f64, @floatFromInt(max_k)) + 0.5 },
        .aggregated = true,
    };
    return .{ .builder = b, .figure = "sweep-atlas", .panels = sweep_panels };
}

pub fn resolveSolverTrace(a: std.mem.Allocator, fs: *const fonts.Fonts, tr: tsci.TelemetryResult, o: Options) !Resolved {
    const rn = tr.residual_norm orelse return error.ColumnNotFound;
    const screen = o.composition == .terminal or o.composition == .narrow;
    const narrow = o.composition == .narrow or (!screen and o.width_mm <= 90);
    const w: f64 = if (screen) (if (narrow) 420.0 else 750.0) else o.width_mm * 72.0 / 25.4;
    const margin: f64 = if (screen) 20 else if (narrow) 14 else 18;
    const head_sz: f64 = if (screen) 16 else if (narrow) 12.0 else 15.5;
    const body_sz: f64 = if (screen) 8.8 else if (narrow) 6.6 else 7.6;
    const tick_sz: f64 = if (screen) 7.4 else if (narrow) 5.8 else 6.4;
    const p = o.policy;

    var b = try s.Builder.init(a, w, 1500, p.background(), .{});
    errdefer b.deinit();
    const z = b.allocator();

    var y: f64 = margin + head_sz;
    _ = try drawText(fs, &b, p, "heading", "Iterative solver convergence", margin, y, 0, head_sz, .ink);
    y += body_sz * 1.45;
    _ = try drawText(fs, &b, p, "subtitle", try std.fmt.allocPrint(z, "{d} iterations · log10 residual norm · {d} event marker(s)", .{ tr.raw_records, tr.events.len }), margin, y, 1, body_sz, .muted);
    y += 8;
    try b.line("header rule", .{ .x = margin, .y = y }, .{ .x = w - margin, .y = y }, .{ .stroke = p.get(.reference), .width = 0.55 }, null);
    y += 18;

    const left_pad: f64 = if (narrow) 36 else 44;
    const plot_w = w - 2 * margin - left_pad - 6;
    const rect: s.Rect = .{ .x = margin + left_pad, .y = y, .w = plot_w, .h = if (narrow) 120 else 160 };
    const x_lo = @as(f64, @floatFromInt(tr.step_min));
    const x_hi = @max(x_lo + 1.0, @as(f64, @floatFromInt(tr.step_max)));
    const xsc: scales.ContinuousScale = .{ .domain_min = x_lo, .domain_max = x_hi, .range_min = rect.x, .range_max = rect.x + rect.w };

    var panels_list: std.ArrayList(PanelMeta) = .empty;
    const positive_count = rn.valid_count -| rn.non_positive_count;
    if (positive_count > 0) {
        const yd = seriesDomain(rn, .log10);
        const ysc: scales.ContinuousScale = .{ .kind = .log10, .domain_min = yd.lo, .domain_max = yd.hi, .range_min = rect.y + rect.h, .range_max = rect.y };
        try drawAxes(fs, &b, p, rect, xsc, ysc, "iteration k", "", tick_sz, true);
        // L08 carryover #2: render ‖rₖ‖₂ via OpenType MATH (STIXTwoMath-Regular.ttf)
        const r_atom = math.Expr{ .atom = .{ .text = "r", .style = .italic } };
        const k_atom = math.Expr{ .atom = .{ .text = "k", .style = .italic } };
        const r_k = math.Expr{ .sub_sup = .{ .base = &r_atom, .sub = &k_atom } };
        const norm_delim = math.Expr{ .delim = .{ .left = "‖", .right = "‖", .body = &r_k } };
        const two_atom = math.Expr{ .atom = .{ .text = "2", .style = .number } };
        const norm_expr = math.Expr{ .sub_sup = .{ .base = &norm_delim, .sub = &two_atom } };
        const mbox = try fs.drawMath(&b, "math y label", norm_expr, tick_sz + 1.8, .{ .x = rect.x, .y = rect.y - 5.5 }, p.get(.ink));
        _ = try drawText(fs, &b, p, "y label", "(log10)", rect.x + mbox.width + 4.0, rect.y - 5.5, 1, tick_sz + 0.5, .ink);
        for (tr.events) |ev| {
            const ex = xsc.map(@as(f64, @floatFromInt(ev.step))) orelse continue;
            try b.line("restart line", .{ .x = ex, .y = rect.y }, .{ .x = ex, .y = rect.y + rect.h }, .{ .stroke = p.get(.eigen), .width = 0.85, .dash = &.{ 3, 2 } }, rect);
            _ = try drawText(fs, &b, p, "restart lbl", ev.label, @min(rect.x + rect.w - 30, ex + 3), rect.y + 11, 1, tick_sz, .ink);
        }
        try drawSeries(&b, rn, xsc, ysc, rect, p.get(.image), p.get(.reference), 1.15, &.{});
        try panels_list.append(z, .{
            .id = "residual_norm",
            .role = .residual_norm,
            .rect = rect,
            .clip = rect,
            .x_scale = .linear,
            .y_scale = .log10,
            .x_domain = .{ x_lo, x_hi },
            .y_domain = .{ yd.lo, yd.hi },
            .aggregated = rn.decimated,
        });
    } else {
        try drawRect(&b, "empty frame", rect, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
        var ny = rect.y + rect.h * 0.5;
        try wrapText(fs, &b, p, "No valid positive residual_norm samples to plot (all missing, NaN, or non-positive).", rect.x + 8.0, &ny, @max(40.0, rect.w - 16.0), body_sz, .ink);
    }

    y = rect.y + rect.h + 40;
    try b.line("reg rule", .{ .x = margin, .y = y - 8 }, .{ .x = w - margin, .y = y - 8 }, .{ .stroke = p.get(.reference), .width = 0.45 }, null);
    try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "Final residual = {s} (iter {d}) · min = {s} · max = {s}.", .{ if (rn.latest_val) |lv| try fmtNum(z, lv) else "undefined", rn.latest_step orelse 0, if (rn.min_val) |mv| try fmtNum(z, mv) else "undefined", if (rn.max_val) |mv| try fmtNum(z, mv) else "undefined" }), margin, &y, w - 2 * margin, body_sz, .ink);
    b.height = y + margin;
    return .{ .builder = b, .figure = "solver-trace", .panels = try panels_list.toOwnedSlice(z) };
}
