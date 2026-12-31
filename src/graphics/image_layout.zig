//! L08 Scientific Image & Spatial Analysis Layout Engine.
//! Three cohesive figure families built on the shared scene.Value (with native ImageRect):
//!   1. image-atlas   — calibrated 2D image + physical scale bar + colour bar + transect A–B + ROI + linked 1D profile + histogram/register
//!   2. segmentation  — calibrated image + sharp vector region boundaries + direct R1..Rk labels + aligned morphometry register
//!   3. image-compare — paired Channel A, Channel B, and signed difference (B − A) using OKLab diverging map centred on 0
const std = @import("std");
const s = @import("scene.zig");
const fonts = @import("fonts.zig");
const color = @import("color.zig");
const cmap = @import("colormap.zig");
const scales = @import("scales.zig");
const isci = @import("image_science.zig");

pub const Composition = enum { publication, engraving, terminal, narrow };
pub const FigureKind = enum { @"image-atlas", segmentation, @"image-compare" };
pub const ColormapChoice = enum { sequential, diverging, cyclic, mono };

pub const Options = struct {
    composition: Composition = .publication,
    width_mm: f64 = 180,
    pixels: usize = 1000,
    policy: color.Policy = .{ .treatment = .color, .ground = .light },
    stretch: isci.StretchKind = .linear,
    colormap: ColormapChoice = .sequential,
};

