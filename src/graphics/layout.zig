//! Content and physical composition; backend sees only the resolved scene.
const std = @import("std");
const s = @import("scene.zig");
const f = @import("figure.zig");
const fonts = @import("fonts.zig");
const math = @import("math/layout.zig");
const c = @import("color.zig");
const science = @import("../matrix_science.zig");
const numeric = @import("../numeric_format.zig");
pub const Composition = enum { publication, engraving, terminal, narrow };
pub const Options = struct { composition: Composition = .publication, width_mm: f64 = 180, pixels: usize = 1000, policy: c.Policy = .{} };
pub const View = struct {
    rect: s.Rect,
    domain: f64,
    pub fn map(v: View, p: f.Point) s.Point {
        return .{ .x = v.rect.x + v.rect.w / 2 + p.x * v.rect.w / (2 * v.domain), .y = v.rect.y + v.rect.h / 2 - p.y * v.rect.w / (2 * v.domain) };
    }
};
pub const Resolved = struct {
    builder: s.Builder,
    views: [2]?View,
    composition: Composition,
    pub fn deinit(r: *Resolved) void {
        r.builder.deinit();
    }
};
const Segment = struct { a: s.Point, b: s.Point, weight: f64, solid: bool };
fn text(fs: *const fonts.Fonts, b: *s.Builder, p: c.Policy, id: []const u8, t: []const u8, x: f64, y: f64, font: usize, size: f64) !void {
    _ = try fs.drawText(b, id, t, font, size, .{ .x = x, .y = y }, p.get(.ink));
}
fn displayMinus(a: std.mem.Allocator, s_in: []const u8) ![]const u8 {
    if (std.mem.indexOfScalar(u8, s_in, '-') == null) return s_in;
    return std.mem.replaceOwned(u8, a, s_in, "-", "−");
}
fn conditionLabel(status: []const u8) []const u8 {
    if (std.mem.eql(u8, status, "infinite_condition")) return "singular (infinite)";
    if (std.mem.eql(u8, status, "undefined_condition")) return "undefined (zero matrix)";
    if (std.mem.eql(u8, status, "overflowed_condition")) return "overflowed";
    if (std.mem.eql(u8, status, "underflowed_condition")) return "underflowed";
    if (std.mem.eql(u8, status, "finite")) return "finite";
    return status;
}
fn drawAlignedRow(fs: *const fonts.Fonts, b: *s.Builder, p: c.Policy, sym: []const u8, val_raw: []const u8, x: f64, dec_x: f64, y: f64, size: f64) !void {
    const z = b.allocator();
    const val = try displayMinus(z, val_raw);
    try text(fs, b, p, "scientific note", sym, x, y, 1, size);
    const val_sz = size - 0.3;
    const is_num = val.len > 0 and ((val[0] >= '0' and val[0] <= '9') or std.mem.startsWith(u8, val, "−") or val[0] == '-');
    if (!is_num) {
        // Non-numeric status text (e.g. "singular (infinite)") left-aligns cleanly at the value column.
        try text(fs, b, p, "scientific note", val, dec_x - 4, y, 2, val_sz);
    } else if (std.mem.indexOfScalar(u8, val, '.')) |dot_idx| {
        const int_part = val[0..dot_idx];
        const frac_part = val[dot_idx..];
        const im = try fs.measure(2, int_part, val_sz);
        try text(fs, b, p, "scientific note", int_part, dec_x - im.advance, y, 2, val_sz);
        try text(fs, b, p, "scientific note", frac_part, dec_x, y, 2, val_sz);
    } else if (std.mem.indexOfScalar(u8, val, 'e')) |e_idx| {
        const int_part = val[0..e_idx];
        const exp_part = val[e_idx..];
        const im = try fs.measure(2, int_part, val_sz);
        try text(fs, b, p, "scientific note", int_part, dec_x - im.advance, y, 2, val_sz);
        try text(fs, b, p, "scientific note", exp_part, dec_x, y, 2, val_sz);
    } else {
        const im = try fs.measure(2, val, val_sz);
        try text(fs, b, p, "scientific note", val, dec_x - im.advance, y, 2, val_sz);
    }
}
fn displayScalar(a: std.mem.Allocator, v: f64, concise: bool) ![]const u8 {
    if (!std.math.isFinite(v)) return error.InvalidDisplayNumber;
    const full = try numeric.scalar(a, v);
    if (!concise or v == 0) return displayMinus(a, full);
    var buf: [64]u8 = undefined;
    const g = std.fmt.float.render(&buf, v, .{ .precision = 5 }) catch return displayMinus(a, full);
    if (g.len < full.len) {
        if (std.fmt.parseFloat(f64, g)) |back| {
            if (std.math.isFinite(back) and back != 0 and std.math.signbit(back) == std.math.signbit(v)) {
                const dup = try a.dupe(u8, g);
                return displayMinus(a, dup);
            }
        } else |_| {}
    }
    return displayMinus(a, full);
}

/// Format the human-readable transformation register, independently of scene data.
fn summaryScalar(a: std.mem.Allocator, value: f64, exact: bool) ![]const u8 {
    if (value == 0) return "0";
    if (std.math.isNan(value)) return "undefined";
    if (std.math.isInf(value)) return if (value < 0) "−∞" else "∞";
    if (exact or nearDisplayBoundary(@abs(value), std.math.floatMax(f64)))
        return summaryExact(a, value);

    var scientific: [64]u8 = undefined;
    const exponent_text = try std.fmt.float.render(&scientific, value, .{ .precision = 7 });
    const e = std.mem.indexOfScalar(u8, exponent_text, 'e').?;
    const exponent = try std.fmt.parseInt(i32, exponent_text[e + 1 ..], 10);
    var decimal: [64]u8 = undefined;
    const raw = if (exponent >= -3 and exponent < 7)
        try std.fmt.float.render(&decimal, value, .{ .mode = .decimal, .precision = @intCast(7 - exponent) })
    else
        exponent_text;
    const exp_start = std.mem.indexOfScalar(u8, raw, 'e') orelse raw.len;
    const mantissa = raw[0..exp_start];
    const trimmed = if (std.mem.indexOfScalar(u8, mantissa, '.') != null)
        std.mem.trimEnd(u8, std.mem.trimEnd(u8, mantissa, "0"), ".")
    else
        mantissa;
    var buf: [64]u8 = undefined;
    const short = try std.fmt.bufPrint(&buf, "{s}{s}", .{ trimmed, raw[exp_start..] });
    const displayed = try std.fmt.parseFloat(f64, short);
    if (displayed == 0 or !std.math.isFinite(displayed))
        return summaryExact(a, value);
    return std.mem.replaceOwned(u8, a, short, "-", "−");
}

