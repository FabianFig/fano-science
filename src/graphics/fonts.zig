//! Five pinned experimental font roles (OFL-1.1); handles borrow owned bytes until deinit.
//! No silent system font fallback. Includes OpenType MATH metrics and shaped glyph runs.
const std = @import("std");
const s = @import("scene.zig");
const n = @import("native.zig");
const ot = @import("math/ot_math.zig");
const math = @import("math/layout.zig");

pub const font_count = 5;
pub const names = [font_count][]const u8{
    "STIXTwoText-VF.ttf",
    "IBMPlexSans-Regular.ttf",
    "IBMPlexMono-Regular.ttf",
    "STIXTwoMath-Regular.ttf",
    "IBMPlexSansArabic-Regular.ttf",
};
pub const hashes = [font_count][]const u8{
    "7962b8b7811e6a896c9a91a0bccbb5241047770eb24d4997c5cb5fe21d5c0df2",
    "b47ebd72b5ce53b60f909033ff84d6fc12358cc147e2981f8c321ad3f36246b6",
    "7c6fbddca4b700be918f5f6183d9bd4464fa427fe435f0b480d77fe2bb8c5a43",
    "562551b15b836e6e01d1b7350909baf3c8c8d83260c1190fbf4544333e6936de",
    "8e0f1046c736bf939d4939ee3ae0116acf61cbcd6592deae7656761627080981",
};

pub fn discoverDir(
    a: std.mem.Allocator,
    io: std.Io,
    explicit: ?[]const u8,
    env_map: ?*const std.process.Environ.Map,
) ![]u8 {
    if (explicit) |dir| {
        if (dir.len > 0) return a.dupe(u8, dir);
    }
    if (std.process.executableDirPathAlloc(io, a)) |exedir| {
        defer a.free(exedir);
        const adjacent = try std.fs.path.join(a, &.{ exedir, "fonts" });
        errdefer a.free(adjacent);
        const probe = try std.fs.path.join(a, &.{ adjacent, names[0] });
        defer a.free(probe);
        if (std.Io.Dir.cwd().access(io, probe, .{})) |_| {
            return adjacent;
        } else |_| {
            a.free(adjacent);
        }
    } else |_| {}
    if (env_map) |em| {
        if (em.get("FANO_SCI_FONT_DIR")) |dir| {
            if (dir.len > 0) return a.dupe(u8, dir);
        }
    }
    return error.FontDirNotFound;
}

pub fn validateDir(a: std.mem.Allocator, io: std.Io, dir: []const u8) !void {
    for (names, 0..) |name, i| {
        const path = try std.fs.path.join(a, &.{ dir, name });
        defer a.free(path);
        const bytes = try @import("../io_util.zig").readLocal(a, io, path, 4 * 1024 * 1024);
        defer a.free(bytes);
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
        const h = std.fmt.bytesToHex(digest, .lower);
        if (!std.mem.eql(u8, &h, hashes[i])) return error.FontPinMismatch;
    }
}

