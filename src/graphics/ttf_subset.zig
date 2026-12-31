//! Pure-Zig TrueType subsetter for PDF CIDFontType2 embedding.
//! Preserves original glyph IDs (safe for Identity-H & compound glyphs) by
//! stripping unused glyph payloads from `glyf` and updating `loca` offsets.
const std = @import("std");
const ot = @import("math/ot_math.zig");

const TableSlice = struct {
    tag: [4]u8,
    data: []const u8,
};

fn tableChecksum(data: []const u8) u32 {
    var sum: u32 = 0;
    var i: usize = 0;
    while (i < data.len) : (i += 4) {
        var word: [4]u8 = .{ 0, 0, 0, 0 };
        const n = @min(4, data.len - i);
        @memcpy(word[0..n], data[i .. i + n]);
        sum +%= std.mem.readInt(u32, &word, .big);
    }
    return sum;
}

const max_compound_depth: usize = 16;

fn markCompoundDeps(glyf: []const u8, loca: []const u8, short_loca: bool, num_glyphs: usize, used: []bool, visiting: []bool, gid: usize, depth: usize) !void {
    if (depth > max_compound_depth) return error.InvalidFont;
    if (gid >= num_glyphs) return;
    if (visiting[gid]) return error.InvalidFont;
    const off0: usize = if (short_loca) @as(usize, ot.readU16(loca, gid * 2) orelse return error.InvalidFont) * 2 else @as(usize, ot.readU32(loca, gid * 4) orelse return error.InvalidFont);
    const off1: usize = if (short_loca) @as(usize, ot.readU16(loca, (gid + 1) * 2) orelse return error.InvalidFont) * 2 else @as(usize, ot.readU32(loca, (gid + 1) * 4) orelse return error.InvalidFont);
    if (off1 < off0 or off1 > glyf.len) return error.InvalidFont;
    if (off1 == off0 or off0 + 10 > glyf.len) return;
    const n_contours = ot.readI16(glyf, off0) orelse return error.InvalidFont;
    if (n_contours >= 0) return; // simple glyph
    visiting[gid] = true;
    defer visiting[gid] = false;
    // Compound glyph: walk component records after 10-byte header.
    var pos: usize = off0 + 10;
    while (pos + 4 <= off1) {
        const flags = ot.readU16(glyf, pos) orelse return error.InvalidFont;
        const comp_gid = ot.readU16(glyf, pos + 2) orelse return error.InvalidFont;
        pos += 4;
        if (comp_gid < num_glyphs) {
            if (visiting[comp_gid]) return error.InvalidFont;
            if (!used[comp_gid]) {
                used[comp_gid] = true;
                try markCompoundDeps(glyf, loca, short_loca, num_glyphs, used, visiting, comp_gid, depth + 1);
            }
        }
        if ((flags & 0x0001) != 0) pos += 4 else pos += 2; // ARG_1_AND_2_ARE_WORDS
        if ((flags & 0x0008) != 0) {
            pos += 2; // WE_HAVE_A_SCALE
        } else if ((flags & 0x0040) != 0) {
            pos += 4; // WE_HAVE_AN_X_AND_Y_SCALE
        } else if ((flags & 0x0080) != 0) {
            pos += 8; // WE_HAVE_A_TWO_BY_TWO
        }
        if ((flags & 0x0020) == 0) break; // MORE_COMPONENTS
    }
}

