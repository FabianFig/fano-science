//! L06 Mathematical Fields, Contour Engravings & Dynamical Systems Layout Engine.
//! Three cohesive figure families built on the shared resolved RGBA scene.Value:
//!   1. contour     — major/minor isoline engraving + OKLab bands + masked-cell hatching + extrema/saddles
//!   2. phase       — autonomous ODE trajectories + mid-stream arrowheads + nullclines + equilibrium markers
//!   3. field-atlas — linked 2D phase portrait + time-series x(t), y(t) or Hamiltonian drift H(t)
//!
//! Zero numerical solving in exporters. Equal physical aspect ratio by default.
const std = @import("std");
const s = @import("scene.zig");
const fonts = @import("fonts.zig");
const color = @import("color.zig");
const cmap = @import("colormap.zig");
const scales = @import("scales.zig");
const fs_sci = @import("fields_science.zig");

pub const Composition = enum { publication, engraving, terminal, narrow };
pub const FigureKind = enum { contour, phase, @"field-atlas" };

pub const Options = struct {
    composition: Composition = .publication,
    width_mm: f64 = 180,
    pixels: usize = 1000,
    policy: color.Policy = .{ .treatment = .color, .ground = .light },
    nullclines: bool = true,
    direction_field: bool = true,
};

pub const Resolved = struct {
    builder: s.Builder,
    figure: []const u8,
    equal_aspect: bool = true,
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
    if (!std.math.isFinite(val)) return "undefined";
    const c = if (@abs(val) < 1e-12) @as(f64, 0) else val;
    const av = @abs(c);
    const raw = if (av != 0 and (av < 1e-3 or av >= 1e5))
        try std.fmt.allocPrint(a, "{e:.2}", .{c})
    else if (av < 10.0)
        try std.fmt.allocPrint(a, "{d:.2}", .{c})
    else
        try std.fmt.allocPrint(a, "{d:.1}", .{c});
    return displayMinus(a, raw);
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

fn drawHatch(b: *s.Builder, id: []const u8, r: s.Rect, step: f64, rgba: s.Rgba, width: f64) !void {
    var d: f64 = -r.h;
    while (d < r.w) : (d += step) {
        try b.line(id, .{ .x = r.x + d, .y = r.y }, .{ .x = r.x + d + r.h, .y = r.y + r.h }, .{ .stroke = rgba, .width = width }, r);
    }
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

fn equalAspectRect(box: s.Rect, dom: fs_sci.Domain) s.Rect {
    const dw = dom.x_max - dom.x_min;
    const dh = dom.y_max - dom.y_min;
    const k = @min(box.w / dw, box.h / dh);
    const rw = dw * k;
    const rh = dh * k;
    return .{ .x = box.x + (box.w - rw) * 0.5, .y = box.y + (box.h - rh) * 0.5, .w = rw, .h = rh };
}

fn mapPt(rect: s.Rect, dom: fs_sci.Domain, p: fs_sci.Pt) s.Point {
    const tx = (p.x - dom.x_min) / (dom.x_max - dom.x_min);
    const ty = (p.y - dom.y_min) / (dom.y_max - dom.y_min);
    return .{ .x = rect.x + tx * rect.w, .y = rect.y + (1.0 - ty) * rect.h };
}

fn drawAxes(fs: *const fonts.Fonts, b: *s.Builder, p: color.Policy, rect: s.Rect, dom: fs_sci.Domain, xl: []const u8, yl: []const u8, tick_sz: f64) !void {
    const a = b.allocator();
    try drawRect(b, "plot frame", rect, .{ .stroke = p.get(.muted), .width = 0.6 }, null);
    const xsc: scales.ContinuousScale = .{ .domain_min = dom.x_min, .domain_max = dom.x_max, .range_min = rect.x, .range_max = rect.x + rect.w };
    const ysc: scales.ContinuousScale = .{ .domain_min = dom.y_min, .domain_max = dom.y_max, .range_min = rect.y + rect.h, .range_max = rect.y };
    const xts = try xsc.ticks(a, 5);
    for (xts) |tv| {
        const px = xsc.map(tv) orelse continue;
        try b.line("x tick", .{ .x = px, .y = rect.y + rect.h }, .{ .x = px, .y = rect.y + rect.h + 3 }, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
        const tl = try fmtNum(a, tv);
        const tm = try fs.measure(2, tl, tick_sz);
        _ = try drawText(fs, b, p, "x tick label", tl, @max(1, @min(b.width - tm.advance - 1, px - tm.advance * 0.5)), rect.y + rect.h + tick_sz + 3.5, 2, tick_sz, .muted);
    }
    const yts = try ysc.ticks(a, 4);
    for (yts) |tv| {
        const py = ysc.map(tv) orelse continue;
        try b.line("y tick", .{ .x = rect.x - 3, .y = py }, .{ .x = rect.x, .y = py }, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
        const tl = try fmtNum(a, tv);
        const tm = try fs.measure(2, tl, tick_sz);
        _ = try drawText(fs, b, p, "y tick label", tl, @max(2, rect.x - 5 - tm.advance), py + tick_sz * 0.33, 2, tick_sz, .muted);
    }
    if (xl.len > 0) {
        const em = try fs.measure(0, xl, tick_sz + 0.8);
        _ = try drawText(fs, b, p, "x label", xl, rect.x + (rect.w - em.advance) * 0.5, rect.y + rect.h + tick_sz * 2.6 + 4, 0, tick_sz + 0.8, .ink);
    }
    if (yl.len > 0) _ = try drawText(fs, b, p, "y label", yl, rect.x, rect.y - 4.5, 0, tick_sz + 0.8, .ink);
}

fn drawArrowHead(b: *s.Builder, p0: s.Point, p1: s.Point, sz: f64, rgba: s.Rgba, clip: s.Rect) !void {
    const dx = p1.x - p0.x;
    const dy = p1.y - p0.y;
    const len = @sqrt(dx * dx + dy * dy);
    if (len < 1e-4) return;
    const ux = dx / len;
    const uy = dy / len;
    try b.poly("flow arrow", &.{
        .{ .x = p1.x - sz * ux + sz * 0.52 * uy, .y = p1.y - sz * uy - sz * 0.52 * ux },
        p1,
        .{ .x = p1.x - sz * ux - sz * 0.52 * uy, .y = p1.y - sz * uy + sz * 0.52 * ux },
    }, false, .{ .stroke = rgba, .width = 0.75 }, clip);
}

fn drawEquilibriumMarker(b: *s.Builder, pt: s.Point, cls: fs_sci.EquilibriumClass, p: color.Policy, clip: s.Rect) !void {
    const r: f64 = 3.2;
    const bg = if (p.ground == .transparent) color.Rgba{} else p.background();
    var circ: [17]s.Point = undefined;
    for (&circ, 0..) |*q, i| {
        const ang = 2.0 * std.math.pi * @as(f64, @floatFromInt(i)) / 16.0;
        q.* = .{ .x = pt.x + r * @cos(ang), .y = pt.y + r * @sin(ang) };
    }
    switch (cls) {
        .stable_node, .stable_spiral => try b.poly("eq stable", &circ, true, .{ .fill = p.get(.ink), .stroke = bg, .width = 0.6 }, clip),
        .unstable_node, .unstable_spiral => try b.poly("eq unstable", &circ, true, .{ .fill = bg, .stroke = p.get(.ink), .width = 1.0 }, clip),
        .saddle => {
            try b.line("eq saddle", .{ .x = pt.x - r, .y = pt.y - r }, .{ .x = pt.x + r, .y = pt.y + r }, .{ .stroke = p.get(.ink), .width = 1.1 }, clip);
            try b.line("eq saddle", .{ .x = pt.x + r, .y = pt.y - r }, .{ .x = pt.x - r, .y = pt.y + r }, .{ .stroke = p.get(.ink), .width = 1.1 }, clip);
        },
        .linear_center => {
            try b.poly("eq centre", &circ, true, .{ .fill = bg, .stroke = p.get(.ink), .width = 0.9 }, clip);
            try b.poly("eq centre dot", &.{
                .{ .x = pt.x - 1.1, .y = pt.y - 1.1 },
                .{ .x = pt.x + 1.1, .y = pt.y - 1.1 },
                .{ .x = pt.x + 1.1, .y = pt.y + 1.1 },
                .{ .x = pt.x - 1.1, .y = pt.y + 1.1 },
            }, true, .{ .fill = p.get(.ink) }, clip);
        },
    }
}

fn drawScalarBar(fs: *const fonts.Fonts, b: *s.Builder, p: color.Policy, cm: cmap.ColorMap, rect: s.Rect, label: []const u8, size: f64) !void {
    const a = b.allocator();
    const steps: usize = 64;
    const sh = rect.h / @as(f64, @floatFromInt(steps));
    for (0..steps) |i| {
        const t = 1.0 - (@as(f64, @floatFromInt(i)) + 0.5) / @as(f64, @floatFromInt(steps));
        const rgba = cmap.sampleNormalized(cm.family, t, cm.treatment);
        const sy = rect.y + @as(f64, @floatFromInt(i)) * sh;
        try drawRect(b, "cbar step", .{ .x = rect.x, .y = sy, .w = rect.w, .h = sh + 0.4 }, .{ .fill = rgba }, rect);
    }
    try drawRect(b, "cbar frame", rect, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
    const sc: scales.ContinuousScale = .{ .domain_min = cm.domain_min, .domain_max = cm.domain_max, .range_min = rect.y + rect.h, .range_max = rect.y };
    const ts = try sc.ticks(a, 5);
    for (ts) |tv| {
        const py = sc.map(tv) orelse continue;
        try b.line("cbar tick", .{ .x = rect.x + rect.w, .y = py }, .{ .x = rect.x + rect.w + 3, .y = py }, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
        const tl = try fmtNum(a, tv);
        _ = try drawText(fs, b, p, "cbar lbl", tl, rect.x + rect.w + 5, py + size * 0.33, 2, size, .muted);
    }
    _ = try drawText(fs, b, p, "cbar title", label, rect.x, rect.y - 5, 1, size, .ink);
}

pub fn resolveContour(a: std.mem.Allocator, fs: *const fonts.Fonts, spec: fs_sci.Spec, field: fs_sci.FieldResult, o: Options) !Resolved {
    const screen = o.composition == .terminal or o.composition == .narrow;
    const narrow = o.composition == .narrow or (!screen and o.width_mm <= 90);
    const engraving = o.composition == .engraving or p_is_mono(o.policy);
    const w: f64 = if (screen) (if (narrow) 420.0 else 750.0) else o.width_mm * 72.0 / 25.4;
    const margin: f64 = if (screen) 20 else if (narrow) 14 else 18;
    const head_sz: f64 = if (screen) 16 else if (narrow) 12.0 else 15.5;
    const body_sz: f64 = if (screen) 9.0 else if (narrow) 6.8 else 7.8;
    const tick_sz: f64 = if (screen) 7.8 else if (narrow) 6.0 else 6.6;

    var b = try s.Builder.init(a, w, 1500, o.policy.background(), .{});
    errdefer b.deinit();
    const z = b.allocator();
    const p = o.policy;

    var y: f64 = margin + head_sz;
    _ = try drawText(fs, &b, p, "heading", spec.title, margin, y, 0, head_sz, .ink);
    y += body_sz * 1.45;
    const sub = if (spec.formula.len > 0) try displayMinus(z, spec.formula) else "Scalar field contour plate";
    _ = try drawText(fs, &b, p, "subtitle", sub, margin, y, 1, body_sz, .muted);
    y += 8;
    try b.line("header rule", .{ .x = margin, .y = y }, .{ .x = w - margin, .y = y }, .{ .stroke = p.get(.reference), .width = 0.55 }, null);
    y += 16;

    const cbar_space: f64 = if (narrow) 44 else 62;
    const avail_box: s.Rect = .{
        .x = margin + (if (narrow) @as(f64, 28) else 36),
        .y = y + 4,
        .w = w - 2 * margin - (if (narrow) @as(f64, 28) else 36) - cbar_space,
        .h = if (narrow) 170 else if (screen) 200 else 196,
    };
    const rect = equalAspectRect(avail_box, field.domain);

    const fam: cmap.Family = if (std.mem.eql(u8, spec.colormap, "diverging"))
        .diverging
    else if (std.mem.eql(u8, spec.colormap, "cyclic"))
        .cyclic
    else
        .sequential;
    const cm: cmap.ColorMap = .{ .family = fam, .scale = .linear, .domain_min = field.min_val, .domain_max = if (field.max_val > field.min_val) field.max_val else field.min_val + 1.0, .treatment = p.treatment, .dark_ground = p.dark() };

    // Filled cells (stride-bounded so background colour field stays compact inside scene.Limits.primitives,
    // while Marching Squares isolines and critical points always use the FULL solver grid).
    if (!field.is_constant) {
        const use_fill = !engraving and p.treatment == .color;
        const max_dim: usize = 40;
        const step_x: usize = @max(1, (field.nx - 1 + max_dim - 1) / max_dim);
        const step_y: usize = @max(1, (field.ny - 1 + max_dim - 1) / max_dim);
        const cw = rect.w / @as(f64, @floatFromInt(field.nx - 1));
        const ch = rect.h / @as(f64, @floatFromInt(field.ny - 1));
        var j: usize = 0;
        while (j < field.ny - 1) : (j += step_y) {
            const je = @min(field.ny - 1, j + step_y);
            var i: usize = 0;
            while (i < field.nx - 1) : (i += step_x) {
                const ie = @min(field.nx - 1, i + step_x);
                var sum: f64 = 0;
                var sum_sin: f64 = 0;
                var sum_cos: f64 = 0;
                var cnt: usize = 0;
                var has_mask = false;
                for (j..je + 1) |jj| {
                    for (i..ie + 1) |ii| {
                        if (field.values[jj * field.nx + ii]) |fv| {
                            sum += fv;
                            if (field.periodic) {
                                sum_sin += @sin(fv);
                                sum_cos += @cos(fv);
                            }
                            cnt += 1;
                        } else has_mask = true;
                    }
                }
                const cell_r: s.Rect = .{
                    .x = rect.x + @as(f64, @floatFromInt(i)) * cw,
                    .y = rect.y + @as(f64, @floatFromInt(field.ny - 1 - je)) * ch,
                    .w = @as(f64, @floatFromInt(ie - i)) * cw + 0.35,
                    .h = @as(f64, @floatFromInt(je - j)) * ch + 0.35,
                };
                if (has_mask) {
                    const sr = cm.mapValue(std.math.nan(f64));
                    try drawRect(&b, "masked cell", cell_r, .{ .fill = sr.rgba }, rect);
                    try drawHatch(&b, "mask hatch", cell_r, 3.8, p.get(.muted), 0.3);
                } else if (use_fill and cnt > 0) {
                    const avg = if (field.periodic)
                        std.math.atan2(sum_sin, sum_cos)
                    else
                        sum / @as(f64, @floatFromInt(cnt));
                    const sr = cm.mapValue(avg);
                    try drawRect(&b, "field cell", cell_r, .{ .fill = sr.rgba }, rect);
                }
            }
        }
    }

    // Major / minor isolines: always use dark ink over light-valued opaque colour fills (even on transparent dark-terminal grounds).
    const has_light_fill = !engraving and p.treatment == .color and !field.is_constant and fam == .sequential;
    const iso_col = if (!engraving and p.treatment == .color and !field.periodic)
        (if (p.dark() and !has_light_fill) color.Rgba{ .r = 0.94, .g = 0.95, .b = 0.94, .a = 0.78 } else color.Rgba{ .r = 0.08, .g = 0.11, .b = 0.13, .a = 0.76 })
    else if (has_light_fill and p.dark())
        color.Rgba{ .r = 0.08, .g = 0.11, .b = 0.13, .a = 0.76 }
    else
        p.get(.ink);

    for (field.contours) |pl| {
        if (pl.points.len < 2) continue;
        const pts = try z.alloc(s.Point, pl.points.len);
        for (pl.points, pts) |wp, *sp| sp.* = mapPt(rect, field.domain, wp);
        const lw: f64 = if (pl.major) (if (engraving) 0.95 else 0.75) else (if (engraving) 0.38 else 0.32);
        try b.poly(if (pl.major) "contour major" else "contour minor", pts, false, .{ .stroke = iso_col, .width = lw }, rect);
    }

    // Extrema & saddle markers
    for (field.critical_points) |cp| {
        const sp = mapPt(rect, field.domain, .{ .x = cp.x, .y = cp.y });
        const cls: fs_sci.EquilibriumClass = switch (cp.kind) {
            .minimum => .stable_node,
            .maximum => .unstable_node,
            .saddle => .saddle,
            .flat => .linear_center,
        };
        try drawEquilibriumMarker(&b, sp, cls, p, rect);
    }

    try drawAxes(fs, &b, p, rect, field.domain, "x", "y", tick_sz);
    if (!field.is_constant and (!engraving or p.treatment == .mono)) {
        try drawScalarBar(fs, &b, p, cm, .{ .x = rect.x + rect.w + 10, .y = rect.y, .w = 9, .h = rect.h }, if (field.periodic) "rad" else "f", tick_sz);
    }

    y = rect.y + rect.h + 40;
    try b.line("reg rule", .{ .x = margin, .y = y - 8 }, .{ .x = w - margin, .y = y - 8 }, .{ .stroke = p.get(.reference), .width = 0.45 }, null);
    if (field.is_constant) {
        try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "Constant flat field f(x, y) = {s}; 0 isolines extracted.", .{try fmtNum(z, field.min_val)}), margin, &y, w - 2 * margin, body_sz, .ink);
    } else {
        const summary = try std.fmt.allocPrint(z, "Range [{s}, {s}] · {d} contours · {d} critical pts · {d} masked cells · Equal x/y aspect.", .{
            try fmtNum(z, field.min_val),
            try fmtNum(z, field.max_val),
            field.contours.len,
            field.critical_points.len,
            field.masked_cells,
        });
        try wrapText(fs, &b, p, summary, margin, &y, w - 2 * margin, body_sz, .ink);
        if (field.periodic) {
            try wrapText(fs, &b, p, "Cyclic OKLab map with ±π branch-cut guard (no false cliff isoline).", margin, &y, w - 2 * margin, body_sz - 0.5, .muted);
        }
    }
    b.height = y + margin;
    return .{ .builder = b, .figure = "contour", .equal_aspect = true };
}

fn p_is_mono(p: color.Policy) bool {
    return p.treatment == .mono;
}

pub fn arcLengthMidpoint(pts: []const s.Point) usize {
    if (pts.len <= 2) return if (pts.len >= 2) 1 else 0;
    var total: f64 = 0;
    for (1..pts.len) |i| {
        const dx = pts[i].x - pts[i - 1].x;
        const dy = pts[i].y - pts[i - 1].y;
        total += @sqrt(dx * dx + dy * dy);
    }
    if (total <= 1e-12) return pts.len / 2;
    const half = total * 0.5;
    var acc: f64 = 0;
    for (1..pts.len) |i| {
        const dx = pts[i].x - pts[i - 1].x;
        const dy = pts[i].y - pts[i - 1].y;
        acc += @sqrt(dx * dx + dy * dy);
        if (acc >= half) return i;
    }
    return pts.len - 1;
}

fn drawPhasePanel(fs: *const fonts.Fonts, b: *s.Builder, p: color.Policy, spec: fs_sci.Spec, ode: fs_sci.OdeResult, rect: s.Rect, tick_sz: f64) !void {
    const z = b.allocator();
    // Restrained direction field ticks
    if (spec.direction_field) {
        const nx_t: usize = 15;
        const ny_t: usize = 11;
        const dx = (ode.domain.x_max - ode.domain.x_min) / @as(f64, @floatFromInt(nx_t + 1));
        const dy = (ode.domain.y_max - ode.domain.y_min) / @as(f64, @floatFromInt(ny_t + 1));
        for (1..ny_t + 1) |j| {
            const wy = ode.domain.y_min + dy * @as(f64, @floatFromInt(j));
            for (1..nx_t + 1) |i| {
                const wx = ode.domain.x_min + dx * @as(f64, @floatFromInt(i));
                const v = fs_sci.evalOde(spec, wx, wy);
                const sp = mapPt(rect, ode.domain, .{ .x = wx, .y = wy });
                const mag = @sqrt(v.x * v.x + v.y * v.y);
                if (!std.math.isFinite(mag) or mag < 1e-8) continue;
                const ux = v.x / mag;
                const uy = -v.y / mag;
                const hl: f64 = 4.2;
                try b.line("dir tick", .{ .x = sp.x - hl * ux, .y = sp.y - hl * uy }, .{ .x = sp.x + hl * ux, .y = sp.y + hl * uy }, .{ .stroke = p.get(.grid), .width = 0.45 }, rect);
            }
        }
    }
    // Nullclines f=0 and g=0
    if (spec.nullclines) {
        for (ode.nullcline_x) |pl| {
            if (pl.points.len < 2) continue;
            const pts = try z.alloc(s.Point, pl.points.len);
            for (pl.points, pts) |wp, *sp| sp.* = mapPt(rect, ode.domain, wp);
            try b.poly("nullcline x", pts, false, .{ .stroke = p.get(.reference), .width = 0.65, .dash = &.{ 3.0, 2.0 } }, rect);
        }
        for (ode.nullcline_y) |pl| {
            if (pl.points.len < 2) continue;
            const pts = try z.alloc(s.Point, pl.points.len);
            for (pl.points, pts) |wp, *sp| sp.* = mapPt(rect, ode.domain, wp);
            try b.poly("nullcline y", pts, false, .{ .stroke = p.get(.eigen), .width = 0.65, .dash = &.{ 1.2, 2.0 } }, rect);
        }
    }
    // Integrated trajectories + arc-length midpoint arrowheads (prevents clumping near slow equilibria under RK45)
    for (ode.trajectories) |tr| {
        if (tr.points.len < 2) continue;
        const pts = try z.alloc(s.Point, tr.points.len);
        for (tr.points, pts) |wp, *sp| sp.* = mapPt(rect, ode.domain, wp);
        const col_tr = if (tr.is_separatrix) p.get(.eigen) else p.get(.image);
        const lw: f64 = if (tr.is_separatrix) 1.05 else 0.78;
        try b.poly(if (tr.is_separatrix) "separatrix" else "trajectory", pts, false, .{ .stroke = col_tr, .width = lw }, rect);
        const mid = arcLengthMidpoint(pts);
        if (mid >= 1 and mid < pts.len) {
            try drawArrowHead(b, pts[mid - 1], pts[mid], 4.2, col_tr, rect);
        }
    }
    // Equilibrium markers
    for (ode.equilibria) |eq| {
        const sp = mapPt(rect, ode.domain, .{ .x = eq.x, .y = eq.y });
        try drawEquilibriumMarker(b, sp, eq.class, p, rect);
    }
    try drawAxes(fs, b, p, rect, ode.domain, "x", "y", tick_sz);
}

pub fn resolvePhase(a: std.mem.Allocator, fs: *const fonts.Fonts, spec: fs_sci.Spec, ode: fs_sci.OdeResult, o: Options) !Resolved {
    const screen = o.composition == .terminal or o.composition == .narrow;
    const narrow = o.composition == .narrow or (!screen and o.width_mm <= 90);
    const w: f64 = if (screen) (if (narrow) 420.0 else 750.0) else o.width_mm * 72.0 / 25.4;
    const margin: f64 = if (screen) 20 else if (narrow) 14 else 18;
    const head_sz: f64 = if (screen) 16 else if (narrow) 12.0 else 15.5;
    const body_sz: f64 = if (screen) 9.0 else if (narrow) 6.8 else 7.8;
    const tick_sz: f64 = if (screen) 7.8 else if (narrow) 6.0 else 6.6;

    var b = try s.Builder.init(a, w, 1500, o.policy.background(), .{});
    errdefer b.deinit();
    const z = b.allocator();
    const p = o.policy;

    var y: f64 = margin + head_sz;
    _ = try drawText(fs, &b, p, "heading", spec.title, margin, y, 0, head_sz, .ink);
    y += body_sz * 1.45;
    _ = try drawText(fs, &b, p, "subtitle", try displayMinus(z, spec.formula), margin, y, 1, body_sz, .muted);
    y += 8;
    try b.line("header rule", .{ .x = margin, .y = y }, .{ .x = w - margin, .y = y }, .{ .stroke = p.get(.reference), .width = 0.55 }, null);
    y += 16;

    const avail: s.Rect = .{
        .x = margin + (if (narrow) @as(f64, 28) else 36),
        .y = y + 4,
        .w = w - 2 * margin - (if (narrow) @as(f64, 34) else 44),
        .h = if (narrow) 160 else if (screen) 200 else 192,
    };
    const rect = equalAspectRect(avail, ode.domain);
    try drawPhasePanel(fs, &b, p, spec, ode, rect, tick_sz);

    y = rect.y + rect.h + 40;
    try b.line("reg rule", .{ .x = margin, .y = y - 8 }, .{ .x = w - margin, .y = y - 8 }, .{ .stroke = p.get(.reference), .width = 0.45 }, null);
    try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "Integrator: {s} · {d} total steps · {d} equilibria · {d} trajectories · Equal x/y aspect.", .{ @tagName(ode.integrator), ode.total_steps, ode.equilibria.len, ode.trajectories.len }), margin, &y, w - 2 * margin, body_sz, .ink);
    if (ode.is_hamiltonian) {
        try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "Hamiltonian drift max |ΔH| = {s} (disclosed numerical drift, not physical damping).", .{try fmtNum(z, ode.max_hamiltonian_drift)}), margin, &y, w - 2 * margin, body_sz - 0.3, .muted);
    }
    if (ode.blow_up_count > 0) {
        try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "Disclosed: {d} trajectories terminated early due to domain exit / finite-time blow-up.", .{ode.blow_up_count}), margin, &y, w - 2 * margin, body_sz - 0.3, .ink);
    }
    for (ode.equilibria) |eq| {
        const line = if (@abs(eq.lambda1_im) > 1e-12)
            try std.fmt.allocPrint(z, "({s}, {s}): λ = {s} ± {s}i ({s})", .{ try fmtNum(z, eq.x), try fmtNum(z, eq.y), try fmtNum(z, eq.lambda1_re), try fmtNum(z, @abs(eq.lambda1_im)), eq.nonlinear_note })
        else
            try std.fmt.allocPrint(z, "({s}, {s}): λ₁ = {s}, λ₂ = {s} ({s})", .{ try fmtNum(z, eq.x), try fmtNum(z, eq.y), try fmtNum(z, eq.lambda1_re), try fmtNum(z, eq.lambda2_re), eq.nonlinear_note });
        try wrapText(fs, &b, p, line, margin, &y, w - 2 * margin, body_sz - 0.4, .muted);
    }
    b.height = y + margin;
    return .{ .builder = b, .figure = "phase", .equal_aspect = true };
}