pub const Resolved = struct {
    builder: s.Builder,
    figure: []const u8,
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
    const c = if (@abs(val) < 1e-18) @as(f64, 0) else val;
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

fn samplePalette(t: f64, choice: ColormapChoice, treatment: color.Treatment) color.Rgba {
    const fam: cmap.Family = switch (choice) {
        .sequential, .mono => .sequential,
        .diverging => .diverging,
        .cyclic => .cyclic,
    };
    const eff_treat: color.Treatment = if (choice == .mono) .mono else treatment;
    const raw = cmap.sampleNormalized(fam, std.math.clamp(t, 0.0, 1.0), eff_treat);
    return if (eff_treat == .mono) cmap.toMono(raw) else raw;
}

fn rgbaToByte(v: f64) u8 {
    return @intFromFloat(@round(std.math.clamp(v, 0.0, 1.0) * 255.0));
}

fn rasterizeField(
    a: std.mem.Allocator,
    vals: []const ?f64,
    sr: isci.StretchResult,
    choice: ColormapChoice,
    treatment: color.Treatment,
    masked_col: color.Rgba,
    nonpos_col: color.Rgba,
    out_w: u32,
    out_h: u32,
) ![]u8 {
    const px = @as(usize, out_w) * @as(usize, out_h);
    const buf = try a.alloc(u8, px * 4);
    for (0..px) |i| {
        const ov = vals[i];
        const c: color.Rgba = if (ov) |v| blk: {
            if (!std.math.isFinite(v)) break :blk masked_col;
            if (sr.kind == .log10 and v <= 0) break :blk nonpos_col;
            const norm = isci.normalizeValue(v, sr) orelse break :blk masked_col;
            // Invert sequential luminance slightly? Keep dark-high for bright cells on light paper, or standard cmap.
            break :blk samplePalette(norm, choice, treatment);
        } else masked_col;
        buf[i * 4 + 0] = rgbaToByte(c.r);
        buf[i * 4 + 1] = rgbaToByte(c.g);
        buf[i * 4 + 2] = rgbaToByte(c.b);
        buf[i * 4 + 3] = rgbaToByte(c.a);
    }
    return buf;
}

fn drawColorbar(fs: *const fonts.Fonts, b: *s.Builder, p: color.Policy, r: s.Rect, choice: ColormapChoice, lo: f64, hi: f64, unit_lbl: []const u8, tick_sz: f64) !void {
    const z = b.allocator();
    const steps: u32 = 96;
    const bar_rgba = try z.alloc(u8, @as(usize, steps) * 4);
    for (0..steps) |iy| {
        // Top = high value (1.0), bottom = low value (0.0)
        const t = 1.0 - @as(f64, @floatFromInt(iy)) / @as(f64, @floatFromInt(steps - 1));
        const c = samplePalette(t, choice, p.treatment);
        bar_rgba[iy * 4 + 0] = rgbaToByte(c.r);
        bar_rgba[iy * 4 + 1] = rgbaToByte(c.g);
        bar_rgba[iy * 4 + 2] = rgbaToByte(c.b);
        bar_rgba[iy * 4 + 3] = 255;
    }
    _ = try b.addImage("colorbar", r, 1, steps, bar_rgba, .nearest, null);
    try drawRect(b, "colorbar border", r, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
    const ticks = [_]struct { f: f64, val: f64 }{
        .{ .f = 0.0, .val = hi },
        .{ .f = 0.5, .val = (lo + hi) * 0.5 },
        .{ .f = 1.0, .val = lo },
    };
    for (ticks) |tk| {
        const py = r.y + tk.f * r.h;
        try b.line("cb tick", .{ .x = r.x + r.w, .y = py }, .{ .x = r.x + r.w + 2.5, .y = py }, .{ .stroke = p.get(.muted), .width = 0.45 }, null);
        _ = try drawText(fs, b, p, "cb label", try fmtNum(z, tk.val), r.x + r.w + 4.0, py + tick_sz * 0.34, 2, tick_sz, .muted);
    }
    if (unit_lbl.len > 0) {
        _ = try drawText(fs, b, p, "cb unit", unit_lbl, r.x, r.y - 4.0, 1, tick_sz, .ink);
    }
}

fn niceScaleBarLen(phys_w: f64) f64 {
    const target = phys_w * 0.22;
    if (target <= 0 or !std.math.isFinite(target)) return 1.0;
    const exp10 = @floor(@log10(target));
    const base = std.math.pow(f64, 10.0, exp10);
    const f = target / base;
    return if (f < 1.5) base else if (f < 3.5) 2.0 * base else if (f < 7.5) 5.0 * base else 10.0 * base;
}

fn localContrastInk(rgba: []const u8, px_w: u32, px_h: u32, img_r: s.Rect, x_pt: f64, y_pt: f64) color.Rgba {
    if (px_w == 0 or px_h == 0 or img_r.w <= 0 or img_r.h <= 0 or rgba.len < @as(usize, px_w) * @as(usize, px_h) * 4) {
        return .{ .r = 0.08, .g = 0.10, .b = 0.12, .a = 1.0 };
    }
    const u = std.math.clamp((x_pt - img_r.x) / img_r.w, 0.0, 1.0);
    const v = std.math.clamp((y_pt - img_r.y) / img_r.h, 0.0, 1.0);
    const cx: isize = @intFromFloat(@round(u * @as(f64, @floatFromInt(px_w - 1))));
    const cy: isize = @intFromFloat(@round(v * @as(f64, @floatFromInt(px_h - 1))));
    var sum_l: f64 = 0;
    var cnt: f64 = 0;
    var dy: isize = -1;
    while (dy <= 1) : (dy += 1) {
        var dx: isize = -1;
        while (dx <= 1) : (dx += 1) {
            const ix = std.math.clamp(cx + dx, 0, @as(isize, @intCast(px_w - 1)));
            const iy = std.math.clamp(cy + dy, 0, @as(isize, @intCast(px_h - 1)));
            const off = (@as(usize, @intCast(iy)) * @as(usize, px_w) + @as(usize, @intCast(ix))) * 4;
            const r = @as(f64, @floatFromInt(rgba[off + 0])) / 255.0;
            const g = @as(f64, @floatFromInt(rgba[off + 1])) / 255.0;
            const b = @as(f64, @floatFromInt(rgba[off + 2])) / 255.0;
            sum_l += 0.2126 * r + 0.7152 * g + 0.0722 * b;
            cnt += 1.0;
        }
    }
    const lum = sum_l / @max(1.0, cnt);
    return if (lum >= 0.52)
        .{ .r = 0.08, .g = 0.10, .b = 0.12, .a = 0.98 }
    else
        .{ .r = 0.97, .g = 0.98, .b = 0.98, .a = 0.98 };
}

fn drawScaleBar(fs: *const fonts.Fonts, b: *s.Builder, p: color.Policy, img_r: s.Rect, phys_w: f64, unit: []const u8, tick_sz: f64, rgba: []const u8, px_w: u32, px_h: u32) !void {
    const z = b.allocator();
    const len_phys = niceScaleBarLen(phys_w);
    const bar_pt = img_r.w * (len_phys / phys_w);
    const x1 = img_r.x + img_r.w - 7.0;
    const x0 = @max(img_r.x + 6.0, x1 - bar_pt);
    const y0 = img_r.y + img_r.h - 8.0;
    const lbl_ink = localContrastInk(rgba, px_w, px_h, img_r, (x0 + x1) * 0.5, y0 - tick_sz * 0.75);
    const bar_back: color.Rgba = if (lbl_ink.r < 0.5) .{ .r = 1, .g = 1, .b = 1, .a = 0.92 } else .{ .r = 0.08, .g = 0.10, .b = 0.12, .a = 0.85 };
    try b.line("scalebar back", .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 }, .{ .stroke = bar_back, .width = 3.0 }, img_r);
    try b.line("scalebar fg", .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 }, .{ .stroke = lbl_ink, .width = 1.5 }, img_r);
    const lbl = try std.fmt.allocPrint(z, "{s} {s}", .{ try fmtNum(z, len_phys), unit });
    const lm = try fs.measure(2, lbl, tick_sz);
    const lx = x0 + ((x1 - x0) - lm.advance) * 0.5;
    _ = try fs.drawText(b, "scalebar lbl", lbl, 2, tick_sz, .{ .x = lx, .y = y0 - 3.6 }, lbl_ink);
    _ = p;
}

