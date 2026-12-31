//! Standalone L04 Scientific Typography & Mathematical Composition Specimen Plate.
//! Exercises fractions, stretched 2x2/3x3/tall-fractional matrix brackets,
//! nested sub/superscripts, complex eigenvalue/SVD equations, Greek/operator conventions,
//! decimal-aligned numerical registers, and standalone RTL Arabic shaping boundary.
const std = @import("std");
const s = @import("scene.zig");
const fonts = @import("fonts.zig");
const color = @import("color.zig");
const math = @import("math/layout.zig");

pub const Options = struct {
    width_mm: f64 = 180,
    policy: color.Policy = .{ .treatment = .color, .ground = .light },
};

fn txt(fs: *const fonts.Fonts, b: *s.Builder, p: color.Policy, id: []const u8, t: []const u8, x: f64, y: f64, font: usize, size: f64, role: color.Role) !void {
    _ = try fs.drawText(b, id, t, font, size, .{ .x = x, .y = y }, p.get(role));
}

fn rule(b: *s.Builder, x0: f64, x1: f64, y: f64, c: s.Rgba, w: f64) !void {
    try b.line("section rule", .{ .x = x0, .y = y }, .{ .x = x1, .y = y }, .{ .stroke = c, .width = w }, null);
}

fn atom(text: []const u8, style: math.Style) math.Expr {
    return .{ .atom = .{ .text = text, .style = style } };
}

