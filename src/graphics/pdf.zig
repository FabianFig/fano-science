//! Deterministic native Zig PDF 1.7 exporter consuming `scene.Value`.
//! Zero external runtime dependencies (no Cairo, libharu, PoDoFo, LaTeX, or Ghostscript).
//! Emits exact physical MediaBox/TrimBox, vector paths, clipping, ExtGState RGBA alpha,
//! and embedded subsetted TrueType CIDFontType2 fonts with Identity-H & ToUnicode CMap.
const std = @import("std");
const s = @import("scene.zig");
const fonts = @import("fonts.zig");
const ot = @import("math/ot_math.zig");
const subset = @import("ttf_subset.zig");

const FontUse = struct {
    used_gids: std.AutoHashMap(u32, u32), // gid -> unicode codepoint
    font_index: usize,
    pdf_name: u8, // 0..4 => /F0../F4
};

fn escapePdfString(w: *std.Io.Writer, text: []const u8) !void {
    try w.writeByte('(');
    for (text) |c| {
        switch (c) {
            '(', ')', '\\' => {
                try w.writeByte('\\');
                try w.writeByte(c);
            },
            0...31 => try w.writeByte(' '),
            else => {
                if (c < 128) try w.writeByte(c) else try w.writeByte('?');
            },
        }
    }
    try w.writeByte(')');
}

fn findOrAddAlpha(list: *std.ArrayList(f64), a: std.mem.Allocator, alpha: f64) !usize {
    for (list.items, 0..) |v, i| {
        if (@abs(v - alpha) < 1e-4) return i;
    }
    const idx = list.items.len;
    try list.append(a, alpha);
    return idx;
}

fn flateCompress(a: std.mem.Allocator, input: []const u8) ![]u8 {
    var out_alloc = std.Io.Writer.Allocating.init(a);
    errdefer out_alloc.deinit();
    // Ensure output writer buffer has > 8 bytes capacity as asserted by Compress.init.
    try out_alloc.ensureUnusedCapacity(64);
    const window_buf = try a.alloc(u8, std.compress.flate.max_window_len);
    defer a.free(window_buf);
    var comp = try std.compress.flate.Compress.init(&out_alloc.writer, window_buf, .zlib, .level_6);
    try comp.writer.writeAll(input);
    try comp.finish();
    return out_alloc.toOwnedSlice();
}

fn writeToUnicodeCMap(a: std.mem.Allocator, w: *std.Io.Writer, map: *const std.AutoHashMap(u32, u32)) !void {
    try w.writeAll(
        \\ /CIDInit /ProcSet findresource begin
        \\12 dict begin
        \\begincmap
        \\/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def
        \\/CMapName /Fano-ToUnicode def
        \\/CMapType 2 def
        \\1 begincodespacerange
        \\<0000> <FFFF>
        \\endcodespacerange
        \\
    );
    var keys: std.ArrayList(u32) = .empty;
    defer keys.deinit(a);
    var it = map.iterator();
    while (it.next()) |e| {
        try keys.append(a, e.key_ptr.*);
    }
    if (keys.items.len > 0) {
        std.mem.sort(u32, keys.items, {}, std.sort.asc(u32));
        var emitted: usize = 0;
        while (emitted < keys.items.len) {
            const chunk = @min(100, keys.items.len - emitted);
            try w.print("{d} beginbfchar\n", .{chunk});
            for (keys.items[emitted .. emitted + chunk]) |gid| {
                const cp = map.get(gid) orelse ' ';
                if (gid > 0xFFFF) continue;
                if (cp <= 0xFFFF) {
                    try w.print("<{X:0>4}> <{X:0>4}>\n", .{ gid, cp });
                } else {
                    // Encode non-BMP Unicode (e.g. Math Italic U+1D434) as UTF-16BE surrogate pair!
                    const u = cp - 0x10000;
                    const hi: u16 = @intCast(0xD800 + (u >> 10));
                    const lo: u16 = @intCast(0xDC00 + (u & 0x3FF));
                    try w.print("<{X:0>4}> <{X:0>4}{X:0>4}>\n", .{ gid, hi, lo });
                }
            }
            try w.writeAll("endbfchar\n");
            emitted += chunk;
        }
    }
    try w.writeAll(
        \\endcmap
        \\CMapName currentdict /CMap defineresource pop
        \\end
        \\end
        \\
    );
}

