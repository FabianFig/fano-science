//! Fano-owned mathematical layout IR and composition engine.
//! Reads real OpenType MATH constants & italics correction from STIX Two Math
//! and compiles structured expressions into positioned glyph runs & vector rules.
const std = @import("std");
const s = @import("../scene.zig");
const ot = @import("ot_math.zig");

pub const Style = enum {
    italic,
    upright,
    operator_name,
    number,
    symbol,
};

pub const Box = struct {
    width: f64,
    ascent: f64, // positive distance above baseline
    descent: f64, // positive distance below baseline
    italics_corr: f64 = 0,
};

pub const PlacedItem = union(enum) {
    glyph: struct {
        font: usize,
        gid: u32,
        x: f64, // relative to expression origin baseline
        y: f64, // relative to expression origin baseline (y-down in scene coords)
        size: f64,
        advance: f64,
        unicode: u32,
    },
    rule: struct {
        x: f64,
        y: f64,
        w: f64,
        h: f64,
    },
};

pub const Compiled = struct {
    box: Box,
    items: std.ArrayList(PlacedItem) = .empty,
    text: std.ArrayList(u8) = .empty,

    pub fn deinit(c: *Compiled, a: std.mem.Allocator) void {
        c.items.deinit(a);
        c.text.deinit(a);
    }
};

pub const Expr = union(enum) {
    atom: struct { text: []const u8, style: Style = .italic },
    row: []const Expr,
    sub_sup: struct { base: *const Expr, sub: ?*const Expr = null, sup: ?*const Expr = null },
    frac: struct { num: *const Expr, den: *const Expr, display: bool = true },
    delim: struct { left: []const u8, right: []const u8, body: *const Expr },
    matrix: struct { rows: []const []const Expr, left: []const u8 = "[", right: []const u8 = "]", col_gap: f64 = 0.9, row_gap: f64 = 0.35 },
};

pub const ShapeFn = *const fn (ctx: *const anyopaque, font: usize, utf8: []const u8, size: f64, out_buf: []GlyphInfo) anyerror!usize;
pub const GlyphInfo = struct { gid: u32, advance: f64, x_offset: f64, y_offset: f64, unicode: u32 };

/// Map common ASCII/Greek characters to Mathematical Italic Unicode codepoints
/// (U+1D434..U+1D467 for Latin, U+1D6FC..U+1D714 for Greek) so STIX Two Math
/// renders true mathematical italic variables without manual escaping.
pub fn toMathItalic(cp: u21) u21 {
    if (cp >= 'A' and cp <= 'Z') return 0x1D434 + (cp - 'A');
    if (cp >= 'a' and cp <= 'z') {
        if (cp == 'h') return 0x210E; // Planck constant / italic h
        return 0x1D44E + (cp - 'a');
    }
    return switch (cp) {
        0x03B1...0x03C9 => 0x1D6FC + (cp - 0x03B1), // α..ω -> italic math α..ω
        else => cp,
    };
}

pub fn formatMathAtom(a: std.mem.Allocator, text: []const u8, style: Style) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |cp| {
        const mapped: u21 = if (style == .italic) toMathItalic(cp) else if (cp == '-') 0x2212 else cp;
        var buf: [4]u8 = undefined;
        const len = try std.unicode.utf8Encode(mapped, &buf);
        try out.appendSlice(a, buf[0..len]);
    }
    return out.toOwnedSlice(a);
}

