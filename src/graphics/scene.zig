//! Physical points, explicit geometry/materials; owners and checked bounds.
const std = @import("std");
pub const native = @import("native.zig");
pub const Rgba = @import("color.zig").Rgba;
pub const Vertex = native.Vertex;
pub const Rect = native.Rect;
pub const Point = struct { x: f64, y: f64 };
pub const Affine = struct {
    a: f64 = 1,
    b: f64 = 0,
    c: f64 = 0,
    d: f64 = 1,
    tx: f64 = 0,
    ty: f64 = 0,
    pub fn apply(t: Affine, p: Point) Point {
        return .{ .x = t.a * p.x + t.c * p.y + t.tx, .y = t.b * p.x + t.d * p.y + t.ty };
    }
};
pub const Style = struct { stroke: Rgba = .{}, fill: Rgba = .{}, width: f64 = 0, join: enum { miter, round, bevel } = .round, cap: enum { butt, round, square } = .round, dash: []const f64 = &.{} };
pub const Path = struct { id: []const u8, vertices: []const Vertex, style: Style, clip: ?Rect = null, layer: usize };
pub const Text = struct { id: []const u8, value: []const u8, font: usize, size: f64, baseline: Point, bounds: Rect, path_index: usize };
pub const PlacedGlyph = struct { gid: u32, x: f64, y: f64, advance: f64, unicode: u32 };
pub const GlyphRun = struct { id: []const u8, font: usize, size: f64, color: Rgba, baseline: Point, text: []const u8, glyphs: []const PlacedGlyph, rtl: bool = false };
pub const Interpolation = enum(c_int) { nearest = 0, bilinear = 1 };
pub const ImageRect = struct {
    id: []const u8,
    rect: Rect,
    px_w: u32,
    px_h: u32,
    rgba: []const u8, // straight-alpha RGBA8, length == px_w * px_h * 4
    interpolation: Interpolation = .nearest,
    clip: ?Rect = null,
    layer: usize = 0,
};
pub const Value = struct { schema: []const u8 = "native-scene-l08-1", width_pt: f64, height_pt: f64, background: Rgba, color_space: []const u8 = "sRGB straight alpha; source-over", paths: []const Path, text: []const Text, glyph_runs: []const GlyphRun = &.{}, images: []const ImageRect = &.{}, point_to_pixel: ?f64 = null, omitted_basis_labels: usize = 0 };
pub const Limits = struct { primitives: usize = 4096, vertices: usize = 400000, text_bytes: usize = 32768, path_vertices: usize = 65536, image_dim: u32 = 4096, image_pixels: usize = 4_000_000, image_bytes: usize = 32 * 1024 * 1024, allocation_bytes: usize = 128 * 1024 * 1024, output_bytes: usize = 64 * 1024 * 1024 };
pub fn validate(v: Value) !void {
    if (!std.math.isFinite(v.width_pt) or !std.math.isFinite(v.height_pt) or v.width_pt < 100 or v.height_pt < 100 or v.width_pt > 2000 or v.height_pt > 2000) return error.LimitCanvas;
    try v.background.validate();
    if (v.paths.len > 4096 or v.text.len > 4096 or v.images.len > 64) return error.LimitScene;
    var img_total: usize = 0;
    for (v.images) |img| {
        if (img.px_w == 0 or img.px_h == 0 or img.px_w > 4096 or img.px_h > 4096) return error.LimitImage;
        const px = std.math.mul(usize, img.px_w, img.px_h) catch return error.LimitImage;
        if (px > 4_000_000) return error.LimitImage;
        const need = std.math.mul(usize, px, 4) catch return error.LimitImage;
        if (img.rgba.len != need) return error.InvalidImage;
        if (need > 32 * 1024 * 1024 - img_total) return error.LimitImage;
        img_total += need;
        try validRect(img.rect);
        if (img.clip) |cr| try validRect(cr);
    }
    var count: usize = 0;
    for (v.paths, 0..) |p, i| {
        if (p.layer != i or p.vertices.len > 65536 or p.vertices.len > 400000 - count) return error.LimitScene;
        count += p.vertices.len;
        try validatePath(p.vertices);
        try p.style.stroke.validate();
        try p.style.fill.validate();
        if (!std.math.isFinite(p.style.width) or p.style.width < 0 or p.style.width > 20 or p.style.dash.len != 0) return error.UnresolvedStyle;
        if (p.clip) |r| try validRect(r);
    }
}
pub fn validRect(r: Rect) !void {
    for ([_]f64{ r.x, r.y, r.w, r.h }) |v| {
        if (!std.math.isFinite(v) or @abs(v) > 10000) return error.InvalidGeometry;
    }
    if (r.w < 0 or r.h < 0) return error.InvalidGeometry;
}
pub fn validatePath(vs: []const Vertex) !void {
    var active = false;
    var i: usize = 0;
    while (i < vs.len) {
        const v = vs[i];
        if (!std.math.isFinite(v.x) or !std.math.isFinite(v.y) or @abs(v.x) > 10000 or @abs(v.y) > 10000) return error.InvalidGeometry;
        switch (v.op) {
            0 => {
                active = true;
                i += 1;
            },
            1 => {
                if (!active) return error.InvalidPath;
                i += 1;
            },
            2 => {
                if (!active or i + 1 >= vs.len or vs[i + 1].op != 1) return error.InvalidPath;
                i += 1;
            },
            3 => {
                if (!active or i + 2 >= vs.len or vs[i + 1].op != 3 or vs[i + 2].op != 1) return error.InvalidPath;
                for (vs[i + 1 .. i + 3]) |p| {
                    if (!std.math.isFinite(p.x) or !std.math.isFinite(p.y) or @abs(p.x) > 10000 or @abs(p.y) > 10000) return error.InvalidGeometry;
                }
                i += 3;
            },
            4 => {
                if (!active or v.x != 0 or v.y != 0) return error.InvalidPath;
                active = false;
                i += 1;
            },
            else => return error.InvalidPath,
        }
    }
}
pub const Builder = struct {
    arena: std.heap.ArenaAllocator,
    width: f64,
    height: f64,
    background: Rgba,
    limits: Limits,
    paths: std.ArrayList(Path) = .empty,
    texts: std.ArrayList(Text) = .empty,
    glyph_runs: std.ArrayList(GlyphRun) = .empty,
    images: std.ArrayList(ImageRect) = .empty,
    vertices: usize = 0,
    text_bytes: usize = 0,
    image_bytes: usize = 0,
    charged: usize = 0,
    omitted_basis_labels: usize = 0,
    pub fn init(a: std.mem.Allocator, w: f64, h: f64, bg: Rgba, limits: Limits) !Builder {
        if (!std.math.isFinite(w) or !std.math.isFinite(h) or w < 100 or h < 100 or w > 2000 or h > 2000) return error.LimitCanvas;
        try bg.validate();
        return .{ .arena = std.heap.ArenaAllocator.init(a), .width = w, .height = h, .background = bg, .limits = limits };
    }
    pub fn deinit(b: *Builder) void {
        b.arena.deinit();
        b.* = undefined;
    }
    pub fn allocator(b: *Builder) std.mem.Allocator {
        return b.arena.allocator();
    }
    pub fn charge(b: *Builder, n: usize) !void {
        if (n > b.limits.allocation_bytes - b.charged) return error.LimitSceneMemory;
        b.charged += n;
    }
    pub fn path(b: *Builder, id: []const u8, vs: []const Vertex, style: Style, clip: ?Rect) anyerror!usize {
        if (b.paths.items.len >= b.limits.primitives or vs.len > b.limits.path_vertices or vs.len > b.limits.vertices - b.vertices) return error.LimitScene;
        try validatePath(vs);
        try style.stroke.validate();
        try style.fill.validate();
        if (!std.math.isFinite(style.width) or style.width < 0 or style.width > 20 or style.dash.len > 8) return error.InvalidGraphics;
        for (style.dash) |d| {
            if (!std.math.isFinite(d) or d < 0.05 or d > 100) return error.InvalidGraphics;
        }
        if (clip) |r| try validRect(r);
        // Blend2D 0.21.2 stores but does not apply dash arrays in its stroker.
        // Resolve linear path dashes once, in physical points, for BOTH exporters.
        // Curve dashing is explicitly unsupported rather than silently solid.
        if (style.dash.len > 0) return b.dashed(id, vs, style, clip);
        try b.charge(vs.len * @sizeOf(Vertex) + @sizeOf(Path) + id.len + style.dash.len * 8);
        const a = b.allocator();
        var copied = style;
        copied.dash = try a.dupe(f64, style.dash);
        const index = b.paths.items.len;
        try b.paths.append(a, .{ .id = try a.dupe(u8, id), .vertices = try a.dupe(Vertex, vs), .style = copied, .clip = clip, .layer = index });
        b.vertices += vs.len;
        return index;
    }
    fn dashed(b: *Builder, id: []const u8, vs: []const Vertex, style: Style, clip: ?Rect) anyerror!usize {
        for (vs) |v| if (v.op == 2 or v.op == 3) return error.UnsupportedCurveDash;
        // Build temporary dash segments with the child allocator so they are freed
        // instead of retained in the scene arena or double-charged against b.charged.
        const scratch = b.arena.child_allocator;
        var out: std.ArrayList(Vertex) = .empty;
        defer out.deinit(scratch);
        var prev: Point = .{ .x = 0, .y = 0 };
        var first = prev;
        var phase: usize = 0;
        var remaining = style.dash[0];
        const cycle = style.dash.len * (if (style.dash.len % 2 == 0) @as(usize, 1) else 2);
        for (vs) |v| {
            if (v.op == 0) {
                prev = .{ .x = v.x, .y = v.y };
                first = prev;
                phase = 0;
                remaining = style.dash[0];
                continue;
            }
            const end: Point = if (v.op == 4) first else .{ .x = v.x, .y = v.y };
            const dx = end.x - prev.x;
            const dy = end.y - prev.y;
            const length = @sqrt(dx * dx + dy * dy);
            var distance: f64 = 0;
            while (distance < length - 1e-12) {
                const step = @min(remaining, length - distance);
                if (phase % 2 == 0 and step > 1e-12) {
                    if (out.items.len + 2 > b.limits.path_vertices) return error.LimitScene;
                    try out.appendSlice(scratch, &.{ .{ .op = 0, .x = prev.x + dx * distance / length, .y = prev.y + dy * distance / length }, .{ .op = 1, .x = prev.x + dx * (distance + step) / length, .y = prev.y + dy * (distance + step) / length } });
                }
                distance += step;
                remaining -= step;
                if (remaining < 1e-12) {
                    phase = (phase + 1) % cycle;
                    remaining = style.dash[phase % style.dash.len];
                }
            }
            prev = end;
        }
        var resolved = style;
        resolved.dash = &.{};
        if (style.fill.a > 0) {
            var fill = resolved;
            fill.width = 0;
            fill.stroke = .{};
            _ = try b.path(id, vs, fill, clip);
        }
        resolved.fill = .{};
        return b.path(id, out.items, resolved, clip);
    }
    pub fn poly(b: *Builder, id: []const u8, pts: []const Point, closed: bool, style: Style, clip: ?Rect) !void {
        if (pts.len == 0) return;
        const n = pts.len + @intFromBool(closed);
        var stack_buf: [64]Vertex = undefined;
        const heap_buf = if (n > stack_buf.len) try b.arena.child_allocator.alloc(Vertex, n) else null;
        defer if (heap_buf) |buf| b.arena.child_allocator.free(buf);
        const vs = heap_buf orelse stack_buf[0..n];
        for (pts, vs[0..pts.len], 0..) |p, *v, i| v.* = .{ .op = if (i == 0) 0 else 1, .x = p.x, .y = p.y };
        if (closed) vs[pts.len] = .{ .op = 4, .x = 0, .y = 0 };
        _ = try b.path(id, vs, style, clip);
    }
    pub fn line(b: *Builder, id: []const u8, p: Point, q: Point, style: Style, clip: ?Rect) !void {
        try b.poly(id, &.{ p, q }, false, style, clip);
    }
    pub fn addGlyphRun(b: *Builder, id: []const u8, font: usize, size: f64, color: Rgba, baseline: Point, text: []const u8, glyphs: []const PlacedGlyph, rtl: bool) !void {
        if (!std.math.isFinite(size) or size <= 0 or size > 144) return error.InvalidGraphics;
        try color.validate();
        const bytes = @sizeOf(GlyphRun) + id.len + text.len + glyphs.len * @sizeOf(PlacedGlyph);
        try b.charge(bytes);
        const a = b.allocator();
        try b.glyph_runs.append(a, .{
            .id = try a.dupe(u8, id),
            .font = font,
            .size = size,
            .color = color,
            .baseline = baseline,
            .text = try a.dupe(u8, text),
            .glyphs = try a.dupe(PlacedGlyph, glyphs),
            .rtl = rtl,
        });
    }
    pub fn addImage(b: *Builder, id: []const u8, rect: Rect, px_w: u32, px_h: u32, rgba: []const u8, interpolation: Interpolation, clip: ?Rect) !usize {
        if (b.images.items.len >= 64) return error.LimitScene;
        if (px_w == 0 or px_h == 0 or px_w > b.limits.image_dim or px_h > b.limits.image_dim) return error.LimitImage;
        const px = std.math.mul(usize, px_w, px_h) catch return error.LimitImage;
        if (px > b.limits.image_pixels) return error.LimitImage;
        const need = std.math.mul(usize, px, 4) catch return error.LimitImage;
        if (rgba.len != need) return error.InvalidImage;
        if (need > b.limits.image_bytes - b.image_bytes) return error.LimitImage;
        try validRect(rect);
        if (clip) |cr| try validRect(cr);
        const bytes = need + @sizeOf(ImageRect) + id.len;
        try b.charge(bytes);
        const a = b.allocator();
        const idx = b.images.items.len;
        try b.images.append(a, .{
            .id = try a.dupe(u8, id),
            .rect = rect,
            .px_w = px_w,
            .px_h = px_h,
            .rgba = try a.dupe(u8, rgba),
            .interpolation = interpolation,
            .clip = clip,
            .layer = idx,
        });
        b.image_bytes += need;
        return idx;
    }
    pub fn value(b: Builder, scale: ?f64) Value {
        return .{ .width_pt = b.width, .height_pt = b.height, .background = b.background, .paths = b.paths.items, .text = b.texts.items, .glyph_runs = b.glyph_runs.items, .images = b.images.items, .point_to_pixel = scale, .omitted_basis_labels = b.omitted_basis_labels };
    }
};
