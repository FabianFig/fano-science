//! L05 Statistical Graphics & Integrated Data Atlas Layout Engine.
//! Composes four cohesive figure families onto a single resolved RGBA scene.Value:
//!   1. distribution — histogram + ECDF + quantile/IQR strip + rug + decimal summary register
//!   2. scatter      — categorical markers + marginal rugs + optional OLS line + residual/corr register
//!   3. atlas        — diverging correlation matrix (with missing/zero-var hatching) + missingness spark-register
//!   4. colormap-specimen — sequential, diverging, cyclic, categorical + special swatches + linear/log10/symlog scales
//!
//! Zero statistical recomputation: consumes pre-computed DatasetAnalysis / PairStats.
//! Exporters (PDF/SVG/PNG) see only the resolved scene.Value.
const std = @import("std");
const s = @import("scene.zig");
const fonts = @import("fonts.zig");
const color = @import("color.zig");
const cmap = @import("colormap.zig");
const scales = @import("scales.zig");
const stats_sci = @import("stats_science.zig");
const numeric = @import("../numeric_format.zig");

pub const Composition = enum { publication, engraving, terminal, narrow };
pub const FigureKind = enum { distribution, scatter, atlas };

pub const Options = struct {
    composition: Composition = .publication,
    width_mm: f64 = 180,
    pixels: usize = 1000,
    policy: color.Policy = .{ .treatment = .color, .ground = .light },
    scale: cmap.ScaleKind = .linear,
    linthresh: f64 = 1.0,
    col_x: ?[]const u8 = null,
    col_y: ?[]const u8 = null,
    group_col: ?[]const u8 = null,
    title: ?[]const u8 = null,
    max_points: ?usize = null,
    ols: bool = true,
};

pub const PanelRecord = struct {
    id: []const u8,
    rect: s.Rect,
    x_scale: ?scales.ScaleKind = null,
    y_scale: ?scales.ScaleKind = null,
    x_domain: ?[2]f64 = null,
    y_domain: ?[2]f64 = null,
};

pub const ScatterSamplingMeta = struct {
    total_rows: usize,
    valid_paired: usize,
    scale_eligible: usize,
    rendered_points: usize,
    max_points: ?usize,
    sampling_method: []const u8,
    group_counts_before: []const usize = &.{},
    group_counts_after: []const usize = &.{},
};

pub const Resolved = struct {
    builder: s.Builder,
    panels: []const PanelRecord,
    composition: Composition,
    figure: []const u8,
    scatter_meta: ?ScatterSamplingMeta = null,
    pub fn deinit(r: *Resolved) void {
        r.builder.deinit();
        r.* = undefined;
    }
};

fn axisLabelWithUnit(a: std.mem.Allocator, name: []const u8, unit: []const u8) ![]const u8 {
    if (unit.len > 0 and !std.mem.eql(u8, unit, "unknown")) {
        return std.fmt.allocPrint(a, "{s} ({s})", .{ name, unit });
    }
    return name;
}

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