fn fitAspectRect(avail_x: f64, avail_y: f64, avail_w: f64, avail_h: f64, phys_w: f64, phys_h: f64) s.Rect {
    const aspect = phys_w / @max(1e-9, phys_h);
    var rw = avail_w;
    var rh = rw / aspect;
    if (rh > avail_h) {
        rh = avail_h;
        rw = rh * aspect;
    }
    return .{ .x = avail_x, .y = avail_y + (avail_h - rh) * 0.5, .w = rw, .h = rh };
}

pub fn resolveImageAtlas(a: std.mem.Allocator, fs: *const fonts.Fonts, d: *const isci.ImageData, o: Options) !Resolved {
    const screen = o.composition == .terminal or o.composition == .narrow;
    const narrow = o.composition == .narrow or (!screen and o.width_mm <= 90);
    const w: f64 = if (screen) (if (narrow) 420.0 else 750.0) else o.width_mm * 72.0 / 25.4;
    const margin: f64 = if (screen) 18 else if (narrow) 12 else 18;
    const head_sz: f64 = if (screen) 15.5 else if (narrow) 11.5 else 15.0;
    const body_sz: f64 = if (screen) 8.4 else if (narrow) 6.3 else 7.4;
    const tick_sz: f64 = if (screen) 7.0 else if (narrow) 5.5 else 6.1;
    const p = o.policy;

    var b = try s.Builder.init(a, w, 1500, p.background(), .{});
    errdefer b.deinit();
    const z = b.allocator();

    var y: f64 = margin + head_sz;
    const heading_text = if (narrow and d.title.len > 28) d.name else d.title;
    _ = try drawText(fs, &b, p, "heading", heading_text, margin, y, 0, head_sz, .ink);
    y += body_sz * 1.45;
    _ = try drawText(fs, &b, p, "subtitle", try std.fmt.allocPrint(z, "{d}×{d} px · {s}×{s} {s}/px · stretch: {s}", .{
        d.width, d.height, try fmtNum(z, d.pixel_size_x), try fmtNum(z, d.pixel_size_y), d.unit, @tagName(o.stretch),
    }), margin, y, 1, body_sz, .muted);
    y += 8;
    try b.line("header rule", .{ .x = margin, .y = y }, .{ .x = w - margin, .y = y }, .{ .stroke = p.get(.reference), .width = 0.55 }, null);
    y += 14;

    const phys_w = @as(f64, @floatFromInt(d.width)) * d.pixel_size_x;
    const phys_h = @as(f64, @floatFromInt(d.height)) * d.pixel_size_y;
    const sr = isci.resolveStretch(d.values, d.stats_a, o.stretch);
    const eff_cmap: ColormapChoice = if (p.treatment == .mono) .mono else o.colormap;
    const masked_col: color.Rgba = .{ .r = 0.72, .g = 0.32, .b = 0.28, .a = 1.0 }; // explicit NaN marker
    const nonpos_col: color.Rgba = .{ .r = 0.26, .g = 0.28, .b = 0.32, .a = 1.0 }; // explicit <=0 marker on log10
    const rgba = try rasterizeField(z, d.values, sr, eff_cmap, p.treatment, if (p.treatment == .mono) .{ .r = 0.75, .g = 0.75, .b = 0.75, .a = 1.0 } else masked_col, nonpos_col, d.width, d.height);

    const cb_w: f64 = 9.0;
    const cb_reserve: f64 = if (narrow) 40.0 else 46.0;
    const img_avail_w = if (narrow) (w - 2 * margin - cb_reserve) else (w - 2 * margin) * 0.56 - cb_reserve;
    const img_avail_h: f64 = if (narrow) 155.0 else 190.0;
    const img_r = fitAspectRect(margin, y, img_avail_w, img_avail_h, phys_w, phys_h);
    _ = try b.addImage(d.name, img_r, d.width, d.height, rgba, .nearest, null);
    try drawRect(&b, "image border", img_r, .{ .stroke = p.get(.muted), .width = 0.55 }, null);
    try drawScaleBar(fs, &b, p, img_r, phys_w, d.unit, tick_sz, rgba, d.width, d.height);

    // Optional ROI zoom box
    if (d.roi) |roi| {
        const rx = img_r.x + (roi.x / @as(f64, @floatFromInt(d.width))) * img_r.w;
        const ry = img_r.y + (roi.y / @as(f64, @floatFromInt(d.height))) * img_r.h;
        const rw = (roi.w / @as(f64, @floatFromInt(d.width))) * img_r.w;
        const rh = (roi.h / @as(f64, @floatFromInt(d.height))) * img_r.h;
        try drawRect(&b, "roi box", .{ .x = rx, .y = ry, .w = rw, .h = rh }, .{ .stroke = .{ .r = 0.96, .g = 0.78, .b = 0.25, .a = 0.95 }, .width = 0.9, .dash = &.{ 3, 2 } }, img_r);
    }

    // Optional transect line A–B
    if (d.transect) |tr| {
        const ax = img_r.x + ((tr.x0 + 0.5) / @as(f64, @floatFromInt(d.width))) * img_r.w;
        const ay = img_r.y + ((tr.y0 + 0.5) / @as(f64, @floatFromInt(d.height))) * img_r.h;
        const bx = img_r.x + ((tr.x1 + 0.5) / @as(f64, @floatFromInt(d.width))) * img_r.w;
        const by = img_r.y + ((tr.y1 + 0.5) / @as(f64, @floatFromInt(d.height))) * img_r.h;
        try b.line("transect back", .{ .x = ax, .y = ay }, .{ .x = bx, .y = by }, .{ .stroke = .{ .r = 1, .g = 1, .b = 1, .a = 0.85 }, .width = 2.0 }, img_r);
        try b.line("transect fg", .{ .x = ax, .y = ay }, .{ .x = bx, .y = by }, .{ .stroke = p.get(.eigen), .width = 1.0, .dash = &.{ 3, 2 } }, img_r);
        try drawRect(&b, "pt A", .{ .x = ax - 2.0, .y = ay - 2.0, .w = 4.0, .h = 4.0 }, .{ .fill = p.get(.eigen) }, img_r);
        try drawRect(&b, "pt B", .{ .x = bx - 2.0, .y = by - 2.0, .w = 4.0, .h = 4.0 }, .{ .fill = p.get(.eigen) }, img_r);
        const ink_a = localContrastInk(rgba, d.width, d.height, img_r, ax - 5.5, ay - 3.0);
        const ink_b = localContrastInk(rgba, d.width, d.height, img_r, bx + 5.5, by - 3.0);
        _ = try fs.drawText(&b, "lbl A", "A", 1, tick_sz + 0.6, .{ .x = ax - 7.5, .y = ay - 3.0 }, ink_a);
        _ = try fs.drawText(&b, "lbl B", "B", 1, tick_sz + 0.6, .{ .x = bx + 3.5, .y = by - 3.0 }, ink_b);
    }

    // Colour bar
    const cb_r: s.Rect = .{ .x = img_r.x + img_r.w + 8.0, .y = img_r.y, .w = cb_w, .h = img_r.h };
    try drawColorbar(fs, &b, p, cb_r, eff_cmap, sr.lo, sr.hi, d.intensity_unit, tick_sz);

    // Linked 1D transect profile + intensity histogram
    var bottom_y = img_r.y + img_r.h + 18.0;
    const prof_x = if (narrow) margin + 28.0 else img_r.x + img_r.w + cb_reserve + 32.0;
    const prof_w = if (narrow) w - 2 * margin - 32.0 else (w - margin) - prof_x;
    const prof_y = if (narrow) bottom_y + 10.0 else img_r.y + 8.0;
    const prof_h: f64 = if (narrow) 64.0 else 86.0;
    const prof_r: s.Rect = .{ .x = prof_x, .y = prof_y, .w = @max(60.0, prof_w), .h = prof_h };

    if (d.transect_samples.len >= 2) {
        try drawRect(&b, "profile frame", prof_r, .{ .stroke = p.get(.grid), .width = 0.5 }, null);
        _ = try drawText(fs, &b, p, "prof title", try std.fmt.allocPrint(z, "Transect A-B ({s})", .{d.intensity_unit}), prof_r.x, prof_r.y - 4.0, 1, tick_sz + 0.4, .ink);
        const s_max = @max(1e-6, d.transect_samples[d.transect_samples.len - 1].s);
        var p_lo: f64 = std.math.inf(f64);
        var p_hi: f64 = -std.math.inf(f64);
        for (d.transect_samples) |ts| {
            if (ts.value) |v| {
                p_lo = @min(p_lo, v);
                p_hi = @max(p_hi, v);
            }
        }
        if (!std.math.isFinite(p_lo)) {
            p_lo = 0;
            p_hi = 1;
        }
        const yd = scales.niceLinearDomain(p_lo, p_hi, 0.08);
        const xsc: scales.ContinuousScale = .{ .domain_min = 0, .domain_max = s_max, .range_min = prof_r.x, .range_max = prof_r.x + prof_r.w };
        const ysc: scales.ContinuousScale = .{ .domain_min = yd.lo, .domain_max = yd.hi, .range_min = prof_r.y + prof_r.h, .range_max = prof_r.y };
        var seg: std.ArrayList(s.Point) = .empty;
        for (d.transect_samples) |ts| {
            const v = ts.value orelse {
                if (seg.items.len >= 2) try b.poly("transect curve", seg.items, false, .{ .stroke = p.get(.image), .width = 1.0 }, prof_r);
                seg.clearRetainingCapacity();
                continue;
            };
            const px = xsc.map(ts.s) orelse continue;
            const py = ysc.map(v) orelse continue;
            try seg.append(z, .{ .x = px, .y = py });
        }
        if (seg.items.len >= 2) try b.poly("transect curve", seg.items, false, .{ .stroke = p.get(.image), .width = 1.0 }, prof_r);
        // Axes ticks
        _ = try drawText(fs, &b, p, "prof y max", try fmtNum(z, yd.hi), @max(2, prof_r.x - 28.0), prof_r.y + tick_sz * 0.8, 2, tick_sz - 0.3, .muted);
        _ = try drawText(fs, &b, p, "prof y min", try fmtNum(z, yd.lo), @max(2, prof_r.x - 28.0), prof_r.y + prof_r.h, 2, tick_sz - 0.3, .muted);
        _ = try drawText(fs, &b, p, "prof x max", try std.fmt.allocPrint(z, "{s} {s}", .{ try fmtNum(z, s_max), d.unit }), prof_r.x + prof_r.w - 30.0, prof_r.y + prof_r.h + tick_sz + 2.5, 2, tick_sz - 0.3, .muted);
    }

    // Compact intensity histogram below profile on wide plates
    if (!narrow and d.histogram != null) {
        const hist = d.histogram.?;
        const hr: s.Rect = .{ .x = prof_r.x, .y = prof_r.y + prof_r.h + 26.0, .w = prof_r.w, .h = 54.0 };
        try drawRect(&b, "hist frame", hr, .{ .stroke = p.get(.grid), .width = 0.5 }, null);
        _ = try drawText(fs, &b, p, "hist title", "Intensity histogram (finite pixels)", hr.x, hr.y - 4.0, 1, tick_sz + 0.4, .ink);
        if (hist.max_count > 0) {
            const bw = hr.w / @as(f64, @floatFromInt(hist.counts.len));
            for (hist.counts, 0..) |cnt, bi| {
                if (cnt == 0) continue;
                const bh = hr.h * (@as(f64, @floatFromInt(cnt)) / @as(f64, @floatFromInt(hist.max_count)));
                try drawRect(&b, "hist bar", .{ .x = hr.x + @as(f64, @floatFromInt(bi)) * bw, .y = hr.y + hr.h - bh, .w = @max(0.8, bw - 0.6), .h = bh }, .{ .fill = p.get(.image) }, hr);
            }
        }
        bottom_y = @max(bottom_y, hr.y + hr.h + 18.0);
    } else if (narrow and d.transect_samples.len >= 2) {
        bottom_y = prof_r.y + prof_r.h + 22.0;
    }

    y = bottom_y;
    try b.line("reg rule", .{ .x = margin, .y = y - 6 }, .{ .x = w - margin, .y = y - 6 }, .{ .stroke = p.get(.reference), .width = 0.45 }, null);
    const st = d.stats_a;
    if (st.valid_count == 0) {
        try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "All {d} pixels are masked (NaN/missing). No valid intensity statistics.", .{st.masked_count}), margin, &y, w - 2 * margin, body_sz, .ink);
    } else if (st.zero_contrast) {
        try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "Constant flat image: value = {s} {s} · zero contrast (range = 0) · valid = {d} · masked = {d}.", .{ try fmtNum(z, st.min_val.?), d.intensity_unit, st.valid_count, st.masked_count }), margin, &y, w - 2 * margin, body_sz, .ink);
    } else {
        const tail_dot: []const u8 = if (std.mem.endsWith(u8, d.intensity_unit, ".")) "" else ".";
        try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "valid = {d} · masked = {d} · min = {s} · median = {s} · max = {s} · SD = {s} {s}{s}", .{
            st.valid_count, st.masked_count, try fmtNum(z, st.min_val.?), try fmtNum(z, st.median_val.?), try fmtNum(z, st.max_val.?), try fmtNum(z, st.sd_val orelse 0), d.intensity_unit, tail_dot,
        }), margin, &y, w - 2 * margin, body_sz, .ink);
        if (sr.clipped_low > 0 or sr.clipped_high > 0 or sr.non_positive > 0) {
            try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "Stretch disclosure ({s}): clipped_low = {d} · clipped_high = {d} · non_positive = {d}.", .{
                @tagName(sr.kind), sr.clipped_low, sr.clipped_high, sr.non_positive,
            }), margin, &y, w - 2 * margin, body_sz - 0.3, .muted);
        }
    }
    b.height = y + margin;
    return .{ .builder = b, .figure = "image-atlas" };
}