pub const Engine = struct {
    a: std.mem.Allocator,
    math_font: usize,
    math_metrics: ot.FontMetrics,
    shape_ctx: *const anyopaque,
    shape_fn: ShapeFn,

    pub fn compile(e: *const Engine, expr: Expr, size: f64, depth: usize) !Compiled {
        var out: Compiled = .{ .box = .{ .width = 0, .ascent = 0, .descent = 0 } };
        errdefer out.deinit(e.a);
        try e.layoutExpr(expr, size, depth, 0, 0, &out);
        return out;
    }

    fn shiftItems(items: []PlacedItem, dx: f64, dy: f64) void {
        for (items) |*it| switch (it.*) {
            .glyph => |*g| {
                g.x += dx;
                g.y += dy;
            },
            .rule => |*r| {
                r.x += dx;
                r.y += dy;
            },
        };
    }

    fn layoutExpr(e: *const Engine, expr: Expr, size: f64, depth: usize, ox: f64, oy: f64, out: *Compiled) anyerror!void {
        const mc = e.math_metrics.constants;
        const axis = e.math_metrics.designToPt(mc.axis_height, size);
        const rule_t = @max(0.45, e.math_metrics.designToPt(mc.fraction_rule_thickness, size));

        switch (expr) {
            .atom => |at| {
                try out.text.appendSlice(e.a, at.text);
                const mapped = try formatMathAtom(e.a, at.text, at.style);
                defer e.a.free(mapped);
                var gbuf: [128]GlyphInfo = undefined;
                const count = try e.shape_fn(e.shape_ctx, e.math_font, mapped, size, &gbuf);
                var x = ox;
                var last_ic: f64 = 0;
                for (gbuf[0..count]) |g| {
                    try out.items.append(e.a, .{ .glyph = .{
                        .font = e.math_font,
                        .gid = g.gid,
                        .x = x + g.x_offset,
                        .y = oy + g.y_offset,
                        .size = size,
                        .advance = g.advance,
                        .unicode = g.unicode,
                    } });
                    x += g.advance;
                    last_ic = e.math_metrics.designToPt(e.math_metrics.italicsCorrection(g.gid), size);
                }
                const asc = size * 0.72;
                const desc = size * 0.22;
                out.box = .{ .width = x - ox, .ascent = asc, .descent = desc, .italics_corr = last_ic };
            },
            .row => |children| {
                var x = ox;
                var max_asc: f64 = 0;
                var max_desc: f64 = 0;
                var last_ic: f64 = 0;
                for (children, 0..) |ch, i| {
                    if (i > 0) {
                        const prev = children[i - 1];
                        const is_rel = (ch == .atom and std.mem.eql(u8, ch.atom.text, "=")) or (prev == .atom and std.mem.eql(u8, prev.atom.text, "="));
                        const is_bin = (ch == .atom and (std.mem.eql(u8, ch.atom.text, "+") or std.mem.eql(u8, ch.atom.text, "−") or std.mem.eql(u8, ch.atom.text, "±"))) or
                            (prev == .atom and (std.mem.eql(u8, prev.atom.text, "+") or std.mem.eql(u8, prev.atom.text, "−") or std.mem.eql(u8, prev.atom.text, "±")));
                        if (is_rel) {
                            x += size * 0.28;
                        } else if (is_bin) {
                            x += size * 0.22;
                        } else if (prev == .atom and prev.atom.style == .operator_name) {
                            x += size * 0.16;
                        }
                    }
                    var sub = try e.compile(ch, size, depth);
                    defer sub.deinit(e.a);
                    shiftItems(sub.items.items, x, oy);
                    try out.items.appendSlice(e.a, sub.items.items);
                    try out.text.appendSlice(e.a, sub.text.items);
                    x += sub.box.width;
                    max_asc = @max(max_asc, sub.box.ascent);
                    max_desc = @max(max_desc, sub.box.descent);
                    last_ic = sub.box.italics_corr;
                }
                out.box = .{ .width = x - ox, .ascent = max_asc, .descent = max_desc, .italics_corr = last_ic };
            },
            .sub_sup => |ss| {
                var base = try e.compile(ss.base.*, size, depth);
                defer base.deinit(e.a);
                shiftItems(base.items.items, ox, oy);
                try out.items.appendSlice(e.a, base.items.items);
                try out.text.appendSlice(e.a, base.text.items);

                const scale_pct: f64 = if (depth == 0)
                    @floatFromInt(mc.script_percent_scale_down)
                else
                    @floatFromInt(mc.script_script_percent_scale_down);
                const script_size = @max(4.5, size * scale_pct / 100.0);
                var sub_shift = e.math_metrics.designToPt(mc.subscript_shift_down, size);
                var sup_shift = e.math_metrics.designToPt(mc.superscript_shift_up, size);
                if (ss.sub != null and ss.sup != null) {
                    sub_shift = @max(sub_shift, size * 0.24);
                    sup_shift = @max(sup_shift, size * 0.42);
                }

                var max_w = base.box.width;
                var max_asc = base.box.ascent;
                var max_desc = base.box.descent;
                if (ss.sub) |sub_expr| {
                    var sc = try e.compile(sub_expr.*, script_size, depth + 1);
                    defer sc.deinit(e.a);
                    shiftItems(sc.items.items, ox + base.box.width, oy + sub_shift);
                    try out.items.appendSlice(e.a, sc.items.items);
                    try out.text.appendSlice(e.a, "_");
                    try out.text.appendSlice(e.a, sc.text.items);
                    max_w = @max(max_w, base.box.width + sc.box.width);
                    max_desc = @max(max_desc, sub_shift + sc.box.descent);
                }
                if (ss.sup) |sup_expr| {
                    var sc = try e.compile(sup_expr.*, script_size, depth + 1);
                    defer sc.deinit(e.a);
                    // Apply OpenType MATH italics correction on superscripts!
                    const sup_x = ox + base.box.width + base.box.italics_corr;
                    shiftItems(sc.items.items, sup_x, oy - sup_shift);
                    try out.items.appendSlice(e.a, sc.items.items);
                    try out.text.appendSlice(e.a, "^");
                    try out.text.appendSlice(e.a, sc.text.items);
                    max_w = @max(max_w, base.box.width + base.box.italics_corr + sc.box.width);
                    max_asc = @max(max_asc, sup_shift + sc.box.ascent);
                }
                out.box = .{ .width = max_w + size * 0.04, .ascent = max_asc, .descent = max_desc };
            },
            .frac => |fr| {
                const fsize = if (fr.display) size * 0.88 else size * 0.72;
                var num = try e.compile(fr.num.*, fsize, depth + 1);
                defer num.deinit(e.a);
                var den = try e.compile(fr.den.*, fsize, depth + 1);
                defer den.deinit(e.a);
                const pad = size * 0.14;
                const w = @max(num.box.width, den.box.width) + 2 * pad;
                const num_gap = e.math_metrics.designToPt(mc.fraction_num_gap_min, size);
                const den_gap = e.math_metrics.designToPt(mc.fraction_denom_gap_min, size);
                const rule_y = oy - axis;
                const num_y = rule_y - rule_t / 2 - @max(num_gap, size * 0.16) - num.box.descent;
                const den_y = rule_y + rule_t / 2 + @max(den_gap, size * 0.16) + den.box.ascent;
                shiftItems(num.items.items, ox + (w - num.box.width) / 2, num_y);
                shiftItems(den.items.items, ox + (w - den.box.width) / 2, den_y);
                try out.items.appendSlice(e.a, num.items.items);
                try out.items.appendSlice(e.a, den.items.items);
                try out.items.append(e.a, .{ .rule = .{ .x = ox, .y = rule_y - rule_t / 2, .w = w, .h = rule_t } });
                try out.text.appendSlice(e.a, "(");
                try out.text.appendSlice(e.a, num.text.items);
                try out.text.appendSlice(e.a, ")/(");
                try out.text.appendSlice(e.a, den.text.items);
                try out.text.appendSlice(e.a, ")");
                out.box = .{
                    .width = w,
                    .ascent = oy - (num_y - num.box.ascent),
                    .descent = (den_y + den.box.descent) - oy,
                };
            },
            .delim => |dl| {
                var body = try e.compile(dl.body.*, size, depth);
                defer body.deinit(e.a);
                const top_y = oy - body.box.ascent - size * 0.10;
                const bot_y = oy + body.box.descent + size * 0.10;
                const total_h = bot_y - top_y;
                const dw = try emitBracket(e.a, &out.items, dl.left, ox, top_y, total_h, size, rule_t * 1.15);
                shiftItems(body.items.items, ox + dw + size * 0.10, oy);
                try out.items.appendSlice(e.a, body.items.items);
                const rw = try emitBracket(e.a, &out.items, dl.right, ox + dw + size * 0.10 + body.box.width + size * 0.10, top_y, total_h, size, rule_t * 1.15);
                try out.text.appendSlice(e.a, dl.left);
                try out.text.appendSlice(e.a, body.text.items);
                try out.text.appendSlice(e.a, dl.right);
                out.box = .{
                    .width = dw + body.box.width + rw + size * 0.20,
                    .ascent = oy - top_y,
                    .descent = bot_y - oy,
                };
            },
            .matrix => |mat| {
                if (mat.rows.len == 0) return;
                const ncols = mat.rows[0].len;
                const col_w = try e.a.alloc(f64, ncols);
                defer e.a.free(col_w);
                @memset(col_w, 0);
                const row_asc = try e.a.alloc(f64, mat.rows.len);
                defer e.a.free(row_asc);
                const row_desc = try e.a.alloc(f64, mat.rows.len);
                defer e.a.free(row_desc);
                @memset(row_asc, 0);
                @memset(row_desc, 0);

                var cells: std.ArrayList(Compiled) = .empty;
                defer {
                    for (cells.items) |*cc| cc.deinit(e.a);
                    cells.deinit(e.a);
                }
                for (mat.rows, 0..) |r, ri| {
                    for (r, 0..) |cell_expr, ci| {
                        var cc = try e.compile(cell_expr, size, depth);
                        cells.append(e.a, cc) catch |err| {
                            cc.deinit(e.a);
                            return err;
                        };
                        col_w[ci] = @max(col_w[ci], cc.box.width);
                        row_asc[ri] = @max(row_asc[ri], cc.box.ascent);
                        row_desc[ri] = @max(row_desc[ri], cc.box.descent);
                    }
                }
                const cgap = size * mat.col_gap;
                const rgap = size * mat.row_gap;
                var inner_w: f64 = 0;
                for (col_w, 0..) |cw, ci| {
                    inner_w += cw;
                    if (ci + 1 < ncols) inner_w += cgap;
                }
                var inner_h: f64 = 0;
                for (0..mat.rows.len) |ri| {
                    inner_h += row_asc[ri] + row_desc[ri];
                    if (ri + 1 < mat.rows.len) inner_h += rgap;
                }
                // Center matrix vertically on the OpenType MATH axis!
                const top_y = oy - axis - inner_h / 2 - size * 0.12;
                const total_h = inner_h + size * 0.24;
                const dw = try emitBracket(e.a, &out.items, mat.left, ox, top_y, total_h, size, rule_t * 1.15);
                var y = top_y + size * 0.12;
                try out.text.appendSlice(e.a, mat.left);
                var idx: usize = 0;
                for (0..mat.rows.len) |ri| {
                    if (ri > 0) try out.text.appendSlice(e.a, "; ");
                    const baseline = y + row_asc[ri];
                    var x = ox + dw + size * 0.18;
                    for (0..ncols) |ci| {
                        if (ci > 0) try out.text.appendSlice(e.a, ", ");
                        const cc = &cells.items[idx];
                        idx += 1;
                        // Center each column cleanly.
                        shiftItems(cc.items.items, x + (col_w[ci] - cc.box.width) / 2, baseline);
                        try out.items.appendSlice(e.a, cc.items.items);
                        try out.text.appendSlice(e.a, cc.text.items);
                        x += col_w[ci] + cgap;
                    }
                    y += row_asc[ri] + row_desc[ri] + rgap;
                }
                try out.text.appendSlice(e.a, mat.right);
                const rw = try emitBracket(e.a, &out.items, mat.right, ox + dw + size * 0.18 + inner_w + size * 0.18, top_y, total_h, size, rule_t * 1.15);
                out.box = .{
                    .width = dw + size * 0.36 + inner_w + rw,
                    .ascent = oy - top_y,
                    .descent = (top_y + total_h) - oy,
                };
            },
        }
    }
};

