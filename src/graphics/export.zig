//! Both exporters traverse exactly the same validated scene. No scientific logic.
const std = @import("std");
const s = @import("scene.zig");
const n = @import("native.zig");
pub fn validateText(text: []const u8) !void {
    if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidUtf8;
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |cp| {
        if ((cp < 32 and cp != 9 and cp != 10 and cp != 13) or cp == 0xfffe or cp == 0xffff) return error.InvalidText;
    }
}
fn escaped(w: *std.Io.Writer, text: []const u8) !void {
    try validateText(text);
    for (text) |c| {
        switch (c) {
            '&' => try w.writeAll("&amp;"),
            '<' => try w.writeAll("&lt;"),
            '\"' => try w.writeAll("&quot;"),
            '\'' => try w.writeAll("&apos;"),
            '>' => try w.writeAll("&gt;"),
            0...8, 11, 12, 14...31 => return error.InvalidText,
            else => try w.writeByte(c),
        }
    }
}
fn paint(w: *std.Io.Writer, key: []const u8, c: s.Rgba) !void {
    try w.print(" {s}=\"rgb({d:.5},{d:.5},{d:.5})\" {s}-opacity=\"{d:.8}\"", .{ key, c.r * 255, c.g * 255, c.b * 255, key, c.a });
}
const fonts = @import("fonts.zig");
pub const SvgTextMode = enum { hybrid, outline, text };
pub fn svg(a: std.mem.Allocator, v: s.Value, title: []const u8, max: usize) ![]u8 {
    return svgMode(a, v, title, max, .outline);
}
pub fn svgMode(a: std.mem.Allocator, v: s.Value, title: []const u8, max: usize, mode: SvgTextMode) ![]u8 {
    return svgModeFonts(a, v, null, title, max, mode);
}
pub fn svgModeFonts(a: std.mem.Allocator, v: s.Value, fs: ?*const fonts.Fonts, title: []const u8, max: usize, mode: SvgTextMode) ![]u8 {
    try s.validate(v);
    var out_buf = std.Io.Writer.Allocating.init(a);
    errdefer out_buf.deinit();
    writeSvg(a, &out_buf.writer, v, fs, title, mode) catch |err| return switch (err) {
        error.WriteFailed => error.OutOfMemory,
        else => err,
    };
    const bytes = try out_buf.toOwnedSlice();
    if (bytes.len > max) {
        a.free(bytes);
        return error.LimitOutputBytes;
    }
    return bytes;
}
fn writePathD(w: *std.Io.Writer, vs: []const s.Vertex) !void {
    var j: usize = 0;
    while (j < vs.len) {
        const q = vs[j];
        switch (q.op) {
            0, 1 => {
                try w.print("{c}{d:.3},{d:.3}", .{ @as(u8, if (q.op == 0) 'M' else 'L'), q.x, q.y });
                j += 1;
            },
            2 => {
                const e = vs[j + 1];
                try w.print("Q{d:.3},{d:.3} {d:.3},{d:.3}", .{ q.x, q.y, e.x, e.y });
                j += 2;
            },
            3 => {
                const c = vs[j + 1];
                const e = vs[j + 2];
                try w.print("C{d:.3},{d:.3} {d:.3},{d:.3} {d:.3},{d:.3}", .{ q.x, q.y, c.x, c.y, e.x, e.y });
                j += 3;
            },
            4 => {
                try w.writeByte('Z');
                j += 1;
            },
            else => return error.InvalidPath,
        }
    }
}
fn rectEq(a: s.Rect, b: s.Rect) bool {
    return @abs(a.x - b.x) < 1e-6 and @abs(a.y - b.y) < 1e-6 and @abs(a.w - b.w) < 1e-6 and @abs(a.h - b.h) < 1e-6;
}
fn writeSvg(a: std.mem.Allocator, w: *std.Io.Writer, v: s.Value, fs: ?*const fonts.Fonts, title: []const u8, mode: SvgTextMode) !void {
    try w.print("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{d:.4}mm\" height=\"{d:.4}mm\" viewBox=\"0 0 {d:.4} {d:.4}\" color-interpolation=\"sRGB\" role=\"img\"><title>", .{ v.width_pt * 25.4 / 72, v.height_pt * 25.4 / 72, v.width_pt, v.height_pt });
    try escaped(w, title);
    try w.writeAll("</title><desc>Fano Science 0.1.0-alpha vector SVG. Equal physical axis scales. No external fonts or resources.</desc>\n");

    const use_glyph_defs = (mode != .text and fs != null and v.glyph_runs.len > 0);
    const canonical_size: f64 = 100.0;

    // Deduplicate <clipPath> rects and unique (font, gid) outlines inside a single <defs> block.
    var clips: std.ArrayList(s.Rect) = .empty;
    defer clips.deinit(a);
    for (v.paths) |p| {
        if (p.clip) |r| {
            var found = false;
            for (clips.items) |existing| {
                if (rectEq(existing, r)) {
                    found = true;
                    break;
                }
            }
            if (!found) try clips.append(a, r);
        }
    }
    for (v.images) |img| {
        if (img.clip) |r| {
            var found = false;
            for (clips.items) |existing| {
                if (rectEq(existing, r)) {
                    found = true;
                    break;
                }
            }
            if (!found) try clips.append(a, r);
        }
    }

    const GlyphKey = struct { font: usize, gid: u32 };
    var unique_glyphs: std.ArrayList(GlyphKey) = .empty;
    defer unique_glyphs.deinit(a);
    var seen_glyphs = std.AutoHashMap(u64, void).init(a);
    defer seen_glyphs.deinit();
    if (use_glyph_defs) {
        for (v.glyph_runs) |gr| {
            for (gr.glyphs) |g| {
                const key = (@as(u64, gr.font) << 32) | @as(u64, g.gid);
                const entry = try seen_glyphs.getOrPut(key);
                if (!entry.found_existing) try unique_glyphs.append(a, .{ .font = gr.font, .gid = g.gid });
            }
        }
    }

    if (clips.items.len > 0 or unique_glyphs.items.len > 0) {
        try w.writeAll("<defs>\n");
        for (clips.items, 0..) |r, ci| {
            try w.print("<clipPath id=\"c{d}\"><rect x=\"{d:.3}\" y=\"{d:.3}\" width=\"{d:.3}\" height=\"{d:.3}\"/></clipPath>\n", .{ ci, r.x, r.y, r.w, r.h });
        }
        if (use_glyph_defs) {
            const fnt = fs.?;
            for (unique_glyphs.items) |gk| {
                const vs = try fnt.glyphOutline(a, gk.font, gk.gid, canonical_size);
                defer a.free(vs);
                if (vs.len == 0) continue;
                try w.print("<path id=\"g{d}_{d}\" d=\"", .{ gk.font, gk.gid });
                try writePathD(w, vs);
                try w.writeAll("\"/>\n");
            }
        }
        try w.writeAll("</defs>\n");
    }

    if (v.background.a > 0) {
        try w.print("<rect width=\"{d:.4}\" height=\"{d:.4}\"", .{ v.width_pt, v.height_pt });
        try paint(w, "fill", v.background);
        try w.writeAll("/>\n");
    }

    // Self-contained deterministic base64 PNG <image> elements (zero external hrefs).
    for (v.images) |img| {
        const png_bytes = try encodeRgbaPng(a, img.px_w, img.px_h, img.rgba);
        defer a.free(png_bytes);
        const b64_len = std.base64.standard.Encoder.calcSize(png_bytes.len);
        const b64 = try a.alloc(u8, b64_len);
        defer a.free(b64);
        _ = std.base64.standard.Encoder.encode(b64, png_bytes);
        const render_mode: []const u8 = if (img.interpolation == .nearest) "pixelated" else "auto";
        try w.print("<image x=\"{d:.4}\" y=\"{d:.4}\" width=\"{d:.4}\" height=\"{d:.4}\" preserveAspectRatio=\"none\" image-rendering=\"{s}\"", .{
            img.rect.x, img.rect.y, img.rect.w, img.rect.h, render_mode,
        });
        if (img.clip) |cr| {
            for (clips.items, 0..) |existing, ci| {
                if (rectEq(existing, cr)) {
                    try w.print(" clip-path=\"url(#c{d})\"", .{ci});
                    break;
                }
            }
        }
        try w.print(" href=\"data:image/png;base64,{s}\"/>\n", .{b64});
    }

    // Track paths covered by glyph_runs or pure text mode so outlines are not duplicated inline.
    const skip_text_outlines = (mode == .text and v.text.len > 0) or use_glyph_defs;
    var is_text_path = std.AutoHashMap(usize, void).init(a);
    defer is_text_path.deinit();
    if (skip_text_outlines) {
        for (v.text) |t| try is_text_path.put(t.path_index, {});
    }
    for (v.paths, 0..) |p, i| {
        if (is_text_path.contains(i)) continue;
        if (use_glyph_defs and p.style.stroke.a == 0 and p.style.fill.a > 0 and p.vertices.len != 5) {
            var match_run = false;
            for (v.glyph_runs) |gr| {
                if (std.mem.eql(u8, gr.id, p.id)) {
                    match_run = true;
                    break;
                }
            }
            if (match_run) continue;
        }
        try s.validatePath(p.vertices);
        try w.writeAll("<g");
        if (p.clip) |cr| {
            for (clips.items, 0..) |existing, ci| {
                if (rectEq(existing, cr)) {
                    try w.print(" clip-path=\"url(#c{d})\"", .{ci});
                    break;
                }
            }
        }
        try w.writeAll("><title>");
        try escaped(w, p.id);
        for (v.text) |t| {
            if (t.path_index == i) {
                try w.writeAll(": ");
                try escaped(w, t.value);
            }
        }
        try w.writeAll("</title><path d=\"");
        try writePathD(w, p.vertices);
        try w.writeByte('"');
        try paint(w, "fill", p.style.fill);
        try paint(w, "stroke", p.style.stroke);
        try w.print(" stroke-width=\"{d:.4}\" stroke-linecap=\"{s}\" stroke-linejoin=\"{s}\"", .{ p.style.width, @tagName(p.style.cap), @tagName(p.style.join) });
        if (p.style.dash.len > 0) {
            try w.writeAll(" stroke-dasharray=\"");
            for (p.style.dash) |d| try w.print("{d} ", .{d});
            try w.writeByte('"');
        }
        try w.writeAll("/></g>\n");
    }

    // Emit deduplicated <use> glyph instances when glyph defs are active.
    if (use_glyph_defs) {
        for (v.glyph_runs) |gr| {
            if (gr.glyphs.len == 0 or gr.color.a <= 0) continue;
            const sc = gr.size / canonical_size;
            try w.writeAll("<g");
            try paint(w, "fill", gr.color);
            try w.writeAll(">");
            for (gr.glyphs) |g| {
                if (g.gid == 0) continue;
                try w.print("<use href=\"#g{d}_{d}\" transform=\"translate({d:.3},{d:.3}) scale({d:.5})\"/>", .{ gr.font, g.gid, g.x, g.y, sc });
            }
            try w.writeAll("</g>\n");
        }
    }

    // Emit semantic/accessible <text> overlay for hybrid (fill-opacity=0) and text (visible) modes.
    if (mode != .outline and v.text.len > 0) {
        for (v.text) |t| {
            const fill_op: []const u8 = if (mode == .hybrid) "0" else "1";
            try w.print("<text x=\"{d:.4}\" y=\"{d:.4}\" font-size=\"{d:.4}\" font-family=\"{s}\" fill=\"rgb(26,31,33)\" fill-opacity=\"{s}\">", .{
                t.baseline.x,
                t.baseline.y,
                t.size,
                switch (t.font) {
                    0, 3 => "serif",
                    2 => "monospace",
                    else => "sans-serif",
                },
                fill_op,
            });
            try escaped(w, t.value);
            try w.writeAll("</text>\n");
        }
    }
    try w.writeAll("</svg>\n");
}

