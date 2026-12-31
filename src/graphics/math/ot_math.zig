//! Pure-Zig, bounds-checked OpenType SFNT and MATH table reader.
//! Zero external C dependencies; reads directly from pinned font bytes.
const std = @import("std");

pub const Constants = struct {
    units_per_em: u16,
    script_percent_scale_down: i16 = 70,
    script_script_percent_scale_down: i16 = 55,
    axis_height: i16 = 250,
    subscript_shift_down: i16 = 210,
    superscript_shift_up: i16 = 360,
    superscript_shift_up_cramped: i16 = 280,
    subscript_top_max: i16 = 350,
    superscript_bottom_min: i16 = 120,
    sub_superscript_gap_min: i16 = 150,
    fraction_num_display_up: i16 = 600,
    fraction_num_up: i16 = 450,
    fraction_denom_display_down: i16 = 600,
    fraction_denom_down: i16 = 450,
    fraction_num_gap_min: i16 = 120,
    fraction_denom_gap_min: i16 = 120,
    fraction_rule_thickness: i16 = 68,
    min_connector_overlap: i16 = 100,
};

pub const Table = struct {
    tag: [4]u8,
    offset: u32,
    length: u32,
};

pub fn findTable(bytes: []const u8, tag: *const [4]u8) ?[]const u8 {
    if (bytes.len < 12) return null;
    const num_tables = readU16(bytes, 4) orelse return null;
    var i: usize = 0;
    while (i < num_tables) : (i += 1) {
        const rec = 12 + i * 16;
        if (rec + 16 > bytes.len) return null;
        if (std.mem.eql(u8, bytes[rec .. rec + 4], tag)) {
            const off = readU32(bytes, rec + 8) orelse return null;
            const len = readU32(bytes, rec + 12) orelse return null;
            if (@as(u64, off) + @as(u64, len) > bytes.len) return null;
            return bytes[off .. off + len];
        }
    }
    return null;
}

pub fn readU16(b: []const u8, off: usize) ?u16 {
    if (off + 2 > b.len) return null;
    return std.mem.readInt(u16, b[off..][0..2], .big);
}

pub fn readI16(b: []const u8, off: usize) ?i16 {
    if (off + 2 > b.len) return null;
    return std.mem.readInt(i16, b[off..][0..2], .big);
}

pub fn readU32(b: []const u8, off: usize) ?u32 {
    if (off + 4 > b.len) return null;
    return std.mem.readInt(u32, b[off..][0..4], .big);
}