/// Emit crisp stretched vector brackets/norm bars so arbitrary matrix heights
/// always align symmetrically around the OpenType MATH axis.
fn emitBracket(a: std.mem.Allocator, items: *std.ArrayList(PlacedItem), sym: []const u8, x: f64, top_y: f64, height: f64, size: f64, t: f64) !f64 {
    const hook = @max(2.2, size * 0.24);
    if (std.mem.eql(u8, sym, "[")) {
        try items.append(a, .{ .rule = .{ .x = x, .y = top_y, .w = t, .h = height } });
        try items.append(a, .{ .rule = .{ .x = x, .y = top_y, .w = hook, .h = t } });
        try items.append(a, .{ .rule = .{ .x = x, .y = top_y + height - t, .w = hook, .h = t } });
        return hook + t;
    } else if (std.mem.eql(u8, sym, "]")) {
        try items.append(a, .{ .rule = .{ .x = x + hook - t, .y = top_y, .w = t, .h = height } });
        try items.append(a, .{ .rule = .{ .x = x, .y = top_y, .w = hook, .h = t } });
        try items.append(a, .{ .rule = .{ .x = x, .y = top_y + height - t, .w = hook, .h = t } });
        return hook + t;
    } else if (std.mem.eql(u8, sym, "‖")) {
        try items.append(a, .{ .rule = .{ .x = x, .y = top_y, .w = t * 0.85, .h = height } });
        try items.append(a, .{ .rule = .{ .x = x + t * 2.2, .y = top_y, .w = t * 0.85, .h = height } });
        return t * 3.1 + size * 0.06;
    } else if (std.mem.eql(u8, sym, "|")) {
        try items.append(a, .{ .rule = .{ .x = x, .y = top_y, .w = t * 0.9, .h = height } });
        return t + size * 0.08;
    } else {
        try items.append(a, .{ .rule = .{ .x = x, .y = top_y, .w = t, .h = height } });
        return t + size * 0.10;
    }
}