pub const Timings = struct { surface_ns: i96 = 0, raster_ns: i96 = 0, png_encode_ns: i96 = 0, copy_metadata_ns: i96 = 0 };
fn now(io: ?std.Io) i96 {
    return if (io) |i| std.Io.Clock.awake.now(i).toNanoseconds() else 0;
}
pub fn png(a: std.mem.Allocator, v: s.Value, pixels: usize, max: usize) ![]u8 {
    var timing: Timings = .{};
    return pngTimed(a, v, pixels, max, null, &timing);
}
pub fn pngTimed(a: std.mem.Allocator, v: s.Value, pixels: usize, max: usize, io: ?std.Io, timing: *Timings) ![]u8 {
    const started = now(io);
    try s.validate(v);
    if (pixels < 240 or pixels > 4096) return error.LimitPixels;
    const scale = @as(f64, @floatFromInt(pixels)) / v.width_pt;
    const height: usize = @intFromFloat(@ceil(v.height_pt * scale));
    if (height > 4096 or pixels * height > 16_000_000) return error.LimitPixels;
    var image: ?*anyopaque = null;
    try n.check(n.fg_image_open(@intCast(pixels), @intCast(height), scale, &image));
    defer n.fg_image_close(image);
    const surface = now(io);
    if (v.background.a > 0) {
        const vs = [_]s.Vertex{ .{ .op = 0, .x = 0, .y = 0 }, .{ .op = 1, .x = v.width_pt, .y = 0 }, .{ .op = 1, .x = v.width_pt, .y = @as(f64, @floatFromInt(height)) / scale }, .{ .op = 1, .x = 0, .y = @as(f64, @floatFromInt(height)) / scale }, .{ .op = 4, .x = 0, .y = 0 } };
        try n.check(n.fg_draw(image, &vs, vs.len, .{}, v.background, 0, 0, 0, &.{}, 0, null));
    }
    for (v.images) |img| {
        try n.check(n.fg_draw_image(image, img.rgba.ptr, img.rgba.len, @intCast(img.px_w), @intCast(img.px_h), img.rect, @backingInt(img.interpolation), if (img.clip) |*r| r else null));
    }
    for (v.paths) |p| {
        try s.validatePath(p.vertices);
        try n.check(n.fg_draw(image, p.vertices.ptr, p.vertices.len, p.style.stroke, p.style.fill, p.style.width, @backingInt(p.style.join), @backingInt(p.style.cap), p.style.dash.ptr, p.style.dash.len, if (p.clip) |*r| r else null));
    }
    var bytes: [*]const u8 = undefined;
    var len: usize = 0;
    const drawn = now(io);
    try n.check(n.fg_png(image, &bytes, &len));
    const encoded = now(io);
    if (len + 34 > max) return error.LimitOutputBytes;
    if (len < 33 or !std.mem.eql(u8, bytes[12..16], "IHDR")) return error.GraphicsBackendFailure;
    const out = try a.alloc(u8, len + 34);
    @memcpy(out[0..33], bytes[0..33]);
    chunk(out[33..46], "sRGB", &.{0}); // perceptual rendering intent, sRGB samples
    var density: [9]u8 = undefined;
    const ppm: u32 = @intFromFloat(@round(scale * 72 / 0.0254));
    std.mem.writeInt(u32, density[0..4], ppm, .big);
    std.mem.writeInt(u32, density[4..8], ppm, .big);
    density[8] = 1;
    chunk(out[46..67], "pHYs", &density);
    @memcpy(out[67..], bytes[33..len]);
    timing.* = .{ .surface_ns = surface - started, .raster_ns = drawn - surface, .png_encode_ns = encoded - drawn, .copy_metadata_ns = now(io) - encoded };
    return out;
}
fn encodeRgbaPng(a: std.mem.Allocator, w: u32, h: u32, rgba: []const u8) ![]u8 {
    const row_bytes = @as(usize, w) * 4;
    const raw_len = (1 + row_bytes) * @as(usize, h);
    const raw = try a.alloc(u8, raw_len);
    defer a.free(raw);
    for (0..h) |y| {
        const dst = raw[y * (1 + row_bytes) ..][0 .. 1 + row_bytes];
        dst[0] = 0; // PNG filter type: None
        @memcpy(dst[1..], rgba[y * row_bytes ..][0..row_bytes]);
    }
    var zbuf = std.Io.Writer.Allocating.init(a);
    errdefer zbuf.deinit();
    try zbuf.ensureUnusedCapacity(64);
    const window_buf = try a.alloc(u8, std.compress.flate.max_window_len);
    defer a.free(window_buf);
    var comp = try std.compress.flate.Compress.init(&zbuf.writer, window_buf, .zlib, .level_6);
    try comp.writer.writeAll(raw);
    try comp.finish();
    const idat = try zbuf.toOwnedSlice();
    defer a.free(idat);

    const total = 8 + (12 + 13) + (12 + idat.len) + 12;
    const out = try a.alloc(u8, total);
    @memcpy(out[0..8], "\x89PNG\r\n\x1a\n");
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], w, .big);
    std.mem.writeInt(u32, ihdr[4..8], h, .big);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // RGBA
    ihdr[10] = 0;
    ihdr[11] = 0;
    ihdr[12] = 0;
    chunk(out[8..33], "IHDR", &ihdr);
    chunk(out[33..][0 .. 12 + idat.len], "IDAT", idat);
    chunk(out[33 + 12 + idat.len ..][0..12], "IEND", &.{});
    return out;
}
fn chunk(out: []u8, tag: *const [4]u8, payload: []const u8) void {
    std.mem.writeInt(u32, out[0..4], @intCast(payload.len), .big);
    @memcpy(out[4..8], tag);
    @memcpy(out[8..][0..payload.len], payload);
    const checksum = std.hash.crc.@"CRC-32/ISO-HDLC".hash(out[4..][0 .. 4 + payload.len]);
    std.mem.writeInt(u32, out[8 + payload.len ..][0..4], checksum, .big);
}