pub const Meta = struct {
    title: []const u8 = "Fano scientific figure",
    subject: []const u8 = "Fano Science native vector PDF",
    creator: []const u8 = "fanosci-figure (Zig 0.17.1; Eigen 5.0.1; Blend2D 0.21.2)",
};

pub fn exportPdf(a: std.mem.Allocator, v: s.Value, fs: *const fonts.Fonts, meta: Meta, max_bytes: usize) ![]u8 {
    return exportPdfInner(a, v, fs, meta, max_bytes) catch |err| switch (err) {
        error.WriteFailed => error.OutOfMemory,
        else => err,
    };
}

fn exportPdfInner(a: std.mem.Allocator, v: s.Value, fs: *const fonts.Fonts, meta: Meta, max_bytes: usize) ![]u8 {
    try s.validate(v);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var offsets: std.ArrayList(usize) = .empty;
    defer offsets.deinit(a);

    // Track used fonts & their (gid -> unicode) maps in deterministic order.
    var font_uses: [fonts.font_count]FontUse = undefined;
    var font_used: [fonts.font_count]bool = @splat(false);
    for (0..fonts.font_count) |fi| {
        font_uses[fi] = .{ .used_gids = std.AutoHashMap(u32, u32).init(a), .font_index = fi, .pdf_name = @intCast(fi) };
    }
    defer {
        for (0..fonts.font_count) |fi| font_uses[fi].used_gids.deinit();
    }

    // Track which path indices belong to text/glyph runs so we emit real PDF text
    // instead of redundant path outlines when glyph_runs are present.
    var is_text_path: std.AutoHashMap(usize, void) = .init(a);
    defer is_text_path.deinit();
    for (v.text) |t| {
        if (v.glyph_runs.len > 0) try is_text_path.put(t.path_index, {});
    }
    for (v.glyph_runs) |gr| {
        if (gr.font >= fonts.font_count) continue;
        font_used[gr.font] = true;
        for (gr.glyphs) |g| {
            const existing = font_uses[gr.font].used_gids.get(g.gid);
            if (existing == null or existing.? == ' ') {
                try font_uses[gr.font].used_gids.put(g.gid, if (g.unicode != 0) g.unicode else ' ');
            }
        }
    }

    // Collect deduplicated alpha states.
    var alphas: std.ArrayList(f64) = .empty;
    defer alphas.deinit(a);
    _ = try findOrAddAlpha(&alphas, a, 1.0);
    if (v.background.a > 0) _ = try findOrAddAlpha(&alphas, a, v.background.a);
    for (v.paths) |p| {
        if (p.style.fill.a > 0) _ = try findOrAddAlpha(&alphas, a, p.style.fill.a);
        if (p.style.stroke.a > 0) _ = try findOrAddAlpha(&alphas, a, p.style.stroke.a);
    }
    for (v.glyph_runs) |gr| {
        if (gr.color.a > 0) _ = try findOrAddAlpha(&alphas, a, gr.color.a);
    }

    // Build PDF content stream in memory first.
    var content_alloc = std.Io.Writer.Allocating.init(a);
    defer content_alloc.deinit();
    const cw = &content_alloc.writer;
    const h = v.height_pt;

    // Background fill.
    if (v.background.a > 0) {
        const gs = try findOrAddAlpha(&alphas, a, v.background.a);
        try cw.print("q /GSF{d} gs {d:.5} {d:.5} {d:.5} rg 0 0 {d:.6} {d:.6} re f Q\n", .{ gs, v.background.r, v.background.g, v.background.b, v.width_pt, v.height_pt });
    }

    // Native raster images (/Image XObjects, drawn beneath vector overlays).
    var img_has_alpha = try a.alloc(bool, v.images.len);
    defer a.free(img_has_alpha);
    for (v.images, 0..) |img, ii| {
        var has_a = false;
        var px_i: usize = 3;
        while (px_i < img.rgba.len) : (px_i += 4) {
            if (img.rgba[px_i] < 255) {
                has_a = true;
                break;
            }
        }
        img_has_alpha[ii] = has_a;
        try cw.writeAll("q ");
        if (img.clip) |cr| {
            try cw.print("{d:.6} {d:.6} {d:.6} {d:.6} re W n ", .{ cr.x, h - (cr.y + cr.h), cr.w, cr.h });
        }
        try cw.print("{d:.6} 0 0 {d:.6} {d:.6} {d:.6} cm /Im{d} Do Q\n", .{
            img.rect.w,
            img.rect.h,
            img.rect.x,
            h - (img.rect.y + img.rect.h),
            ii,
        });
    }

    // Vector paths (excluding text outline paths when selectable glyph_runs are emitted).
    for (v.paths, 0..) |p, pi| {
        if (is_text_path.contains(pi)) continue;
        // Also skip individual Arabic/math glyph outline paths matching a glyph_run id when glyph_runs are emitted.
        if (v.glyph_runs.len > 0 and p.style.stroke.a == 0 and p.style.fill.a > 0) {
            var skip = false;
            for (v.glyph_runs) |gr| {
                if (std.mem.eql(u8, gr.id, p.id)) {
                    // Keep vector rules (4-5 vertex rectangles from math brackets/fraction bars).
                    if (p.vertices.len != 5) {
                        skip = true;
                        break;
                    }
                }
            }
            if (skip) continue;
        }
        const do_fill = p.style.fill.a > 0;
        const do_stroke = p.style.stroke.a > 0 and p.style.width > 0;
        if (!do_fill and !do_stroke) continue;

        try cw.writeAll("q ");
        if (p.clip) |cr| {
            try cw.print("{d:.6} {d:.6} {d:.6} {d:.6} re W n ", .{ cr.x, h - (cr.y + cr.h), cr.w, cr.h });
        }
        if (do_fill) {
            const gs = try findOrAddAlpha(&alphas, a, p.style.fill.a);
            try cw.print("/GSF{d} gs {d:.5} {d:.5} {d:.5} rg ", .{ gs, p.style.fill.r, p.style.fill.g, p.style.fill.b });
        }
        if (do_stroke) {
            const gs = try findOrAddAlpha(&alphas, a, p.style.stroke.a);
            const cap: u8 = switch (p.style.cap) {
                .butt => 0,
                .round => 1,
                .square => 2,
            };
            const join: u8 = switch (p.style.join) {
                .miter => 0,
                .round => 1,
                .bevel => 2,
            };
            try cw.print("/GSS{d} gs {d:.5} {d:.5} {d:.5} RG {d:.6} w {d} J {d} j ", .{ gs, p.style.stroke.r, p.style.stroke.g, p.style.stroke.b, p.style.width, cap, join });
        }
        var j: usize = 0;
        while (j < p.vertices.len) {
            const q = p.vertices[j];
            switch (q.op) {
                0 => {
                    try cw.print("{d:.5} {d:.5} m ", .{ q.x, h - q.y });
                    j += 1;
                },
                1 => {
                    try cw.print("{d:.5} {d:.5} l ", .{ q.x, h - q.y });
                    j += 1;
                },
                2 => {
                    const e = p.vertices[j + 1];
                    // Promote quadratic Bezier to exact cubic Bezier for PDF!
                    const prev = p.vertices[j - 1];
                    const c1x = prev.x + (2.0 / 3.0) * (q.x - prev.x);
                    const c1y = prev.y + (2.0 / 3.0) * (q.y - prev.y);
                    const c2x = e.x + (2.0 / 3.0) * (q.x - e.x);
                    const c2y = e.y + (2.0 / 3.0) * (q.y - e.y);
                    try cw.print("{d:.5} {d:.5} {d:.5} {d:.5} {d:.5} {d:.5} c ", .{ c1x, h - c1y, c2x, h - c2y, e.x, h - e.y });
                    j += 2;
                },
                3 => {
                    const c = p.vertices[j + 1];
                    const e = p.vertices[j + 2];
                    try cw.print("{d:.5} {d:.5} {d:.5} {d:.5} {d:.5} {d:.5} c ", .{ q.x, h - q.y, c.x, h - c.y, e.x, h - e.y });
                    j += 3;
                },
                4 => {
                    try cw.writeAll("h ");
                    j += 1;
                },
                else => return error.InvalidPath,
            }
        }
        const paint_op: []const u8 = if (do_fill and do_stroke) "B" else if (do_fill) "f" else "S";
        try cw.print("{s} Q\n", .{paint_op});
    }

    // Embedded, selectable, searchable glyph runs!
    for (v.glyph_runs) |gr| {
        if (gr.glyphs.len == 0 or gr.color.a <= 0) continue;
        const gs = try findOrAddAlpha(&alphas, a, gr.color.a);
        try cw.print("q /GSF{d} gs /GSS0 gs {d:.5} {d:.5} {d:.5} rg BT /F{d} {d:.4} Tf\n", .{ gs, gr.color.r, gr.color.g, gr.color.b, gr.font, gr.size });
        for (gr.glyphs) |g| {
            if (g.gid > 0xFFFF) continue;
            try cw.print("1 0 0 1 {d:.5} {d:.5} Tm <{X:0>4}> Tj\n", .{ g.x, h - g.y, g.gid });
        }
        try cw.writeAll("ET Q\n");
    }

    const content = content_alloc.written();

    // Begin PDF 1.7 serialization.
    var pdf_buf = std.Io.Writer.Allocating.init(a);
    defer pdf_buf.deinit();
    const pw = &pdf_buf.writer;
    try pw.writeAll("%PDF-1.7\n%\xE2\xE3\xCF\xD3\n");

    // Helper to record object offset.
    const beginObj = struct {
        fn call(w: *std.Io.Writer.Allocating, offs: *std.ArrayList(usize), alloc: std.mem.Allocator) !usize {
            const id = offs.items.len + 1;
            try offs.append(alloc, w.written().len);
            try w.writer.print("{d} 0 obj\n", .{id});
            return id;
        }
    }.call;

    // Reserve fixed IDs:
    // 1 = Catalog, 2 = Pages, 3 = Page, 4 = Info, 5 = Content stream
    // Following IDs: ExtGState, Font objects (4 objs per used font: Type0, CIDFont, Descriptor, FontFile2, ToUnicode = 5 objs)
    const catalog_id: usize = 1;
    const pages_id: usize = 2;
    const page_id: usize = 3;
    const info_id: usize = 4;
    const content_id: usize = 5;

    var next_id: usize = 6;
    const gsf_base_id = next_id;
    next_id += alphas.items.len;
    const gss_base_id = next_id;
    next_id += alphas.items.len;

    var font_obj_ids: [fonts.font_count]usize = @splat(0);
    for (0..fonts.font_count) |fi| {
        if (!font_used[fi]) continue;
        font_obj_ids[fi] = next_id;
        next_id += 5; // Type0, CIDFontType2, FontDescriptor, FontFile2, ToUnicode
    }

    var img_obj_ids = try a.alloc(usize, v.images.len);
    defer a.free(img_obj_ids);
    var smask_obj_ids = try a.alloc(usize, v.images.len);
    defer a.free(smask_obj_ids);
    for (v.images, 0..) |_, ii| {
        img_obj_ids[ii] = next_id;
        next_id += 1;
        if (img_has_alpha[ii]) {
            smask_obj_ids[ii] = next_id;
            next_id += 1;
        } else {
            smask_obj_ids[ii] = 0;
        }
    }

    // 1: Catalog
    _ = try beginObj(&pdf_buf, &offsets, a);
    try pw.print("<< /Type /Catalog /Pages {d} 0 R >>\nendobj\n", .{pages_id});

    // 2: Pages
    _ = try beginObj(&pdf_buf, &offsets, a);
    try pw.print("<< /Type /Pages /Kids [{d} 0 R] /Count 1 >>\nendobj\n", .{page_id});

    // 3: Page (exact physical MediaBox & TrimBox in points!)
    _ = try beginObj(&pdf_buf, &offsets, a);
    try pw.print("<< /Type /Page /Parent {d} 0 R /MediaBox [0 0 {d:.6} {d:.6}] /TrimBox [0 0 {d:.6} {d:.6}] /Resources << /ExtGState << ", .{ pages_id, v.width_pt, v.height_pt, v.width_pt, v.height_pt });
    for (0..alphas.items.len) |gi| {
        try pw.print("/GSF{d} {d} 0 R /GSS{d} {d} 0 R ", .{ gi, gsf_base_id + gi, gi, gss_base_id + gi });
    }
    try pw.writeAll(">> /Font << ");
    for (0..fonts.font_count) |fi| {
        if (font_used[fi]) try pw.print("/F{d} {d} 0 R ", .{ fi, font_obj_ids[fi] });
    }
    try pw.writeAll(">> ");
    if (v.images.len > 0) {
        try pw.writeAll("/XObject << ");
        for (v.images, 0..) |_, ii| {
            try pw.print("/Im{d} {d} 0 R ", .{ ii, img_obj_ids[ii] });
        }
        try pw.writeAll(">> ");
    }
    try pw.print(">> /Contents {d} 0 R >>\nendobj\n", .{content_id});

    // 4: Info (deterministic metadata; zero host usernames, paths, or timestamps)
    _ = try beginObj(&pdf_buf, &offsets, a);
    try pw.writeAll("<< /Title ");
    try escapePdfString(pw, meta.title);
    try pw.writeAll(" /Subject ");
    try escapePdfString(pw, meta.subject);
    try pw.writeAll(" /Creator ");
    try escapePdfString(pw, meta.creator);
    try pw.writeAll(" /Producer (fano-sci-pdf-0.2.0-alpha) >>\nendobj\n");

    // 5: Content stream (FlateDecode compressed, deterministic zlib level 6)
    const content_z = try flateCompress(a, content);
    defer a.free(content_z);
    _ = try beginObj(&pdf_buf, &offsets, a);
    try pw.print("<< /Length {d} /Filter /FlateDecode >>\nstream\n", .{content_z.len});
    try pw.writeAll(content_z);
    try pw.writeAll("\nendstream\nendobj\n");

    // Separate fill (/ca) and stroke (/CA) ExtGState objects so stroke alpha
    // NEVER clobbers fill alpha (or vice versa) on combined fill+stroke paths.
    for (alphas.items) |alpha| {
        _ = try beginObj(&pdf_buf, &offsets, a);
        try pw.print("<< /Type /ExtGState /ca {d:.5} >>\nendobj\n", .{alpha});
    }
    for (alphas.items) |alpha| {
        _ = try beginObj(&pdf_buf, &offsets, a);
        try pw.print("<< /Type /ExtGState /CA {d:.5} >>\nendobj\n", .{alpha});
    }

    // Embedded subsetted TrueType fonts + CIDFontType2 + ToUnicode CMap
    for (0..fonts.font_count) |fi| {
        if (!font_used[fi]) continue;
        const base = font_obj_ids[fi];
        const cid_id = base + 1;
        const desc_id = base + 2;
        const ff2_id = base + 3;
        const tounicode_id = base + 4;
        const fm = fs.metrics[fi].?;
        const font_name = switch (fi) {
            0 => "STIXTwoText-VF",
            1 => "IBMPlexSans-Regular",
            2 => "IBMPlexMono-Regular",
            3 => "STIXTwoMath-Regular",
            4 => "IBMPlexSansArabic-Regular",
            else => "FanoFont",
        };

        // Collect used GIDs sorted for deterministic subsetting and /W widths array.
        var gids_list: std.ArrayList(u32) = .empty;
        defer gids_list.deinit(a);
        var it = font_uses[fi].used_gids.keyIterator();
        while (it.next()) |kp| try gids_list.append(a, kp.*);
        std.mem.sort(u32, gids_list.items, {}, std.sort.asc(u32));

        // Build subsetted TrueType stream.
        const subset_bytes = try subset.subset(a, fs.bytes[fi].?, gids_list.items);
        defer a.free(subset_bytes);

        // Build ToUnicode CMap bytes.
        var cmap_buf = std.Io.Writer.Allocating.init(a);
        defer cmap_buf.deinit();
        try writeToUnicodeCMap(a, &cmap_buf.writer, &font_uses[fi].used_gids);
        const cmap_bytes = cmap_buf.written();
        const subset_z = try flateCompress(a, subset_bytes);
        defer a.free(subset_z);
        const cmap_z = try flateCompress(a, cmap_bytes);
        defer a.free(cmap_z);

        // base: Type0 font dict
        _ = try beginObj(&pdf_buf, &offsets, a);
        try pw.print("<< /Type /Font /Subtype /Type0 /BaseFont /FANO+{s} /Encoding /Identity-H /DescendantFonts [{d} 0 R] /ToUnicode {d} 0 R >>\nendobj\n", .{ font_name, cid_id, tounicode_id });

        // base+1: CIDFontType2
        _ = try beginObj(&pdf_buf, &offsets, a);
        try pw.print("<< /Type /Font /Subtype /CIDFontType2 /BaseFont /FANO+{s} /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor {d} 0 R /CIDToGIDMap /Identity /DW 500 /W [ ", .{ font_name, desc_id });
        for (gids_list.items) |gid| {
            try pw.print("{d} [{d}] ", .{ gid, fm.advanceWidth1000(gid) });
        }
        try pw.writeAll("] >>\nendobj\n");

        // base+2: FontDescriptor
        const scale = 1000.0 / @as(f64, @floatFromInt(fm.units_per_em));
        _ = try beginObj(&pdf_buf, &offsets, a);
        try pw.print("<< /Type /FontDescriptor /FontName /FANO+{s} /Flags 4 /FontBBox [{d:.0} {d:.0} {d:.0} {d:.0}] /ItalicAngle 0 /Ascent {d:.0} /Descent {d:.0} /CapHeight {d:.0} /StemV 80 /FontFile2 {d} 0 R >>\nendobj\n", .{
            font_name,
            @as(f64, @floatFromInt(fm.x_min)) * scale,
            @as(f64, @floatFromInt(fm.y_min)) * scale,
            @as(f64, @floatFromInt(fm.x_max)) * scale,
            @as(f64, @floatFromInt(fm.y_max)) * scale,
            @as(f64, @floatFromInt(fm.ascender)) * scale,
            @as(f64, @floatFromInt(fm.descender)) * scale,
            @as(f64, @floatFromInt(fm.ascender)) * scale * 0.72,
            ff2_id,
        });

        // base+3: FontFile2 (embedded TrueType subset, FlateDecode compressed)
        _ = try beginObj(&pdf_buf, &offsets, a);
        try pw.print("<< /Length {d} /Length1 {d} /Filter /FlateDecode >>\nstream\n", .{ subset_z.len, subset_bytes.len });
        try pw.writeAll(subset_z);
        try pw.writeAll("\nendstream\nendobj\n");

        // base+4: ToUnicode CMap (FlateDecode compressed)
        _ = try beginObj(&pdf_buf, &offsets, a);
        try pw.print("<< /Length {d} /Filter /FlateDecode >>\nstream\n", .{cmap_z.len});
        try pw.writeAll(cmap_z);
        try pw.writeAll("\nendstream\nendobj\n");
    }

    // Native /Image XObjects (+ optional /SMask when any pixel has alpha < 255)
    for (v.images, 0..) |img, ii| {
        const px_count = @as(usize, img.px_w) * @as(usize, img.px_h);
        const rgb = try a.alloc(u8, px_count * 3);
        defer a.free(rgb);
        for (0..px_count) |k| {
            rgb[k * 3 + 0] = img.rgba[k * 4 + 0];
            rgb[k * 3 + 1] = img.rgba[k * 4 + 1];
            rgb[k * 3 + 2] = img.rgba[k * 4 + 2];
        }
        const rgb_z = try flateCompress(a, rgb);
        defer a.free(rgb_z);
        const interp_str: []const u8 = if (img.interpolation == .nearest) "false" else "true";
        _ = try beginObj(&pdf_buf, &offsets, a);
        if (img_has_alpha[ii]) {
            try pw.print("<< /Type /XObject /Subtype /Image /Width {d} /Height {d} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Interpolate {s} /SMask {d} 0 R /Filter /FlateDecode /Length {d} >>\nstream\n", .{
                img.px_w, img.px_h, interp_str, smask_obj_ids[ii], rgb_z.len,
            });
        } else {
            try pw.print("<< /Type /XObject /Subtype /Image /Width {d} /Height {d} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Interpolate {s} /Filter /FlateDecode /Length {d} >>\nstream\n", .{
                img.px_w, img.px_h, interp_str, rgb_z.len,
            });
        }
        try pw.writeAll(rgb_z);
        try pw.writeAll("\nendstream\nendobj\n");

        if (img_has_alpha[ii]) {
            const alpha_plane = try a.alloc(u8, px_count);
            defer a.free(alpha_plane);
            for (0..px_count) |k| {
                alpha_plane[k] = img.rgba[k * 4 + 3];
            }
            const alpha_z = try flateCompress(a, alpha_plane);
            defer a.free(alpha_z);
            _ = try beginObj(&pdf_buf, &offsets, a);
            try pw.print("<< /Type /XObject /Subtype /Image /Width {d} /Height {d} /ColorSpace /DeviceGray /BitsPerComponent 8 /Interpolate false /Filter /FlateDecode /Length {d} >>\nstream\n", .{
                img.px_w, img.px_h, alpha_z.len,
            });
            try pw.writeAll(alpha_z);
            try pw.writeAll("\nendstream\nendobj\n");
        }
    }

    // xref table
    const xref_pos = pdf_buf.written().len;
    try pw.print("xref\n0 {d}\n0000000000 65535 f \n", .{offsets.items.len + 1});
    for (offsets.items) |off| {
        try pw.print("{d:0>10} 00000 n \n", .{off});
    }
    try pw.print("trailer\n<< /Size {d} /Root {d} 0 R /Info {d} 0 R >>\nstartxref\n{d}\n%%EOF\n", .{ offsets.items.len + 1, catalog_id, info_id, xref_pos });

    const final = pdf_buf.written();
    if (final.len > max_bytes) return error.LimitOutputBytes;
    return a.dupe(u8, final);
}