pub fn resolveSegmentation(a: std.mem.Allocator, fs: *const fonts.Fonts, d: *const isci.ImageData, o: Options) !Resolved {
    const screen = o.composition == .terminal or o.composition == .narrow;
    const narrow = o.composition == .narrow or (!screen and o.width_mm <= 90);
    const w: f64 = if (screen) (if (narrow) 420.0 else 750.0) else o.width_mm * 72.0 / 25.4;
    const margin: f64 = if (screen) 18 else if (narrow) 12 else 18;
    const head_sz: f64 = if (screen) 15.5 else if (narrow) 11.5 else 15.0;
    const body_sz: f64 = if (screen) 8.4 else if (narrow) 6.2 else 7.2;
    const tick_sz: f64 = if (screen) 7.0 else if (narrow) 5.5 else 6.1;
    const p = o.policy;

    var b = try s.Builder.init(a, w, 1500, p.background(), .{});
    errdefer b.deinit();
    const z = b.allocator();

    var y: f64 = margin + head_sz;
    const seg_head = if (narrow) "Segmentation" else "Segmentation & region morphometry";
    _ = try drawText(fs, &b, p, "heading", seg_head, margin, y, 0, head_sz, .ink);
    y += body_sz * 1.45;
    _ = try drawText(fs, &b, p, "subtitle", try std.fmt.allocPrint(z, "{s} · {d} labelled region(s) · vector pixel-edge contours", .{ d.name, d.regions.len }), margin, y, 1, body_sz, .muted);
    y += 8;
    try b.line("header rule", .{ .x = margin, .y = y }, .{ .x = w - margin, .y = y }, .{ .stroke = p.get(.reference), .width = 0.55 }, null);
    y += 14;

    const phys_w = @as(f64, @floatFromInt(d.width)) * d.pixel_size_x;
    const phys_h = @as(f64, @floatFromInt(d.height)) * d.pixel_size_y;
    const sr = isci.resolveStretch(d.values, d.stats_a, o.stretch);
    const rgba = try rasterizeField(z, d.values, sr, .mono, .mono, .{ .r = 0.72, .g = 0.32, .b = 0.28, .a = 1.0 }, .{ .r = 0.26, .g = 0.28, .b = 0.32, .a = 1.0 }, d.width, d.height);

    const img_avail_w = if (narrow) w - 2 * margin else (w - 2 * margin) * 0.54;
    const img_avail_h: f64 = if (narrow) 150.0 else 195.0;
    const img_r = fitAspectRect(margin, y, img_avail_w, img_avail_h, phys_w, phys_h);
    _ = try b.addImage("seg base", img_r, d.width, d.height, rgba, .nearest, null);
    try drawRect(&b, "image border", img_r, .{ .stroke = p.get(.muted), .width = 0.55 }, null);

    // Sharp vector segmentation boundary overlays (distinct colour or dash style for mono!)
    const sx = img_r.w / @as(f64, @floatFromInt(d.width));
    const sy = img_r.h / @as(f64, @floatFromInt(d.height));
    const dashes = [_][]const f64{ &.{}, &.{ 3, 1.5 }, &.{ 1.2, 1.2 }, &.{ 4, 1.5, 1, 1.5 }, &.{ 2, 1 } };
    for (d.regions, 0..) |reg, ri| {
        const rc = if (p.treatment == .mono) color.Rgba{ .r = 0.96, .g = 0.96, .b = 0.96, .a = 1.0 } else cmap.categoricalColor(ri, .color);
        const dash = if (p.treatment == .mono) dashes[ri % dashes.len] else &.{};
        for (reg.boundary) |seg| {
            try b.line("seg edge", .{ .x = img_r.x + seg.x0 * sx, .y = img_r.y + seg.y0 * sy }, .{ .x = img_r.x + seg.x1 * sx, .y = img_r.y + seg.y1 * sy }, .{ .stroke = rc, .width = 0.95, .dash = dash }, img_r);
        }
        const cx = img_r.x + (reg.centroid_x / d.pixel_size_x) * sx;
        const cy = img_r.y + (reg.centroid_y / d.pixel_size_y) * sy;
        const lbl = try std.fmt.allocPrint(z, "R{d}", .{@as(u32, @intCast(@max(0, reg.label)))});
        _ = try fs.drawText(&b, "region id", lbl, 1, tick_sz + 0.8, .{ .x = cx - 4.5, .y = cy + 2.2 }, .{ .r = 1, .g = 1, .b = 1, .a = 0.98 });
    }
    try drawScaleBar(fs, &b, p, img_r, phys_w, d.unit, tick_sz, rgba, d.width, d.height);

    // Aligned morphometry table
    var ty = if (narrow) img_r.y + img_r.h + 18.0 else img_r.y + 8.0;
    const tx = if (narrow) margin else img_r.x + img_r.w + 14.0;
    const tw = if (narrow) w - 2 * margin else (w - margin) - tx;
    _ = try drawText(fs, &b, p, "tbl head", try std.fmt.allocPrint(z, "ID   Area({s}²)  Centroid        Mean / SD", .{d.unit}), tx, ty, 2, tick_sz, .ink);
    ty += 4.0;
    try b.line("tbl rule", .{ .x = tx, .y = ty }, .{ .x = tx + tw, .y = ty }, .{ .stroke = p.get(.muted), .width = 0.45 }, null);
    ty += tick_sz * 1.55;
    if (d.regions.len == 0) {
        _ = try drawText(fs, &b, p, "tbl empty", "No labelled regions in segmentation mask.", tx, ty, 1, body_sz, .muted);
        ty += body_sz * 1.5;
    } else {
        for (d.regions) |reg| {
            const uid: u32 = @intCast(@max(0, reg.label));
            const row_s = try std.fmt.allocPrint(z, "R{d:<2} {s:>8}  ({s:>4},{s:>4})  {s:>5} / {s:>4}", .{
                uid,
                try fmtNum(z, reg.physical_area),
                try fmtNum(z, reg.centroid_x),
                try fmtNum(z, reg.centroid_y),
                if (reg.mean_val) |mv| try fmtNum(z, mv) else "n/a",
                if (reg.sd_val) |sv| try fmtNum(z, sv) else "n/a",
            });
            _ = try drawText(fs, &b, p, "tbl row", row_s, tx, ty, 2, tick_sz - 0.1, .ink);
            ty += tick_sz * 1.7;
        }
    }

    y = @max(img_r.y + img_r.h + 14.0, ty + 10.0);
    b.height = y + margin;
    return .{ .builder = b, .figure = "segmentation" };
}