pub const FontMetrics = struct {
    units_per_em: u16,
    ascender: i16,
    descender: i16,
    num_hmetrics: u16,
    num_glyphs: u16,
    x_min: i16,
    y_min: i16,
    x_max: i16,
    y_max: i16,
    hmtx: []const u8,
    math: ?[]const u8,
    constants: Constants,

    pub fn parse(bytes: []const u8) !FontMetrics {
        const head = findTable(bytes, "head") orelse return error.InvalidFont;
        const hhea = findTable(bytes, "hhea") orelse return error.InvalidFont;
        const maxp = findTable(bytes, "maxp") orelse return error.InvalidFont;
        const hmtx = findTable(bytes, "hmtx") orelse return error.InvalidFont;
        const upem = readU16(head, 18) orelse return error.InvalidFont;
        if (upem == 0) return error.InvalidFont;
        const x_min = readI16(head, 36) orelse return error.InvalidFont;
        const y_min = readI16(head, 38) orelse return error.InvalidFont;
        const x_max = readI16(head, 40) orelse return error.InvalidFont;
        const y_max = readI16(head, 42) orelse return error.InvalidFont;
        const asc = readI16(hhea, 4) orelse return error.InvalidFont;
        const desc = readI16(hhea, 6) orelse return error.InvalidFont;
        const nhm = readU16(hhea, 34) orelse return error.InvalidFont;
        const ng = readU16(maxp, 4) orelse return error.InvalidFont;
        if (nhm == 0) return error.InvalidFont;
        const math = findTable(bytes, "MATH");
        var constants: Constants = .{ .units_per_em = upem };
        if (math) |mt| {
            constants = parseMathConstants(mt, upem) catch constants;
        }
        return .{
            .units_per_em = upem,
            .ascender = asc,
            .descender = desc,
            .num_hmetrics = nhm,
            .num_glyphs = ng,
            .x_min = x_min,
            .y_min = y_min,
            .x_max = x_max,
            .y_max = y_max,
            .hmtx = hmtx,
            .math = math,
            .constants = constants,
        };
    }

    /// Return glyph advance width in PDF 1000-unit space.
    pub fn advanceWidth1000(fm: FontMetrics, gid: u32) i32 {
        const idx: usize = if (gid < fm.num_hmetrics) gid else fm.num_hmetrics - 1;
        const raw = readU16(fm.hmtx, idx * 4) orelse 0;
        return @intFromFloat(@round(@as(f64, @floatFromInt(raw)) * 1000.0 / @as(f64, @floatFromInt(fm.units_per_em))));
    }

    /// Return OpenType MATH italics correction for glyph `gid` in font design units (0 if absent).
    pub fn italicsCorrection(fm: FontMetrics, gid: u32) i16 {
        const mt = fm.math orelse return 0;
        if (mt.len < 10) return 0;
        const glyph_info_off = readU16(mt, 6) orelse return 0;
        if (glyph_info_off == 0 or @as(usize, glyph_info_off) + 4 > mt.len) return 0;
        const ic_rel = readU16(mt, glyph_info_off) orelse return 0;
        if (ic_rel == 0) return 0;
        const ic_off = @as(usize, glyph_info_off) + ic_rel;
        if (ic_off + 4 > mt.len) return 0;
        const cov_rel = readU16(mt, ic_off) orelse return 0;
        const count = readU16(mt, ic_off + 2) orelse return 0;
        const idx = coverageIndex(mt, ic_off + cov_rel, gid) orelse return 0;
        if (idx >= count) return 0;
        return readI16(mt, ic_off + 4 + idx * 4) orelse 0;
    }

    /// Return the smallest vertical glyph variant whose advance >= `min_height` (design units), if available.
    pub fn verticalVariant(fm: FontMetrics, gid: u32, min_height: i32) ?u32 {
        const mt = fm.math orelse return null;
        if (mt.len < 10) return null;
        const vars_off = readU16(mt, 8) orelse return null;
        if (vars_off == 0 or @as(usize, vars_off) + 10 > mt.len) return null;
        const min_ov = readU16(mt, vars_off) orelse 0;
        _ = min_ov;
        const vcov_rel = readU16(mt, vars_off + 2) orelse return null;
        const vcount = readU16(mt, vars_off + 6) orelse return null;
        if (vcov_rel == 0) return null;
        const idx = coverageIndex(mt, @as(usize, vars_off) + vcov_rel, gid) orelse return null;
        if (idx >= vcount) return null;
        const constr_rel = readU16(mt, @as(usize, vars_off) + 10 + idx * 2) orelse return null;
        if (constr_rel == 0) return null;
        const c_off = @as(usize, vars_off) + constr_rel;
        if (c_off + 4 > mt.len) return null;
        const variant_count = readU16(mt, c_off + 2) orelse return null;
        var chosen: ?u32 = null;
        var i: usize = 0;
        while (i < variant_count) : (i += 1) {
            const v_off = c_off + 4 + i * 4;
            if (v_off + 4 > mt.len) break;
            const v_gid = readU16(mt, v_off) orelse break;
            const v_adv = readU16(mt, v_off + 2) orelse break;
            chosen = v_gid;
            if (@as(i32, v_adv) >= min_height) return v_gid;
        }
        return chosen;
    }

    pub fn designToPt(fm: FontMetrics, units: anytype, size_pt: f64) f64 {
        return @as(f64, @floatFromInt(units)) * size_pt / @as(f64, @floatFromInt(fm.units_per_em));
    }
};

fn coverageIndex(table: []const u8, cov_off: usize, gid: u32) ?usize {
    const fmt = readU16(table, cov_off) orelse return null;
    if (fmt == 1) {
        const count = readU16(table, cov_off + 2) orelse return null;
        var lo: usize = 0;
        var hi: usize = count;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const g = readU16(table, cov_off + 4 + mid * 2) orelse return null;
            if (g == gid) return mid;
            if (g < gid) lo = mid + 1 else hi = mid;
        }
        return null;
    } else if (fmt == 2) {
        const count = readU16(table, cov_off + 2) orelse return null;
        var lo: usize = 0;
        var hi: usize = count;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const off = cov_off + 4 + mid * 6;
            const start = readU16(table, off) orelse return null;
            const end = readU16(table, off + 2) orelse return null;
            const start_idx = readU16(table, off + 4) orelse return null;
            if (gid < start) {
                hi = mid;
            } else if (gid > end) {
                lo = mid + 1;
            } else {
                return @as(usize, start_idx) + @as(usize, gid - start);
            }
        }
        return null;
    }
    return null;
}