fn fmtNum(a: std.mem.Allocator, val: f64, compact: bool) ![]const u8 {
    if (!std.math.isFinite(val)) return "undefined";
    const clean = if (val == 0) @as(f64, 0) else val;
    const raw = if (compact) blk: {
        const av = @abs(clean);
        if (av != 0 and (av < 1e-3 or av >= 1e5)) {
            break :blk try std.fmt.allocPrint(a, "{e:.2}", .{clean});
        } else if (av < 1.0 and av != 0) {
            break :blk try std.fmt.allocPrint(a, "{d:.3}", .{clean});
        } else if (av < 100.0) {
            break :blk try std.fmt.allocPrint(a, "{d:.2}", .{clean});
        } else {
            break :blk try std.fmt.allocPrint(a, "{d:.1}", .{clean});
        }
    } else try numeric.scalar(a, clean);
    return displayMinus(a, raw);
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

fn drawText(fs: *const fonts.Fonts, b: *s.Builder, p: color.Policy, id: []const u8, t: []const u8, x: f64, y: f64, font: usize, size: f64, role: color.Role) !s.Rect {
    return fs.drawText(b, id, t, font, size, .{ .x = x, .y = y }, p.get(role));
}

fn drawTextColor(fs: *const fonts.Fonts, b: *s.Builder, id: []const u8, t: []const u8, x: f64, y: f64, font: usize, size: f64, rgba: s.Rgba) !s.Rect {
    return fs.drawText(b, id, t, font, size, .{ .x = x, .y = y }, rgba);
}

fn drawRect(b: *s.Builder, id: []const u8, r: s.Rect, style: s.Style, clip: ?s.Rect) !void {
    try b.poly(id, &.{
        .{ .x = r.x, .y = r.y },
        .{ .x = r.x + r.w, .y = r.y },
        .{ .x = r.x + r.w, .y = r.y + r.h },
        .{ .x = r.x, .y = r.y + r.h },
    }, true, style, clip);
}

fn drawHatch(b: *s.Builder, id: []const u8, r: s.Rect, step: f64, rgba: s.Rgba, width: f64) !void {
    var d: f64 = -r.h;
    while (d < r.w) : (d += step) {
        try b.line(id, .{ .x = r.x + d, .y = r.y }, .{ .x = r.x + d + r.h, .y = r.y + r.h }, .{ .stroke = rgba, .width = width }, r);
    }
}

fn drawHatchBack(b: *s.Builder, id: []const u8, r: s.Rect, step: f64, rgba: s.Rgba, width: f64) !void {
    var d: f64 = 0;
    while (d < r.w + r.h) : (d += step) {
        try b.line(id, .{ .x = r.x + d, .y = r.y }, .{ .x = r.x + d - r.h, .y = r.y + r.h }, .{ .stroke = rgba, .width = width }, r);
    }
}

/// Draw distinct marker shapes for categorical & monochrome-safe encoding.
pub fn drawMarker(b: *s.Builder, id: []const u8, center: s.Point, shape: usize, radius: f64, rgba: s.Rgba, clip: ?s.Rect) !void {
    const r = radius;
    switch (shape % 6) {
        0 => { // filled circle
            var pts: [13]s.Point = undefined;
            for (&pts, 0..) |*q, i| {
                const ang = 2.0 * std.math.pi * @as(f64, @floatFromInt(i)) / 12.0;
                q.* = .{ .x = center.x + r * @cos(ang), .y = center.y + r * @sin(ang) };
            }
            try b.poly(id, &pts, true, .{ .fill = rgba }, clip);
        },
        1 => { // open square
            try b.poly(id, &.{
                .{ .x = center.x - r, .y = center.y - r },
                .{ .x = center.x + r, .y = center.y - r },
                .{ .x = center.x + r, .y = center.y + r },
                .{ .x = center.x - r, .y = center.y + r },
            }, true, .{ .stroke = rgba, .width = 0.85 }, clip);
        },
        2 => { // diamond
            try b.poly(id, &.{
                .{ .x = center.x, .y = center.y - r * 1.15 },
                .{ .x = center.x + r * 1.15, .y = center.y },
                .{ .x = center.x, .y = center.y + r * 1.15 },
                .{ .x = center.x - r * 1.15, .y = center.y },
            }, true, .{ .fill = rgba }, clip);
        },
        3 => { // triangle up
            try b.poly(id, &.{
                .{ .x = center.x, .y = center.y - r * 1.15 },
                .{ .x = center.x + r * 1.05, .y = center.y + r * 0.9 },
                .{ .x = center.x - r * 1.05, .y = center.y + r * 0.9 },
            }, true, .{ .stroke = rgba, .width = 0.85 }, clip);
        },
        4 => { // cross x
            try b.line(id, .{ .x = center.x - r, .y = center.y - r }, .{ .x = center.x + r, .y = center.y + r }, .{ .stroke = rgba, .width = 0.9 }, clip);
            try b.line(id, .{ .x = center.x + r, .y = center.y - r }, .{ .x = center.x - r, .y = center.y + r }, .{ .stroke = rgba, .width = 0.9 }, clip);
        },
        else => { // plus +
            try b.line(id, .{ .x = center.x - r, .y = center.y }, .{ .x = center.x + r, .y = center.y }, .{ .stroke = rgba, .width = 0.9 }, clip);
            try b.line(id, .{ .x = center.x, .y = center.y - r }, .{ .x = center.x, .y = center.y + r }, .{ .stroke = rgba, .width = 0.9 }, clip);
        },
    }
}

fn drawScatterMarker(b: *s.Builder, id: []const u8, center: s.Point, group: ?usize, radius: f64, rgba: s.Rgba, clip: ?s.Rect) !void {
    if (group) |index| return drawMarker(b, id, center, index, radius, rgba, clip);
    // An open downward triangle is reserved for missing or unlisted groups.
    try b.poly(id, &.{
        .{ .x = center.x, .y = center.y + radius * 1.15 },
        .{ .x = center.x + radius * 1.05, .y = center.y - radius * 0.9 },
        .{ .x = center.x - radius * 1.05, .y = center.y - radius * 0.9 },
    }, true, .{ .stroke = rgba, .width = 0.85 }, clip);
}

fn drawAlignedStatRow(fs: *const fonts.Fonts, b: *s.Builder, p: color.Policy, label: []const u8, val_str: []const u8, x: f64, dec_x: f64, y: f64, size: f64) !void {
    const z = b.allocator();
    const disp = try displayMinus(z, val_str);
    _ = try drawText(fs, b, p, "stat label", label, x, y, 1, size, .muted);
    const dot_idx = std.mem.indexOfScalar(u8, disp, '.');
    const is_num = blk: {
        if (disp.len == 0) break :blk false;
        var idx: usize = 0;
        if (std.mem.startsWith(u8, disp, "−")) idx = 3;
        break :blk idx < disp.len and disp[idx] >= '0' and disp[idx] <= '9';
    };
    if (!is_num) {
        _ = try drawText(fs, b, p, "stat status", disp, dec_x - 16, y, 1, size - 0.3, .ink);
        return;
    }
    const int_part = if (dot_idx) |di| disp[0..di] else disp;
    const frac_part = if (dot_idx) |di| disp[di..] else "";
    const im = try fs.measure(2, int_part, size);
    _ = try drawText(fs, b, p, "stat int", int_part, dec_x - im.advance, y, 2, size, .ink);
    if (frac_part.len > 0) _ = try drawText(fs, b, p, "stat frac", frac_part, dec_x, y, 2, size, .ink);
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

fn drawColorBar(fs: *const fonts.Fonts, b: *s.Builder, p: color.Policy, cm: cmap.ColorMap, rect: s.Rect, horizontal: bool, label: []const u8, size: f64) !void {
    const a = b.allocator();
    const n_steps: usize = 64;
    if (horizontal) {
        const sw = rect.w / @as(f64, @floatFromInt(n_steps));
        for (0..n_steps) |i| {
            const t = (@as(f64, @floatFromInt(i)) + 0.5) / @as(f64, @floatFromInt(n_steps));
            const rgba = cmap.sampleNormalized(cm.family, t, cm.treatment);
            const sx = rect.x + @as(f64, @floatFromInt(i)) * sw;
            const ov = if (i + 1 < n_steps) @as(f64, 0.5) else 0.0;
            try drawRect(b, "colorbar step", .{ .x = sx, .y = rect.y, .w = @min(sw + ov, rect.x + rect.w - sx), .h = rect.h }, .{ .fill = rgba }, rect);
        }
        try drawRect(b, "colorbar frame", rect, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
        const sc: scales.ContinuousScale = .{ .kind = cm.scale, .domain_min = cm.domain_min, .domain_max = cm.domain_max, .range_min = rect.x, .range_max = rect.x + rect.w, .linthresh = cm.linthresh };
        const ts = try sc.ticks(a, 5);
        for (ts) |tv| {
            const px = sc.map(tv) orelse continue;
            try b.line("colorbar tick", .{ .x = px, .y = rect.y + rect.h }, .{ .x = px, .y = rect.y + rect.h + 3 }, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
            const tl = try fmtTick(a, tv);
            const tm = try fs.measure(2, tl, size);
            _ = try drawText(fs, b, p, "colorbar tick label", tl, px - tm.advance * 0.5, rect.y + rect.h + size + 3, 2, size, .muted);
        }
        _ = try drawText(fs, b, p, "colorbar title", label, rect.x, rect.y - 4, 1, size, .ink);
    } else {
        const sh = rect.h / @as(f64, @floatFromInt(n_steps));
        for (0..n_steps) |i| {
            const t = 1.0 - (@as(f64, @floatFromInt(i)) + 0.5) / @as(f64, @floatFromInt(n_steps));
            const rgba = cmap.sampleNormalized(cm.family, t, cm.treatment);
            const sy = rect.y + @as(f64, @floatFromInt(i)) * sh;
            const ov = if (i + 1 < n_steps) @as(f64, 0.5) else 0.0;
            try drawRect(b, "colorbar step", .{ .x = rect.x, .y = sy, .w = rect.w, .h = @min(sh + ov, rect.y + rect.h - sy) }, .{ .fill = rgba }, rect);
        }
        try drawRect(b, "colorbar frame", rect, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
        const sc: scales.ContinuousScale = .{ .kind = cm.scale, .domain_min = cm.domain_min, .domain_max = cm.domain_max, .range_min = rect.y + rect.h, .range_max = rect.y, .linthresh = cm.linthresh };
        const ts = try sc.ticks(a, 5);
        for (ts) |tv| {
            const py = sc.map(tv) orelse continue;
            try b.line("colorbar tick", .{ .x = rect.x + rect.w, .y = py }, .{ .x = rect.x + rect.w + 3, .y = py }, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
            const tl = try fmtTick(a, tv);
            _ = try drawText(fs, b, p, "colorbar tick label", tl, rect.x + rect.w + 5, py + size * 0.33, 2, size, .muted);
        }
        _ = try drawText(fs, b, p, "colorbar title", label, rect.x, rect.y - 5, 1, size, .ink);
    }
}

fn drawAxes(fs: *const fonts.Fonts, b: *s.Builder, p: color.Policy, rect: s.Rect, xsc: scales.ContinuousScale, ysc: scales.ContinuousScale, xlabel: []const u8, ylabel: []const u8, tick_sz: f64, max_x_ticks: usize, max_y_ticks: usize) !void {
    const a = b.allocator();
    // Subtle light frame & baselines
    try b.line("x axis", .{ .x = rect.x, .y = rect.y + rect.h }, .{ .x = rect.x + rect.w, .y = rect.y + rect.h }, .{ .stroke = p.get(.muted), .width = 0.6 }, null);
    try b.line("y axis", .{ .x = rect.x, .y = rect.y }, .{ .x = rect.x, .y = rect.y + rect.h }, .{ .stroke = p.get(.muted), .width = 0.6 }, null);
    const xts = try xsc.ticks(a, max_x_ticks);
    for (xts) |tv| {
        const px = xsc.map(tv) orelse continue;
        if (px < rect.x - 0.5 or px > rect.x + rect.w + 0.5) continue;
        try b.line("x grid", .{ .x = px, .y = rect.y }, .{ .x = px, .y = rect.y + rect.h }, .{ .stroke = p.get(.grid), .width = if (tv == 0) 0.55 else 0.3 }, rect);
        try b.line("x tick", .{ .x = px, .y = rect.y + rect.h }, .{ .x = px, .y = rect.y + rect.h + 3 }, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
        const tl = try fmtTick(a, tv);
        const tm = try fs.measure(2, tl, tick_sz);
        _ = try drawText(fs, b, p, "x tick label", tl, @max(0, @min(b.width - tm.advance - 1, px - tm.advance * 0.5)), rect.y + rect.h + tick_sz + 3.5, 2, tick_sz, .muted);
    }
    const yts = try ysc.ticks(a, max_y_ticks);
    for (yts) |tv| {
        const py = ysc.map(tv) orelse continue;
        if (py < rect.y - 0.5 or py > rect.y + rect.h + 0.5) continue;
        try b.line("y grid", .{ .x = rect.x, .y = py }, .{ .x = rect.x + rect.w, .y = py }, .{ .stroke = p.get(.grid), .width = if (tv == 0) 0.55 else 0.3 }, rect);
        try b.line("y tick", .{ .x = rect.x - 3, .y = py }, .{ .x = rect.x, .y = py }, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
        const tl = try fmtTick(a, tv);
        const tm = try fs.measure(2, tl, tick_sz);
        _ = try drawText(fs, b, p, "y tick label", tl, @max(2, rect.x - 5 - tm.advance), py + tick_sz * 0.32, 2, tick_sz, .muted);
    }
    if (xlabel.len > 0) {
        const em = try fs.measure(1, xlabel, tick_sz + 0.6);
        _ = try drawText(fs, b, p, "x label", xlabel, rect.x + (rect.w - em.advance) * 0.5, rect.y + rect.h + tick_sz * 2.5 + 5, 1, tick_sz + 0.6, .ink);
    }
    if (ylabel.len > 0) {
        _ = try drawText(fs, b, p, "y label", ylabel, rect.x, rect.y - 5, 1, tick_sz + 0.6, .ink);
    }
}

pub fn resolveDistribution(a: std.mem.Allocator, fs: *const fonts.Fonts, data: stats_sci.DatasetAnalysis, o: Options) !Resolved {
    const screen = o.composition == .terminal or o.composition == .narrow;
    const narrow = o.composition == .narrow or (!screen and o.width_mm <= 90);
    const engraving = o.composition == .engraving;
    const w: f64 = if (screen) (if (narrow) 420.0 else 750.0) else o.width_mm * 72.0 / 25.4;
    const margin: f64 = if (screen) 20 else if (narrow) 14 else 18;
    const head_sz: f64 = if (screen) 16 else if (narrow) 12.5 else 15.5;
    const body_sz: f64 = if (screen) 9.5 else if (narrow) 7.0 else 8.0;
    const tick_sz: f64 = if (screen) 8.0 else if (narrow) 6.0 else 6.8;

    var out: Resolved = .{ .builder = try s.Builder.init(a, w, 1500, o.policy.background(), .{}), .panels = &.{}, .composition = o.composition, .figure = "distribution" };
    errdefer out.deinit();
    const b = &out.builder;
    const z = b.allocator();
    const p = o.policy;

    const col_idx: usize = if (o.col_x) |nm| (data.findNumeric(nm) orelse return error.ColumnNotFound) else if (data.numeric.len > 0) 0 else return error.NoNumericColumns;
    const col = data.numeric[col_idx];
    const f = col.field;
    var panels: std.ArrayList(PanelRecord) = .empty;

    var y: f64 = margin + head_sz;
    const heading_text = o.title orelse try std.fmt.allocPrint(z, "Distribution: {s}", .{col.name});
    _ = try drawText(fs, b, p, "heading", heading_text, margin, y, 0, head_sz, .ink);
    y += body_sz * 1.45;
    const sub = try std.fmt.allocPrint(z, "n = {d} valid · {d} missing · {d} total rows · {s} scale", .{ f.n_valid, f.n_missing, f.n_total, @tagName(o.scale) });
    _ = try drawText(fs, b, p, "subtitle", sub, margin, y, 1, body_sz, .muted);
    y += 8;
    try b.line("header rule", .{ .x = margin, .y = y }, .{ .x = w - margin, .y = y }, .{ .stroke = p.get(.reference), .width = 0.55 }, null);
    y += 18;

    var non_pos_count: usize = 0;
    if (f.n_valid == 0) {
        try wrapText(fs, b, p, "No valid numeric observations in this column (all missing or unparsed). No histogram or ECDF constructed.", margin, &y, w - 2 * margin, body_sz + 0.5, .ink);
        y += 12;
    } else if (o.scale == .log10 and col.sorted[0] <= 0) {
        for (col.sorted) |v| if (v <= 0) {
            non_pos_count += 1;
        };
    }

    if (f.n_valid > 0) {
        const usable_min = if (o.scale == .log10) blk: {
            var mv: ?f64 = null;
            for (col.sorted) |v| if (v > 0) {
                mv = v;
                break;
            };
            break :blk mv orelse col.sorted[0];
        } else col.sorted[0];
        const max_v = col.sorted[col.sorted.len - 1];
        const dom = scales.niceLinearDomain(usable_min, max_v, 0.04);
        const eff_scale: scales.ScaleKind = if (o.scale == .log10 and usable_min <= 0) .linear else o.scale;
        const dom_lo = if (eff_scale == .log10) usable_min * 0.9 else dom.lo;
        const dom_hi = if (eff_scale == .log10) max_v * 1.1 else dom.hi;

        const left_pad: f64 = if (narrow) 28 else 36;
        const hist_w: f64 = if (narrow) w - 2 * margin - left_pad - 6 else (w - 2 * margin) * 0.44 - left_pad;
        const hist_h: f64 = if (narrow) 98 else if (screen) 128 else 120;
        const hist_rect: s.Rect = .{ .x = margin + left_pad, .y = y, .w = hist_w, .h = hist_h };
        const xsc: scales.ContinuousScale = .{ .kind = eff_scale, .domain_min = dom_lo, .domain_max = dom_hi, .range_min = hist_rect.x, .range_max = hist_rect.x + hist_rect.w, .linthresh = o.linthresh };

        // Compute histogram bins in transformed scale space for log10 / symlog.
        const hist_kind: stats_sci.HistScale = switch (eff_scale) {
            .linear => .linear,
            .log10 => .log10,
            .symlog => .symlog,
        };
        var t_hist = try stats_sci.computeTransformedHistogram(z, col.sorted, hist_kind, o.linthresh, if (f.histogram.bin_count > 0) f.histogram.bin_count else 10);
        const h_edges = if (eff_scale == .linear) f.histogram.edges else t_hist.edges;
        const h_counts = if (eff_scale == .linear) f.histogram.counts else t_hist.counts;
        const h_peak = if (eff_scale == .linear) f.histogram.peak_count else t_hist.peak_count;
        _ = &t_hist;

        // Histogram panel
        const peak = @max(@as(usize, 1), h_peak);
        const ysc_h: scales.ContinuousScale = .{ .kind = .linear, .domain_min = 0, .domain_max = @as(f64, @floatFromInt(peak)) * 1.12, .range_min = hist_rect.y + hist_rect.h, .range_max = hist_rect.y };
        const x_dist_lbl = try axisLabelWithUnit(z, col.name, col.unit);
        try drawAxes(fs, b, p, hist_rect, xsc, ysc_h, x_dist_lbl, "count (empirical)", tick_sz, if (narrow) 4 else 5, 4);
        try panels.append(z, .{ .id = "histogram", .rect = hist_rect, .x_scale = eff_scale, .y_scale = .linear, .x_domain = .{ dom_lo, dom_hi }, .y_domain = .{ 0, @as(f64, @floatFromInt(peak)) * 1.12 } });

        const bar_fill = if (p.treatment == .mono) color.Rgba{ .r = 0.72, .g = 0.72, .b = 0.72, .a = 1.0 } else if (p.dark()) color.Rgba{ .r = 0.30, .g = 0.56, .b = 0.70, .a = 0.85 } else color.Rgba{ .r = 0.24, .g = 0.48, .b = 0.62, .a = 0.80 };
        if (h_edges.len >= 2 and h_counts.len + 1 == h_edges.len) {
            for (h_counts, 0..) |cnt, bi| {
                if (cnt == 0) continue;
                const x0 = xsc.map(h_edges[bi]) orelse continue;
                const x1 = xsc.map(h_edges[bi + 1]) orelse continue;
                const by = ysc_h.map(@as(f64, @floatFromInt(cnt))) orelse continue;
                const br: s.Rect = .{ .x = @min(x0, x1), .y = by, .w = @max(1.2, @abs(x1 - x0)), .h = (hist_rect.y + hist_rect.h) - by };
                try drawRect(b, "hist bar", br, .{ .fill = if (engraving) color.Rgba{} else bar_fill, .stroke = p.get(.ink), .width = 0.45 }, hist_rect);
                if (engraving) try drawHatch(b, "hist hatch", br, 4.0, p.get(.ink), 0.3);
            }
        } else {
            // Constant or singleton: draw an honest impulse bar at the exact value.
            const vx = xsc.map(col.sorted[0]) orelse hist_rect.x + hist_rect.w * 0.5;
            try b.line("constant impulse", .{ .x = vx, .y = hist_rect.y + hist_rect.h }, .{ .x = vx, .y = hist_rect.y + hist_rect.h * 0.15 }, .{ .stroke = p.get(.image), .width = 2.0 }, hist_rect);
            _ = try drawText(fs, b, p, "constant note", "constant value", @min(hist_rect.x + hist_rect.w - 48, vx + 4), hist_rect.y + 18, 1, tick_sz, .muted);
        }

        // Individual rug ticks along baseline for n <= 120
        if (col.sorted.len <= 120) {
            for (col.sorted) |vx| {
                const px = xsc.map(vx) orelse continue;
                try b.line("rug", .{ .x = px, .y = hist_rect.y + hist_rect.h }, .{ .x = px, .y = hist_rect.y + hist_rect.h - 4.0 }, .{ .stroke = p.get(.ink), .width = 0.45 }, hist_rect);
            }
        }

        // ECDF panel (right side on wide; stacked below on narrow)
        const ecdf_rect: s.Rect = if (narrow)
            .{ .x = hist_rect.x, .y = hist_rect.y + hist_rect.h + 34, .w = hist_rect.w, .h = 78 }
        else
            .{ .x = hist_rect.x + hist_rect.w + 38, .y = y, .w = hist_rect.w, .h = hist_h };
        const xsc_e: scales.ContinuousScale = .{ .kind = eff_scale, .domain_min = dom_lo, .domain_max = dom_hi, .range_min = ecdf_rect.x, .range_max = ecdf_rect.x + ecdf_rect.w, .linthresh = o.linthresh };
        const ysc_e: scales.ContinuousScale = .{ .kind = .linear, .domain_min = 0, .domain_max = 1.0, .range_min = ecdf_rect.y + ecdf_rect.h, .range_max = ecdf_rect.y };
        try drawAxes(fs, b, p, ecdf_rect, xsc_e, ysc_e, x_dist_lbl, "ECDF F(x)", tick_sz, if (narrow) 4 else 5, 4);
        try panels.append(z, .{ .id = "ecdf", .rect = ecdf_rect, .x_scale = eff_scale, .y_scale = .linear, .x_domain = .{ dom_lo, dom_hi }, .y_domain = .{ 0, 1 } });

        var ecdf_pts: std.ArrayList(s.Point) = .empty;
        const n_f = @as(f64, @floatFromInt(col.sorted.len));
        var prev_y: f64 = 0;
        for (col.sorted, 0..) |vx, i| {
            const px = xsc_e.map(vx) orelse continue;
            const py0 = ysc_e.map(prev_y) orelse continue;
            const ny = @as(f64, @floatFromInt(i + 1)) / n_f;
            const py1 = ysc_e.map(ny) orelse continue;
            try ecdf_pts.append(z, .{ .x = px, .y = py0 });
            try ecdf_pts.append(z, .{ .x = px, .y = py1 });
            prev_y = ny;
        }
        if (ecdf_pts.items.len >= 2) {
            try b.poly("ecdf step", ecdf_pts.items, false, .{ .stroke = p.get(.image), .width = 1.15 }, ecdf_rect);
        }
        // Median & IQR indicator strip inside ECDF
        if (f.statistics.q1) |q1| if (f.statistics.q3) |q3| {
            if (xsc_e.map(q1)) |qx1| if (xsc_e.map(q3)) |qx3| {
                const iy = ecdf_rect.y + ecdf_rect.h * 0.5;
                try b.line("iqr line", .{ .x = qx1, .y = iy }, .{ .x = qx3, .y = iy }, .{ .stroke = p.get(.reference), .width = 2.2 }, ecdf_rect);
            };
        };
        if (f.statistics.median) |med| {
            if (xsc_e.map(med)) |mx| {
                try drawMarker(b, "median mark", .{ .x = mx, .y = ecdf_rect.y + ecdf_rect.h * 0.5 }, 2, 2.8, p.get(.eigen), ecdf_rect);
            }
        }

        y = (if (narrow) ecdf_rect.y + ecdf_rect.h else hist_rect.y + hist_rect.h) + 34;
    }

    // Decimal-aligned summary register
    try b.line("reg rule", .{ .x = margin, .y = y - 8 }, .{ .x = w - margin, .y = y - 8 }, .{ .stroke = p.get(.reference), .width = 0.45 }, null);
    const dec_x = margin + (if (narrow) @as(f64, 72) else 92);
    const row_h = body_sz * 1.55;
    const compact = screen or narrow;
    const entries = [_]struct { lbl: []const u8, val: ?f64, undef: []const u8 }{
        .{ .lbl = "mean", .val = f.statistics.mean, .undef = "undefined (empty)" },
        .{ .lbl = "sample SD", .val = f.statistics.sample_std, .undef = "undefined (n < 2)" },
        .{ .lbl = "min", .val = f.statistics.min, .undef = "undefined (empty)" },
        .{ .lbl = "Q1", .val = f.statistics.q1, .undef = "undefined (empty)" },
        .{ .lbl = "median", .val = f.statistics.median, .undef = "undefined (empty)" },
        .{ .lbl = "Q3", .val = f.statistics.q3, .undef = "undefined (empty)" },
        .{ .lbl = "max", .val = f.statistics.max, .undef = "undefined (empty)" },
    };
    const left_y0 = y + 4;
    var left_y = left_y0;
    for (entries) |en| {
        const vs = if (en.val) |vv| try fmtNum(z, vv, compact) else en.undef;
        try drawAlignedStatRow(fs, b, p, en.lbl, vs, margin, dec_x, left_y, body_sz);
        left_y += row_h;
    }
    var right_y = left_y0;
    const rx = if (narrow) margin else margin + (w - 2 * margin) * 0.52;
    const rw = if (narrow) w - 2 * margin else (w - 2 * margin) * 0.48;
    if (narrow) right_y = left_y + 4;
    const bin_desc = if (std.mem.eql(u8, f.histogram.kind, "constant"))
        "constant value (0 bins)"
    else if (f.n_valid == 0)
        "none"
    else if (o.scale == .log10 and non_pos_count < f.n_valid)
        "10 equal-width bins in log10 space"
    else if (o.scale == .symlog)
        "10 equal-width bins in symlog space"
    else
        "10 equal-width bins in linear space";
    try wrapText(fs, b, p, try std.fmt.allocPrint(z, "Bins: {s}. Rug ticks show exact observations (n ≤ 120).", .{bin_desc}), rx, &right_y, rw, body_sz - 0.5, .muted);
    if (non_pos_count > 0) {
        try wrapText(fs, b, p, try std.fmt.allocPrint(z, "Disclosed: {d} non-positive values omitted from log10 scale.", .{non_pos_count}), rx, &right_y, rw, body_sz - 0.5, .ink);
    }
    if (f.statistics.q1) |q1| if (f.statistics.q3) |q3| {
        const iqr = q3 - q1;
        try wrapText(fs, b, p, try std.fmt.allocPrint(z, "Q1 = {s}; Q3 = {s}; IQR = {s}.", .{ try fmtNum(z, q1, true), try fmtNum(z, q3, true), try fmtNum(z, iqr, true) }), rx, &right_y, rw, body_sz - 0.5, .muted);
    };
    out.panels = panels.items;
    b.height = @max(left_y, right_y) + margin;
    if (b.height > 1500) return error.LimitCanvas;
    return out;
}

pub fn resolveScatter(a: std.mem.Allocator, fs: *const fonts.Fonts, data: stats_sci.DatasetAnalysis, o: Options) !Resolved {
    const screen = o.composition == .terminal or o.composition == .narrow;
    const narrow = o.composition == .narrow or (!screen and o.width_mm <= 90);
    const w: f64 = if (screen) (if (narrow) 420.0 else 750.0) else o.width_mm * 72.0 / 25.4;
    const margin: f64 = if (screen) 20 else if (narrow) 14 else 18;
    const head_sz: f64 = if (screen) 16 else if (narrow) 12.5 else 15.5;
    const body_sz: f64 = if (screen) 9.5 else if (narrow) 7.0 else 8.0;
    const tick_sz: f64 = if (screen) 8.0 else if (narrow) 6.0 else 6.8;

    const ix: usize = if (o.col_x) |nm| (data.findNumeric(nm) orelse return error.ColumnNotFound) else if (data.numeric.len > 0) 0 else return error.NoNumericColumns;
    const iy: usize = if (o.col_y) |nm| (data.findNumeric(nm) orelse return error.ColumnNotFound) else if (data.numeric.len > 1) 1 else ix;
    const xc = data.numeric[ix];
    const yc = data.numeric[iy];

    var out: Resolved = .{ .builder = try s.Builder.init(a, w, 1500, o.policy.background(), .{}), .panels = &.{}, .composition = o.composition, .figure = "scatter" };
    errdefer out.deinit();
    const b = &out.builder;
    const z = b.allocator();
    const p = o.policy;
    const ps = try stats_sci.computePair(a, xc, yc);
    var panels: std.ArrayList(PanelRecord) = .empty;

    var y: f64 = margin + head_sz;
    const heading_text = o.title orelse try std.fmt.allocPrint(z, "{s} vs {s}", .{ yc.name, xc.name });
    _ = try drawText(fs, b, p, "heading", heading_text, margin, y, 0, head_sz, .ink);
    y += body_sz * 1.45;
    const sub_y = y;
    y += 8;
    try b.line("header rule", .{ .x = margin, .y = y }, .{ .x = w - margin, .y = y }, .{ .stroke = p.get(.reference), .width = 0.55 }, null);
    y += 18;

    const left_pad: f64 = if (narrow) 30 else 40;
    const plot_w: f64 = if (narrow) w - 2 * margin - left_pad - 6 else (w - 2 * margin) * 0.62 - left_pad;
    const plot_h: f64 = if (narrow) 138 else if (screen) 172 else 166;
    const rect: s.Rect = .{ .x = margin + left_pad, .y = y, .w = plot_w, .h = plot_h };

    if (ps.n_paired == 0) {
        out.scatter_meta = .{
            .total_rows = data.table_rows,
            .valid_paired = 0,
            .scale_eligible = 0,
            .rendered_points = 0,
            .max_points = o.max_points,
            .sampling_method = "none",
        };
        const sub_text = try std.fmt.allocPrint(z, "n_paired = 0 · {d} missing pair · status: {s}", .{ ps.n_missing_pair, ps.status });
        _ = try drawText(fs, b, p, "subtitle", sub_text, margin, sub_y, 1, body_sz, .muted);
        try wrapText(fs, b, p, "No valid paired observations to plot.", rect.x, &y, plot_w, body_sz + 0.5, .ink);
    } else {
        var min_x: f64 = std.math.inf(f64);
        var max_x: f64 = -std.math.inf(f64);
        var min_y: f64 = std.math.inf(f64);
        var max_y: f64 = -std.math.inf(f64);
        for (xc.values, yc.values) |ovx, ovy| {
            if (ovx) |vx| if (ovy) |vy| {
                if (o.scale == .log10 and (vx <= 0 or vy <= 0)) continue;
                min_x = @min(min_x, vx);
                max_x = @max(max_x, vx);
                min_y = @min(min_y, vy);
                max_y = @max(max_y, vy);
            };
        }
        const eff_scale: scales.ScaleKind = if (o.scale == .log10 and (!std.math.isFinite(min_x) or min_x <= 0 or min_y <= 0)) .linear else o.scale;
        const dx = scales.niceLinearDomain(min_x, max_x, 0.06);
        const dy = scales.niceLinearDomain(min_y, max_y, 0.08);
        const xsc: scales.ContinuousScale = .{ .kind = eff_scale, .domain_min = if (eff_scale == .log10) min_x * 0.85 else dx.lo, .domain_max = if (eff_scale == .log10) max_x * 1.15 else dx.hi, .range_min = rect.x, .range_max = rect.x + rect.w, .linthresh = o.linthresh };
        const ysc: scales.ContinuousScale = .{ .kind = eff_scale, .domain_min = if (eff_scale == .log10) min_y * 0.85 else dy.lo, .domain_max = if (eff_scale == .log10) max_y * 1.15 else dy.hi, .range_min = rect.y + rect.h, .range_max = rect.y, .linthresh = o.linthresh };

        const x_lbl = try axisLabelWithUnit(z, xc.name, xc.unit);
        const y_lbl = try axisLabelWithUnit(z, yc.name, yc.unit);
        try drawAxes(fs, b, p, rect, xsc, ysc, x_lbl, y_lbl, tick_sz, if (narrow) 4 else 6, if (narrow) 4 else 5);
        try panels.append(z, .{ .id = "scatter", .rect = rect, .x_scale = eff_scale, .y_scale = eff_scale, .x_domain = .{ xsc.domain_min, xsc.domain_max }, .y_domain = .{ ysc.domain_min, ysc.domain_max } });

        // OLS reference line (linear scale only)
        if (o.ols and eff_scale == .linear) {
            if (ps.ols_slope) |sl| if (ps.ols_intercept) |ic| {
                const p0y = sl * xsc.domain_min + ic;
                const p1y = sl * xsc.domain_max + ic;
                if (ysc.map(p0y)) |sy0| if (ysc.map(p1y)) |sy1| {
                    try b.line("ols fit", .{ .x = rect.x, .y = sy0 }, .{ .x = rect.x + rect.w, .y = sy1 }, .{ .stroke = p.get(.reference), .width = 1.0, .dash = &.{ 4, 2 } }, rect);
                };
            };
        }

        // Collect scale-eligible valid paired row indices so log10 exclusions never skew rendered counts.
        var eligible: std.ArrayList(usize) = .empty;
        defer eligible.deinit(a);
        for (xc.values, yc.values, 0..) |ovx, ovy, ri| {
            if (ovx) |vx| if (ovy) |vy| {
                if (xsc.map(vx) != null and ysc.map(vy) != null) try eligible.append(a, ri);
            };
        }
        const n_elig = eligible.items.len;
        const cap_n = if (o.max_points) |mp| @min(mp, n_elig) else n_elig;
        const has_grp = data.group != null;
        const n_groups: usize = if (data.group) |g| g.labels.len + 1 else 1;
        const buckets = try a.alloc(std.ArrayList(usize), n_groups);
        defer a.free(buckets);
        for (buckets) |*bk| bk.* = .empty;
        defer for (buckets) |*bk| bk.deinit(a);
        var counts_before = try z.alloc(usize, n_groups);
        var counts_after = try z.alloc(usize, n_groups);
        @memset(counts_before, 0);
        @memset(counts_after, 0);
        for (eligible.items) |ri| {
            const gi: usize = if (data.group) |g| (g.row_group[ri] orelse g.labels.len) else 0;
            if (cap_n < n_elig) try buckets[gi].append(a, ri);
            counts_before[gi] += 1;
        }
        var selected: std.ArrayList(usize) = .empty;
        defer selected.deinit(a);
        const sampling_method: []const u8 = if (n_elig == 0) "none" else if (cap_n < n_elig) "deterministic_stratified_golden" else "all_eligible";
        if (cap_n >= n_elig) {
            @memcpy(counts_after, counts_before);
        } else {
            var quotas = try z.alloc(usize, n_groups);
            @memset(quotas, 0);
            var remaining: usize = cap_n;
            for (buckets, 0..) |bk, gi| {
                if (bk.items.len > 0 and remaining > 0) {
                    quotas[gi] = 1;
                    remaining -= 1;
                }
            }
            if (remaining > 0) {
                var extra_total: usize = 0;
                for (buckets, 0..) |bk, gi| extra_total += bk.items.len - quotas[gi];
                if (extra_total > 0) {
                    var rem_assign = remaining;
                    for (buckets, 0..) |bk, gi| {
                        const avail = bk.items.len - quotas[gi];
                        if (avail == 0) continue;
                        const take = @min(avail, (avail * remaining) / extra_total);
                        quotas[gi] += take;
                        rem_assign -= take;
                    }
                    var gi: usize = 0;
                    while (rem_assign > 0) : (gi = (gi + 1) % n_groups) {
                        if (quotas[gi] < buckets[gi].items.len) {
                            quotas[gi] += 1;
                            rem_assign -= 1;
                        }
                    }
                }
            }
            // Low-discrepancy golden-ratio fractional rank order per group avoids periodic-order bias.
            for (buckets, 0..) |bk, gi| {
                const q = quotas[gi];
                if (q == 0) continue;
                const blen = bk.items.len;
                const order = try a.alloc(usize, blen);
                defer a.free(order);
                for (0..blen) |i| order[i] = i;
                std.mem.sort(usize, order, {}, struct {
                    fn less(_: void, lhs: usize, rhs: usize) bool {
                        const fl = @mod(@as(f64, @floatFromInt(lhs + 1)) * 0.6180339887498949, 1.0);
                        const fr = @mod(@as(f64, @floatFromInt(rhs + 1)) * 0.6180339887498949, 1.0);
                        return fl < fr;
                    }
                }.less);
                for (0..q) |k| try selected.append(a, bk.items[order[k]]);
                counts_after[gi] = q;
            }
        }
        const rendered = if (cap_n < n_elig) selected.items else eligible.items;
        out.scatter_meta = .{
            .total_rows = data.table_rows,
            .valid_paired = ps.n_paired,
            .scale_eligible = n_elig,
            .rendered_points = rendered.len,
            .max_points = o.max_points,
            .sampling_method = sampling_method,
            .group_counts_before = counts_before,
            .group_counts_after = counts_after,
        };
        const sub_text = if (rendered.len < n_elig)
            try std.fmt.allocPrint(z, "n_paired = {d} ({d}/{d} scale-eligible shown) · {d} missing pair · status: {s}", .{ ps.n_paired, rendered.len, n_elig, ps.n_missing_pair, ps.status })
        else if (n_elig < ps.n_paired)
            try std.fmt.allocPrint(z, "n_paired = {d} ({d} scale-eligible) · {d} missing pair · status: {s}", .{ ps.n_paired, n_elig, ps.n_missing_pair, ps.status })
        else
            try std.fmt.allocPrint(z, "n_paired = {d} · {d} missing pair · status: {s}", .{ ps.n_paired, ps.n_missing_pair, ps.status });
        _ = try drawText(fs, b, p, "subtitle", sub_text, margin, sub_y, 1, body_sz, .muted);
        const show_rugs = !narrow and n_elig <= 120;
        for (rendered) |ri| {
            const vx = xc.values[ri].?;
            const vy = yc.values[ri].?;
            const px = xsc.map(vx).?;
            const py = ysc.map(vy).?;
            const group: ?usize = if (data.group) |g| g.row_group[ri] else 0;
            const col_pt = if (group) |gi| (if (has_grp) cmap.categoricalColor(gi, p.treatment) else p.get(.image)) else p.get(.muted);
            try drawScatterMarker(b, "scatter point", .{ .x = px, .y = py }, group, if (narrow) 2.2 else 2.6, col_pt, rect);
            if (show_rugs) {
                try b.line("x rug", .{ .x = px, .y = rect.y + rect.h }, .{ .x = px, .y = rect.y + rect.h - 3.0 }, .{ .stroke = col_pt, .width = 0.4 }, rect);
                try b.line("y rug", .{ .x = rect.x, .y = py }, .{ .x = rect.x + 3.0, .y = py }, .{ .stroke = col_pt, .width = 0.4 }, rect);
            }
        }
        y = rect.y + rect.h + 28;
    }

    // Side register on wide; stacked below on narrow
    const rx: f64 = if (narrow) margin else rect.x + rect.w + 22;
    var ry: f64 = if (narrow) y else rect.y + 4;
    const rw: f64 = if (narrow) w - 2 * margin else w - margin - rx;
    const dec_x = rx + 62;
    const row_h = body_sz * 1.55;
    if (narrow) {
        try b.line("reg rule", .{ .x = margin, .y = ry - 6 }, .{ .x = w - margin, .y = ry - 6 }, .{ .stroke = p.get(.reference), .width = 0.45 }, null);
        ry += 4;
    }
    try drawAlignedStatRow(fs, b, p, "Pearson r", if (ps.pearson_r) |v| try fmtNum(z, v, true) else ps.status, rx, dec_x, ry, body_sz);
    ry += row_h;
    try drawAlignedStatRow(fs, b, p, "Spearman ρ", if (ps.spearman_rho) |v| try fmtNum(z, v, true) else ps.status, rx, dec_x, ry, body_sz);
    ry += row_h;
    try drawAlignedStatRow(fs, b, p, "OLS slope", if (ps.ols_slope) |v| try fmtNum(z, v, true) else "undefined", rx, dec_x, ry, body_sz);
    ry += row_h;
    try drawAlignedStatRow(fs, b, p, "intercept", if (ps.ols_intercept) |v| try fmtNum(z, v, true) else "undefined", rx, dec_x, ry, body_sz);
    ry += row_h;
    try drawAlignedStatRow(fs, b, p, "R²", if (ps.r_squared) |v| try fmtNum(z, v, true) else "undefined", rx, dec_x, ry, body_sz);
    ry += row_h;
    try drawAlignedStatRow(fs, b, p, "resid. SD", if (ps.residual_sd) |v| try fmtNum(z, v, true) else "undefined (n ≤ 2)", rx, dec_x, ry, body_sz);
    ry += row_h + 6;
    if (data.group) |g| {
        _ = try drawText(fs, b, p, "group header", try std.fmt.allocPrint(z, "Groups ({s}):", .{g.name}), rx, ry, 1, body_sz - 0.3, .muted);
        ry += row_h;
        for (g.labels, 0..) |lbl, gi| {
            const gc = cmap.categoricalColor(gi, p.treatment);
            try drawScatterMarker(b, "legend mark", .{ .x = rx + 5, .y = ry - body_sz * 0.3 }, gi, 2.7, gc, null);
            _ = try drawText(fs, b, p, "legend label", lbl, rx + 13, ry, 1, body_sz - 0.3, .ink);
            ry += row_h * 0.92;
        }
        const sampling = out.scatter_meta.?;
        if (sampling.group_counts_before.len != 0 and sampling.group_counts_before[g.labels.len] != 0) {
            const label = if (g.omitted_groups == 0) "Missing group" else "Missing or unlisted group";
            try drawScatterMarker(b, "legend mark", .{ .x = rx + 5, .y = ry - body_sz * 0.3 }, null, 2.7, p.get(.muted), null);
            _ = try drawText(fs, b, p, "legend label", label, rx + 13, ry, 1, body_sz - 0.3, .ink);
            ry += row_h * 0.92;
        }
    }
    const fit_note = if (o.ols and o.scale == .linear and ps.ols_slope != null)
        "Dashed line: OLS reference fit. Statistics use all valid pairs."
    else
        "Statistics use all valid pairs.";
    try wrapText(fs, b, p, fit_note, rx, &ry, rw, body_sz - 0.6, .muted);
    out.panels = panels.items;
    b.height = @max(y, ry) + margin;
    if (b.height > 1500) return error.LimitCanvas;
    return out;
}

pub fn resolveAtlas(a: std.mem.Allocator, fs: *const fonts.Fonts, data: stats_sci.DatasetAnalysis, o: Options) !Resolved {
    const screen = o.composition == .terminal or o.composition == .narrow;
    const narrow = o.composition == .narrow or (!screen and o.width_mm <= 90);
    const engraving = o.composition == .engraving;
    const w: f64 = if (screen) (if (narrow) 420.0 else 750.0) else o.width_mm * 72.0 / 25.4;
    const margin: f64 = if (screen) 20 else if (narrow) 14 else 18;
    const head_sz: f64 = if (screen) 16 else if (narrow) 12.5 else 15.5;
    const body_sz: f64 = if (screen) 9.0 else if (narrow) 6.6 else 7.8;

    var out: Resolved = .{ .builder = try s.Builder.init(a, w, 1500, o.policy.background(), .{}), .panels = &.{}, .composition = o.composition, .figure = "atlas" };
    errdefer out.deinit();
    const b = &out.builder;
    const z = b.allocator();
    const p = o.policy;
    var panels: std.ArrayList(PanelRecord) = .empty;

    const m = data.numeric.len;
    var y: f64 = margin + head_sz;
    const heading_text = o.title orelse "Correlation & missingness atlas";
    _ = try drawText(fs, b, p, "heading", heading_text, margin, y, 0, head_sz, .ink);
    y += body_sz * 1.45;
    _ = try drawText(fs, b, p, "subtitle", try std.fmt.allocPrint(z, "{d} rows · {d} numeric columns · diverging OKLab scale (r in [−1, +1])", .{ data.table_rows, m }), margin, y, 1, body_sz, .muted);
    y += 8;
    try b.line("header rule", .{ .x = margin, .y = y }, .{ .x = w - margin, .y = y }, .{ .stroke = p.get(.reference), .width = 0.55 }, null);
    y += 18;

    if (m == 0) {
        try wrapText(fs, b, p, "No numeric columns found in input CSV.", margin, &y, w - 2 * margin, body_sz + 0.5, .ink);
        b.height = y + margin;
        return out;
    }

    const cm: cmap.ColorMap = .{ .family = .diverging, .scale = .linear, .domain_min = -1.0, .domain_max = 1.0, .treatment = p.treatment, .dark_ground = p.dark() };
    const dense = m >= 8;
    const stacked = narrow or dense;
    const row_lbl_sz: f64 = if (dense) @max(6.2, body_sz - 0.8) else body_sz - 0.5;
    const top_sz: f64 = if (dense) @max(6.2, body_sz - 0.8) else body_sz - (if (narrow) @as(f64, 1.0) else 1.2);
    const val_sz: f64 = if (dense) @max(5.8, body_sz - 1.2) else body_sz - 0.7;
    const min_cell_padding: f64 = 4.0;
    // On dense (m >= 8) matrices, use consistent short collision-free IDs (C1..Cm) on both axes
    // and place a full-name completeness register below the full-width matrix.
    var annotations_omitted: bool = false;
    var display_names = try z.alloc([]const u8, m);
    var abbrev_any = false;
    var max_row_w: f64 = 0;
    const max_lbl_budget: f64 = if (dense) 28.0 else if (narrow) 48.0 else 72.0;
    for (0..m) |i| {
        const raw_name = data.numeric[i].name;
        const meas = try fs.measure(1, raw_name, row_lbl_sz);
        if (!dense and meas.advance <= max_lbl_budget) {
            display_names[i] = raw_name;
            max_row_w = @max(max_row_w, meas.advance);
        } else {
            abbrev_any = true;
            const prefixes = [_][]const u8{ "C", "F", "V", "X", "A" };
            var chosen: []const u8 = "";
            var attempt: usize = i + 1;
            outer: while (true) : (attempt += 1) {
                for (prefixes) |pf| {
                    const cand = try std.fmt.allocPrint(z, "{s}{d}", .{ pf, attempt });
                    var collision = false;
                    for (data.numeric) |other| {
                        if (std.mem.eql(u8, other.name, cand)) {
                            collision = true;
                            break;
                        }
                    }
                    if (!collision) {
                        for (0..i) |prev| {
                            if (std.mem.eql(u8, display_names[prev], cand)) {
                                collision = true;
                                break;
                            }
                        }
                    }
                    if (!collision) {
                        chosen = cand;
                        break :outer;
                    }
                }
            }
            display_names[i] = chosen;
            max_row_w = @max(max_row_w, (try fs.measure(1, chosen, row_lbl_sz)).advance);
        }
    }
    const lbl_w: f64 = @min(max_lbl_budget + 8.0, @max(if (narrow) @as(f64, 24.0) else 26.0, max_row_w + 8.0));
    const max_side: f64 = if (stacked) w - 2 * margin - lbl_w - 4 else (w - 2 * margin) * 0.54 - lbl_w;
    const cell_sz: f64 = @min(if (narrow) @as(f64, 34) else 42, max_side / @as(f64, @floatFromInt(m)));
    const mat_side = cell_sz * @as(f64, @floatFromInt(m));
    const mat_rect: s.Rect = .{ .x = margin + lbl_w, .y = y + (if (narrow) @as(f64, 22) else 24), .w = mat_side, .h = mat_side };
    try panels.append(z, .{ .id = "correlation_matrix", .rect = mat_rect, .x_domain = .{ -1, 1 }, .y_domain = .{ -1, 1 } });

    for (0..m) |i| {
        const short = display_names[i];
        const rm = try fs.measure(1, short, row_lbl_sz);
        _ = try drawText(fs, b, p, "row label", short, @max(margin, mat_rect.x - rm.advance - 5), mat_rect.y + (@as(f64, @floatFromInt(i)) + 0.5) * cell_sz + row_lbl_sz * 0.3, 1, row_lbl_sz, .ink);
        const top_lbl = display_names[i];
        const cm_m = try fs.measure(1, top_lbl, top_sz);
        const stagger_y: f64 = if (!stacked and i % 2 == 1) -10.0 else 0.0;
        const tx = @max(margin, @min(w - margin - cm_m.advance, mat_rect.x + (@as(f64, @floatFromInt(i)) + 0.5) * cell_sz - cm_m.advance * 0.5));
        _ = try drawText(fs, b, p, "col label", top_lbl, tx, mat_rect.y - 5 + stagger_y, 1, top_sz, .ink);

        for (0..m) |j| {
            const cr: s.Rect = .{ .x = mat_rect.x + @as(f64, @floatFromInt(j)) * cell_sz, .y = mat_rect.y + @as(f64, @floatFromInt(i)) * cell_sz, .w = cell_sz, .h = cell_sz };
            const orv = data.corr_pearson[i * m + j];
            if (orv) |rv| {
                const sr = cm.mapValue(rv);
                try drawRect(b, "corr cell", cr, .{ .fill = sr.rgba, .stroke = p.get(.grid), .width = 0.4 }, null);
                // In monochrome/engraving, distinguish negative correlation cells unambiguously using reverse-angle hatching (distinct from missing-cell forward hatching).
                if ((engraving or p.treatment == .mono) and rv < 0) try drawHatchBack(b, "neg hatch", cr, 5.5, if (cmap.luminance(sr.rgba) < 0.5) color.Rgba{ .r = 1, .g = 1, .b = 1, .a = 0.48 } else color.Rgba{ .r = 0, .g = 0, .b = 0, .a = 0.28 }, 0.35);
                const lum = cmap.luminance(sr.rgba);
                const ink_c: s.Rgba = if (lum < 0.48) .{ .r = 0.96, .g = 0.96, .b = 0.95, .a = 1 } else .{ .r = 0.10, .g = 0.12, .b = 0.13, .a = 1 };
                const vtxt = try displayMinus(z, try std.fmt.allocPrint(z, "{d:.2}", .{rv}));
                const vm = try fs.measure(2, vtxt, val_sz);
                const vx = cr.x + (cell_sz - vm.advance) * 0.5;
                const vy = cr.y + cell_sz * 0.5 + val_sz * 0.32;
                if (vm.advance > cell_sz - min_cell_padding) {
                    annotations_omitted = true;
                } else {
                    // Clean digit knockout on opaque monochrome hatched negative cells (never on transparent grounds).
                    if ((engraving or p.treatment == .mono) and rv < 0 and p.ground != .transparent) {
                        const pad_x: f64 = 2.0;
                        const pad_y: f64 = 1.6;
                        try drawRect(b, "corr knockout", .{
                            .x = vx - pad_x,
                            .y = vy - val_sz * 0.78 - pad_y * 0.5,
                            .w = vm.advance + 2 * pad_x,
                            .h = val_sz * 0.96 + pad_y,
                        }, .{ .fill = sr.rgba }, cr);
                    }
                    _ = try drawTextColor(fs, b, "corr val", vtxt, vx, vy, 2, val_sz, ink_c);
                }
            } else {
                const sr = cm.mapValue(std.math.nan(f64));
                try drawRect(b, "corr missing", cr, .{ .fill = sr.rgba, .stroke = p.get(.grid), .width = 0.4 }, null);
                try drawHatch(b, "missing hatch", cr, 4.5, p.get(.muted), 0.35);
                const na = "n/a";
                const nm = try fs.measure(1, na, body_sz - 1.0);
                _ = try drawText(fs, b, p, "corr na", na, cr.x + (cell_sz - nm.advance) * 0.5, cr.y + cell_sz * 0.5 + (body_sz - 1.0) * 0.32, 1, body_sz - 1.0, .ink);
            }
        }
    }

    // Diverging colorbar under the matrix
    const cb_y = mat_rect.y + mat_rect.h + 18;
    const cb_rect: s.Rect = .{ .x = mat_rect.x, .y = cb_y, .w = mat_side, .h = 9 };
    try drawColorBar(fs, b, p, cm, cb_rect, true, "Pearson r", body_sz - 1.0);

    // Missingness & completeness spark-register (right on sparse wide, below on narrow or dense m >= 8)
    const mr_x: f64 = if (stacked) margin else mat_rect.x + mat_rect.w + 26;
    var mr_y: f64 = if (stacked) cb_y + 42 else mat_rect.y;
    const mr_w: f64 = if (stacked) w - 2 * margin else w - margin - mr_x;
    _ = try drawText(fs, b, p, "miss head", "Completeness & valid counts", mr_x, mr_y - 5, 1, body_sz, .ink);
    const bar_w = @max(40.0, mr_w - (if (narrow) @as(f64, 86.0) else if (stacked) @as(f64, 150.0) else 112.0));
    const bar_h: f64 = 10;
    const row_step: f64 = if (dense) 14 else 20;
    for (data.numeric, 0..) |col, ci| {
        const f = col.field;
        const frac: f64 = if (f.n_total > 0) @as(f64, @floatFromInt(f.n_valid)) / @as(f64, @floatFromInt(f.n_total)) else 0;
        const bg_r: s.Rect = .{ .x = mr_x, .y = mr_y + 4, .w = bar_w, .h = bar_h };
        const miss_rgba = cm.mapValue(std.math.nan(f64)).rgba;
        try drawRect(b, "miss bg", bg_r, .{ .fill = miss_rgba, .stroke = p.get(.grid), .width = 0.35 }, null);
        if (frac < 1.0) try drawHatch(b, "miss bar hatch", bg_r, 4.0, p.get(.muted), 0.25);
        if (frac > 0) {
            const val_rgba = if (p.treatment == .mono) color.Rgba{ .r = 0.25, .g = 0.25, .b = 0.25, .a = 1 } else p.get(.image);
            try drawRect(b, "valid bar", .{ .x = bg_r.x, .y = bg_r.y, .w = bar_w * frac, .h = bar_h }, .{ .fill = val_rgba }, null);
        }
        const info = try std.fmt.allocPrint(z, "{s}  {d}/{d}", .{ display_names[ci], f.n_valid, f.n_total });
        _ = try drawText(fs, b, p, "miss info", info, mr_x + bar_w + 5, mr_y + 12, 2, body_sz - 1.0, .ink);
        mr_y += row_step;
    }
    mr_y += 10;
    const hatch_note = if (engraving or p.treatment == .mono)
        "Monochrome: negative r cells reverse-hatched; n/a & missing forward-hatched (undefined: zero variance or < 2 pairs)."
    else
        "Hatched cells (n/a): undefined (zero variance or < 2 pairs). Hatched bars: missing observations.";
    try wrapText(fs, b, p, hatch_note, mr_x, &mr_y, mr_w, body_sz - 0.8, .muted);
    if (annotations_omitted) {
        const disc = "Cell annotations omitted at narrow width for readability; cell colors retain correlation values and full precision is available in scene data.";
        try wrapText(fs, b, p, disc, mr_x, &mr_y, mr_w, body_sz - 0.8, .muted);
        mr_y += 6;
    }

    out.panels = panels.items;
    y = @max(cb_y + 34, mr_y) + 6;
    if (abbrev_any) {
        var key_buf: std.ArrayList(u8) = .empty;
        try key_buf.appendSlice(z, "Column key: ");
        for (data.numeric, 0..) |col, ci| {
            if (ci > 0) try key_buf.appendSlice(z, "; ");
            const item = try std.fmt.allocPrint(z, "{s} = {s}", .{ display_names[ci], col.name });
            try key_buf.appendSlice(z, item);
        }
        try wrapText(fs, b, p, key_buf.items, margin, &y, w - 2 * margin, body_sz - 1.0, .muted);
    }
    b.height = y + margin;
    if (b.height > 1500) return error.LimitCanvas;
    return out;
}

/// Dedicated 180 mm (or 85 mm) Scientific Colour-Map & Scale Specimen plate.
pub fn resolveColormapSpecimen(a: std.mem.Allocator, fs: *const fonts.Fonts, o: Options) !Resolved {
    const narrow = o.width_mm <= 90;
    const w: f64 = o.width_mm * 72.0 / 25.4;
    const margin: f64 = if (narrow) 14 else 20;
    const cw = w - 2 * margin;
    const head_sz: f64 = if (narrow) 12.5 else 16;
    const lbl_sz: f64 = if (narrow) 6.8 else 8.0;
    const p = o.policy;

    var out: Resolved = .{ .builder = try s.Builder.init(a, w, 1200, p.background(), .{}), .panels = &.{}, .composition = o.composition, .figure = "colormap-specimen" };
    errdefer out.deinit();
    const b = &out.builder;
    const z = b.allocator();

    var y: f64 = margin + head_sz;
    _ = try drawText(fs, b, p, "heading", if (narrow) "Colour-map & scale specimen" else "Scientific colour-map & scale specimen", margin, y, 0, head_sz, .ink);
    y += 13;
    try wrapText(fs, b, p, if (narrow) "OKLab · 4 families · special swatches" else "OKLab interpolation · sequential, diverging, cyclic, categorical · special swatches · mono check", margin, &y, cw, lbl_sz - 0.5, .muted);
    y += 2;
    try b.line("rule", .{ .x = margin, .y = y }, .{ .x = w - margin, .y = y }, .{ .stroke = p.get(.reference), .width = 0.55 }, null);
    y += 18;

    const families = [_]struct { fam: cmap.Family, title: []const u8, lo: f64, hi: f64 }{
        .{ .fam = .sequential, .title = "Sequential (slate-teal, monotonic lightness)", .lo = 0, .hi = 100 },
        .{ .fam = .diverging, .title = "Diverging (steel / neutral / ochre)", .lo = -1, .hi = 1 },
        .{ .fam = .cyclic, .title = "Cyclic (closed periodic loop, 0 = 2π)", .lo = 0, .hi = 360 },
    };
    const bar_w = if (narrow) cw else cw * 0.62;
    const mono_w = if (narrow) cw else cw * 0.32;
    const bar_h: f64 = 14;
    for (families) |item| {
        const cm_c: cmap.ColorMap = .{ .family = item.fam, .domain_min = item.lo, .domain_max = item.hi, .treatment = .color, .dark_ground = p.dark() };
        try drawColorBar(fs, b, p, cm_c, .{ .x = margin, .y = y, .w = bar_w, .h = bar_h }, true, item.title, lbl_sz - 0.8);
        if (!narrow) {
            const cm_m: cmap.ColorMap = .{ .family = item.fam, .domain_min = item.lo, .domain_max = item.hi, .treatment = .mono, .dark_ground = p.dark() };
            try drawColorBar(fs, b, p, cm_m, .{ .x = margin + bar_w + cw * 0.06, .y = y, .w = mono_w, .h = bar_h }, true, "Luminance (mono)", lbl_sz - 0.8);
        }
        y += bar_h + 30;
    }

    // Categorical palette + redundant marker shapes
    _ = try drawText(fs, b, p, "cat title", if (narrow) "Categorical (6 slots + markers)" else "Categorical (6 restrained slots + redundant marker shapes)", margin, y, 1, lbl_sz, .ink);
    y += 10;
    const sw_w = (cw - 5 * 8) / 6.0;
    for (0..6) |i| {
        const sx = margin + @as(f64, @floatFromInt(i)) * (sw_w + 8);
        const cc = cmap.categoricalColor(i, p.treatment);
        try drawRect(b, "cat swatch", .{ .x = sx, .y = y, .w = sw_w, .h = 16 }, .{ .fill = cc, .stroke = p.get(.grid), .width = 0.4 }, null);
        try drawMarker(b, "cat marker", .{ .x = sx + sw_w * 0.5, .y = y + 26 }, i, 3.0, cc, null);
        _ = try drawText(fs, b, p, "cat lbl", try std.fmt.allocPrint(z, "S{d}", .{i + 1}), sx + sw_w * 0.5 - 5, y + 38, 2, lbl_sz - 0.8, .muted);
    }
    y += 54;

    // Special-value swatches
    _ = try drawText(fs, b, p, "spec title", if (narrow) "Special-value encodings" else "Special-value encodings (never silently mapped to 0 or endpoints)", margin, y, 1, lbl_sz, .ink);
    y += 10;
    const specials = [_]struct { lbl: []const u8, rgba: s.Rgba, hatch: bool }{
        .{ .lbl = if (narrow) "missing" else "missing (NaN)", .rgba = if (p.dark()) cmap.missing_swatch_dark else cmap.missing_swatch_light, .hatch = true },
        .{ .lbl = if (narrow) "< min" else "below (< min)", .rgba = cmap.underflow_swatch, .hatch = false },
        .{ .lbl = if (narrow) "> max" else "above (> max)", .rgba = cmap.overflow_swatch, .hatch = false },
        .{ .lbl = if (narrow) "≤ 0 log" else "non-pos (log10)", .rgba = cmap.non_positive_swatch, .hatch = true },
    };
    const sp_w = (cw - 3 * 10) / 4.0;
    for (specials, 0..) |sp, i| {
        const sx = margin + @as(f64, @floatFromInt(i)) * (sp_w + 10);
        const sr: s.Rect = .{ .x = sx, .y = y, .w = sp_w, .h = 14 };
        try drawRect(b, "special swatch", sr, .{ .fill = if (p.treatment == .mono) cmap.toMono(sp.rgba) else sp.rgba, .stroke = p.get(.muted), .width = 0.45 }, null);
        if (sp.hatch) try drawHatch(b, "special hatch", sr, 4.5, p.get(.ink), 0.3);
        _ = try drawText(fs, b, p, "special lbl", sp.lbl, sx, y + 24, 1, lbl_sz - 1.0, .muted);
    }
    y += 38;

    // Linear vs Log10 vs Symlog axis scale showcase
    _ = try drawText(fs, b, p, "scale title", "Axis scale transforms (linear, log10, symlog)", margin, y, 1, lbl_sz, .ink);
    y += 12;
    const ax_defs = [_]struct { kind: cmap.ScaleKind, lo: f64, hi: f64, lt: f64, lbl: []const u8 }{
        .{ .kind = .linear, .lo = -10, .hi = 10, .lt = 1, .lbl = "linear [−10, 10]" },
        .{ .kind = .log10, .lo = 0.1, .hi = 10000, .lt = 1, .lbl = "log10 [0.1, 10⁴]" },
        .{ .kind = .symlog, .lo = -10000, .hi = 10000, .lt = 1, .lbl = "symlog [−10⁴, 10⁴], lt=1" },
    };
    for (ax_defs) |ad| {
        const sc: scales.ContinuousScale = .{ .kind = ad.kind, .domain_min = ad.lo, .domain_max = ad.hi, .range_min = margin + 4, .range_max = w - margin - 4, .linthresh = ad.lt };
        try b.line("scale axis", .{ .x = sc.range_min, .y = y + 12 }, .{ .x = sc.range_max, .y = y + 12 }, .{ .stroke = p.get(.ink), .width = 0.7 }, null);
        const ts = try sc.ticks(z, if (narrow) 4 else 7);
        for (ts) |tv| {
            const px = sc.map(tv) orelse continue;
            try b.line("scale tick", .{ .x = px, .y = y + 9 }, .{ .x = px, .y = y + 15 }, .{ .stroke = p.get(.ink), .width = 0.6 }, null);
            const tl = try fmtTick(z, tv);
            const tm = try fs.measure(2, tl, lbl_sz - 1.0);
            _ = try drawText(fs, b, p, "scale tick lbl", tl, @max(margin, @min(w - margin - tm.advance, px - tm.advance * 0.5)), y + 24, 2, lbl_sz - 1.0, .muted);
        }
        _ = try drawText(fs, b, p, "scale lbl", ad.lbl, margin, y + 4, 1, lbl_sz - 0.8, .muted);
        y += 38;
    }

    b.height = y + margin;
    return out;
}