/// Produce a deterministic TrueType subset containing only `used_gids` (plus
/// `.notdef` gid 0 and any compound-glyph dependencies). Original GIDs stay intact.
pub fn subset(a: std.mem.Allocator, font_bytes: []const u8, used_gids: []const u32) ![]u8 {
    if (font_bytes.len < 12) return error.InvalidFont;
    const head_src = ot.findTable(font_bytes, "head") orelse return error.InvalidFont;
    const maxp_src = ot.findTable(font_bytes, "maxp") orelse return error.InvalidFont;
    const loca_src = ot.findTable(font_bytes, "loca") orelse return error.InvalidFont;
    const glyf_src = ot.findTable(font_bytes, "glyf") orelse return error.InvalidFont;
    const hhea_src = ot.findTable(font_bytes, "hhea") orelse return error.InvalidFont;
    const hmtx_src = ot.findTable(font_bytes, "hmtx") orelse return error.InvalidFont;

    const num_glyphs: usize = ot.readU16(maxp_src, 4) orelse return error.InvalidFont;
    const index_to_loc_fmt = ot.readI16(head_src, 50) orelse return error.InvalidFont;
    const short_loca = index_to_loc_fmt == 0;
    if (num_glyphs == 0) return error.InvalidFont;
    const required_loca: usize = (num_glyphs + 1) * (if (short_loca) @as(usize, 2) else 4);
    if (loca_src.len < required_loca) return error.InvalidFont;

    const used = try a.alloc(bool, num_glyphs);
    defer a.free(used);
    @memset(used, false);
    const visiting = try a.alloc(bool, num_glyphs);
    defer a.free(visiting);
    @memset(visiting, false);
    used[0] = true; // always retain .notdef
    for (used_gids) |g| {
        if (g < num_glyphs) {
            used[g] = true;
        }
    }
    // Recursively pull in compound-glyph components with cycle/depth protection.
    for (0..num_glyphs) |g| {
        if (used[g]) try markCompoundDeps(glyf_src, loca_src, short_loca, num_glyphs, used, visiting, g, 0);
    }

    // Build compact glyf and long-format loca (always 4-byte offsets for safety).
    var new_glyf: std.ArrayList(u8) = .empty;
    defer new_glyf.deinit(a);
    const new_loca = try a.alloc(u8, (num_glyphs + 1) * 4);
    defer a.free(new_loca);

    for (0..num_glyphs) |g| {
        std.mem.writeInt(u32, new_loca[g * 4 ..][0..4], @intCast(new_glyf.items.len), .big);
        if (!used[g]) continue;
        const off0: usize = if (short_loca) @as(usize, ot.readU16(loca_src, g * 2) orelse 0) * 2 else @as(usize, ot.readU32(loca_src, g * 4) orelse 0);
        const off1: usize = if (short_loca) @as(usize, ot.readU16(loca_src, (g + 1) * 2) orelse 0) * 2 else @as(usize, ot.readU32(loca_src, (g + 1) * 4) orelse 0);
        if (off1 > off0 and off1 <= glyf_src.len) {
            try new_glyf.appendSlice(a, glyf_src[off0..off1]);
            // 4-byte align each glyph payload.
            while (new_glyf.items.len % 4 != 0) try new_glyf.append(a, 0);
        }
    }
    std.mem.writeInt(u32, new_loca[num_glyphs * 4 ..][0..4], @intCast(new_glyf.items.len), .big);

    // Clone head so we can set indexToLocFormat = 1 (long offsets) and zero checkSumAdjustment.
    const new_head = try a.dupe(u8, head_src);
    defer a.free(new_head);
    if (new_head.len < 54) return error.InvalidFont;
    std.mem.writeInt(u32, new_head[8..12], 0, .big);
    std.mem.writeInt(i16, new_head[50..52], 1, .big); // long loca

    // Minimal tables required for PDF CIDFontType2. Ordered alphabetically by tag.
    var tables_buf: [10]TableSlice = undefined;
    var tc: usize = 0;
    const os2 = ot.findTable(font_bytes, "OS/2");
    if (os2) |t| {
        tables_buf[tc] = .{ .tag = "OS/2".*, .data = t };
        tc += 1;
    }
    tables_buf[tc] = .{ .tag = "glyf".*, .data = new_glyf.items };
    tc += 1;
    tables_buf[tc] = .{ .tag = "head".*, .data = new_head };
    tc += 1;
    tables_buf[tc] = .{ .tag = "hhea".*, .data = hhea_src };
    tc += 1;
    tables_buf[tc] = .{ .tag = "hmtx".*, .data = hmtx_src };
    tc += 1;
    tables_buf[tc] = .{ .tag = "loca".*, .data = new_loca };
    tc += 1;
    tables_buf[tc] = .{ .tag = "maxp".*, .data = maxp_src };
    tc += 1;
    const name_t = ot.findTable(font_bytes, "name");
    if (name_t) |t| {
        tables_buf[tc] = .{ .tag = "name".*, .data = t };
        tc += 1;
    }
    const post_t = ot.findTable(font_bytes, "post");
    if (post_t) |t| {
        tables_buf[tc] = .{ .tag = "post".*, .data = t };
        tc += 1;
    }
    const tables = tables_buf[0..tc];

    // Assemble SFNT header + table directory + 4-byte aligned table payloads.
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    const header_len = 12 + tables.len * 16;
    try out.resize(a, header_len);
    std.mem.writeInt(u32, out.items[0..4], 0x00010000, .big); // TrueType
    std.mem.writeInt(u16, out.items[4..6], @intCast(tables.len), .big);
    var entry_selector: u16 = 0;
    var search_range: u16 = 16;
    while (@as(usize, search_range) * 2 <= tables.len * 16) {
        search_range *= 2;
        entry_selector += 1;
    }
    const range_shift: u16 = @intCast(tables.len * 16 - search_range);
    std.mem.writeInt(u16, out.items[6..8], search_range, .big);
    std.mem.writeInt(u16, out.items[8..10], entry_selector, .big);
    std.mem.writeInt(u16, out.items[10..12], range_shift, .big);

    var head_dir_offset: usize = 0;
    for (tables, 0..) |tbl, i| {
        const off: u32 = @intCast(out.items.len);
        const rec = 12 + i * 16;
        @memcpy(out.items[rec .. rec + 4], &tbl.tag);
        std.mem.writeInt(u32, out.items[rec + 4 ..][0..4], tableChecksum(tbl.data), .big);
        std.mem.writeInt(u32, out.items[rec + 8 ..][0..4], off, .big);
        std.mem.writeInt(u32, out.items[rec + 12 ..][0..4], @intCast(tbl.data.len), .big);
        if (std.mem.eql(u8, &tbl.tag, "head")) head_dir_offset = off;
        try out.appendSlice(a, tbl.data);
        while (out.items.len % 4 != 0) try out.append(a, 0);
    }

    // Write valid head.checkSumAdjustment.
    if (head_dir_offset + 12 <= out.items.len) {
        const adj = @as(u32, 0xB1B0AFBA) -% tableChecksum(out.items);
        std.mem.writeInt(u32, out.items[head_dir_offset + 8 ..][0..4], adj, .big);
    }
    return out.toOwnedSlice(a);
}