pub fn resolveFieldAtlas(a: std.mem.Allocator, fs: *const fonts.Fonts, spec: fs_sci.Spec, ode: fs_sci.OdeResult, o: Options) !Resolved {
    const screen = o.composition == .terminal or o.composition == .narrow;
    const narrow = o.composition == .narrow or (!screen and o.width_mm <= 90);
    const w: f64 = if (screen) (if (narrow) 420.0 else 750.0) else o.width_mm * 72.0 / 25.4;
    const margin: f64 = if (screen) 20 else if (narrow) 14 else 18;
    const head_sz: f64 = if (screen) 16 else if (narrow) 12.0 else 15.5;
    const body_sz: f64 = if (screen) 9.0 else if (narrow) 6.6 else 7.6;
    const tick_sz: f64 = if (screen) 7.6 else if (narrow) 5.8 else 6.4;

    var b = try s.Builder.init(a, w, 1500, o.policy.background(), .{});
    errdefer b.deinit();
    const z = b.allocator();
    const p = o.policy;

    var y: f64 = margin + head_sz;
    const head_txt = if (narrow) spec.title else try std.fmt.allocPrint(z, "{s}: paired atlas", .{spec.title});
    _ = try drawText(fs, &b, p, "heading", head_txt, margin, y, 0, head_sz, .ink);
    y += body_sz * 1.45;
    _ = try drawText(fs, &b, p, "subtitle", try displayMinus(z, spec.formula), margin, y, 1, body_sz, .muted);
    y += 8;
    try b.line("header rule", .{ .x = margin, .y = y }, .{ .x = w - margin, .y = y }, .{ .stroke = p.get(.reference), .width = 0.55 }, null);
    y += 16;

    const left_pad: f64 = if (narrow) 28 else 34;
    const phase_box: s.Rect = if (narrow)
        .{ .x = margin + left_pad, .y = y + 4, .w = w - 2 * margin - left_pad - 6, .h = 135 }
    else
        .{ .x = margin + left_pad, .y = y + 4, .w = (w - 2 * margin) * 0.50 - left_pad, .h = 158 };
    const phase_rect = equalAspectRect(phase_box, ode.domain);
    try drawPhasePanel(fs, &b, p, spec, ode, phase_rect, tick_sz);

    // Linked right panel (or stacked below on narrow): time series x(t), y(t) or H(t)
    const ts_rect: s.Rect = if (narrow)
        .{ .x = margin + left_pad, .y = phase_rect.y + phase_rect.h + 30, .w = w - 2 * margin - left_pad - 6, .h = 92 }
    else
        .{ .x = phase_box.x + phase_box.w + 38, .y = phase_rect.y, .w = w - margin - (phase_box.x + phase_box.w + 38), .h = phase_rect.h };

    if (ode.atlas_traj) |tr| {
        if (tr.points.len >= 2) {
            const t_lo = tr.ts[0];
            const t_hi = @max(t_lo + 1e-6, tr.ts[tr.ts.len - 1]);
            if (ode.is_hamiltonian and tr.hamiltonian.len == tr.points.len) {
                const h0 = tr.hamiltonian[0];
                var dmin: f64 = std.math.inf(f64);
                var dmax: f64 = -std.math.inf(f64);
                for (tr.hamiltonian) |hv| {
                    const dv = hv - h0;
                    dmin = @min(dmin, dv);
                    dmax = @max(dmax, dv);
                }
                const hd = scales.niceLinearDomain(dmin, dmax, 0.2);
                const hdom: fs_sci.Domain = .{ .x_min = t_lo, .x_max = t_hi, .y_min = hd.lo, .y_max = hd.hi };
                const pts = try z.alloc(s.Point, tr.hamiltonian.len);
                for (tr.ts, tr.hamiltonian, pts) |tv, hv, *sp| sp.* = mapPt(ts_rect, hdom, .{ .x = tv, .y = hv - h0 });
                try b.poly("hamiltonian dH(t)", pts, false, .{ .stroke = p.get(.image), .width = 1.0 }, ts_rect);
                try drawAxes(fs, &b, p, ts_rect, hdom, "t", try std.fmt.allocPrint(z, "ΔH(t) = H(t) − H(0), H(0) = {s}", .{try fmtNum(z, h0)}), tick_sz);
            } else {
                var ymin: f64 = std.math.inf(f64);
                var ymax: f64 = -std.math.inf(f64);
                for (tr.points) |q| {
                    ymin = @min(ymin, @min(q.x, q.y));
                    ymax = @max(ymax, @max(q.x, q.y));
                }
                const yd = scales.niceLinearDomain(ymin, ymax, 0.08);
                const tdom: fs_sci.Domain = .{ .x_min = t_lo, .x_max = t_hi, .y_min = yd.lo, .y_max = yd.hi };
                const pxs = try z.alloc(s.Point, tr.points.len);
                const pys = try z.alloc(s.Point, tr.points.len);
                for (tr.ts, tr.points, pxs, pys) |tv, q, *sx, *sy| {
                    sx.* = mapPt(ts_rect, tdom, .{ .x = tv, .y = q.x });
                    sy.* = mapPt(ts_rect, tdom, .{ .x = tv, .y = q.y });
                }
                try b.poly("series x(t)", pxs, false, .{ .stroke = p.get(.image), .width = 1.0 }, ts_rect);
                try b.poly("series y(t)", pys, false, .{ .stroke = p.get(.eigen), .width = 0.85, .dash = &.{ 3.0, 1.8 } }, ts_rect);
                try drawAxes(fs, &b, p, ts_rect, tdom, "t", "x(t) solid · y(t) dashed", tick_sz);
            }
        }
    }

    y = @max(phase_rect.y + phase_rect.h, ts_rect.y + ts_rect.h) + 40;
    try b.line("reg rule", .{ .x = margin, .y = y - 8 }, .{ .x = w - margin, .y = y - 8 }, .{ .stroke = p.get(.reference), .width = 0.45 }, null);
    try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "Phase plane: equal x/y aspect · Integrator: {s} ({d} steps). Time series uses independent aspect.", .{ @tagName(ode.integrator), ode.total_steps }), margin, &y, w - 2 * margin, body_sz, .ink);
    if (ode.is_hamiltonian) {
        try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "Max Hamiltonian drift |ΔH| = {s}.", .{try fmtNum(z, ode.max_hamiltonian_drift)}), margin, &y, w - 2 * margin, body_sz - 0.3, .muted);
    }
    b.height = y + margin;
    return .{ .builder = b, .figure = "field-atlas", .equal_aspect = true };
}