pub fn resolveImageCompare(a: std.mem.Allocator, fs: *const fonts.Fonts, d: *const isci.ImageData, o: Options) !Resolved {
    const screen = o.composition == .terminal or o.composition == .narrow;
    const narrow = o.composition == .narrow or (!screen and o.width_mm <= 90);
    const w: f64 = if (screen) (if (narrow) 420.0 else 750.0) else o.width_mm * 72.0 / 25.4;
    const margin: f64 = if (screen) 18 else if (narrow) 12 else 18;
    const head_sz: f64 = if (screen) 15.5 else if (narrow) 11.5 else 15.0;
    const body_sz: f64 = if (screen) 8.4 else if (narrow) 6.3 else 7.4;
    const tick_sz: f64 = if (screen) 7.0 else if (narrow) 5.5 else 6.1;
    const p = o.policy;

    var b = try s.Builder.init(a, w, 1500, p.background(), .{});
    errdefer b.deinit();
    const z = b.allocator();

    var y: f64 = margin + head_sz;
    const cmp_head = if (narrow and d.title.len > 28) "Difference B − A" else d.title;
    _ = try drawText(fs, &b, p, "heading", cmp_head, margin, y, 0, head_sz, .ink);
    y += body_sz * 1.45;
    _ = try drawText(fs, &b, p, "subtitle", try std.fmt.allocPrint(z, "{d}×{d} px · {s} vs {s} · diverging Δ = B − A centred on 0", .{ d.width, d.height, d.label_a, d.label_b }), margin, y, 1, body_sz, .muted);
    y += 8;
    try b.line("header rule", .{ .x = margin, .y = y }, .{ .x = w - margin, .y = y }, .{ .stroke = p.get(.reference), .width = 0.55 }, null);
    y += 16;

    const phys_w = @as(f64, @floatFromInt(d.width)) * d.pixel_size_x;
    const phys_h = @as(f64, @floatFromInt(d.height)) * d.pixel_size_y;
    const vb = d.values_b orelse d.values;
    const delta = d.delta orelse d.values;
    const ds = d.diff_stats orelse isci.DiffSummary{ .valid_count = 0, .masked_count = d.stats_a.masked_count };
    const max_abs = @max(1e-6, ds.max_abs_delta orelse 1.0);

    const sr_ab = isci.resolveStretch(d.values, d.stats_a, o.stretch);
    const sr_diff: isci.StretchResult = .{ .kind = .linear, .lo = -max_abs, .hi = max_abs, .clipped_low = 0, .clipped_high = 0, .non_positive = 0, .masked = ds.masked_count };

    const masked_col: color.Rgba = .{ .r = 0.72, .g = 0.32, .b = 0.28, .a = 1.0 };
    const nonpos_col: color.Rgba = .{ .r = 0.26, .g = 0.28, .b = 0.32, .a = 1.0 };
    const eff_seq: ColormapChoice = if (p.treatment == .mono) .mono else .sequential;
    const eff_div: ColormapChoice = if (p.treatment == .mono) .mono else .diverging;

    const rgba_a = try rasterizeField(z, d.values, sr_ab, eff_seq, p.treatment, masked_col, nonpos_col, d.width, d.height);
    const rgba_b = try rasterizeField(z, vb, sr_ab, eff_seq, p.treatment, masked_col, nonpos_col, d.width, d.height);
    const rgba_d = try rasterizeField(z, delta, sr_diff, eff_div, p.treatment, masked_col, nonpos_col, d.width, d.height);

    const gap: f64 = 10.0;
    const cb_space: f64 = 38.0;
    const panel_w = if (narrow) (w - 2 * margin - cb_space) else ((w - 2 * margin - cb_space - gap * 2) / 3.0);
    const panel_h: f64 = if (narrow) 115.0 else 125.0;

    if (narrow) {
        // Recompose vertically: show Δ = B − A directly on narrow 560 px / 85 mm plates
        const r_d = fitAspectRect(margin, y, panel_w, panel_h * 1.25, phys_w, phys_h);
        _ = try drawText(fs, &b, p, "lbl d", "Difference B − A", r_d.x, r_d.y - 4.0, 1, tick_sz + 0.5, .ink);
        _ = try b.addImage("diff", r_d, d.width, d.height, rgba_d, .nearest, null);
        try drawRect(&b, "d border", r_d, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
        try drawScaleBar(fs, &b, p, r_d, phys_w, d.unit, tick_sz, rgba_d, d.width, d.height);
        try drawColorbar(fs, &b, p, .{ .x = r_d.x + r_d.w + 7.0, .y = r_d.y, .w = 8.0, .h = r_d.h }, eff_div, -max_abs, max_abs, d.intensity_unit, tick_sz);
        y = r_d.y + r_d.h + 18.0;
    } else {
        const ra = fitAspectRect(margin, y, panel_w, panel_h, phys_w, phys_h);
        const rb = fitAspectRect(margin + panel_w + gap, y, panel_w, panel_h, phys_w, phys_h);
        const rd = fitAspectRect(margin + 2 * (panel_w + gap), y, panel_w, panel_h, phys_w, phys_h);
        _ = try drawText(fs, &b, p, "lbl a", d.label_a, ra.x, ra.y - 4.0, 1, tick_sz + 0.5, .ink);
        _ = try drawText(fs, &b, p, "lbl b", d.label_b, rb.x, rb.y - 4.0, 1, tick_sz + 0.5, .ink);
        _ = try drawText(fs, &b, p, "lbl d", "Difference B − A", rd.x, rd.y - 4.0, 1, tick_sz + 0.5, .ink);
        _ = try b.addImage("chA", ra, d.width, d.height, rgba_a, .nearest, null);
        _ = try b.addImage("chB", rb, d.width, d.height, rgba_b, .nearest, null);
        _ = try b.addImage("diff", rd, d.width, d.height, rgba_d, .nearest, null);
        try drawRect(&b, "a border", ra, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
        try drawRect(&b, "b border", rb, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
        try drawRect(&b, "d border", rd, .{ .stroke = p.get(.muted), .width = 0.5 }, null);
        try drawScaleBar(fs, &b, p, rd, phys_w, d.unit, tick_sz, rgba_d, d.width, d.height);
        try drawColorbar(fs, &b, p, .{ .x = rd.x + rd.w + 7.0, .y = rd.y, .w = 8.0, .h = rd.h }, eff_div, -max_abs, max_abs, "Δ", tick_sz);
        y = rd.y + rd.h + 20.0;
    }

    try b.line("reg rule", .{ .x = margin, .y = y - 6 }, .{ .x = w - margin, .y = y - 6 }, .{ .stroke = p.get(.reference), .width = 0.45 }, null);
    try wrapText(fs, &b, p, try std.fmt.allocPrint(z, "Δ = B − A: mean = {s} · median = {s} · RMS = {s} · max |Δ| = {s} {s} · valid = {d} · masked = {d}.", .{
        if (ds.mean_delta) |mv| try fmtNum(z, mv) else "n/a",
        if (ds.median_delta) |mv| try fmtNum(z, mv) else "n/a",
        if (ds.rms_delta) |mv| try fmtNum(z, mv) else "n/a",
        if (ds.max_abs_delta) |mv| try fmtNum(z, mv) else "n/a",
        d.intensity_unit,
        ds.valid_count,
        ds.masked_count,
    }), margin, &y, w - 2 * margin, body_sz, .ink);
    b.height = y + margin;
    return .{ .builder = b, .figure = "image-compare" };
}