fn readMathValueRecord(mt: []const u8, off: usize) ?i16 {
    return readI16(mt, off);
}

fn parseMathConstants(mt: []const u8, upem: u16) !Constants {
    // OpenType MATH header: majorVersion(u16), minorVersion(u16),
    // mathConstantsOffset(u16), mathGlyphInfoOffset(u16), mathVariantsOffset(u16).
    if (mt.len < 10) return error.InvalidMathTable;
    const major = readU16(mt, 0) orelse return error.InvalidMathTable;
    if (major != 1) return error.InvalidMathTable;
    const mc = readU16(mt, 4) orelse return error.InvalidMathTable;
    if (mc == 0 or @as(usize, mc) + 4 > mt.len) return error.InvalidMathTable;
    const base: usize = mc;
    var c: Constants = .{ .units_per_em = upem };
    // Exact byte offsets per OpenType MATH spec (MathConstants table):
    // 0: scriptPercentScaleDown (i16)
    // 2: scriptScriptPercentScaleDown (i16)
    // 4: delimitedSubFormulaMinHeight (u16)
    // 6: displayOperatorMinHeight (u16)
    // 8: mathLeading (MathValueRecord, 4 bytes)
    // 12: axisHeight (MVR)
    // 16: accentBaseHeight (MVR)
    // 20: flattenedAccentBaseHeight (MVR)
    // 24: subscriptShiftDown (MVR)
    // 28: subscriptTopMax (MVR)
    // 32: subscriptBaselineDropMin (MVR)
    // 36: superscriptShiftUp (MVR)
    // 40: superscriptShiftUpCramped (MVR)
    // 44: superscriptBottomMin (MVR)
    // 48: superscriptBaselineDropMax (MVR)
    // 52: subSuperscriptGapMin (MVR)
    // ...
    // 116: fractionNumeratorShiftUp (MVR)
    // 120: fractionNumeratorDisplayStyleShiftUp (MVR)
    // 124: fractionDenominatorShiftDown (MVR)
    // 128: fractionDenominatorDisplayStyleShiftDown (MVR)
    // 132: fractionNumeratorGapMin (MVR)
    // 136: fractionNumDisplayStyleGapMin (MVR)
    // 140: fractionRuleThickness (MVR)
    // 144: fractionDenominatorGapMin (MVR)
    // 148: fractionDenomDisplayStyleGapMin (MVR)
    if (readI16(mt, base + 0)) |v| c.script_percent_scale_down = v;
    if (readI16(mt, base + 2)) |v| c.script_script_percent_scale_down = v;
    if (readMathValueRecord(mt, base + 12)) |v| c.axis_height = v;
    if (readMathValueRecord(mt, base + 24)) |v| c.subscript_shift_down = v;
    if (readMathValueRecord(mt, base + 28)) |v| c.subscript_top_max = v;
    if (readMathValueRecord(mt, base + 36)) |v| c.superscript_shift_up = v;
    if (readMathValueRecord(mt, base + 40)) |v| c.superscript_shift_up_cramped = v;
    if (readMathValueRecord(mt, base + 44)) |v| c.superscript_bottom_min = v;
    if (readMathValueRecord(mt, base + 52)) |v| c.sub_superscript_gap_min = v;
    if (readMathValueRecord(mt, base + 120)) |v| c.fraction_num_up = v;
    if (readMathValueRecord(mt, base + 124)) |v| c.fraction_num_display_up = v;
    if (readMathValueRecord(mt, base + 128)) |v| c.fraction_denom_down = v;
    if (readMathValueRecord(mt, base + 132)) |v| c.fraction_denom_display_down = v;
    if (readMathValueRecord(mt, base + 136)) |v| c.fraction_num_gap_min = v;
    if (readMathValueRecord(mt, base + 144)) |v| c.fraction_rule_thickness = v;
    if (readMathValueRecord(mt, base + 148)) |v| c.fraction_denom_gap_min = v;
    if (mt.len >= 10) {
        const vo = readU16(mt, 8) orelse 0;
        if (vo != 0 and @as(usize, vo) + 2 <= mt.len) {
            if (readU16(mt, vo)) |ov| c.min_connector_overlap = @intCast(@min(ov, 32767));
        }
    }
    return c;
}