pub fn parseSpecJson(a: std.mem.Allocator, bytes: []const u8) !fs_sci.Spec {
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, a, bytes, .{ .allocate = .alloc_always });
    if (parsed != .object) return error.InvalidMatrix;
    const obj = parsed.object;
    const kind_s = if (obj.get("kind")) |v| (if (v == .string) v.string else return error.InvalidMatrix) else return error.InvalidMatrix;
    const kind = std.meta.stringToEnum(fs_sci.SpecKind, kind_s) orelse return error.InvalidMatrix;
    var spec: fs_sci.Spec = .{ .kind = kind };
    if (obj.get("family")) |v| {
        if (v == .string) {
            if (kind == .ode) {
                spec.ode_family = std.meta.stringToEnum(fs_sci.OdeFamily, v.string) orelse return error.InvalidMatrix;
            } else {
                spec.scalar_family = std.meta.stringToEnum(fs_sci.ScalarFamily, v.string) orelse return error.InvalidMatrix;
            }
        }
    }
    if (obj.get("title")) |v| if (v == .string) {
        spec.title = v.string;
    };
    if (obj.get("formula")) |v| if (v == .string) {
        spec.formula = v.string;
    };
    if (obj.get("colormap")) |v| if (v == .string) {
        spec.colormap = v.string;
    };
    if (obj.get("periodic")) |v| if (v == .bool) {
        spec.periodic = v.bool;
    };
    if (obj.get("levels")) |v| if (v == .integer) {
        spec.levels = @intCast(@max(0, v.integer));
    };
    if (obj.get("integrator")) |v| if (v == .string) {
        spec.integrator = std.meta.stringToEnum(fs_sci.Integrator, v.string) orelse return error.InvalidMatrix;
    };
    if (obj.get("t_max")) |v| {
        spec.t_max = numVal(v) orelse return error.InvalidMatrix;
    }
    if (obj.get("dt")) |v| {
        spec.dt = numVal(v) orelse return error.InvalidMatrix;
    }
    if (obj.get("nullclines")) |v| if (v == .bool) {
        spec.nullclines = v.bool;
    };
    if (obj.get("direction_field")) |v| if (v == .bool) {
        spec.direction_field = v.bool;
    };
    if (obj.get("domain")) |dv| if (dv == .object) {
        if (dv.object.get("x_min")) |x| spec.domain.x_min = numVal(x) orelse return error.InvalidMatrix;
        if (dv.object.get("x_max")) |x| spec.domain.x_max = numVal(x) orelse return error.InvalidMatrix;
        if (dv.object.get("y_min")) |x| spec.domain.y_min = numVal(x) orelse return error.InvalidMatrix;
        if (dv.object.get("y_max")) |x| spec.domain.y_max = numVal(x) orelse return error.InvalidMatrix;
    };
    if (obj.get("grid")) |gv| if (gv == .object) {
        if (gv.object.get("nx")) |x| if (x == .integer) {
            spec.nx = @intCast(@max(2, x.integer));
        };
        if (gv.object.get("ny")) |x| if (x == .integer) {
            spec.ny = @intCast(@max(2, x.integer));
        };
    };
    if (obj.get("params")) |pv| if (pv == .object) {
        if (pv.object.get("a")) |x| spec.a = numVal(x) orelse spec.a;
        if (pv.object.get("b")) |x| spec.b = numVal(x) orelse spec.b;
        if (pv.object.get("c")) |x| spec.c = numVal(x) orelse spec.c;
        if (pv.object.get("mu")) |x| spec.mu = numVal(x) orelse spec.mu;
        if (pv.object.get("r_mask")) |x| spec.r_mask = numVal(x) orelse spec.r_mask;
    };
    if (obj.get("seeds")) |sv| if (sv == .array) {
        const list = try a.alloc(fs_sci.Pt, sv.array.items.len);
        for (sv.array.items, list) |item, *dst| {
            if (item != .array or item.array.items.len != 2) return error.InvalidMatrix;
            dst.* = .{ .x = numVal(item.array.items[0]) orelse return error.InvalidMatrix, .y = numVal(item.array.items[1]) orelse return error.InvalidMatrix };
        }
        spec.seeds = list;
    };
    if (obj.get("atlas_seed")) |sv| if (sv == .array and sv.array.items.len == 2) {
        spec.atlas_seed = .{ .x = numVal(sv.array.items[0]) orelse spec.atlas_seed.x, .y = numVal(sv.array.items[1]) orelse spec.atlas_seed.y };
    };
    if (obj.get("values")) |vv| if (vv == .array) {
        const list = try a.alloc(?f64, vv.array.items.len);
        for (vv.array.items, list) |item, *dst| {
            dst.* = if (item == .null) null else numVal(item);
        }
        spec.sampled_values = list;
    };
    return spec;
}

fn numVal(v: std.json.Value) ?f64 {
    return switch (v) {
        .float => |f| if (std.math.isFinite(f)) f else null,
        .integer => |i| @as(f64, @floatFromInt(i)),
        else => null,
    };
}