pub const Fonts = struct {
    a: std.mem.Allocator,
    bytes: [font_count]?[]u8 = .{ null, null, null, null, null },
    handles: [font_count]?*anyopaque = .{ null, null, null, null, null },
    metrics: [font_count]?ot.FontMetrics = .{ null, null, null, null, null },

    pub fn init(a: std.mem.Allocator, io: std.Io, dir: []const u8) !Fonts {
        var f: Fonts = .{ .a = a };
        errdefer f.deinit();
        for (names, 0..) |name, i| {
            const path = try std.fs.path.join(a, &.{ dir, name });
            defer a.free(path);
            const bytes = try @import("../io_util.zig").readLocal(a, io, path, 4 * 1024 * 1024);
            f.bytes[i] = bytes;
            var digest: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
            const h = std.fmt.bytesToHex(digest, .lower);
            if (!std.mem.eql(u8, &h, hashes[i])) return error.FontPinMismatch;
            f.metrics[i] = try ot.FontMetrics.parse(bytes);
            try n.check(n.fg_font_open(bytes.ptr, bytes.len, &f.handles[i]));
        }
        return f;
    }

    pub fn deinit(f: *Fonts) void {
        for (0..font_count) |i| {
            n.fg_font_close(f.handles[i]);
            if (f.bytes[i]) |b| f.a.free(b);
        }
        f.* = undefined;
    }

    pub fn measure(f: *const Fonts, font: usize, text: []const u8, size: f64) !n.TextMetrics {
        var m: n.TextMetrics = undefined;
        var outline: ?*anyopaque = null;
        try n.check(n.fg_text(f.handles[font], text.ptr, text.len, size, &m, &outline));
        defer n.fg_outline_close(outline);
        return m;
    }

    pub fn mathEngine(f: *const Fonts, a: std.mem.Allocator) math.Engine {
        return .{
            .a = a,
            .math_font = 3,
            .math_metrics = f.metrics[3].?,
            .shape_ctx = @ptrCast(f),
            .shape_fn = shapeCallback,
        };
    }

    fn shapeCallback(ctx: *const anyopaque, font: usize, utf8: []const u8, size: f64, out_buf: []math.GlyphInfo) !usize {
        const f: *const Fonts = @ptrCast(@alignCast(ctx));
        var m: n.TextMetrics = undefined;
        var graw: [256]n.Glyph = undefined;
        var gcount: usize = 0;
        var outline: ?*anyopaque = null;
        const cap = @min(graw.len, out_buf.len);
        try n.check(n.fg_text_glyphs(f.handles[font], utf8.ptr, utf8.len, size, &m, &graw, cap, &gcount, &outline));
        defer n.fg_outline_close(outline);
        for (graw[0..gcount], 0..) |g, i| {
            const cp: u32 = if (g.cluster < utf8.len) blk: {
                const slice = utf8[g.cluster..];
                const seq_len = std.unicode.utf8ByteSequenceLength(slice[0]) catch break :blk ' ';
                if (seq_len > slice.len) break :blk ' ';
                break :blk std.unicode.utf8Decode(slice[0..seq_len]) catch ' ';
            } else ' ';
            out_buf[i] = .{ .gid = g.gid, .advance = g.x_advance, .x_offset = g.x_offset, .y_offset = g.y_offset, .unicode = cp };
        }
        return gcount;
    }

    pub fn glyphOutline(f: *const Fonts, a: std.mem.Allocator, font: usize, gid: u32, size: f64) ![]s.Vertex {
        var outline: ?*anyopaque = null;
        var nv: usize = 0;
        try n.check(n.fg_glyph_outline(f.handles[font], gid, size, &outline, &nv));
        defer n.fg_outline_close(outline);
        const vs = try a.alloc(s.Vertex, nv);
        errdefer a.free(vs);
        if (nv > 0) try n.check(n.fg_outline_copy(outline, vs.ptr, nv));
        return vs;
    }

    pub fn drawText(f: *const Fonts, b: *s.Builder, id: []const u8, text: []const u8, font: usize, size: f64, base: s.Point, color: s.Rgba) !s.Rect {
        if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidUtf8;
        if (font >= font_count or text.len > 2048 or text.len > b.limits.text_bytes - b.text_bytes) return error.LimitText;
        // Explicitly bounded scientific labels. No bidi override/isolate controls.
        var utf = std.unicode.Utf8View.initUnchecked(text).iterator();
        while (utf.nextCodepoint()) |cp| {
            if (cp < 32 or (cp >= 0x590 and cp <= 0x5ff) or (cp >= 0x202a and cp <= 0x202e) or (cp >= 0x2066 and cp <= 0x2069)) return error.UnsupportedTypography;
        }
        var m: n.TextMetrics = undefined;
        var graw: [256]n.Glyph = undefined;
        var gcount: usize = 0;
        var outline: ?*anyopaque = null;
        try n.check(n.fg_text_glyphs(f.handles[font], text.ptr, text.len, size, &m, &graw, graw.len, &gcount, &outline));
        defer n.fg_outline_close(outline);
        const scratch = b.arena.child_allocator;
        const vs = try scratch.alloc(s.Vertex, m.vertices);
        defer scratch.free(vs);
        try n.check(n.fg_outline_copy(outline, vs.ptr, vs.len));
        for (vs) |*v| {
            if (v.op != 4) {
                v.x += base.x;
                v.y += base.y;
            }
        }
        const pi = try b.path(id, vs, .{ .fill = color }, null);
        const r: s.Rect = .{ .x = base.x + m.x0, .y = base.y + m.y0, .w = @max(0, m.x1 - m.x0), .h = @max(0, m.y1 - m.y0) };
        try s.validRect(r);
        if (r.x < 0 or r.y < 0 or r.x + r.w > b.width or r.y + r.h > b.height) {
            std.debug.print("LabelOutsideCanvas id={s} text=\"{s}\" size={d:.2} rect=({d:.2},{d:.2},{d:.2},{d:.2}) canvas=({d:.2},{d:.2})\n", .{ id, text, size, r.x, r.y, r.w, r.h, b.width, b.height });
            return error.LabelOutsideCanvas;
        }
        const a = b.allocator();
        try b.charge(text.len + @sizeOf(s.Text));
        try b.texts.append(a, .{ .id = try a.dupe(u8, id), .value = try a.dupe(u8, text), .font = font, .size = size, .baseline = base, .bounds = r, .path_index = pi });
        b.text_bytes += text.len;

        // Also record positioned glyph IDs for PDF embedded fonts and hybrid SVG.
        var placed: [256]s.PlacedGlyph = undefined;
        var cx = base.x;
        for (graw[0..gcount], 0..) |g, i| {
            const cp: u32 = if (g.cluster < text.len) blk: {
                const slice = text[g.cluster..];
                const seq_len = std.unicode.utf8ByteSequenceLength(slice[0]) catch break :blk ' ';
                if (seq_len > slice.len) break :blk ' ';
                break :blk std.unicode.utf8Decode(slice[0..seq_len]) catch ' ';
            } else ' ';
            placed[i] = .{ .gid = g.gid, .x = cx + g.x_offset, .y = base.y + g.y_offset, .advance = g.x_advance, .unicode = cp };
            cx += g.x_advance;
        }
        try b.addGlyphRun(id, font, size, color, base, text, placed[0..gcount], false);
        return r;
    }

    /// Draw a standalone right-to-left Arabic scientific label (qualified L04 boundary).
    /// Shapes contextual Arabic forms via pinned IBMPlexSansArabic-Regular.ttf,
    /// positions glyph IDs right-to-left visually, and retains logical UTF-8 for search/ToUnicode.
    pub fn drawArabic(f: *const Fonts, b: *s.Builder, id: []const u8, text: []const u8, size: f64, base: s.Point, color: s.Rgba) !s.Rect {
        if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidUtf8;
        const font: usize = 4; // IBMPlexSansArabic-Regular.ttf
        var m: n.TextMetrics = undefined;
        var graw: [256]n.Glyph = undefined;
        var gcount: usize = 0;
        var outline: ?*anyopaque = null;
        try n.check(n.fg_text_glyphs(f.handles[font], text.ptr, text.len, size, &m, &graw, graw.len, &gcount, &outline));
        defer n.fg_outline_close(outline);
        const scratch = b.arena.child_allocator;
        var placed: [256]s.PlacedGlyph = undefined;
        var total_adv: f64 = 0;
        for (graw[0..gcount]) |g| total_adv += g.x_advance;
        var cx = base.x + total_adv;
        var first_pi: usize = b.paths.items.len;
        // Blend2D shape() returns logical-order Arabic contextual glyphs; place visual RTL.
        for (graw[0..gcount], 0..) |g, i| {
            cx -= g.x_advance;
            const gx = cx + g.x_offset;
            const gy = base.y + g.y_offset;
            const cp: u32 = if (g.cluster < text.len) blk: {
                const slice = text[g.cluster..];
                const seq_len = std.unicode.utf8ByteSequenceLength(slice[0]) catch break :blk ' ';
                if (seq_len > slice.len) break :blk ' ';
                break :blk std.unicode.utf8Decode(slice[0..seq_len]) catch ' ';
            } else ' ';
            placed[i] = .{ .gid = g.gid, .x = gx, .y = gy, .advance = g.x_advance, .unicode = cp };
            const vs = try f.glyphOutline(scratch, font, g.gid, size);
            defer scratch.free(vs);
            if (vs.len > 0) {
                for (vs) |*v| {
                    if (v.op != 4) {
                        v.x += gx;
                        v.y += gy;
                    }
                }
                const pi = try b.path(id, vs, .{ .fill = color }, null);
                if (i == 0) first_pi = pi;
            }
        }
        const r: s.Rect = .{ .x = base.x, .y = base.y - size * 0.85, .w = @max(1, total_adv), .h = size * 1.2 };
        try s.validRect(r);
        const a = b.allocator();
        try b.charge(text.len + @sizeOf(s.Text));
        try b.texts.append(a, .{ .id = try a.dupe(u8, id), .value = try a.dupe(u8, text), .font = font, .size = size, .baseline = base, .bounds = r, .path_index = first_pi });
        b.text_bytes += text.len;
        try b.addGlyphRun(id, font, size, color, base, text, placed[0..gcount], true);
        return r;
    }

    /// Compile and render a structured mathematical expression into `scene.Builder`.
    /// Emits vector rules (fraction bars, stretched brackets), glyph outlines (for PNG/SVG parity),
    /// and positioned glyph IDs (for PDF embedded STIX Two Math + ToUnicode CMap).
    pub fn drawMath(f: *const Fonts, b: *s.Builder, id: []const u8, expr: math.Expr, size: f64, origin: s.Point, color: s.Rgba) !math.Box {
        const scratch = b.arena.child_allocator;
        const eng = f.mathEngine(scratch);
        var compiled = try eng.compile(expr, size, 0);
        defer compiled.deinit(scratch);
        var placed: std.ArrayList(s.PlacedGlyph) = .empty;
        defer placed.deinit(scratch);
        var first_pi: usize = b.paths.items.len;
        var have_pi = false;
        for (compiled.items.items) |it| switch (it) {
            .rule => |rl| {
                const x = origin.x + rl.x;
                const y = origin.y + rl.y;
                try b.poly(id, &.{
                    .{ .x = x, .y = y },
                    .{ .x = x + rl.w, .y = y },
                    .{ .x = x + rl.w, .y = y + rl.h },
                    .{ .x = x, .y = y + rl.h },
                }, true, .{ .fill = color }, null);
            },
            .glyph => |g| {
                const gx = origin.x + g.x;
                const gy = origin.y + g.y;
                try placed.append(scratch, .{ .gid = g.gid, .x = gx, .y = gy, .advance = g.advance, .unicode = g.unicode });
                const vs = try f.glyphOutline(scratch, g.font, g.gid, g.size);
                defer scratch.free(vs);
                if (vs.len > 0) {
                    for (vs) |*v| {
                        if (v.op != 4) {
                            v.x += gx;
                            v.y += gy;
                        }
                    }
                    const pi = try b.path(id, vs, .{ .fill = color }, null);
                    if (!have_pi) {
                        first_pi = pi;
                        have_pi = true;
                    }
                }
            },
        };
        if (placed.items.len > 0) {
            // Add each glyph as a single-glyph-size run grouped by size so PDF keeps exact Tf scale!
            var start: usize = 0;
            while (start < compiled.items.items.len) {
                if (compiled.items.items[start] != .glyph) {
                    start += 1;
                    continue;
                }
                const g0 = compiled.items.items[start].glyph;
                var run: std.ArrayList(s.PlacedGlyph) = .empty;
                defer run.deinit(scratch);
                var j = start;
                while (j < compiled.items.items.len) : (j += 1) {
                    if (compiled.items.items[j] != .glyph) break;
                    const gj = compiled.items.items[j].glyph;
                    if (gj.font != g0.font or @abs(gj.size - g0.size) > 1e-6) break;
                    try run.append(scratch, .{ .gid = gj.gid, .x = origin.x + gj.x, .y = origin.y + gj.y, .advance = gj.advance, .unicode = gj.unicode });
                }
                try b.addGlyphRun(id, g0.font, g0.size, color, .{ .x = origin.x + g0.x, .y = origin.y + g0.y }, compiled.text.items, run.items, false);
                start = j;
            }
        }
        const a = b.allocator();
        const r: s.Rect = .{ .x = origin.x, .y = origin.y - compiled.box.ascent, .w = @max(0, compiled.box.width), .h = @max(0, compiled.box.ascent + compiled.box.descent) };
        try s.validRect(r);
        try b.charge(compiled.text.items.len + @sizeOf(s.Text));
        try b.texts.append(a, .{ .id = try a.dupe(u8, id), .value = try a.dupe(u8, compiled.text.items), .font = 3, .size = size, .baseline = origin, .bounds = r, .path_index = first_pi });
        b.text_bytes += compiled.text.items.len;
        return compiled.box;
    }
};