fn summaryExact(a: std.mem.Allocator, value: f64) ![]const u8 {
    const full = try numeric.scalar(a, value);
    if (std.mem.indexOfScalar(u8, full, '-') == null) return full;
    defer a.free(full);
    return std.mem.replaceOwned(u8, a, full, "-", "−");
}

fn nearDisplayBoundary(value: f64, boundary: f64) bool {
    return @abs(value - boundary) <= @max(@abs(value), @abs(boundary)) * 1e-7;
}

test "transformation summary formatting protects diagnostic boundaries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("1.57674", try summaryScalar(a, 1.5767399999999998, false));
    try std.testing.expectEqualStrings("0.42326", try summaryScalar(a, 0.42325999999999986, false));
    try std.testing.expectEqualStrings("0", try summaryScalar(a, -0.0, false));
    try std.testing.expectEqualStrings("−1e−15", try summaryScalar(a, -1e-15, false));
    try std.testing.expectEqualStrings("1e100", try summaryScalar(a, 1e100, false));
    try std.testing.expectEqualStrings("undefined", try summaryScalar(a, std.math.nan(f64), false));
    try std.testing.expectEqualStrings("∞", try summaryScalar(a, std.math.inf(f64), false));
    try std.testing.expectEqualStrings("−∞", try summaryScalar(a, -std.math.inf(f64), false));
    const below = 0.9999999999999999;
    try std.testing.expect(nearDisplayBoundary(below, 1));
    try std.testing.expectEqual(below, try std.fmt.parseFloat(f64, try summaryScalar(a, below, true)));
    const subnormal = std.math.floatTrueMin(f64);
    try std.testing.expectEqual(subnormal, try std.fmt.parseFloat(f64, try std.mem.replaceOwned(u8, a, try summaryScalar(a, subnormal, false), "−", "-")));
    const largest = std.math.floatMax(f64);
    try std.testing.expectEqual(largest, try std.fmt.parseFloat(f64, try summaryScalar(a, largest, false)));
}
fn mapped(b: *s.Builder, id: []const u8, view: View, pts: []const f.Point, closed: bool, style: s.Style) !void {
    var stack_buf: [257]s.Point = undefined;
    const heap_buf = if (pts.len > stack_buf.len) try b.arena.child_allocator.alloc(s.Point, pts.len) else null;
    defer if (heap_buf) |buf| b.arena.child_allocator.free(buf);
    const q = heap_buf orelse stack_buf[0..pts.len];
    for (pts, q) |p, *o| o.* = view.map(p);
    try b.poly(id, q, closed, style, view.rect);
}
fn arrow(b: *s.Builder, id: []const u8, p: s.Point, q: s.Point, color: s.Rgba, width: f64, clip: s.Rect) !void {
    try b.line(id, p, q, .{ .stroke = color, .width = width }, clip);
    const dx = q.x - p.x;
    const dy = q.y - p.y;
    const len = @sqrt(dx * dx + dy * dy);
    if (len < 2) return;
    const h = @min(5, len / 3);
    const ux = dx / len;
    const uy = dy / len;
    try b.poly(id, &.{ .{ .x = q.x - h * ux + 2 * uy, .y = q.y - h * uy - 2 * ux }, q, .{ .x = q.x - h * ux - 2 * uy, .y = q.y - h * uy + 2 * ux } }, false, .{ .stroke = color, .width = width }, clip);
}
fn marker(b: *s.Builder, id: []const u8, p: s.Point, square: bool, color: s.Rgba, clip: s.Rect) !void {
    if (square) {
        try b.poly(id, &.{ .{ .x = p.x - 2, .y = p.y - 2 }, .{ .x = p.x + 2, .y = p.y - 2 }, .{ .x = p.x + 2, .y = p.y + 2 }, .{ .x = p.x - 2, .y = p.y + 2 } }, true, .{ .stroke = color, .width = 0.65 }, clip);
    } else {
        var pts: [17]s.Point = undefined;
        for (&pts, 0..) |*q, i| {
            const t = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / 16;
            q.* = .{ .x = p.x + 2.2 * @cos(t), .y = p.y + 2.2 * @sin(t) };
        }
        try b.poly(id, &pts, true, .{ .stroke = color, .width = 0.65 }, clip);
    }
}
fn rectsOverlap(a: s.Rect, b: s.Rect, pad: f64) bool {
    return a.x < b.x + b.w + pad and a.x + a.w + pad > b.x and a.y < b.y + b.h + pad and a.y + a.h + pad > b.y;
}
fn pointInRect(p: s.Point, r: s.Rect) bool {
    return p.x >= r.x and p.x <= r.x + r.w and p.y >= r.y and p.y <= r.y + r.h;
}
fn orient(a: s.Point, b: s.Point, q: s.Point) f64 {
    return (b.x - a.x) * (q.y - a.y) - (b.y - a.y) * (q.x - a.x);
}
fn segsIntersect(a: s.Point, b: s.Point, q: s.Point, d: s.Point) bool {
    const o1 = orient(a, b, q);
    const o2 = orient(a, b, d);
    const o3 = orient(q, d, a);
    const o4 = orient(q, d, b);
    if (((o1 > 0 and o2 < 0) or (o1 < 0 and o2 > 0)) and ((o3 > 0 and o4 < 0) or (o3 < 0 and o4 > 0))) return true;
    const on = struct {
        fn check(u: s.Point, v: s.Point, w: s.Point) bool {
            return w.x <= @max(u.x, v.x) and w.x >= @min(u.x, v.x) and w.y <= @max(u.y, v.y) and w.y >= @min(u.y, v.y);
        }
    }.check;
    if (o1 == 0 and on(a, b, q)) return true;
    if (o2 == 0 and on(a, b, d)) return true;
    if (o3 == 0 and on(q, d, a)) return true;
    if (o4 == 0 and on(q, d, b)) return true;
    return false;
}
fn segmentHitsRect(a: s.Point, b: s.Point, r: s.Rect) bool {
    if (pointInRect(a, r) or pointInRect(b, r)) return true;
    const tl: s.Point = .{ .x = r.x, .y = r.y };
    const tr: s.Point = .{ .x = r.x + r.w, .y = r.y };
    const br: s.Point = .{ .x = r.x + r.w, .y = r.y + r.h };
    const bl: s.Point = .{ .x = r.x, .y = r.y + r.h };
    return segsIntersect(a, b, tl, tr) or segsIntersect(a, b, tr, br) or segsIntersect(a, b, br, bl) or segsIntersect(a, b, bl, tl);
}
fn pointInQuad(p: s.Point, q0: s.Point, q1: s.Point, q2: s.Point, q3: s.Point) bool {
    const o0 = orient(q0, q1, p);
    const o1 = orient(q1, q2, p);
    const o2 = orient(q2, q3, p);
    const o3 = orient(q3, q0, p);
    const has_neg = (o0 < 0) or (o1 < 0) or (o2 < 0) or (o3 < 0);
    const has_pos = (o0 > 0) or (o1 > 0) or (o2 > 0) or (o3 > 0);
    return !(has_neg and has_pos);
}
fn equalSingular(m: f.Model) bool {
    return std.mem.startsWith(u8, m.singular_note, "Equal") or std.mem.startsWith(u8, m.singular_note, "equal");
}
const PlotResult = struct { lattice_clipped: bool };
fn plot(b: *s.Builder, fs: *const fonts.Fonts, m: f.Model, v: View, transformed: bool, overlay: bool, p: c.Policy, size: f64, engraving: bool) !PlotResult {
    const grid: s.Style = .{ .stroke = p.get(.grid), .width = 0.35 };
    const ref: s.Style = .{ .stroke = p.get(.reference), .width = 0.7, .dash = &.{ 2.0, 2.0 } };
    const image: s.Style = .{ .stroke = p.get(.image), .width = if (engraving) 0.7 else 1.05 };
    const scratch = b.arena.child_allocator;
    var obstacles: std.ArrayList(Segment) = .empty;
    defer obstacles.deinit(scratch);
    var lattice_clipped = false;
    // Reference and image share one world coordinate system. Clipped lattice is disclosed when actually clipped.
    for (0..7) |i| {
        const k = (@as(f64, @floatFromInt(i)) - 3) / 2;
        const pts = [_]f.Point{ .{ .x = k, .y = -1.5 }, .{ .x = k, .y = 1.5 } };
        const horiz = [_]f.Point{ .{ .x = -1.5, .y = k }, .{ .x = 1.5, .y = k } };
        try mapped(b, "reference lattice", v, &pts, false, grid);
        try mapped(b, "reference lattice", v, &horiz, false, grid);
        if (transformed) {
            var t: [2]f.Point = undefined;
            var u: [2]f.Point = undefined;
            for (0..2) |j| {
                t[j] = try m.apply(pts[j]);
                u[j] = try m.apply(horiz[j]);
                const mt = v.map(t[j]);
                const mu = v.map(u[j]);
                if (m.unit_area != null and m.unit_area.? > 1e-6) {
                    if (mt.x < v.rect.x - 0.5 or mt.x > v.rect.x + v.rect.w + 0.5 or mt.y < v.rect.y - 0.5 or mt.y > v.rect.y + v.rect.h + 0.5) lattice_clipped = true;
                    if (mu.x < v.rect.x - 0.5 or mu.x > v.rect.x + v.rect.w + 0.5 or mu.y < v.rect.y - 0.5 or mu.y > v.rect.y + v.rect.h + 0.5) lattice_clipped = true;
                }
            }
            try mapped(b, "transformed lattice", v, &t, false, .{ .stroke = p.get(.image), .width = 0.35, .dash = &.{ 0.7, 1.8 } });
            try mapped(b, "transformed lattice", v, &u, false, .{ .stroke = p.get(.image), .width = 0.35, .dash = &.{ 0.7, 1.8 } });
            try obstacles.append(scratch, .{ .a = v.map(t[0]), .b = v.map(t[1]), .weight = 2.0, .solid = false });
            try obstacles.append(scratch, .{ .a = v.map(u[0]), .b = v.map(u[1]), .weight = 2.0, .solid = false });
        }
    }
    const axis: s.Style = .{ .stroke = p.get(.muted), .width = 0.45 };
    const x0 = v.map(.{ .x = -v.domain, .y = 0 });
    const x1 = v.map(.{ .x = v.domain, .y = 0 });
    const y0 = v.map(.{ .x = 0, .y = -v.domain * v.rect.h / v.rect.w });
    const y1 = v.map(.{ .x = 0, .y = v.domain * v.rect.h / v.rect.w });
    try mapped(b, "x axis", v, &.{ .{ .x = -v.domain, .y = 0 }, .{ .x = v.domain, .y = 0 } }, false, axis);
    try mapped(b, "y axis", v, &.{ .{ .x = 0, .y = -v.domain * v.rect.h / v.rect.w }, .{ .x = 0, .y = v.domain * v.rect.h / v.rect.w } }, false, axis);
    try obstacles.append(scratch, .{ .a = x0, .b = x1, .weight = 14.0, .solid = true });
    try obstacles.append(scratch, .{ .a = y0, .b = y1, .weight = 14.0, .solid = true });
    var cell_pts: [4]s.Point = undefined;
    if (transformed) {
        const cell = [_]f.Point{ .{ .x = 0, .y = 0 }, m.basis[0], try m.apply(.{ .x = 1, .y = 1 }), m.basis[1] };
        for (cell, &cell_pts) |cp, *op| op.* = v.map(cp);
        try mapped(b, "image unit cell", v, &cell, true, .{ .fill = p.get(.area) });
    }
    if (transformed and engraving) {
        for (1..17) |i| {
            const t = @as(f64, @floatFromInt(i)) / 17;
            const p0 = try m.apply(.{ .x = t, .y = 0 });
            const p1 = try m.apply(.{ .x = t, .y = 1 });
            try mapped(b, "engraved unit-area hatch", v, &.{ p0, p1 }, false, .{ .stroke = p.get(.reference), .width = 0.25 });
        }
    }
    try mapped(b, "unit reference circle", v, &m.reference_circle, true, if (transformed or overlay) ref else image);
    for (0..m.reference_circle.len - 1) |i| {
        try obstacles.append(scratch, .{ .a = v.map(m.reference_circle[i]), .b = v.map(m.reference_circle[i + 1]), .weight = 6.0, .solid = !(transformed or overlay) });
    }
    if (transformed) {
        try mapped(b, "transformed unit circle", v, &m.image_circle.?, true, image);
        for (0..m.image_circle.?.len - 1) |i| {
            try obstacles.append(scratch, .{ .a = v.map(m.image_circle.?[i]), .b = v.map(m.image_circle.?[i + 1]), .weight = 22.0, .solid = true });
        }
    }
    if (transformed and !equalSingular(m)) for (m.singular_output) |q| {
        const qa = v.map(.{ .x = -q.x, .y = -q.y });
        const qb = v.map(q);
        try mapped(b, "stored SVD principal diameter", v, &.{ .{ .x = -q.x, .y = -q.y }, q }, false, .{ .stroke = p.get(.reference), .width = 0.6, .dash = &.{ 4, 2, 0.7, 2 } });
        try obstacles.append(scratch, .{ .a = qa, .b = qb, .weight = 10.0, .solid = true });
    };
    if (transformed) for (m.eigen_directions) |ep| {
        if (ep) |q| {
            const ea: f.Point = .{ .x = -q.x * v.domain, .y = -q.y * v.domain };
            const eb: f.Point = .{ .x = q.x * v.domain, .y = q.y * v.domain };
            try mapped(b, "real right eigenvector line", v, &.{ ea, eb }, false, .{ .stroke = p.get(.eigen), .width = 0.65, .dash = &.{ 5, 2 } });
            try obstacles.append(scratch, .{ .a = v.map(ea), .b = v.map(eb), .weight = 20.0, .solid = true });
        }
    };
    const zero = v.map(.{ .x = 0, .y = 0 });
    var ends: [2]s.Point = undefined;
    for (0..2) |i| {
        const q = if (transformed) m.basis[i] else if (i == 0) f.Point{ .x = 1, .y = 0 } else f.Point{ .x = 0, .y = 1 };
        const end = v.map(q);
        ends[i] = end;
        try arrow(b, if (i == 0) "basis column 1" else "basis column 2", zero, end, p.get(.image), if (i == 0) 1.1 else 0.85, v.rect);
        try marker(b, "basis endpoint", end, i == 1, p.get(.image), v.rect);
        try obstacles.append(scratch, .{ .a = zero, .b = end, .weight = 18.0, .solid = true });
    }
    // Corresponding marked points reveal coincident circles without artificial displacement.
    for ([_]usize{ 24, 88, 152, 216 }) |i| {
        const q = if (transformed) m.image_circle.?[i] else m.reference_circle[i];
        try marker(b, "corresponding circle sample", v.map(q), false, p.get(.image), v.rect);
    }
    // Draw axis labels and ticks BEFORE basis label placement so their exact glyph boxes are avoided.
    // Give `y` label generous clearance above the top unit-circle endpoint so `e₂` never feels snug.
    const one = v.map(.{ .x = 1, .y = 0 });
    if (one.x < v.rect.x + v.rect.w - 8) try text(fs, b, p, "unit tick", "1", one.x - 2, zero.y + 11, 2, size - 1);
    try text(fs, b, p, "x label", "x", v.rect.x + v.rect.w - 8, zero.y - 5, 0, size);
    try text(fs, b, p, "y label", "y", zero.x + 8, v.rect.y + 8, 0, size);
    try text(fs, b, p, "origin", "0", zero.x - 8, zero.y + 11, 2, size - 1);
    // Geometry-aware basis label placement: score candidate boxes around each vector tip.
    // Special case: when both transformed basis vectors collapse to the same point (e.g. zero matrix),
    // emit a single combined label clear of the axes instead of colliding A e₁ and A e₂.
    const dx01 = ends[0].x - ends[1].x;
    const dy01 = ends[0].y - ends[1].y;
    if (transformed and (dx01 * dx01 + dy01 * dy01) < 1.0) {
        const combined = "A e₁ = A e₂ = 0";
        const cm = try fs.measure(0, combined, size);
        const cx = @min(v.rect.x + v.rect.w - cm.advance - 4, ends[0].x + 8);
        const cy = @max(v.rect.y + 14, ends[0].y - 10);
        try text(fs, b, p, "basis label", combined, cx, cy, 0, size);
        return .{ .lattice_clipped = lattice_clipped };
    }
    const Candidate = struct { x: f64, y: f64, score: f64, solid_hits: usize };
    const radii = [_]f64{ 5.0, 9.0, 14.0, 20.0, 27.0 };
    for (0..2) |i| {
        const end = ends[i];
        const label = if (transformed) (if (i == 0) "A e₁" else "A e₂") else (if (i == 0) "e₁" else "e₂");
        const tm = try fs.measure(0, label, size);
        const tw = tm.x1 - tm.x0;
        const th = tm.y1 - tm.y0;
        var best: ?Candidate = null;
        for (radii) |rad| {
            for (0..12) |step| {
                const angle = 2 * std.math.pi * @as(f64, @floatFromInt(step)) / 12.0;
                const cx = end.x + @cos(angle) * rad;
                const cy = end.y + @sin(angle) * rad;
                // Anchor box from candidate point away from the tip along (cos, sin).
                const lx = cx - (if (@cos(angle) < -0.15) tm.x1 else if (@cos(angle) > 0.15) tm.x0 else (tm.x0 + tm.x1) / 2);
                const ly = cy - (if (@sin(angle) < -0.15) tm.y1 else if (@sin(angle) > 0.15) tm.y0 else (tm.y0 + tm.y1) / 2);
                const r: s.Rect = .{ .x = lx + tm.x0, .y = ly + tm.y0, .w = tw, .h = th };
                if (r.x < v.rect.x + 2 or r.y < v.rect.y + 3 or r.x + r.w > v.rect.x + v.rect.w - 2 or r.y + r.h > v.rect.y + v.rect.h - 2) continue;
                var text_collision = false;
                for (b.texts.items) |prior| {
                    if (rectsOverlap(r, prior.bounds, 2.5)) {
                        text_collision = true;
                        break;
                    }
                }
                if (text_collision) continue;
                const padded: s.Rect = .{ .x = r.x - 1.5, .y = r.y - 1.5, .w = r.w + 3.0, .h = r.h + 3.0 };
                var score: f64 = rad * 0.45;
                var solid_hits: usize = 0;
                for (obstacles.items) |seg| {
                    if (segmentHitsRect(seg.a, seg.b, padded)) {
                        score += seg.weight;
                        if (seg.solid) solid_hits += 1;
                    }
                }
                // Penalize sitting inside the endpoint markers (generous clearance for square e₂ marker).
                for (ends) |ep| {
                    const mbox: s.Rect = .{ .x = ep.x - 5.5, .y = ep.y - 5.5, .w = 11, .h = 11 };
                    if (rectsOverlap(padded, mbox, 0)) {
                        score += 38.0;
                        solid_hits += 1;
                    }
                }
                // Penalize placing labels inside the transformed unit cell (stronger for engraved hatching).
                if (transformed) {
                    const center: s.Point = .{ .x = r.x + r.w / 2, .y = r.y + r.h / 2 };
                    if (pointInQuad(center, cell_pts[0], cell_pts[1], cell_pts[2], cell_pts[3])) {
                        score += if (engraving) 45.0 else 12.0;
                        if (engraving) solid_hits += 1;
                    }
                }
                if (best == null or score < best.?.score) {
                    best = .{ .x = lx, .y = ly, .score = score, .solid_hits = solid_hits };
                }
            }
        }
        if (best) |chosen| {
            // Subtle paper-matched halo ONLY on opaque backgrounds when solid geometry still intersects.
            if (chosen.solid_hits > 0 and p.ground != .transparent) {
                const bg = p.background();
                const hr: s.Rect = .{ .x = chosen.x + tm.x0 - 1.5, .y = chosen.y + tm.y0 - 1.2, .w = tw + 3.0, .h = th + 2.4 };
                try b.poly("basis label halo", &.{ .{ .x = hr.x, .y = hr.y }, .{ .x = hr.x + hr.w, .y = hr.y }, .{ .x = hr.x + hr.w, .y = hr.y + hr.h }, .{ .x = hr.x, .y = hr.y + hr.h } }, true, .{ .fill = .{ .r = bg.r, .g = bg.g, .b = bg.b, .a = 0.88 } }, v.rect);
            }
            try text(fs, b, p, "basis label", label, chosen.x, chosen.y, 0, size);
        } else {
            b.omitted_basis_labels += 1;
        }
    }
    return .{ .lattice_clipped = lattice_clipped };
}
fn wrap(fs: *const fonts.Fonts, b: *s.Builder, p: c.Policy, t: []const u8, x: f64, y: *f64, width: f64, size: f64) !void {
    const scratch = b.arena.child_allocator;
    var raw = std.mem.tokenizeScalar(u8, t, ' ');
    // Group "symbol = value" into atomic units so line breaks never fall between "=" and its value.
    var atoms: std.ArrayList([]const u8) = .empty;
    defer {
        for (atoms.items) |it| scratch.free(it);
        atoms.deinit(scratch);
    }
    var pending: std.ArrayList(u8) = .empty;
    defer pending.deinit(scratch);
    var join_next = false;
    while (raw.next()) |word| {
        if (std.mem.eql(u8, word, "=")) {
            if (pending.items.len > 0) try pending.append(scratch, ' ');
            try pending.appendSlice(scratch, word);
            join_next = true;
            continue;
        }
        if (join_next) {
            try pending.append(scratch, ' ');
            try pending.appendSlice(scratch, word);
            try atoms.append(scratch, try scratch.dupe(u8, pending.items));
            pending.clearRetainingCapacity();
            join_next = false;
            continue;
        }
        if (pending.items.len > 0) {
            try atoms.append(scratch, try scratch.dupe(u8, pending.items));
            pending.clearRetainingCapacity();
        }
        try pending.appendSlice(scratch, word);
    }
    if (pending.items.len > 0) try atoms.append(scratch, try scratch.dupe(u8, pending.items));

    var line: std.ArrayList(u8) = .empty;
    defer line.deinit(scratch);
    var proposed: std.ArrayList(u8) = .empty;
    defer proposed.deinit(scratch);
    for (atoms.items) |word| {
        proposed.clearRetainingCapacity();
        try proposed.appendSlice(scratch, line.items);
        if (line.items.len > 0) try proposed.append(scratch, ' ');
        try proposed.appendSlice(scratch, word);
        const tm = try fs.measure(1, proposed.items, size);
        if (tm.advance > width and line.items.len > 0) {
            try text(fs, b, p, "scientific note", line.items, x, y.*, 1, size);
            y.* += size * 1.4;
            line.clearRetainingCapacity();
        }
        if (line.items.len > 0) try line.append(scratch, ' ');
        try line.appendSlice(scratch, word);
    }
    if (line.items.len > 0) {
        try text(fs, b, p, "scientific note", line.items, x, y.*, 1, size);
        y.* += size * 1.4;
    }
}
pub fn resolve(a: std.mem.Allocator, fs: *const fonts.Fonts, m: f.Model, r: science.Result, o: Options) !Resolved {
    const screen = o.composition == .terminal or o.composition == .narrow;
    const narrow = o.composition == .narrow or (!screen and o.width_mm == 85);
    const wide_print = !screen and !narrow;
    const w: f64 = if (screen) (if (narrow) 420.0 else 750.0) else o.width_mm * 72 / 25.4;
    const h: f64 = if (narrow) 280 else if (screen) 320 else 300;
    var out: Resolved = .{ .builder = try s.Builder.init(a, w, 1500, o.policy.background(), .{}), .views = .{ null, null }, .composition = o.composition };
    errdefer out.deinit();
    const b = &out.builder;
    const p = o.policy;
    const z = b.allocator();
    const size: f64 = if (o.composition == .narrow) 11.5 else if (screen) 11.0 else 8.5;
    const note_size: f64 = if (o.composition == .narrow) 10.75 else if (screen) 10.0 else 8.0;
    const margin: f64 = if (screen) 24 else 16;
    try text(fs, b, p, "heading", "Linear transformation", margin, margin + 12, 0, if (screen) 22 else 17);
    const s00 = try displayMinus(z, try numeric.scalar(z, m.matrix[0][0]));
    const s01 = try displayMinus(z, try numeric.scalar(z, m.matrix[0][1]));
    const s10 = try displayMinus(z, try numeric.scalar(z, m.matrix[1][0]));
    const s11 = try displayMinus(z, try numeric.scalar(z, m.matrix[1][1]));
    var top: f64 = 75;
    if (!screen) {
        // Always compose a real 2x2 bracketed matrix A on publication plates.
        // For long finite decimals (>10 chars), display concise rounded entries with explicit JSON disclosure.
        const long_entry = s00.len > 10 or s01.len > 10 or s10.len > 10 or s11.len > 10;
        const d00 = if (long_entry) try displayScalar(z, m.matrix[0][0], true) else s00;
        const d01 = if (long_entry) try displayScalar(z, m.matrix[0][1], true) else s01;
        const d10 = if (long_entry) try displayScalar(z, m.matrix[1][0], true) else s10;
        const d11 = if (long_entry) try displayScalar(z, m.matrix[1][1], true) else s11;
        const r0 = [_]math.Expr{ .{ .atom = .{ .text = d00, .style = .number } }, .{ .atom = .{ .text = d01, .style = .number } } };
        const r1 = [_]math.Expr{ .{ .atom = .{ .text = d10, .style = .number } }, .{ .atom = .{ .text = d11, .style = .number } } };
        const rows = [_][]const math.Expr{ &r0, &r1 };
        const mat_expr: math.Expr = .{ .row = &.{ .{ .atom = .{ .text = "A", .style = .italic } }, .{ .atom = .{ .text = "=", .style = .symbol } }, .{ .matrix = .{ .rows = &rows, .col_gap = 0.85, .row_gap = 0.25 } } } };
        const mb = try fs.drawMath(b, "matrix entries", mat_expr, 9.5, .{ .x = margin, .y = margin + 35 }, p.get(.ink));
        if (long_entry) {
            try text(fs, b, p, "matrix precision note", "Displayed entries rounded for header fit; exact binary64 retained in scene JSON.", margin + mb.width + 10, margin + 35, 1, note_size - 0.8);
        }
        top = @max(88.0, margin + 35 + mb.descent + 16);
    } else {
        const matrix = try std.fmt.allocPrint(z, "A = [ {s}  {s} ; {s}  {s} ]", .{ s00, s01, s10, s11 });
        const matmetric = try fs.measure(2, matrix, size);
        if (matmetric.advance <= w - 2 * margin) try text(fs, b, p, "matrix entries", matrix, margin, margin + 30, 2, size) else {
            try text(fs, b, p, "matrix label", "A: exact binary64 entries", margin, margin + 30, 1, size);
            for (0..2) |i| {
                const row = try std.fmt.allocPrint(z, "{s}  {s}", .{ try numeric.scalar(z, m.matrix[i][0]), try numeric.scalar(z, m.matrix[i][1]) });
                try text(fs, b, p, "matrix row", row, margin, margin + 44 + @as(f64, @floatFromInt(i)) * 12, 2, size - 1);
            }
        }
        top = if (matmetric.advance <= w - 2 * margin) (if (screen and !narrow) @as(f64, 87) else 75) else 99;
    }
    var register_y: f64 = 0;
    var lattice_clipped = false;
    if (m.image_circle != null) {
        if (narrow) {
            const side = w - 2 * margin - 12;
            const v: View = .{ .rect = .{ .x = margin + 6, .y = top, .w = side, .h = side * m.extents[1] / m.extents[0] }, .domain = m.extents[0] };
            out.views[0] = v;
            const pr = try plot(b, fs, m, v, true, true, p, if (screen) 11.0 else size, o.composition == .engraving);
            lattice_clipped = pr.lattice_clipped;
            register_y = top + side * m.extents[1] / m.extents[0] + 23;
        } else {
            const gap: f64 = if (screen) 42 else 28;
            const side = (w - 2 * margin - gap) / 2;
            for (0..2) |i| {
                const x = margin + @as(f64, @floatFromInt(i)) * (side + gap);
                const v: View = .{ .rect = .{ .x = x, .y = top, .w = side, .h = side * m.extents[1] / m.extents[0] }, .domain = m.extents[0] };
                out.views[i] = v;
                try text(fs, b, p, "view title", if (i == 0) "I  /  reference space" else "A  /  image space", x, top - 10, 1, size);
                const pr = try plot(b, fs, m, v, i == 1, false, p, if (screen) 11.0 else size, o.composition == .engraving);
                if (i == 1) lattice_clipped = pr.lattice_clipped;
            }
            register_y = top + side * m.extents[1] / m.extents[0] + 24;
        }
    } else {
        register_y = top + 12;
        try wrap(fs, b, p, m.geometry_status, margin, &register_y, w - 2 * margin, size + 0.5);
        register_y += 15;
    }
    try b.line("register rule", .{ .x = margin, .y = register_y - 12 }, .{ .x = w - margin, .y = register_y - 12 }, .{ .stroke = p.get(.reference), .width = 0.45 }, null);
    const v = r.results;
    const d = v.determinant.?;
    // Use exact values on both sides of a close rank comparison.
    const exact_rank = nearDisplayBoundary(v.singular_values[0], v.rank_threshold) or
        nearDisplayBoundary(v.singular_values[1], v.rank_threshold);
    const sigma_1 = try summaryScalar(z, v.singular_values[0], exact_rank);
    const sigma_2 = try summaryScalar(z, v.singular_values[1], exact_rank);
    const threshold = try summaryScalar(z, v.rank_threshold, exact_rank);
    const determinant = if (d.value) |q| try summaryScalar(z, q, false) else d.status;
    const condition = if (v.condition.value) |q| try summaryScalar(z, q, nearDisplayBoundary(q, 1)) else conditionLabel(v.condition.status);
    const log_det = if (d.log_abs) |q| try summaryScalar(z, q, false) else "undefined";
    const orientation = if (d.sign < 0) "orientation reversed" else if (d.sign > 0) "orientation preserved" else "computed zero determinant";
    const orientation_short = if (d.sign < 0) "reversed" else if (d.sign > 0) "preserved" else "computed zero";
    const below_res = if (m.image_circle != null) blk: {
        const active_view = out.views[1] orelse out.views[0].?;
        const pixel_minor = v.singular_values[1] * active_view.rect.w / (2 * active_view.domain) * @as(f64, @floatFromInt(o.pixels)) / w;
        break :blk v.singular_values[1] > 0 and pixel_minor < 0.75;
    } else false;

    if (wide_print) {
        // Balanced two-column register for 180 mm plates:
        // Left column: shared decimal-aligned numerical table. Right column: key & mathematical disclosures.
        const col_gap: f64 = 24;
        const col_w = (w - 2 * margin - col_gap) / 2;
        const right_x = margin + col_w + col_gap;
        var left_y = register_y;
        var right_y = register_y;
        const dec_x = margin + 66;
        const row_h = note_size * 1.48;

        try drawAlignedRow(fs, b, p, "σ₁", sigma_1, margin, dec_x, left_y, note_size);
        left_y += row_h;
        try drawAlignedRow(fs, b, p, "σ₂", sigma_2, margin, dec_x, left_y, note_size);
        left_y += row_h;
        try drawAlignedRow(fs, b, p, "det A", determinant, margin, dec_x, left_y, note_size);
        left_y += row_h;
        if (d.value == null) {
            try wrap(fs, b, p, try std.fmt.allocPrint(z, "Determinant sign {d}; log |det A| = {s}.", .{ d.sign, log_det }), margin, &left_y, col_w, note_size - 0.5);
        }
        try drawAlignedRow(fs, b, p, "rank", try std.fmt.allocPrint(z, "{d}", .{v.numerical_rank}), margin, dec_x, left_y, note_size);
        try text(fs, b, p, "scientific note", try std.fmt.allocPrint(z, "(tol {s})", .{threshold}), dec_x + 12, left_y, 1, note_size - 0.8);
        left_y += row_h;
        try drawAlignedRow(fs, b, p, "κ₂(A)", condition, margin, dec_x, left_y, note_size);
        left_y += row_h;
        if (v.eigen) |e| {
            for (e.eigenvalues, 0..) |ev, i| {
                const sub = if (i == 0) "₁" else "₂";
                const sym = try std.fmt.allocPrint(z, "λ{s}", .{sub});
                const value = if (ev.imag == 0)
                    try summaryScalar(z, ev.real, false)
                else
                    try std.fmt.allocPrint(z, "{s} {s} {s}i", .{ try summaryScalar(z, ev.real, false), if (ev.imag < 0) "−" else "+", try summaryScalar(z, @abs(ev.imag), false) });
                if (ev.imag == 0) {
                    try drawAlignedRow(fs, b, p, sym, value, margin, dec_x, left_y, note_size);
                    left_y += row_h;
                } else {
                    try wrap(fs, b, p, try std.fmt.allocPrint(z, "{s} = {s}", .{ sym, value }), margin, &left_y, col_w, note_size);
                }
                try wrap(fs, b, p, try std.fmt.allocPrint(z, "residual {s}", .{try summaryScalar(z, e.residuals[i], false)}), dec_x, &left_y, col_w - (dec_x - margin), note_size - 0.9);
            }
        }
        if (m.image_circle != null and d.value != null) {
            const orient_cap = if (d.sign < 0) "Orientation reversed." else if (d.sign > 0) "Orientation preserved." else "Computed zero determinant.";
            try wrap(fs, b, p, orient_cap, right_x, &right_y, col_w, note_size);
        }

        if (m.image_circle != null) {
            const key_txt = if (lattice_clipped)
                "Equal x/y scale. Dashed: unit circle; solid: its image. Dotted image lattice is clipped. Circle / square: first / second basis endpoint."
            else
                "Equal x/y scale. Dashed: unit circle; solid: its image. Circle / square: first / second basis endpoint.";
            try wrap(fs, b, p, key_txt, right_x, &right_y, col_w, note_size);
            if (!equalSingular(m)) try wrap(fs, b, p, "Dash-dot: stored SVD principal diameters (±σ × left singular vectors).", right_x, &right_y, col_w, note_size);
            if (o.composition == .engraving) try wrap(fs, b, p, "Fine hatching: image of the unit square; area scale |det A|.", right_x, &right_y, col_w, note_size);
            if (below_res) try wrap(fs, b, p, "Positive minor singular value lies below graphical resolution; it is not zero.", right_x, &right_y, col_w, note_size);
        }
        try wrap(fs, b, p, "Rank is not a symbolic singularity test.", right_x, &right_y, col_w, note_size);
        if (equalSingular(m)) try wrap(fs, b, p, m.singular_note, right_x, &right_y, col_w, note_size);
        if (r.results.eigen != null) try wrap(fs, b, p, m.eigen_note, right_x, &right_y, col_w, note_size);
        if (b.omitted_basis_labels > 0) try wrap(fs, b, p, "Overlapping basis labels omitted; circle/square endpoints retain column association.", right_x, &right_y, col_w, note_size);
        if (r.diagnostics.input_rounds_to_zero > 0) try wrap(fs, b, p, "Source tokens rounded to zero on binary64 ingestion; inspect exact tokens in scene JSON.", right_x, &right_y, col_w, note_size);
        register_y = @max(left_y, right_y);
    } else if (screen) {
        // Compact terminal & narrow (560 px) register: concise display precision, full binary64 in JSON.
        const max_w = w - 2 * margin;
        try wrap(fs, b, p, try std.fmt.allocPrint(z, "σ₁ = {s};  σ₂ = {s}", .{ sigma_1, sigma_2 }), margin, &register_y, max_w, note_size);
        try wrap(fs, b, p, try std.fmt.allocPrint(z, "det A = {s} ({s});  rank {d} (tol {s});  κ₂ = {s}", .{ determinant, orientation_short, v.numerical_rank, threshold, condition }), margin, &register_y, max_w, note_size);
        if (d.value == null) try wrap(fs, b, p, try std.fmt.allocPrint(z, "det sign {d};  log |det A| = {s}", .{ d.sign, log_det }), margin, &register_y, max_w, note_size);
        if (v.eigen) |e| {
            if (e.eigenvalues[0].imag == 0 and e.eigenvalues[1].imag == 0) {
                try wrap(fs, b, p, try std.fmt.allocPrint(z, "λ₁ = {s};  λ₂ = {s}", .{ try summaryScalar(z, e.eigenvalues[0].real, false), try summaryScalar(z, e.eigenvalues[1].real, false) }), margin, &register_y, max_w, note_size);
            } else {
                for (e.eigenvalues, 0..) |ev, i| {
                    const sub = if (i == 0) "₁" else "₂";
                    const value = if (ev.imag == 0) try summaryScalar(z, ev.real, false) else try std.fmt.allocPrint(z, "{s} {s} {s}i", .{ try summaryScalar(z, ev.real, false), if (ev.imag < 0) "−" else "+", try summaryScalar(z, @abs(ev.imag), false) });
                    try wrap(fs, b, p, try std.fmt.allocPrint(z, "λ{s} = {s}", .{ sub, value }), margin, &register_y, max_w, note_size);
                }
            }
        }
        if (m.image_circle != null) {
            try wrap(fs, b, p, "Dashed: unit circle · Solid: image · Circle/square: basis 1/2. Full precision in scene JSON.", margin, &register_y, max_w, note_size - 0.5);
            if (below_res) try wrap(fs, b, p, "Positive minor singular value below graphical resolution; not zero.", margin, &register_y, max_w, note_size);
        }
        if (equalSingular(m)) try wrap(fs, b, p, m.singular_note, margin, &register_y, max_w, note_size - 0.5);
        if (r.results.eigen != null) try wrap(fs, b, p, m.eigen_note, margin, &register_y, max_w, note_size - 0.5);
        if (b.omitted_basis_labels > 0) try wrap(fs, b, p, "Overlapping basis labels omitted; endpoints retain column association.", margin, &register_y, max_w, note_size - 0.5);
        if (r.diagnostics.input_rounds_to_zero > 0) try wrap(fs, b, p, "Source tokens rounded to zero; inspect exact tokens in scene JSON.", margin, &register_y, max_w, note_size);
    } else {
        // 85 mm single-column publication register with atomic symbol = value wrapping.
        const max_w = w - 2 * margin;
        try wrap(fs, b, p, try std.fmt.allocPrint(z, "σ₁ = {s};  σ₂ = {s}", .{ sigma_1, sigma_2 }), margin, &register_y, max_w, size);
        try wrap(fs, b, p, try std.fmt.allocPrint(z, "det A = {s}; {s}.", .{ determinant, orientation }), margin, &register_y, max_w, size);
        try wrap(fs, b, p, try std.fmt.allocPrint(z, "Numerical rank {d}; threshold {s}. Rank is not a symbolic singularity test.", .{ v.numerical_rank, threshold }), margin, &register_y, max_w, note_size);
        try wrap(fs, b, p, try std.fmt.allocPrint(z, "κ₂ = {s}; {s}.", .{ if (v.condition.value != null) condition else "unrepresentable", conditionLabel(v.condition.status) }), margin, &register_y, max_w, note_size);
        if (d.value == null) try wrap(fs, b, p, try std.fmt.allocPrint(z, "Determinant sign {d}; log |det A| = {s}.", .{ d.sign, log_det }), margin, &register_y, max_w, note_size);
        if (m.image_circle != null) {
            const key85 = if (lattice_clipped)
                "Equal x/y scale. Dashed: unit circle; solid: its image. Dotted image lattice is clipped. Circle / square: first / second basis endpoint."
            else
                "Equal x/y scale. Dashed: unit circle; solid: its image. Circle / square: first / second basis endpoint.";
            try wrap(fs, b, p, key85, margin, &register_y, max_w, note_size);
            if (!equalSingular(m)) try wrap(fs, b, p, "Dash-dot: stored SVD principal diameters (endpoints ±σ times left singular vectors).", margin, &register_y, max_w, note_size);
            if (below_res) try wrap(fs, b, p, "Positive minor singular value lies below graphical resolution; it is not zero.", margin, &register_y, max_w, size);
        }
        if (equalSingular(m)) try wrap(fs, b, p, m.singular_note, margin, &register_y, max_w, note_size);
        if (r.results.eigen != null) try wrap(fs, b, p, m.eigen_note, margin, &register_y, max_w, note_size);
        if (v.eigen) |e| {
            for (e.eigenvalues, 0..) |ev, i| {
                const sub = if (i == 0) "₁" else "₂";
                const value = if (ev.imag == 0) try summaryScalar(z, ev.real, false) else try std.fmt.allocPrint(z, "{s} {s} {s}i", .{ try summaryScalar(z, ev.real, false), if (ev.imag < 0) "−" else "+", try summaryScalar(z, @abs(ev.imag), false) });
                try wrap(fs, b, p, try std.fmt.allocPrint(z, "λ{s} = {s}", .{ sub, value }), margin, &register_y, max_w, note_size);
            }
            try wrap(fs, b, p, "Eigen residuals retained in scene JSON.", margin, &register_y, max_w, note_size);
        }
        if (b.omitted_basis_labels > 0) try wrap(fs, b, p, "Overlapping basis labels omitted; circle/square endpoints retain column association.", margin, &register_y, max_w, note_size);
        if (r.diagnostics.input_rounds_to_zero > 0) try wrap(fs, b, p, "Source tokens rounded to zero on binary64 ingestion; inspect exact tokens in scene JSON.", margin, &register_y, max_w, size);
    }
    // Height follows actual note content rather than truncating or reducing type.
    b.height = @max(h, register_y + margin);
    if (b.height > 1500) return error.LimitCanvas;
    return out;
}