pub fn resolve(a: std.mem.Allocator, fs: *const fonts.Fonts, o: Options) !s.Builder {
    const narrow = o.width_mm <= 90;
    const w: f64 = o.width_mm * 72.0 / 25.4;
    const p = o.policy;
    var b = try s.Builder.init(a, w, 1200, p.background(), .{});
    errdefer b.deinit();

    const margin: f64 = if (narrow) 14 else 20;
    const cw = w - 2 * margin;
    const head_sz: f64 = if (narrow) 12.5 else 18;
    const label_sz: f64 = if (narrow) 7.2 else 8.5;
    const math_sz: f64 = if (narrow) 9.5 else 11.5;

    var y: f64 = margin + head_sz;
    try txt(fs, &b, p, "specimen heading", if (narrow) "Typography & math specimen" else "Scientific typography & math specimen", margin, y, 0, head_sz, .ink);
    y += 14;
    try txt(fs, &b, p, "specimen sub", if (narrow) "STIX Two Math · Plex Sans/Mono · Arabic" else "STIX Two Math (OpenType MATH) · IBM Plex Sans/Mono · IBM Plex Sans Arabic · Fano-owned layout", margin, y, 1, if (narrow) 6.5 else 7.8, .muted);
    y += 10;
    try rule(&b, margin, w - margin, y, p.get(.reference), 0.6);
    y += 18;

    // 1. Stacked & inline fractions using OpenType MATH AxisHeight & FractionRuleThickness
    try txt(fs, &b, p, "sec1", if (narrow) "1. Fractions (OpenType MATH axis)" else "1. Fractions (OpenType MATH axis & rule thickness)", margin, y, 1, label_sz, .muted);
    y += if (narrow) 24 else 26;
    const a_sym = atom("A", .italic);
    const l1_sub = atom("1", .number);
    const l2_sub = atom("2", .number);
    const lam = atom("λ", .italic);
    const lam1: math.Expr = .{ .sub_sup = .{ .base = &lam, .sub = &l1_sub } };
    const lam2: math.Expr = .{ .sub_sup = .{ .base = &lam, .sub = &l2_sub } };
    const sum_lam: math.Expr = .{ .row = &.{ lam1, atom("+", .symbol), lam2 } };
    const two = atom("2", .number);
    const avg_frac: math.Expr = .{ .frac = .{ .num = &sum_lam, .den = &two, .display = true } };
    const det_expr: math.Expr = .{ .row = &.{ atom("det", .operator_name), a_sym } };
    const tr_expr: math.Expr = .{ .row = &.{ atom("tr", .operator_name), a_sym } };
    const frac_eq: math.Expr = .{ .row = &.{ tr_expr, atom("=", .symbol), avg_frac, atom("·", .symbol), two } };
    const box1 = try fs.drawMath(&b, "math frac eq", frac_eq, math_sz, .{ .x = margin, .y = y }, p.get(.ink));

    const kap = atom("κ", .italic);
    const kap2: math.Expr = .{ .sub_sup = .{ .base = &kap, .sub = &two } };
    const sig = atom("σ", .italic);
    const sig1: math.Expr = .{ .sub_sup = .{ .base = &sig, .sub = &l1_sub } };
    const sig2: math.Expr = .{ .sub_sup = .{ .base = &sig, .sub = &l2_sub } };
    const cond_frac: math.Expr = .{ .frac = .{ .num = &sig1, .den = &sig2, .display = true } };
    const cond_eq: math.Expr = .{ .row = &.{ kap2, atom("(", .symbol), a_sym, atom(")", .symbol), atom("=", .symbol), cond_frac } };
    if (narrow) {
        y += box1.descent + 26;
        const b1b = try fs.drawMath(&b, "math cond eq", cond_eq, math_sz, .{ .x = margin, .y = y }, p.get(.image));
        y += b1b.descent + 16;
    } else {
        const b1b = try fs.drawMath(&b, "math cond eq", cond_eq, math_sz, .{ .x = margin + cw * 0.48, .y = y }, p.get(.image));
        y += @max(box1.descent, b1b.descent) + 18;
    }

    // 2. Stretchable 2x2, 3x3, and tall fractional matrix brackets
    try rule(&b, margin, w - margin, y, p.get(.grid), 0.4);
    y += 14;
    try txt(fs, &b, p, "sec2", if (narrow) "2. Stretchable matrix brackets" else "2. Stretchable matrix brackets (2×2, 3×3 & fractional entries)", margin, y, 1, label_sz, .muted);
    y += if (narrow) 24 else 40;
    const m2_row0 = [_]math.Expr{ atom("1", .number), atom("2", .number) };
    const m2_row1 = [_]math.Expr{ atom("0", .number), atom("1", .number) };
    const m2_rows = [_][]const math.Expr{ &m2_row0, &m2_row1 };
    const m2_expr: math.Expr = .{ .row = &.{ a_sym, atom("=", .symbol), .{ .matrix = .{ .rows = &m2_rows } } } };
    const bm2 = try fs.drawMath(&b, "math mat2", m2_expr, math_sz, .{ .x = margin, .y = y }, p.get(.ink));

    // Fractional 2x2 matrix (tall stretched brackets)
    const one = atom("1", .number);
    const three = atom("3", .number);
    const half: math.Expr = .{ .frac = .{ .num = &one, .den = &two, .display = false } };
    const third: math.Expr = .{ .frac = .{ .num = &one, .den = &three, .display = false } };
    const neg_half: math.Expr = .{ .row = &.{ atom("−", .symbol), half } };
    const mf_r0 = [_]math.Expr{ half, neg_half };
    const mf_r1 = [_]math.Expr{ third, one };
    const mf_rows = [_][]const math.Expr{ &mf_r0, &mf_r1 };
    const mf_expr: math.Expr = .{ .row = &.{ atom("B", .italic), atom("=", .symbol), .{ .matrix = .{ .rows = &mf_rows, .row_gap = 0.5 } } } };

    // 3x3 matrix
    const zero = atom("0", .number);
    const m3_r0 = [_]math.Expr{ sig1, zero, zero };
    const m3_r1 = [_]math.Expr{ zero, sig2, zero };
    const m3_r2 = [_]math.Expr{ zero, zero, atom("10", .number) };
    const m3_rows = [_][]const math.Expr{ &m3_r0, &m3_r1, &m3_r2 };
    const m3_expr: math.Expr = .{ .row = &.{ atom("Σ", .upright), atom("=", .symbol), .{ .matrix = .{ .rows = &m3_rows } } } };

    if (narrow) {
        y += bm2.descent + 32;
        const bmf = try fs.drawMath(&b, "math matfrac", mf_expr, math_sz * 0.92, .{ .x = margin, .y = y }, p.get(.image));
        y += bmf.descent + 30;
        const bm3 = try fs.drawMath(&b, "math mat3", m3_expr, math_sz * 0.88, .{ .x = margin, .y = y }, p.get(.ink));
        y += bm3.descent + 16;
    } else {
        const bmf = try fs.drawMath(&b, "math matfrac", mf_expr, math_sz, .{ .x = margin + cw * 0.28, .y = y }, p.get(.image));
        const bm3 = try fs.drawMath(&b, "math mat3", m3_expr, math_sz, .{ .x = margin + cw * 0.63, .y = y }, p.get(.ink));
        y += @max(bm2.descent, @max(bmf.descent, bm3.descent)) + 20;
    }

    // 3. Nested subscripts/superscripts & norms
    try rule(&b, margin, w - margin, y, p.get(.grid), 0.4);
    y += 14;
    try txt(fs, &b, p, "sec3", if (narrow) "3. Sub/superscripts & norms" else "3. Sub/superscripts, italics correction & residuals", margin, y, 1, label_sz, .muted);
    y += 20;
    const sig1_sq: math.Expr = .{ .sub_sup = .{ .base = &sig, .sub = &l1_sub, .sup = &two } };
    const e_sym = atom("e", .italic);
    const ij = atom("ij", .italic);
    const eij: math.Expr = .{ .sub_sup = .{ .base = &e_sym, .sub = &ij } };
    const ten = atom("10", .number);
    const n13 = atom("−13", .number);
    const tiny_pow: math.Expr = .{ .sub_sup = .{ .base = &ten, .sup = &n13 } };
    const v_sym = atom("v", .italic);
    const norm_inner: math.Expr = .{ .row = &.{ a_sym, v_sym, atom("−", .symbol), lam, v_sym } };
    const norm_d: math.Expr = .{ .delim = .{ .left = "‖", .right = "‖", .body = &norm_inner } };
    const norm_sub: math.Expr = .{ .sub_sup = .{ .base = &norm_d, .sub = &two } };
    const sec3_eq: math.Expr = .{ .row = &.{ sig1_sq, atom(";", .symbol), atom(" ", .symbol), eij, atom(";", .symbol), atom(" ", .symbol), tiny_pow, atom(";", .symbol), atom(" ", .symbol), norm_sub } };
    const b3 = try fs.drawMath(&b, "math subsup", sec3_eq, math_sz, .{ .x = margin, .y = y }, p.get(.ink));
    y += b3.descent + 18;

    // 4. SVD & complex eigenvalue equations
    try rule(&b, margin, w - margin, y, p.get(.grid), 0.4);
    y += 14;
    try txt(fs, &b, p, "sec4", "4. SVD & complex eigenvalue equations", margin, y, 1, label_sz, .muted);
    y += 20;
    const t_sup = atom("T", .upright);
    const v_t: math.Expr = .{ .sub_sup = .{ .base = &atom("V", .italic), .sup = &t_sup } };
    const svd_eq: math.Expr = .{ .row = &.{ a_sym, atom("=", .symbol), atom("U", .italic), atom("Σ", .upright), v_t } };
    const b4a = try fs.drawMath(&b, "math svd", svd_eq, math_sz, .{ .x = margin, .y = y }, p.get(.image));
    const l12 = atom("1,2", .number);
    const lam12: math.Expr = .{ .sub_sup = .{ .base = &lam, .sub = &l12 } };
    const eig_eq: math.Expr = .{ .row = &.{ lam12, atom("=", .symbol), atom("α", .italic), atom("±", .symbol), atom("i", .italic), atom("β", .italic) } };
    if (narrow) {
        y += b4a.descent + 20;
        const b4b = try fs.drawMath(&b, "math eig", eig_eq, math_sz, .{ .x = margin, .y = y }, p.get(.eigen));
        y += b4b.descent + 16;
    } else {
        const b4b = try fs.drawMath(&b, "math eig", eig_eq, math_sz, .{ .x = margin + cw * 0.40, .y = y }, p.get(.eigen));
        y += @max(b4a.descent, b4b.descent) + 18;
    }
    _ = det_expr;

    // 5. Greek alphabet & operator conventions
    try rule(&b, margin, w - margin, y, p.get(.grid), 0.4);
    y += 14;
    try txt(fs, &b, p, "sec5", if (narrow) "5. Greek & operators (upright ops)" else "5. Greek alphabet & mathematical operators (upright operators, italic variables)", margin, y, 1, label_sz, .muted);
    y += 18;
    const ops_eq: math.Expr = .{ .row = &.{
        atom("det", .operator_name), a_sym, atom("·", .symbol),
        atom("rank", .operator_name), a_sym, atom("·", .symbol),
        atom("tr", .operator_name), a_sym, atom("  ", .symbol),
        atom("αβγδεθκλμνξπρστφω", .italic),
    } };
    const b5 = try fs.drawMath(&b, "math greek", ops_eq, math_sz * 0.92, .{ .x = margin, .y = y }, p.get(.ink));
    y += b5.descent + 18;

    // 6. Decimal-aligned multi-row numerical register (true Unicode minus −, tabular Mono)
    try rule(&b, margin, w - margin, y, p.get(.grid), 0.4);
    y += 14;
    try txt(fs, &b, p, "sec6", if (narrow) "6. Decimal-aligned register (U+2212)" else "6. Decimal-aligned numerical register (true Unicode minus U+2212)", margin, y, 1, label_sz, .muted);
    y += 15;
    const RegRow = struct { sym: []const u8, int_part: []const u8, frac_part: []const u8, note: []const u8 };
    const rows = [_]RegRow{
        .{ .sym = "σ₁", .int_part = "2", .frac_part = ".414213562373095", .note = "major singular value" },
        .{ .sym = "σ₂", .int_part = "0", .frac_part = ".414213562373095", .note = "minor singular value" },
        .{ .sym = "det A", .int_part = "−1", .frac_part = ".000000000000000", .note = "orientation reversed" },
        .{ .sym = "ε", .int_part = "0", .frac_part = ".000000000000000", .note = "computed exact zero" },
        .{ .sym = "σ_min", .int_part = "1", .frac_part = ".000000000000000e−13", .note = "nonzero subthreshold" },
    };
    const dec_x = margin + (if (narrow) @as(f64, 58) else 86);
    const note_x = margin + (if (narrow) @as(f64, 178) else 255);
    const reg_sz: f64 = if (narrow) 7.2 else 8.8;
    for (rows) |row| {
        if (std.mem.eql(u8, row.sym, "σ_min")) {
            const min_atom = atom("min", .upright);
            const sig_min: math.Expr = .{ .sub_sup = .{ .base = &sig, .sub = &min_atom } };
            _ = try fs.drawMath(&b, "reg sym", sig_min, reg_sz * 1.05, .{ .x = margin, .y = y }, p.get(.ink));
        } else {
            try txt(fs, &b, p, "reg sym", row.sym, margin, y, 1, reg_sz, .ink);
        }
        const im = try fs.measure(2, row.int_part, reg_sz);
        // Right-align integer part against `dec_x` so decimal points align vertically!
        try txt(fs, &b, p, "reg int", row.int_part, dec_x - im.advance, y, 2, reg_sz, .ink);
        try txt(fs, &b, p, "reg frac", row.frac_part, dec_x, y, 2, reg_sz, .ink);
        if (!narrow) try txt(fs, &b, p, "reg note", row.note, note_x, y, 1, reg_sz - 0.8, .muted);
        y += reg_sz * 1.65;
    }
    y += 6;

    // 7. Standalone RTL Arabic scientific label (qualified L04 boundary)
    try rule(&b, margin, w - margin, y, p.get(.grid), 0.4);
    y += 14;
    try txt(fs, &b, p, "sec7", if (narrow) "7. Arabic / RTL boundary (standalone)" else "7. Arabic / RTL shaping boundary (IBM Plex Sans Arabic, standalone label)", margin, y, 1, label_sz, .muted);
    y += 18;
    _ = try fs.drawArabic(&b, "arabic label", "تحويل خطي", if (narrow) 12 else 15, .{ .x = margin, .y = y }, p.get(.ink));
    try txt(fs, &b, p, "arabic gloss", if (narrow) "- Linear transform (RTL)" else "- Linear transformation (RTL isolated forms; contextual joining requires HarfBuzz)", margin + (if (narrow) @as(f64, 68) else 92), y, 1, if (narrow) 6.2 else 7.4, .muted);
    y += 16;

    b.height = y + margin;
    return b;
}
