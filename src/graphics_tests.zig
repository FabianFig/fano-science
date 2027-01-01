const std = @import("std");
const s = @import("graphics/scene.zig");
const color = @import("graphics/color.zig");
const model = @import("graphics/figure.zig");
const input = @import("matrix_input.zig");
const science = @import("matrix_science.zig");
const export_scene = @import("graphics/export.zig");
const bounded = @import("graphics/allocations.zig");
test "scene ownership, valid commands, allocation failure cleanup" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, sceneAlloc, .{});
}
fn sceneAlloc(a: std.mem.Allocator) !void {
    var b = try s.Builder.init(a, 200, 200, .{}, .{});
    defer b.deinit();
    try b.poly("owned", &.{ .{ .x = 1, .y = 2 }, .{ .x = 10, .y = 20 }, .{ .x = 30, .y = 4 } }, true, .{ .stroke = .{ .r = 1, .a = 0.5 }, .fill = .{ .b = 1, .a = 0.3 }, .width = 1, .dash = &.{ 2, 3 } }, null);
    const bytes = try export_scene.svg(a, b.value(1), "<untrusted & \"title\">", 1024 * 1024);
    defer a.free(bytes);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "&lt;untrusted &amp; &quot;") != null);
}
test "reject nonfinite paths, orphan controls and resource overflow" {
    var b = try s.Builder.init(std.testing.allocator, 200, 200, .{}, .{ .primitives = 1, .vertices = 2 });
    defer b.deinit();
    try b.line("ok", .{ .x = 1, .y = 1 }, .{ .x = 2, .y = 2 }, .{}, null);
    try std.testing.expectError(error.LimitScene, b.line("over", .{ .x = 1, .y = 1 }, .{ .x = 2, .y = 2 }, .{}, null));
    try std.testing.expectError(error.InvalidGeometry, s.validatePath(&.{.{ .op = 0, .x = std.math.inf(f64), .y = 0 }}));
    try std.testing.expectError(error.InvalidPath, s.validatePath(&.{.{ .op = 2, .x = 1, .y = 0 }}));
    try std.testing.expectError(error.InvalidPath, s.validatePath(&.{ .{ .op = 0, .x = 0, .y = 0 }, .{ .op = 3, .x = 1, .y = 2 }, .{ .op = 1, .x = 1, .y = 2 } }));
}
test "straight-alpha source-over and color bounds" {
    const q = color.over(.{ .r = 1, .a = 0.5 }, .{ .b = 1, .a = 0.5 });
    try std.testing.expectEqual(@as(f64, 0.75), q.a);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0 / 3.0), q.r, 1e-15);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0 / 3.0), q.b, 1e-15);
    try std.testing.expectError(error.InvalidColor, (color.Rgba{ .r = -1 }).validate());
}
test "actual scientific result feeds complete circle, columns and SVD" {
    var src = try input.parse(std.testing.allocator, "[[1,2],[0,1]]", false, .{});
    defer src.deinit();
    var r = try science.investigate(std.testing.allocator, src, .{ .eigen = true }, null);
    defer r.deinit();
    const m = try model.make(r.value);
    try std.testing.expect(m.image_circle != null);
    try std.testing.expectEqual(@as(f64, 2), m.basis[1].x);
    try std.testing.expectEqual(@as(f64, 1), m.basis[1].y);
    for (m.reference_circle, m.image_circle.?) |p, q| {
        try std.testing.expectApproxEqAbs(p.x + 2 * p.y, q.x, 1e-15);
        try std.testing.expectEqual(p.y, q.y);
    }
    for (m.singular_input, m.singular_output) |v, q| {
        const av = try m.apply(v);
        try std.testing.expectApproxEqAbs(av.x, q.x, 2e-15);
        try std.testing.expectApproxEqAbs(av.y, q.y, 2e-15);
    }
    try std.testing.expect(m.eigen_directions[0] == null); // repeated eigenvalue, no invented unique basis
}
test "complex rotation, zero, and extreme coefficients remain honest" {
    for ([_][]const u8{ "[[0,-1],[1,0]]", "[[0,0],[0,0]]", "[[1e308,0],[0,1]]", "[[1e-310,0],[0,2e-310]]" }, 0..) |data, i| {
        var src = try input.parse(std.testing.allocator, data, false, .{});
        defer src.deinit();
        var r = try science.investigate(std.testing.allocator, src, .{ .eigen = true }, null);
        defer r.deinit();
        const m = try model.make(r.value);
        try std.testing.expectEqual(i < 2, m.image_circle != null);
        if (i == 0) try std.testing.expect(m.eigen_directions[0] == null);
    }
}
test "bounded allocator rejects requests before forwarding" {
    var a: bounded.Allocations = .{ .child = std.testing.allocator, .maximum = 16 };
    const allocator = a.allocator();
    const p = try allocator.alloc(u8, 16);
    defer allocator.free(p);
    try std.testing.expectError(error.OutOfMemory, allocator.alloc(u8, 1));
}
test "PNG resource rejection before foreign allocation" {
    var b = try s.Builder.init(std.testing.allocator, 200, 200, .{}, .{});
    defer b.deinit();
    try std.testing.expectError(error.LimitPixels, export_scene.png(std.testing.allocator, b.value(1), 5000, 1024));
}

test "charged bytes match retained geometry with no double charging" {
    var b = try s.Builder.init(std.testing.allocator, 400, 400, .{}, .{});
    defer b.deinit();
    for (0..8) |_| {
        try b.poly("solid", &.{ .{ .x = 0, .y = 0 }, .{ .x = 20, .y = 0 }, .{ .x = 20, .y = 20 } }, true, .{ .stroke = .{ .a = 1 }, .width = 1 }, null);
        try b.poly("dash", &.{ .{ .x = 0, .y = 0 }, .{ .x = 100, .y = 0 }, .{ .x = 100, .y = 100 } }, true, .{ .stroke = .{ .a = 1 }, .fill = .{ .b = 1, .a = 0.2 }, .width = 1, .dash = &.{ 2, 3 } }, null);
    }
    var expected: usize = 0;
    for (b.paths.items) |p| {
        expected += p.vertices.len * @sizeOf(s.Vertex) + @sizeOf(s.Path) + p.id.len + p.style.dash.len * 8;
    }
    try std.testing.expectEqual(expected, b.charged);
}

test "near-singular minor value in 0.35-0.75 px band triggers resolution disclosure" {
    const fonts = @import("graphics/fonts.zig");
    const layout = @import("graphics/layout.zig");
    var src = try input.parse(std.testing.allocator, "[[1,0],[0,0.003]]", false, .{});
    defer src.deinit();
    var r = try science.investigate(std.testing.allocator, src, .{ .eigen = true }, null);
    defer r.deinit();
    const m = try model.make(r.value);
    var fs = try fonts.Fonts.init(std.testing.allocator, std.testing.io, "assets/fonts");
    defer fs.deinit();
    var resolved = try layout.resolve(std.testing.allocator, &fs, m, r.value, .{ .composition = .publication, .width_mm = 180, .pixels = 1000 });
    defer resolved.deinit();
    const v = resolved.views[1].?;
    const px_minor = r.value.results.singular_values[1] * v.rect.w / (2 * v.domain) * 1000.0 / resolved.builder.width;
    try std.testing.expect(px_minor >= 0.35 and px_minor <= 0.75);
    var disclosed = false;
    for (resolved.builder.texts.items) |t| {
        if (std.mem.indexOf(u8, t.value, "below graphical resolution") != null) disclosed = true;
    }
    try std.testing.expect(disclosed);
}

test "invalid UTF-8 returns InvalidUtf8 instead of LimitText" {
    const fonts = @import("graphics/fonts.zig");
    var fs = try fonts.Fonts.init(std.testing.allocator, std.testing.io, "assets/fonts");
    defer fs.deinit();
    var b = try s.Builder.init(std.testing.allocator, 200, 200, .{}, .{});
    defer b.deinit();
    try std.testing.expectError(error.InvalidUtf8, fs.drawText(&b, "bad", "\xff", 1, 10, .{ .x = 10, .y = 20 }, .{ .a = 1 }));
}

test "OpenType MATH constants read accurately from pinned STIXTwoMath" {
    const fonts = @import("graphics/fonts.zig");
    var fs = try fonts.Fonts.init(std.testing.allocator, std.testing.io, "assets/fonts");
    defer fs.deinit();
    const mc = fs.metrics[3].?.constants;
    try std.testing.expectEqual(@as(u16, 1000), mc.units_per_em);
    try std.testing.expectEqual(@as(i16, 258), mc.axis_height);
    try std.testing.expectEqual(@as(i16, 68), mc.fraction_rule_thickness);
    try std.testing.expectEqual(@as(i16, 70), mc.script_percent_scale_down);
}

test "native PDF 1.7 exporter produces deterministic embedded-font PDF" {
    const fonts = @import("graphics/fonts.zig");
    const pdf = @import("graphics/pdf.zig");
    const specimen = @import("graphics/specimen.zig");
    var fs = try fonts.Fonts.init(std.testing.allocator, std.testing.io, "assets/fonts");
    defer fs.deinit();
    var sb = try specimen.resolve(std.testing.allocator, &fs, .{ .width_mm = 180 });
    defer sb.deinit();
    const p1 = try pdf.exportPdf(std.testing.allocator, sb.value(null), &fs, .{ .title = "Specimen" }, 16 * 1024 * 1024);
    defer std.testing.allocator.free(p1);
    const p2 = try pdf.exportPdf(std.testing.allocator, sb.value(null), &fs, .{ .title = "Specimen" }, 16 * 1024 * 1024);
    defer std.testing.allocator.free(p2);
    try std.testing.expectEqualSlices(u8, p1, p2);
    try std.testing.expect(std.mem.startsWith(u8, p1, "%PDF-1.7"));
    try std.testing.expect(std.mem.indexOf(u8, p1, "/ToUnicode") != null);
    try std.testing.expect(std.mem.indexOf(u8, p1, "/ExtGState") != null);
    try std.testing.expect(std.mem.indexOf(u8, p1, "/MediaBox") != null);
    try std.testing.expect(std.mem.endsWith(u8, p1, "%%EOF\n"));
}

test "degenerate ill-conditioned plate omits dotted lattice clipped disclosure" {
    const fonts = @import("graphics/fonts.zig");
    const layout = @import("graphics/layout.zig");
    var src = try input.parse(std.testing.allocator, "[[1,0],[0,1e-13]]", false, .{});
    defer src.deinit();
    var r = try science.investigate(std.testing.allocator, src, .{ .eigen = true }, null);
    defer r.deinit();
    const m = try model.make(r.value);
    var fs = try fonts.Fonts.init(std.testing.allocator, std.testing.io, "assets/fonts");
    defer fs.deinit();
    var resolved = try layout.resolve(std.testing.allocator, &fs, m, r.value, .{ .composition = .publication, .width_mm = 180, .pixels = 1000 });
    defer resolved.deinit();
    for (resolved.builder.texts.items) |t| {
        try std.testing.expect(std.mem.indexOf(u8, t.value, "Dotted image lattice is clipped") == null);
    }
}

test "pdf uses FlateDecode and stays byte-deterministic" {
    const fonts = @import("graphics/fonts.zig");
    const pdf = @import("graphics/pdf.zig");
    const specimen = @import("graphics/specimen.zig");
    var fs = try fonts.Fonts.init(std.testing.allocator, std.testing.io, "assets/fonts");
    defer fs.deinit();
    var sb = try specimen.resolve(std.testing.allocator, &fs, .{ .width_mm = 180 });
    defer sb.deinit();
    const p1 = try pdf.exportPdf(std.testing.allocator, sb.value(null), &fs, .{ .title = "Specimen" }, 16 * 1024 * 1024);
    defer std.testing.allocator.free(p1);
    const p2 = try pdf.exportPdf(std.testing.allocator, sb.value(null), &fs, .{ .title = "Specimen" }, 16 * 1024 * 1024);
    defer std.testing.allocator.free(p2);
    try std.testing.expectEqualSlices(u8, p1, p2);
    try std.testing.expect(std.mem.indexOf(u8, p1, "/Filter /FlateDecode") != null);
    try std.testing.expect(p1.len < 220_000);
}

test "ttf_subset rejects truncated and cyclic compound fonts cleanly" {
    const ot = @import("graphics/math/ot_math.zig");
    const subset = @import("graphics/ttf_subset.zig");
    try std.testing.expectError(error.InvalidFont, ot.FontMetrics.parse(&.{}));
    try std.testing.expectError(error.InvalidFont, ot.FontMetrics.parse(&[_]u8{ 0, 1, 0, 0, 0, 5 }));
    try std.testing.expectError(error.InvalidFont, subset.subset(std.testing.allocator, &[_]u8{ 0, 1, 0, 0 }, &.{0}));
    // Minimal synthetic SFNT with a 1-glyph cyclic compound glyph (gid 0 references gid 0).
    var buf: [256]u8 = @splat(0);
    std.mem.writeInt(u32, buf[0..4], 0x00010000, .big);
    std.mem.writeInt(u16, buf[4..6], 6, .big); // 6 tables: head, hhea, hmtx, maxp, loca, glyf
    const tags = [_]*const [4]u8{ "head", "hhea", "hmtx", "maxp", "loca", "glyf" };
    const offs = [_]u32{ 108, 162, 198, 202, 208, 212 };
    const lens = [_]u32{ 54, 36, 4, 6, 4, 16 };
    for (tags, offs, lens, 0..) |tg, off, ln, i| {
        const rec = 12 + i * 16;
        @memcpy(buf[rec .. rec + 4], tg);
        std.mem.writeInt(u32, buf[rec + 8 ..][0..4], off, .big);
        std.mem.writeInt(u32, buf[rec + 12 ..][0..4], ln, .big);
    }
    // head: indexToLocFormat = 0 (short loca) at +50
    std.mem.writeInt(u16, buf[108 + 18 ..][0..2], 1000, .big);
    std.mem.writeInt(i16, buf[108 + 50 ..][0..2], 0, .big);
    // maxp: numGlyphs = 1
    std.mem.writeInt(u16, buf[202 + 4 ..][0..2], 1, .big);
    // loca: glyph 0 from 0 to 16 (div 2 => 0, 8)
    std.mem.writeInt(u16, buf[208..210], 0, .big);
    std.mem.writeInt(u16, buf[210..212], 8, .big);
    // glyf[0]: numberOfContours = -1 (compound), flags=0, comp_gid=0 (self cycle!)
    std.mem.writeInt(i16, buf[212..214], -1, .big);
    std.mem.writeInt(u16, buf[212 + 10 ..][0..2], 0, .big);
    std.mem.writeInt(u16, buf[212 + 12 ..][0..2], 0, .big);
    try std.testing.expectError(error.InvalidFont, subset.subset(std.testing.allocator, &buf, &.{0}));
}

test "exhaustive allocation failures across ttf_subset and math layout" {
    const math = @import("graphics/math/layout.zig");
    const ot = @import("graphics/math/ot_math.zig");
    const subset = @import("graphics/ttf_subset.zig");
    const font_bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "assets/fonts/STIXTwoMath-Regular.ttf", std.testing.allocator, .limited(4 * 1024 * 1024));
    defer std.testing.allocator.free(font_bytes);
    const fm = try ot.FontMetrics.parse(font_bytes);

    const Ctx = struct {
        bytes: []const u8,
        metrics: ot.FontMetrics,
        fn run(a: std.mem.Allocator, ctx: @This()) !void {
            const sub = try subset.subset(a, ctx.bytes, &.{ 0, 1, 2 });
            defer a.free(sub);
            const dummy_shape = struct {
                fn shape(_: *const anyopaque, _: usize, _: []const u8, size: f64, out_buf: []math.GlyphInfo) !usize {
                    out_buf[0] = .{ .gid = 1, .advance = size * 0.5, .x_offset = 0, .y_offset = 0, .unicode = 'A' };
                    return 1;
                }
            }.shape;
            const eng: math.Engine = .{ .a = a, .math_font = 3, .math_metrics = ctx.metrics, .shape_ctx = @ptrCast(&ctx), .shape_fn = dummy_shape };
            const r0 = [_]math.Expr{.{ .atom = .{ .text = "1", .style = .number } }};
            const rows = [_][]const math.Expr{&r0};
            var compiled = try eng.compile(.{ .matrix = .{ .rows = &rows } }, 10.0, 0);
            defer compiled.deinit(a);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Ctx.run, .{Ctx{ .bytes = font_bytes, .metrics = fm }});
}

test "zero plate emits combined basis label and human condition status" {
    const fonts = @import("graphics/fonts.zig");
    const layout = @import("graphics/layout.zig");
    var src = try input.parse(std.testing.allocator, "[[0,0],[0,0]]", false, .{});
    defer src.deinit();
    var r = try science.investigate(std.testing.allocator, src, .{ .eigen = true }, null);
    defer r.deinit();
    const m = try model.make(r.value);
    var fs = try fonts.Fonts.init(std.testing.allocator, std.testing.io, "assets/fonts");
    defer fs.deinit();
    var resolved = try layout.resolve(std.testing.allocator, &fs, m, r.value, .{ .composition = .publication, .width_mm = 180, .pixels = 1000 });
    defer resolved.deinit();
    var found_combined = false;
    for (resolved.builder.texts.items) |t| {
        if (std.mem.indexOf(u8, t.value, "A e₁ = A e₂ = 0") != null) found_combined = true;
        try std.testing.expect(std.mem.indexOf(u8, t.value, "undefined_condition") == null);
    }
    try std.testing.expect(found_combined);
}

test "L05 colormap OKLab monotonicity, special swatches and monochrome conversion" {
    const cmap = @import("graphics/colormap.zig");
    const cm: cmap.ColorMap = .{ .family = .sequential, .scale = .linear, .domain_min = 0, .domain_max = 10, .treatment = .color };
    // Sequential lightness decreases strictly from light (0) to dark (10)
    var prev_l: f64 = 2.0;
    for (0..11) |i| {
        const sr = cm.mapValue(@as(f64, @floatFromInt(i)));
        try std.testing.expectEqual(cmap.SampleKind.in_domain, sr.kind);
        const l = cmap.srgbToOklab(sr.rgba).l;
        try std.testing.expect(l < prev_l);
        prev_l = l;
    }
    // Special values never map to endpoints
    try std.testing.expectEqual(cmap.SampleKind.missing, cm.mapValue(std.math.nan(f64)).kind);
    try std.testing.expectEqual(cmap.SampleKind.below_domain, cm.mapValue(-1).kind);
    try std.testing.expectEqual(cmap.SampleKind.below_domain, cm.mapValue(-std.math.inf(f64)).kind);
    try std.testing.expectEqual(cmap.SampleKind.above_domain, cm.mapValue(11).kind);
    try std.testing.expectEqual(cmap.SampleKind.above_domain, cm.mapValue(std.math.inf(f64)).kind);
    // Log10 rejects non-positive
    const lcm: cmap.ColorMap = .{ .family = .sequential, .scale = .log10, .domain_min = 1, .domain_max = 100 };
    try std.testing.expectEqual(cmap.SampleKind.non_positive, lcm.mapValue(0).kind);
    try std.testing.expectEqual(cmap.SampleKind.non_positive, lcm.mapValue(-5).kind);
    // Cyclic wraps smoothly: map(0) == map(1)
    const c0 = cmap.sampleNormalized(.cyclic, 0.0, .color);
    const c1 = cmap.sampleNormalized(.cyclic, 1.0, .color);
    try std.testing.expectApproxEqAbs(c0.r, c1.r, 1e-6);
    try std.testing.expectApproxEqAbs(c0.g, c1.g, 1e-6);
    try std.testing.expectApproxEqAbs(c0.b, c1.b, 1e-6);
    // Monochrome converts to equal RGB channels
    const mc = cmap.sampleNormalized(.diverging, 0.15, .mono);
    try std.testing.expectEqual(mc.r, mc.g);
    try std.testing.expectEqual(mc.g, mc.b);
}

test "L05 scales reject nonfinite inputs and produce clean ticks" {
    const scales = @import("graphics/scales.zig");
    const bad: scales.ContinuousScale = .{ .kind = .log10, .domain_min = -1, .domain_max = 10, .range_min = 0, .range_max = 100 };
    try std.testing.expectError(error.InvalidGeometry, bad.validate());
    const bad_nan: scales.ContinuousScale = .{ .kind = .linear, .domain_min = std.math.nan(f64), .domain_max = 1, .range_min = 0, .range_max = 100 };
    try std.testing.expectError(error.InvalidGeometry, bad_nan.validate());
    const lin: scales.ContinuousScale = .{ .kind = .linear, .domain_min = -5, .domain_max = 5, .range_min = 0, .range_max = 100 };
    try std.testing.expect(lin.map(std.math.inf(f64)) == null);
    const ts = try lin.ticks(std.testing.allocator, 6);
    defer std.testing.allocator.free(ts);
    try std.testing.expect(ts.len >= 3);
    const log_s: scales.ContinuousScale = .{ .kind = .log10, .domain_min = 0.1, .domain_max = 1000, .range_min = 0, .range_max = 100 };
    try std.testing.expect(log_s.map(0) == null);
    try std.testing.expect(log_s.map(-2) == null);
    try std.testing.expectApproxEqAbs(@as(f64, 50.0), log_s.map(10.0).?, 1e-9);
    const sym: scales.ContinuousScale = .{ .kind = .symlog, .domain_min = -100, .domain_max = 100, .range_min = 0, .range_max = 100, .linthresh = 1 };
    try std.testing.expectApproxEqAbs(@as(f64, 50.0), sym.map(0.0).?, 1e-9);
}

test "L05 stats_science handles correlations, constant columns, tiny n and OOM" {
    const csv = @import("input/csv.zig");
    const stats_sci = @import("graphics/stats_science.zig");
    const sample_csv = "g,x,y,c\na,1,2,5\nb,2,4,5\na,3,6,5\nb,4,8,5\n";
    var table = try csv.readTableFromBytes(std.testing.allocator, sample_csv, .{});
    defer table.deinit();
    var an = try stats_sci.analyze(std.testing.allocator, table, "g");
    defer an.deinit();
    try std.testing.expectEqual(@as(usize, 3), an.numeric.len);
    const ps = try stats_sci.computePair(std.testing.allocator, an.numeric[0], an.numeric[1]);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), ps.pearson_r.?, 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), ps.spearman_rho.?, 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), ps.ols_slope.?, 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), ps.ols_intercept.?, 1e-12);
    const pc = try stats_sci.computePair(std.testing.allocator, an.numeric[0], an.numeric[2]);
    try std.testing.expect(pc.pearson_r == null);
    try std.testing.expect(std.mem.indexOf(u8, pc.status, "zero variance") != null);
    // Tiny n = 1
    var t1 = try csv.readTableFromBytes(std.testing.allocator, "x,y\n2,-3\n", .{});
    defer t1.deinit();
    var a1 = try stats_sci.analyze(std.testing.allocator, t1, null);
    defer a1.deinit();
    try std.testing.expect(a1.corr_pearson[0] == null);
    // Exhaustive OOM on scales.ticks
    const scales = @import("graphics/scales.zig");
    const OomCtx = struct {
        fn run(a: std.mem.Allocator) !void {
            const sc: scales.ContinuousScale = .{ .kind = .linear, .domain_min = -10, .domain_max = 10, .range_min = 0, .range_max = 200 };
            const t = try sc.ticks(a, 5);
            defer a.free(t);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, OomCtx.run, .{});
}

test "L04.1 micro-carryovers: specimen U+2212 exponent and aligned residual indent" {
    const fonts = @import("graphics/fonts.zig");
    const specimen = @import("graphics/specimen.zig");
    var fs = try fonts.Fonts.init(std.testing.allocator, std.testing.io, "assets/fonts");
    defer fs.deinit();
    var sb = try specimen.resolve(std.testing.allocator, &fs, .{ .width_mm = 180 });
    defer sb.deinit();
    var found_u2212 = false;
    for (sb.texts.items) |t| {
        if (std.mem.indexOf(u8, t.value, "e−13") != null) found_u2212 = true;
        try std.testing.expect(std.mem.indexOf(u8, t.value, "e-13") == null);
    }
    try std.testing.expect(found_u2212);
    // Verify residual sub-line is aligned to dec_x (margin + 66) instead of flush-left margin
    const layout = @import("graphics/layout.zig");
    var src = try input.parse(std.testing.allocator, "[[1,2],[0,1]]", false, .{});
    defer src.deinit();
    var r = try science.investigate(std.testing.allocator, src, .{ .eigen = true }, null);
    defer r.deinit();
    const m = try model.make(r.value);
    var res = try layout.resolve(std.testing.allocator, &fs, m, r.value, .{ .composition = .publication, .width_mm = 180, .pixels = 1000 });
    defer res.deinit();
    var found_res = false;
    for (res.builder.texts.items) |t| {
        if (std.mem.startsWith(u8, t.value, "residual ")) {
            found_res = true;
            try std.testing.expect(t.baseline.x >= 70.0);
        }
    }
    try std.testing.expect(found_res);
}

test "PDF uses independent fill (/ca) and stroke (/CA) ExtGState without washout" {
    const fonts = @import("graphics/fonts.zig");
    const pdf = @import("graphics/pdf.zig");
    var fs = try fonts.Fonts.init(std.testing.allocator, std.testing.io, "assets/fonts");
    defer fs.deinit();
    var b = try s.Builder.init(std.testing.allocator, 200, 200, .{ .r = 1, .g = 1, .b = 1, .a = 1 }, .{});
    defer b.deinit();
    // Translucent fill + translucent stroke
    try b.poly("trans", &.{ .{ .x = 10, .y = 10 }, .{ .x = 50, .y = 10 }, .{ .x = 50, .y = 50 }, .{ .x = 10, .y = 50 } }, true, .{ .fill = .{ .r = 0.2, .g = 0.4, .b = 0.8, .a = 0.35 }, .stroke = .{ .r = 0.1, .g = 0.1, .b = 0.1, .a = 0.4 }, .width = 1.0 }, null);
    // Opaque fill + translucent border (must NOT inherit stroke's 0.42 alpha as fill /ca!)
    try b.poly("opaque_cell", &.{ .{ .x = 70, .y = 10 }, .{ .x = 120, .y = 10 }, .{ .x = 120, .y = 50 }, .{ .x = 70, .y = 50 } }, true, .{ .fill = .{ .r = 0.8, .g = 0.2, .b = 0.1, .a = 1.0 }, .stroke = .{ .r = 0.5, .g = 0.5, .b = 0.5, .a = 0.42 }, .width = 0.5 }, null);
    const bytes = try pdf.exportPdf(std.testing.allocator, b.value(null), &fs, .{ .title = "AlphaTest" }, 1024 * 1024);
    defer std.testing.allocator.free(bytes);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "/GSF0") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "/GSS0") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "/Type /ExtGState /ca 1.00000 >>") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "/Type /ExtGState /CA 0.42000 >>") != null);
}

test "transformed histogram binning in log10 and symlog space" {
    const stats_sci = @import("graphics/stats_science.zig");
    const log_vals = [_]f64{ 0.1, 0.2, 0.5, 1.0, 2.0, 10.0, 100.0, 1000.0 };
    var hl = try stats_sci.computeTransformedHistogram(std.testing.allocator, &log_vals, .log10, 1.0, 8);
    defer hl.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 8), hl.bin_count);
    try std.testing.expect(hl.peak_count < log_vals.len); // must spread across orders of magnitude!
    var sum_l: usize = 0;
    for (hl.counts) |c| sum_l += c;
    try std.testing.expectEqual(log_vals.len, sum_l);

    // Non-positive values excluded cleanly from log10
    const mixed = [_]f64{ -5.0, 0.0, 1.0, 10.0, 100.0 };
    var hm = try stats_sci.computeTransformedHistogram(std.testing.allocator, &mixed, .log10, 1.0, 5);
    defer hm.deinit(std.testing.allocator);
    var sum_m: usize = 0;
    for (hm.counts) |c| sum_m += c;
    try std.testing.expectEqual(@as(usize, 3), sum_m);

    // Symlog spreads symmetric negative + zero + positive values
    const sym_vals = [_]f64{ -1000.0, -10.0, -1.0, 0.0, 1.0, 10.0, 1000.0 };
    var hs = try stats_sci.computeTransformedHistogram(std.testing.allocator, &sym_vals, .symlog, 1.0, 7);
    defer hs.deinit(std.testing.allocator);
    try std.testing.expect(hs.peak_count <= 2);
}

test "exhaustive allocation failures across scales and transformed histogram" {
    const scales = @import("graphics/scales.zig");
    const stats_sci = @import("graphics/stats_science.zig");
    const run = struct {
        fn f(a: std.mem.Allocator) !void {
            const sc: scales.ContinuousScale = .{ .kind = .symlog, .domain_min = -100, .domain_max = 100, .range_min = 0, .range_max = 200, .linthresh = 1.0 };
            const ts = try sc.ticks(a, 6);
            defer a.free(ts);
            const vals = [_]f64{ -10.0, 0.0, 1.0, 10.0, 100.0 };
            var h = try stats_sci.computeTransformedHistogram(a, &vals, .symlog, 1.0, 5);
            defer h.deinit(a);
        }
    }.f;
    try std.testing.checkAllAllocationFailures(std.testing.allocator, run, .{});
}

test "L06 scalar fields, marching squares saddle, masking, cyclic guard and constant" {
    const fs_sci = @import("graphics/fields_science.zig");
    // Double-well potential: extracts stitched contours and detects minima/saddle
    const dw: fs_sci.Spec = .{ .kind = .analytic_scalar, .scalar_family = .double_well, .nx = 41, .ny = 33, .levels = 8 };
    var fr = try fs_sci.solveScalarField(std.testing.allocator, dw);
    defer fr.deinit();
    try std.testing.expect(fr.contours.len > 0);
    try std.testing.expect(fr.critical_points.len >= 1);
    try std.testing.expectEqual(@as(usize, 0), fr.masked_cells);
    // Vortex cyclic field: masks singularity core and guards ±π branch cut
    const vx: fs_sci.Spec = .{ .kind = .analytic_scalar, .scalar_family = .vortex_phase, .domain = .{ .x_min = -1.5, .x_max = 1.5, .y_min = -1.5, .y_max = 1.5 }, .nx = 33, .ny = 33, .levels = 8, .periodic = true, .r_mask = 0.3 };
    var vf = try fs_sci.solveScalarField(std.testing.allocator, vx);
    defer vf.deinit();
    try std.testing.expect(vf.masked_cells > 0);
    // Constant flat field: 0 isolines, no crash
    const cf: fs_sci.Spec = .{ .kind = .analytic_scalar, .scalar_family = .constant, .nx = 15, .ny = 15, .levels = 6, .c = 2.5 };
    var cfr = try fs_sci.solveScalarField(std.testing.allocator, cf);
    defer cfr.deinit();
    try std.testing.expect(cfr.is_constant);
    try std.testing.expectEqual(@as(usize, 0), cfr.contours.len);
}

test "L06 ODE RK45 pendulum conservation, blow-up guard and OOM safety" {
    const fs_sci = @import("graphics/fields_science.zig");
    const pend: fs_sci.Spec = .{ .kind = .ode, .ode_family = .pendulum, .domain = .{ .x_min = -4.5, .x_max = 4.5, .y_min = -3.0, .y_max = 3.0 }, .integrator = .rk45, .t_max = 10.0, .dt = 0.02, .seeds = &.{.{ .x = 0.0, .y = 1.2 }} };
    var po = try fs_sci.solveOdeSystem(std.testing.allocator, pend);
    defer po.deinit();
    try std.testing.expect(po.is_hamiltonian);
    try std.testing.expect(po.max_hamiltonian_drift < 1e-2);
    // Blow-up ODE terminates cleanly without NaN/Inf
    const blow: fs_sci.Spec = .{ .kind = .ode, .ode_family = .blowup, .domain = .{ .x_min = -3.0, .x_max = 3.0, .y_min = -2.0, .y_max = 2.0 }, .integrator = .rk45, .t_max = 5.0, .dt = 0.02, .seeds = &.{.{ .x = -1.0, .y = 1.0 }} };
    var bo = try fs_sci.solveOdeSystem(std.testing.allocator, blow);
    defer bo.deinit();
    try std.testing.expect(bo.blow_up_count >= 1);
    // Exhaustive OOM on Marching Squares contour extraction
    const OomCtx = struct {
        fn run(a: std.mem.Allocator) !void {
            const vals = [_]?f64{ 0, 1, 1, 0 };
            const pls = try fs_sci.extractContours(a, .{ .x_min = 0, .x_max = 1, .y_min = 0, .y_max = 1 }, 2, 2, &vals, 0.5, true, false);
            for (pls) |pl| a.free(pl.points);
            a.free(pls);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, OomCtx.run, .{});
}

test "L05.1 carryovers: full 180mm completeness labels and monochrome cell knockout" {
    const csv = @import("input/csv.zig");
    const stats_sci = @import("graphics/stats_science.zig");
    const stats_layout = @import("graphics/stats_layout.zig");
    const fonts = @import("graphics/fonts.zig");
    var fs = try fonts.Fonts.init(std.testing.allocator, std.testing.io, "assets/fonts");
    defer fs.deinit();
    const sample = "pressure_kpa,residual_mv\n1,10\n2,8\n3,6\n4,4\n";
    var table = try csv.readTableFromBytes(std.testing.allocator, sample, .{});
    defer table.deinit();
    var an = try stats_sci.analyze(std.testing.allocator, table, null);
    defer an.deinit();
    var res = try stats_layout.resolveAtlas(std.testing.allocator, &fs, an, .{ .composition = .engraving, .width_mm = 180, .policy = .{ .treatment = .mono, .ground = .light } });
    defer res.deinit();
    var found_full_label = false;
    var found_knockout = false;
    for (res.builder.texts.items) |t| {
        if (std.mem.indexOf(u8, t.value, "pressure_kpa") != null) found_full_label = true;
    }
    for (res.builder.paths.items) |p| {
        if (std.mem.eql(u8, p.id, "corr knockout")) found_knockout = true;
    }
    try std.testing.expect(found_full_label);
    try std.testing.expect(found_knockout);
}

test "L06.1 fixes: saddle NMS, circular mean, arc-length midpoint, ΔH axis and OOM" {
    const fs_sci = @import("graphics/fields_science.zig");
    const fs_lay = @import("graphics/fields_layout.zig");
    // Arc-length midpoint places arrow halfway in distance, not index
    const pts = [_]@import("graphics/scene.zig").Point{
        .{ .x = 0, .y = 0 },
        .{ .x = 1, .y = 0 },
        .{ .x = 2, .y = 0 },
        .{ .x = 3, .y = 0 },
        .{ .x = 10, .y = 0 },
    };
    try std.testing.expectEqual(@as(usize, 4), fs_lay.arcLengthMidpoint(&pts));
    // Exhaustive OOM on solveScalarField & solveOdeSystem
    const OomField = struct {
        fn run(a: std.mem.Allocator) !void {
            const spec: fs_sci.Spec = .{ .kind = .analytic_scalar, .scalar_family = .double_well, .nx = 9, .ny = 9, .levels = 2 };
            var fr = try fs_sci.solveScalarField(a, spec);
            defer fr.deinit();
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, OomField.run, .{});
    const OomOde = struct {
        fn run(a: std.mem.Allocator) !void {
            const spec: fs_sci.Spec = .{ .kind = .ode, .ode_family = .saddle, .domain = .{ .x_min = -1, .x_max = 1, .y_min = -1, .y_max = 1 }, .integrator = .rk4, .t_max = 0.2, .dt = 0.1, .seeds = &.{.{ .x = 0.2, .y = 0.2 }}, .nullclines = false };
            var ode = try fs_sci.solveOdeSystem(a, spec);
            defer ode.deinit();
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, OomOde.run, .{});
    // U+2212 scientific-notation tick check via stats_layout extreme scale
    const csv = @import("input/csv.zig");
    const stats_sci = @import("graphics/stats_science.zig");
    const stats_layout = @import("graphics/stats_layout.zig");
    const fonts = @import("graphics/fonts.zig");
    var fs = try fonts.Fonts.init(std.testing.allocator, std.testing.io, "assets/fonts");
    defer fs.deinit();
    var tb = try csv.readTableFromBytes(std.testing.allocator, "tiny,huge\n1e-12,1e12\n5e-12,5e12\n", .{});
    defer tb.deinit();
    var an = try stats_sci.analyze(std.testing.allocator, tb, null);
    defer an.deinit();
    var sc = try stats_layout.resolveScatter(std.testing.allocator, &fs, an, .{ .width_mm = 180 });
    defer sc.deinit();
    var saw_u2212_tick = false;
    for (sc.builder.texts.items) |t| {
        if (std.mem.eql(u8, t.id, "x tick label") and std.mem.indexOf(u8, t.value, "e−") != null) saw_u2212_tick = true;
        if (std.mem.eql(u8, t.id, "x tick label")) try std.testing.expect(std.mem.indexOf(u8, t.value, "e-") == null);
    }
    try std.testing.expect(saw_u2212_tick);
}

test "L07 telemetry: JSONL parsing, peak-preserving decimation, NaN breaks, no-color register and OOM" {
    const tsci = @import("graphics/telemetry_science.zig");
    const tlay = @import("graphics/telemetry_layout.zig");
    // Verify spike preservation under decimation (1000 points with needle spike 99.5 at step 513)
    var samples: [1000]tsci.MetricSample = undefined;
    for (0..1000) |i| samples[i] = .{ .step = @intCast(i), .value = if (i == 513) 99.5 else 1.0 };
    const env = try tsci.decimateEnvelope(std.testing.allocator, &samples, 50);
    defer std.testing.allocator.free(env);
    var max_env: f64 = 0;
    for (env) |bk| max_env = @max(max_env, bk.y_max);
    try std.testing.expectEqual(@as(f64, 99.5), max_env);
    // Verify JSONL parse, divergence detection, duplicate/unsorted tracking, and --no-color zero ANSI
    const sample_jsonl =
        "{\"step\":0,\"run_id\":\"a\",\"group\":\"g1\",\"train_loss\":2.0}\n" ++
        "{\"step\":1,\"run_id\":\"a\",\"group\":\"g1\",\"train_loss\":\"NaN\"}\n" ++
        "{\"step\":1,\"run_id\":\"b\",\"group\":\"g1\",\"train_loss\":1.5}\n";
    var tr = try tsci.parseJsonl(std.testing.allocator, sample_jsonl, .{});
    defer tr.deinit();
    try std.testing.expectEqual(@as(usize, 1), tr.duplicate_steps);
    try std.testing.expectEqual(@as(i64, 1), tr.train_loss.?.first_nonfinite_step.?);
    const plain = try tlay.emitRegister(std.testing.allocator, tr, false, 80);
    defer std.testing.allocator.free(plain);
    try std.testing.expect(std.mem.indexOf(u8, plain, "\x1b[") == null);
    // Exhaustive OOM on decimateEnvelope
    const OomCtx = struct {
        fn run(a: std.mem.Allocator) !void {
            const sm = [_]tsci.MetricSample{ .{ .step = 0, .value = 1.0 }, .{ .step = 1, .value = 5.0 }, .{ .step = 2, .value = 2.0 }, .{ .step = 3, .value = 0.5 } };
            const bks = try tsci.decimateEnvelope(a, &sm, 2);
            defer a.free(bks);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, OomCtx.run, .{});
}

test "L08 ImageRect primitive: charging, limits, PDF /Image+/SMask, SVG data-URI security and Blend2D PNG" {
    const sc = @import("graphics/scene.zig");
    const fonts = @import("graphics/fonts.zig");
    const pdf = @import("graphics/pdf.zig");
    const exp = @import("graphics/export.zig");
    var fs = try fonts.Fonts.init(std.testing.allocator, std.testing.io, "assets/fonts");
    defer fs.deinit();

    var b = try sc.Builder.init(std.testing.allocator, 200, 160, .{ .r = 1, .g = 1, .b = 1, .a = 1 }, .{});
    defer b.deinit();
    // 2x2 RGBA8 with one semi-transparent pixel to force PDF /SMask generation!
    const px = [_]u8{
        255, 0,   0,   255,
        0,   255, 0,   128,
        0,   0,   255, 255,
        255, 255, 0,   0,
    };
    const before = b.charged;
    _ = try b.addImage("calib", .{ .x = 20, .y = 20, .w = 80, .h = 80 }, 2, 2, &px, .nearest, null);
    try std.testing.expect(b.charged >= before + px.len);
    // Reject bad dimension and length mismatch
    try std.testing.expectError(error.LimitImage, b.addImage("bad0", .{ .x = 0, .y = 0, .w = 10, .h = 10 }, 0, 2, &px, .nearest, null));
    try std.testing.expectError(error.InvalidImage, b.addImage("badlen", .{ .x = 0, .y = 0, .w = 10, .h = 10 }, 2, 2, px[0..8], .nearest, null));

    const val = b.value(null);
    // PDF 1.7 /Image + /SMask + /Interpolate false + /FlateDecode
    const pdf_bytes = try pdf.exportPdf(std.testing.allocator, val, &fs, .{ .title = "L08 img test" }, 4 * 1024 * 1024);
    defer std.testing.allocator.free(pdf_bytes);
    try std.testing.expect(std.mem.indexOf(u8, pdf_bytes, "/Subtype /Image") != null);
    try std.testing.expect(std.mem.indexOf(u8, pdf_bytes, "/Interpolate false") != null);
    try std.testing.expect(std.mem.indexOf(u8, pdf_bytes, "/SMask ") != null);
    try std.testing.expect(std.mem.indexOf(u8, pdf_bytes, "/DeviceGray") != null);

    // Hybrid SVG: self-contained data:image/png;base64 + pixelated + zero external hrefs/scripts
    const svg_bytes = try exp.svgModeFonts(std.testing.allocator, val, &fs, "L08 img test", 4 * 1024 * 1024, .hybrid);
    defer std.testing.allocator.free(svg_bytes);
    try std.testing.expect(std.mem.indexOf(u8, svg_bytes, "href=\"data:image/png;base64,") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg_bytes, "image-rendering=\"pixelated\"") != null);
    const svg_no_ns = try std.mem.replaceOwned(u8, std.testing.allocator, svg_bytes, "http://www.w3.org/2000/svg", "");
    defer std.testing.allocator.free(svg_no_ns);
    try std.testing.expect(std.mem.indexOf(u8, svg_no_ns, "http://") == null);
    try std.testing.expect(std.mem.indexOf(u8, svg_no_ns, "https://") == null);
    try std.testing.expect(std.mem.indexOf(u8, svg_no_ns, "file://") == null);
    try std.testing.expect(std.mem.indexOf(u8, svg_no_ns, "<script") == null);
    try std.testing.expect(std.mem.indexOf(u8, svg_no_ns, "<foreignObject") == null);

    // Blend2D PNG render
    const png_bytes = try exp.png(std.testing.allocator, val, 300, 4 * 1024 * 1024);
    defer std.testing.allocator.free(png_bytes);
    try std.testing.expect(png_bytes.len > 64 and std.mem.eql(u8, png_bytes[0..8], "\x89PNG\r\n\x1a\n"));
}

test "L08 image_science: stretch modes, morphometry, vector boundaries, transect NaN gap and OOM" {
    const isci = @import("graphics/image_science.zig");
    const sample =
        "{\"name\":\"t\",\"width\":4,\"height\":4,\"pixel_size_x\":0.5,\"pixel_size_y\":0.5,\"unit\":\"um\"," ++
        "\"values\":[[10,20,null,40],[50,60,70,80],[0,-5,100,200],[10,10,10,10]]," ++
        "\"mask\":[[1,1,0,0],[1,1,0,0],[0,0,2,2],[0,0,0,0]]," ++
        "\"transect\":{\"x0\":0,\"y0\":0,\"x1\":3,\"y1\":0}}";
    var d = try isci.loadJson(std.testing.allocator, sample);
    defer d.deinit();
    try std.testing.expectEqual(@as(usize, 15), d.stats_a.valid_count);
    try std.testing.expectEqual(@as(usize, 1), d.stats_a.masked_count);
    try std.testing.expectEqual(@as(usize, 2), d.regions.len);
    // Region 1 is 2x2 pixels * 0.5 * 0.5 = 1.0 um^2, perimeter 8 px
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), d.regions[0].physical_area, 1e-9);
    try std.testing.expectEqual(@as(usize, 8), d.regions[0].perimeter_px);
    // Log10 stretch honestly counts 2 non-positive pixels (0 and -5)
    const sl = isci.resolveStretch(d.values, d.stats_a, .log10);
    try std.testing.expectEqual(@as(usize, 2), sl.non_positive);
    // Transect passes through null pixel at (2,0)
    var saw_null = false;
    for (d.transect_samples) |ts| {
        if (ts.value == null) saw_null = true;
    }
    try std.testing.expect(saw_null);
    // Exhaustive OOM on computeStats and computeHistogram
    const OomCtx = struct {
        fn run(a: std.mem.Allocator) !void {
            const vals = [_]?f64{ 1.0, null, 3.0, 9.0, 2.0 };
            const st = try isci.computeStats(a, &vals);
            const h = try isci.computeHistogram(a, &vals, st, 4);
            defer a.free(h.counts);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, OomCtx.run, .{});
}

test "L08 L07-carryovers: bucket-max sparkline, solver-trace MATH norm, sweep-atlas legend, degenerate markers" {
    const tsci = @import("graphics/telemetry_science.zig");
    const tlay = @import("graphics/telemetry_layout.zig");
    const fonts = @import("graphics/fonts.zig");
    var fs = try fonts.Fonts.init(std.testing.allocator, std.testing.io, "assets/fonts");
    defer fs.deinit();

    // Carryover #1: single-step needle spike must render as full block █ in 36-char bucket-max sparkline!
    var aw = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    for (0..400) |i| {
        const g: f64 = if (i == 137) 42.5 else 1.0;
        try aw.writer.print("{{\"step\":{d},\"run_id\":\"r\",\"group\":\"g\",\"grad_norm\":{d}}}\n", .{ i, g });
    }
    var tr = try tsci.parseJsonl(std.testing.allocator, aw.written(), .{});
    defer tr.deinit();
    const reg = try tlay.emitRegister(std.testing.allocator, tr, false, 80);
    defer std.testing.allocator.free(reg);
    try std.testing.expect(std.mem.indexOf(u8, reg, "█") != null);

    // Carryover #2: solver-trace emits STIXTwoMath-Regular (font == 3) glyph run for ‖rₖ‖₂
    const s_jsonl =
        "{\"step\":0,\"run_id\":\"s\",\"group\":\"gmres\",\"residual_norm\":1.0}\n" ++
        "{\"step\":10,\"run_id\":\"s\",\"group\":\"gmres\",\"residual_norm\":1e-6}\n" ++
        "{\"step\":20,\"run_id\":\"s\",\"group\":\"gmres\",\"residual_norm\":1e-14}\n";
    var tr_s = try tsci.parseJsonl(std.testing.allocator, s_jsonl, .{});
    defer tr_s.deinit();
    var sr = try tlay.resolveSolverTrace(std.testing.allocator, &fs, tr_s, .{});
    defer sr.deinit();
    var saw_math_font = false;
    for (sr.builder.glyph_runs.items) |gr| {
        if (gr.font == 3) saw_math_font = true;
    }
    try std.testing.expect(saw_math_font);
    // P01.1: verify solver-trace contains plotted series geometry (not just header/rules)
    var saw_series_line = false;
    for (sr.builder.paths.items) |pt| {
        if (std.mem.eql(u8, pt.id, "series line")) saw_series_line = true;
    }
    try std.testing.expect(saw_series_line);
    // P01.1: missing residual_norm must fail loudly with ColumnNotFound instead of silently producing an empty figure
    const no_res_jsonl =
        "{\"step\":0,\"run_id\":\"r\",\"group\":\"baseline\",\"train_loss\":2.0}\n" ++
        "{\"step\":1,\"run_id\":\"r\",\"group\":\"baseline\",\"train_loss\":1.5}\n";
    var tr_no_res = try tsci.parseJsonl(std.testing.allocator, no_res_jsonl, .{});
    defer tr_no_res.deinit();
    try std.testing.expectError(error.ColumnNotFound, tlay.resolveSolverTrace(std.testing.allocator, &fs, tr_no_res, .{}));
    // P01.1: present residual_norm with no positive finite samples renders an explicit empty-data notice
    const bad_res_jsonl =
        "{\"step\":0,\"run_id\":\"s\",\"group\":\"gmres\",\"residual_norm\":\"NaN\"}\n" ++
        "{\"step\":1,\"run_id\":\"s\",\"group\":\"gmres\",\"residual_norm\":0.0}\n";
    var tr_bad_res = try tsci.parseJsonl(std.testing.allocator, bad_res_jsonl, .{});
    defer tr_bad_res.deinit();
    var sr_bad = try tlay.resolveSolverTrace(std.testing.allocator, &fs, tr_bad_res, .{});
    defer sr_bad.deinit();
    var saw_notice = false;
    for (sr_bad.builder.texts.items) |t| {
        if (std.mem.indexOf(u8, t.value, "No valid positive residual_norm") != null) saw_notice = true;
    }
    try std.testing.expect(saw_notice);
    // Carryover #4: log10 ticks use U+2212 − (no ASCII e-)
    for (sr.builder.texts.items) |t| {
        if (std.mem.eql(u8, t.id, "y tick label")) {
            try std.testing.expect(std.mem.indexOf(u8, t.value, "e-") == null);
        }
    }

    // Carryover #3: sweep-atlas emits inline legend labels
    const sw_jsonl =
        "{\"step\":0,\"run_id\":\"a1\",\"group\":\"adamw_base\",\"train_loss\":2.0}\n" ++
        "{\"step\":10,\"run_id\":\"a1\",\"group\":\"adamw_base\",\"train_loss\":1.0}\n" ++
        "{\"step\":0,\"run_id\":\"m1\",\"group\":\"muon_opt\",\"train_loss\":1.8}\n" ++
        "{\"step\":10,\"run_id\":\"m1\",\"group\":\"muon_opt\",\"train_loss\":0.8}\n";
    var tr_sw = try tsci.parseJsonl(std.testing.allocator, sw_jsonl, .{});
    defer tr_sw.deinit();
    var swr = try tlay.resolveSweepAtlas(std.testing.allocator, &fs, tr_sw, .{});
    defer swr.deinit();
    var leg_count: usize = 0;
    for (swr.builder.texts.items) |t| {
        if (std.mem.eql(u8, t.id, "legend label")) leg_count += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), leg_count);

    // Carryover #5: degenerate/small-n training curve emits explicit sample markers
    const deg_jsonl =
        "{\"step\":1,\"run_id\":\"d\",\"group\":\"g\",\"train_loss\":2.3}\n" ++
        "{\"step\":3,\"run_id\":\"d\",\"group\":\"g\",\"train_loss\":1.1}\n";
    var tr_d = try tsci.parseJsonl(std.testing.allocator, deg_jsonl, .{});
    defer tr_d.deinit();
    var dr = try tlay.resolveTrainingCurve(std.testing.allocator, &fs, tr_d, .{});
    defer dr.deinit();
    var markers: usize = 0;
    for (dr.builder.paths.items) |pt| {
        if (std.mem.eql(u8, pt.id, "sample marker")) markers += 1;
    }
    try std.testing.expect(markers >= 2);
}

test "L08.1 remediation: clean R1..R2 IDs, adaptive contrast ink, and full ImageRect/PDF/SVG/layout OOM" {
    const sc = @import("graphics/scene.zig");
    const isci = @import("graphics/image_science.zig");
    const ilay = @import("graphics/image_layout.zig");
    const pdf = @import("graphics/pdf.zig");
    const exp = @import("graphics/export.zig");
    const fonts = @import("graphics/fonts.zig");
    var fs = try fonts.Fonts.init(std.testing.allocator, std.testing.io, "assets/fonts");
    defer fs.deinit();

    // Bright background 4x4 image with 2 labelled regions -> must emit clean R1/R2 (no R+) and dark ink on scalebar/A/B
    const sample =
        "{\"name\":\"bright\",\"width\":4,\"height\":4,\"pixel_size_x\":1.0,\"pixel_size_y\":1.0,\"unit\":\"um\"," ++
        "\"values\":[[10,10,10,10],[10,11,10,10],[10,10,10,10],[10,10,10,10]]," ++
        "\"mask\":[[1,1,0,0],[0,0,0,0],[0,0,2,2],[0,0,0,0]]," ++
        "\"transect\":{\"x0\":0,\"y0\":0,\"x1\":3,\"y1\":0}}";
    var d = try isci.loadJson(std.testing.allocator, sample);
    defer d.deinit();

    var seg_res = try ilay.resolveSegmentation(std.testing.allocator, &fs, &d, .{ .width_mm = 180 });
    defer seg_res.deinit();
    var saw_r1 = false;
    for (seg_res.builder.texts.items) |t| {
        if (std.mem.eql(u8, t.id, "tbl row")) {
            try std.testing.expect(std.mem.indexOf(u8, t.value, "R+") == null);
            if (std.mem.startsWith(u8, t.value, "R1")) saw_r1 = true;
        }
    }
    try std.testing.expect(saw_r1);

    // Adaptive contrast: bright image corner -> dark ink on scalebar lbl and lbl A/B
    var atl_res = try ilay.resolveImageAtlas(std.testing.allocator, &fs, &d, .{ .width_mm = 180 });
    defer atl_res.deinit();
    var saw_dark_lbl = false;
    for (atl_res.builder.glyph_runs.items) |gr| {
        if (std.mem.eql(u8, gr.id, "scalebar lbl") or std.mem.eql(u8, gr.id, "lbl A")) {
            try std.testing.expect(gr.color.r < 0.25 and gr.color.g < 0.25 and gr.color.b < 0.25);
            saw_dark_lbl = true;
        }
    }
    try std.testing.expect(saw_dark_lbl);

    // Exhaustive OOM across ImageRect + PDF /Image+/SMask + SVG base64 PNG embedding
    const OomImgCtx = struct {
        fn run(a: std.mem.Allocator, fnt: *const fonts.Fonts) !void {
            var b = try sc.Builder.init(a, 160, 120, .{ .r = 1, .g = 1, .b = 1, .a = 1 }, .{});
            defer b.deinit();
            const px = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 255, 0, 0, 0, 0 };
            _ = try b.addImage("im", .{ .x = 10, .y = 10, .w = 40, .h = 40 }, 2, 2, &px, .nearest, null);
            const val = b.value(null);
            const pb = try pdf.exportPdf(a, val, fnt, .{ .title = "oom" }, 4 * 1024 * 1024);
            defer a.free(pb);
            const sb = try exp.svgModeFonts(a, val, fnt, "oom", 4 * 1024 * 1024, .hybrid);
            defer a.free(sb);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, OomImgCtx.run, .{&fs});
}

test "L09 terminal_proto: Kitty APC <=4096 chunks, delete, OSC 1337 framing, limits and OOM" {
    const tp = @import("graphics/terminal_proto.zig");
    // Construct deterministic 6000-byte fake PNG payload to force multi-chunk APC splitting (>4096 b64)
    const fake = try std.testing.allocator.alloc(u8, 6000);
    defer std.testing.allocator.free(fake);
    for (fake, 0..) |*b, i| b.* = @intCast(i & 0xff);

    const apc = try tp.emitKittyPng(std.testing.allocator, fake, .{ .image_id = 7, .placement_id = 2, .cols = 60 });
    defer std.testing.allocator.free(apc);
    try std.testing.expect(std.mem.startsWith(u8, apc, "\x1b_Ga=T,f=100,i=7,p=2,q=2,c=60,m=1;"));
    try std.testing.expect(std.mem.indexOf(u8, apc, "\x1b_Gm=0;") != null);
    try std.testing.expect(std.mem.endsWith(u8, apc, "\x1b\\"));

    const del = try tp.emitKittyDelete(std.testing.allocator, 7, 2);
    defer std.testing.allocator.free(del);
    try std.testing.expectEqualStrings("\x1b_Ga=d,d=I,i=7,q=2\x1b\\", del);

    const osc = try tp.emitIterm2Png(std.testing.allocator, fake, .{ .width_px = 560 });
    defer std.testing.allocator.free(osc);
    try std.testing.expect(std.mem.startsWith(u8, osc, "\x1b]1337;File=inline=1;size=6000;preserveAspectRatio=1;width=560px:"));
    try std.testing.expect(std.mem.endsWith(u8, osc, "\x07"));

    // Payload cap enforcement
    try std.testing.expectError(error.LimitTerminalImage, tp.emitKittyPng(std.testing.allocator, fake, .{ .max_bytes = 100 }));
    try std.testing.expectError(error.LimitTerminalImage, tp.emitIterm2Png(std.testing.allocator, fake, .{ .max_bytes = 100 }));

    // Exhaustive OOM
    const OomTp = struct {
        fn run(a: std.mem.Allocator) !void {
            const data = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
            const k = try tp.emitKittyPng(a, &data, .{ .image_id = 1 });
            defer a.free(k);
            const o = try tp.emitIterm2Png(a, &data, .{});
            defer a.free(o);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, OomTp.run, .{});
}

test "L09 session: load, resize, zoom/viewport, inspect hit-testing, telemetry append and malformed recovery" {
    const sess_mod = @import("graphics/session.zig");
    const fonts = @import("graphics/fonts.zig");
    var fs = try fonts.Fonts.init(std.testing.allocator, std.testing.io, "assets/fonts");
    defer fs.deinit();

    var sess = sess_mod.Session.init(std.testing.allocator, &fs);
    defer sess.deinit();

    const img_json =
        "{\"name\":\"s\",\"width\":4,\"height\":4,\"pixel_size_x\":0.5,\"pixel_size_y\":0.5,\"unit\":\"um\"," ++
        "\"values\":[[10,20,null,40],[50,60,70,80],[90,100,110,120],[130,140,150,160]]," ++
        "\"mask\":[[1,1,0,0],[1,1,0,0],[0,0,2,2],[0,0,2,2]]}";
    try sess.loadImageJson(img_json, "segmentation");
    sess.resize(60, 24, 9, 18, .transparent);
    try std.testing.expectEqual(@as(usize, 560), sess.rs.pixels);
    const rr = try sess.renderPng(null, 8 * 1024 * 1024);
    defer std.testing.allocator.free(rr.bytes);
    try std.testing.expect(rr.bytes.len > 64);

    // Hit inside region 1 pixel (0,0)
    const panel = sess.active_panel.?;
    const hit_in = sess.inspect((panel.rect_pt.x + 2.0) * sess.last_scale, (panel.rect_pt.y + 2.0) * sess.last_scale);
    try std.testing.expect(hit_in.hit);
    try std.testing.expectEqual(@as(?u32, 1), hit_in.region_id);
    // Hit outside plot panel -> explicit hit: false
    const hit_out = sess.inspect(-50, -50);
    try std.testing.expect(!hit_out.hit);
    try std.testing.expect(hit_out.panel == null);

    // Invalid viewport rejected cleanly without corrupting active session
    try std.testing.expectError(error.InvalidViewport, sess.setViewport(.{ .x_min = 5.0, .x_max = 1.0 }));

    // Telemetry streaming append
    try sess.loadTelemetryJsonl("{\"step\":0,\"run_id\":\"a\",\"group\":\"g\",\"train_loss\":2.0}\n", "training-curve");
    try sess.appendTelemetryJsonl("{\"step\":1,\"run_id\":\"a\",\"group\":\"g\",\"train_loss\":1.5}");
    try std.testing.expectEqual(@as(usize, 2), sess.telem_records);
    // Malformed JSON command recovery
    const bad_resp = try sess_mod.handleJsonCommand(std.testing.allocator, std.testing.io, &sess, "{not-valid-json");
    defer std.testing.allocator.free(bad_resp);
    try std.testing.expect(std.mem.indexOf(u8, bad_resp, "\"ok\":false") != null);
}

test "S03.2/S03.3 terminal_proto repeated invocations, delete lifecycle, and scene point_to_pixel" {
    const tp = @import("graphics/terminal_proto.zig");
    const png_stub = [_]u8{ 0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a, 0x01, 0x02 };
    const f1 = try tp.emitKittyPng(std.testing.allocator, &png_stub, .{ .image_id = 1, .placement_id = 1 });
    defer std.testing.allocator.free(f1);
    const f2 = try tp.emitKittyPng(std.testing.allocator, &png_stub, .{ .image_id = 1, .placement_id = 1 });
    defer std.testing.allocator.free(f2);
    try std.testing.expectEqualStrings(f1, f2);
    try std.testing.expectError(error.InvalidGraphics, tp.emitKittyPng(std.testing.allocator, &png_stub, .{ .image_id = 0 }));
    try std.testing.expectError(error.InvalidImage, tp.emitKittyPng(std.testing.allocator, &.{}, .{ .image_id = 1 }));
    const del = try tp.emitKittyDelete(std.testing.allocator, 1, 2);
    defer std.testing.allocator.free(del);
    try std.testing.expectEqualStrings("\x1b_Ga=d,d=I,i=1,q=2\x1b\\", del);

    var b = try s.Builder.init(std.testing.allocator, 250, 150, .{ .r = 1, .g = 1, .b = 1, .a = 1 }, .{});
    defer b.deinit();
    const scale = @as(f64, 560.0) / b.width;
    const v_scaled = b.value(scale);
    try std.testing.expectEqual(@as(?f64, scale), v_scaled.point_to_pixel);
    const v_vec = b.value(null);
    try std.testing.expectEqual(@as(?f64, null), v_vec.point_to_pixel);
}

test "S03 register scientific and negative numbers retain ownership through allocation failures" {
    const Check = struct {
        fn run(a: std.mem.Allocator, tr: @import("graphics/telemetry_science.zig").TelemetryResult) !void {
            // Allocating Writer reports its allocation failure as WriteFailed;
            // translate only inside this harness, preserving the public errors.
            const reg = @import("graphics/telemetry_layout.zig").emitRegister(a, tr, false, 80) catch |err| switch (err) {
                error.WriteFailed => return error.OutOfMemory,
                else => return err,
            };
            defer a.free(reg);
            try std.testing.expect(std.mem.indexOf(u8, reg, "e−5") != null);
            try std.testing.expect(std.mem.indexOf(u8, reg, "−1.500") != null);
        }
    };
    var tr = try @import("graphics/telemetry_science.zig").parseJsonl(std.testing.allocator, "{\"step\":0,\"train_loss\":-2.5,\"lr\":1e-5}\n" ++
        "{\"step\":1,\"train_loss\":-1.5,\"lr\":2e-5}\n", .{});
    defer tr.deinit();
    try Check.run(std.testing.allocator, tr);
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Check.run, .{tr});
}

test "S04.2 terminal_geom provenance, parsing, overrides, passive discovery, and bounded VT decoder" {
    const tg = @import("graphics/terminal_geom.zig");

    // Strict explicit override parsing
    const vp = try tg.parseColsRows("120x36");
    try std.testing.expectEqual(@as(u32, 120), vp.cols);
    try std.testing.expectEqual(@as(u32, 36), vp.rows);
    try std.testing.expectEqual(tg.Provenance.explicit, vp.source);
    const vp_upper = try tg.parseColsRows("80X24");
    try std.testing.expectEqual(@as(u32, 80), vp_upper.cols);
    try std.testing.expectError(error.InvalidGeometry, tg.parseColsRows("0x24"));
    try std.testing.expectError(error.InvalidGeometry, tg.parseColsRows("80x0"));
    try std.testing.expectError(error.InvalidGeometry, tg.parseColsRows("1001x24"));
    try std.testing.expectError(error.InvalidGeometry, tg.parseColsRows("80x501"));
    try std.testing.expectError(error.InvalidGeometry, tg.parseColsRows("-80x24"));
    try std.testing.expectError(error.InvalidGeometry, tg.parseColsRows("80x24x1"));
    try std.testing.expectError(error.InvalidGeometry, tg.parseColsRows(" 80x24"));

    const cp = try tg.parseCellPx("9.5x18.25");
    try std.testing.expectApproxEqAbs(@as(f64, 9.5), cp.width, 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 18.25), cp.height, 1e-12);
    try std.testing.expectEqual(tg.Provenance.explicit, cp.source);
    try std.testing.expectError(error.InvalidGeometry, tg.parseCellPx("0x18"));
    try std.testing.expectError(error.InvalidGeometry, tg.parseCellPx("1.5x18"));
    try std.testing.expectError(error.InvalidGeometry, tg.parseCellPx("9x3"));
    try std.testing.expectError(error.InvalidGeometry, tg.parseCellPx("200x18"));
    try std.testing.expectError(error.InvalidGeometry, tg.parseCellPx("9x300"));
    try std.testing.expectError(error.InvalidGeometry, tg.parseCellPx("9x-18"));
    try std.testing.expectError(error.InvalidGeometry, tg.parseCellPx("NaNx18"));
    try std.testing.expectError(error.InvalidGeometry, tg.parseCellPx("9.1.2x18"));

    // Windows ConPTY-like metrics: valid viewport, unusable X=0 font width
    const win_conpty = tg.fromWindowsMetrics(0, 0, 119, 35, 0, 16);
    try std.testing.expectEqual(@as(u32, 120), win_conpty.viewport.?.cols);
    try std.testing.expectEqual(@as(u32, 36), win_conpty.viewport.?.rows);
    try std.testing.expectEqual(tg.Provenance.measured, win_conpty.viewport.?.source);
    try std.testing.expect(win_conpty.cell_px == null);
    try std.testing.expect(win_conpty.text_area_px == null);
    try std.testing.expect(!win_conpty.pixel_trusted);
    try std.testing.expectEqual(tg.Provenance.assumed, win_conpty.effectiveCellPx(true).source);

    // Windows legacy console: valid viewport + valid font cell px -> derived text_area_px
    const win_legacy = tg.fromWindowsMetrics(2, 10, 81, 33, 9, 18);
    try std.testing.expectEqual(@as(u32, 80), win_legacy.viewport.?.cols);
    try std.testing.expectEqual(@as(u32, 24), win_legacy.viewport.?.rows);
    try std.testing.expectEqual(tg.Provenance.measured, win_legacy.cell_px.?.source);
    try std.testing.expectEqual(tg.Provenance.derived, win_legacy.text_area_px.?.source);
    try std.testing.expectEqual(@as(u32, 720), win_legacy.text_area_px.?.width);
    try std.testing.expectEqual(@as(u32, 432), win_legacy.text_area_px.?.height);

    // Linux TIOCGWINSZ: trusted on raw PTY, untrusted inside multiplexer (S04.1 tmux 3.4 finding)
    const lx_raw = tg.fromWinsize(120, 36, 1080, 648, false);
    try std.testing.expectEqual(tg.Provenance.measured, lx_raw.viewport.?.source);
    try std.testing.expectEqual(tg.Provenance.measured, lx_raw.text_area_px.?.source);
    try std.testing.expectEqual(tg.Provenance.derived, lx_raw.cell_px.?.source);
    try std.testing.expect(lx_raw.pixel_trusted);

    const lx_tmux = tg.fromWinsize(100, 30, 1600, 960, true);
    try std.testing.expectEqual(tg.Provenance.measured, lx_tmux.viewport.?.source);
    try std.testing.expect(!lx_tmux.pixel_trusted);
    try std.testing.expectEqual(tg.Provenance.assumed, lx_tmux.effectiveCellPx(true).source);

    // Partial explicit override preserves independent provenance
    const partial = try tg.resolve(win_conpty, null, cp);
    try std.testing.expectEqual(tg.Provenance.measured, partial.viewport.?.source);
    try std.testing.expectEqual(tg.Provenance.explicit, partial.cell_px.?.source);
    try std.testing.expect(partial.pixel_trusted);

    // Invalid override rejected rather than silently replaced
    try std.testing.expectError(error.InvalidGeometry, tg.resolve(win_conpty, .{ .cols = 0, .rows = 24 }, null));
    try std.testing.expectError(error.InvalidGeometry, tg.resolve(win_conpty, null, .{ .width = std.math.nan(f64), .height = 18 }));

    // Unavailable fallback is explicitly .assumed, never .measured
    const empty: tg.Geometry = .{};
    try std.testing.expectEqual(tg.Provenance.assumed, empty.effectiveViewport().source);
    try std.testing.expectEqual(tg.Provenance.assumed, empty.effectiveCellPx(true).source);

    // Windows inverted/huge rect handled safely
    const inv = tg.fromWindowsMetrics(50, 50, 10, 10, 9, 18);
    try std.testing.expect(inv.viewport == null);
    const huge = tg.fromWindowsMetrics(0, 0, 20000, 20000, 100, 200);
    try std.testing.expect(huge.viewport == null);

    // Passive discovery on non-TTY never panics or lies
    _ = tg.detectPassive(std.testing.io, std.Io.File.stdout(), null);

    // Pure bounded VT stream decoder: fragmented, malformed, overflow, unrelated bytes
    var dec: tg.VtStreamDecoder = .{};
    const stream = "Q\x1b[4;648;1080t\x1b[6;18;9t\x1b[8;36;120t\x1b[9;60;200t\x1b[?2048;2$y\x1b[48;36;120;648;1080t\x1b[4;9999999;1t\x1b[?62;cZ";
    for (stream) |b| dec.feed(&.{b});
    dec.finish();
    try std.testing.expectEqual(@as(?u32, 648), dec.state.text_area_px_h);
    try std.testing.expectEqual(@as(?u32, 1080), dec.state.text_area_px_w);
    try std.testing.expectEqual(@as(?u32, 18), dec.state.cell_px_h);
    try std.testing.expectEqual(@as(?u32, 9), dec.state.cell_px_w);
    try std.testing.expectEqual(@as(?u32, 36), dec.state.text_area_rows);
    try std.testing.expectEqual(@as(?u32, 120), dec.state.text_area_cols);
    try std.testing.expectEqual(@as(?u32, 60), dec.state.screen_rows);
    try std.testing.expectEqual(@as(?u32, 200), dec.state.screen_cols);
    try std.testing.expectEqual(@as(?u32, 2), dec.state.mode_2048_status);
    try std.testing.expectEqual(@as(?u32, 36), dec.state.mode_2048_rows);
    try std.testing.expect(dec.state.saw_da1);
    try std.testing.expectEqual(@as(u32, 1), dec.state.malformed_count);
    try std.testing.expectEqualStrings("QZ", dec.unmatchedSlice());

    var ovf: tg.VtStreamDecoder = .{};
    ovf.feed("\x1b[");
    for (0..300) |_| ovf.feed("9");
    ovf.finish();
    try std.testing.expect(ovf.state.overflow_truncated);
    try std.testing.expect(ovf.state.malformed_count >= 1);

    var inc: tg.VtStreamDecoder = .{};
    inc.feed("\x1b[6;18;");
    inc.finish();
    try std.testing.expectEqual(@as(?u32, null), inc.state.cell_px_h);
    try std.testing.expectEqualStrings("\x1b[6;18;", inc.unmatchedSlice());
}

test "S04.2 terminal_size deterministic sizing, rounding, no-upscale, narrow bounds, and PNG IHDR" {
    const tg = @import("graphics/terminal_geom.zig");
    const ts = @import("graphics/terminal_size.zig");

    // PNG IHDR validation
    var hdr: [24]u8 = undefined;
    @memcpy(hdr[0..8], "\x89PNG\r\n\x1a\n");
    std.mem.writeInt(u32, hdr[8..12], 13, .big);
    @memcpy(hdr[12..16], "IHDR");
    std.mem.writeInt(u32, hdr[16..20], 560, .big);
    std.mem.writeInt(u32, hdr[20..24], 459, .big);
    const dims = try ts.parsePngDims(&hdr);
    try std.testing.expectEqual(@as(u32, 560), dims.width);
    try std.testing.expectEqual(@as(u32, 459), dims.height);
    try std.testing.expectError(error.InvalidImage, ts.parsePngDims(hdr[0..12]));
    std.mem.writeInt(u32, hdr[16..20], 0, .big);
    try std.testing.expectError(error.InvalidImage, ts.parsePngDims(&hdr));
    std.mem.writeInt(u32, hdr[16..20], 20_000, .big);
    try std.testing.expectError(error.InvalidImage, ts.parsePngDims(&hdr));

    // Exact S04.1 fixture checks (margin_rows = 2 matches S04.1 reserve_margin_rows=1 + 1)
    const g_unknown: tg.Geometry = .{};
    const p_telem_fb = try ts.computePlacement(560, 459, g_unknown, .{});
    try std.testing.expect(p_telem_fb.pixel_fallback_used);
    try std.testing.expectEqual(@as(u32, 54), p_telem_fb.box_cols);
    try std.testing.expectEqual(@as(u32, 22), p_telem_fb.box_rows);
    try std.testing.expect(!p_telem_fb.content_upscaled);

    const g_120 = tg.fromWinsize(120, 36, 1080, 648, false);
    const p_telem_120 = try ts.computePlacement(560, 459, g_120, .{});
    try std.testing.expect(!p_telem_120.pixel_fallback_used);
    try std.testing.expectEqual(@as(u32, 63), p_telem_120.box_cols);
    try std.testing.expectEqual(@as(u32, 26), p_telem_120.box_rows);
    try std.testing.expect(!p_telem_120.content_upscaled);

    // Portrait (360x540), landscape (640x360), square (500x500)
    const p_port = try ts.computePlacement(360, 540, g_120, .{});
    try std.testing.expectEqual(@as(u32, 40), p_port.box_cols);
    try std.testing.expectEqual(@as(u32, 30), p_port.box_rows);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), p_port.box_aspect_delta_pct, 1e-6);

    const p_land = try ts.computePlacement(640, 360, g_120, .{});
    try std.testing.expectEqual(@as(u32, 72), p_land.box_cols);
    try std.testing.expectEqual(@as(u32, 20), p_land.box_rows);

    const p_sq = try ts.computePlacement(500, 500, g_120, .{});
    try std.testing.expectEqual(@as(u32, 56), p_sq.box_cols);
    try std.testing.expectEqual(@as(u32, 28), p_sq.box_rows);

    // No-upscale vs upscale on small image inside large viewport
    const p_no_up = try ts.computePlacement(360, 180, g_120, .{ .allow_upscale = false });
    try std.testing.expectEqual(@as(u32, 40), p_no_up.box_cols);
    try std.testing.expectEqual(@as(u32, 10), p_no_up.box_rows);
    try std.testing.expect(!p_no_up.content_upscaled);
    const p_up = try ts.computePlacement(360, 180, g_120, .{ .allow_upscale = true });
    try std.testing.expect(p_up.box_cols > p_no_up.box_cols);
    try std.testing.expect(p_up.content_upscaled);

    // Exact fractional cell size (1000/120 = 8.333...) without spurious +1 cell
    const g_frac = tg.fromWinsize(120, 36, 1000, 600, false);
    const p_frac = try ts.computePlacement(1000, 600, g_frac, .{ .margin_rows = 0 });
    try std.testing.expectEqual(@as(u32, 120), p_frac.box_cols);
    try std.testing.expectEqual(@as(u32, 36), p_frac.box_rows);

    // Very narrow terminal (1x1 and margin >= rows)
    const g_tiny = try tg.resolve(.{}, .{ .cols = 1, .rows = 1 }, null);
    const p_tiny = try ts.computePlacement(640, 360, g_tiny, .{});
    try std.testing.expectEqual(@as(u32, 1), p_tiny.box_cols);
    try std.testing.expectEqual(@as(u32, 1), p_tiny.box_rows);

    // Untrusted multiplexer pixels fall back to assumed 9x18 when require_trusted_pixels = true
    const g_tmux = tg.fromWinsize(100, 30, 1600, 960, true);
    const p_tmux = try ts.computePlacement(640, 360, g_tmux, .{});
    try std.testing.expect(p_tmux.pixel_fallback_used);
    try std.testing.expectEqual(tg.Provenance.assumed, p_tmux.cell_px.source);

    // Invalid sizing inputs rejected explicitly
    try std.testing.expectError(error.InvalidImage, ts.computePlacement(0, 100, g_120, .{}));
    try std.testing.expectError(error.InvalidGeometry, ts.computePlacement(100, 100, g_120, .{ .max_cols = 0 }));
    try std.testing.expectError(error.InvalidGeometry, ts.computePlacement(100, 100, g_120, .{ .max_rows = 0 }));
    try std.testing.expectError(error.InvalidGeometry, ts.computePlacement(100, 100, g_120, .{ .margin_rows = 501 }));
}

test "S04.2 terminal_proto additive framing, cursor policy, OSC 1337 height, and legacy compatibility" {
    const tp = @import("graphics/terminal_proto.zig");
    const png_stub = [_]u8{ 0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a, 0x01, 0x02 };

    // Legacy Kitty default omits c=, r=, and C=
    const k_legacy = try tp.emitKittyPng(std.testing.allocator, &png_stub, .{ .image_id = 1 });
    defer std.testing.allocator.free(k_legacy);
    try std.testing.expect(std.mem.startsWith(u8, k_legacy, "\x1b_Ga=T,f=100,i=1,p=1,q=2,m=0;"));

    // Explicit c, r, and cursor_policy = .preserve
    const k_sized = try tp.emitKittyPng(std.testing.allocator, &png_stub, .{
        .image_id = 1,
        .cols = 54,
        .rows = 22,
        .cursor_policy = .preserve,
    });
    defer std.testing.allocator.free(k_sized);
    try std.testing.expect(std.mem.startsWith(u8, k_sized, "\x1b_Ga=T,f=100,i=1,p=1,q=2,c=54,r=22,C=1,m=0;"));

    // Invalid Kitty params rejected
    try std.testing.expectError(error.InvalidGraphics, tp.emitKittyPng(std.testing.allocator, &png_stub, .{ .cols = 0 }));
    try std.testing.expectError(error.InvalidGraphics, tp.emitKittyPng(std.testing.allocator, &png_stub, .{ .rows = 0 }));
    try std.testing.expectError(error.InvalidGraphics, tp.emitKittyPng(std.testing.allocator, &png_stub, .{ .quiet = 3 }));
    try std.testing.expectError(error.InvalidGraphics, tp.emitKittyDelete(std.testing.allocator, 0, 2));
    try std.testing.expectError(error.InvalidGraphics, tp.emitKittyDelete(std.testing.allocator, 1, 3));

    // Legacy OSC 1337 default omits height and doNotMoveCursor
    const o_legacy = try tp.emitIterm2Png(std.testing.allocator, &png_stub, .{ .width_px = 560 });
    defer std.testing.allocator.free(o_legacy);
    try std.testing.expect(std.mem.startsWith(u8, o_legacy, "\x1b]1337;File=inline=1;size=10;preserveAspectRatio=1;width=560px:"));
    try std.testing.expect(std.mem.indexOf(u8, o_legacy, "height=") == null);
    try std.testing.expect(std.mem.indexOf(u8, o_legacy, "doNotMoveCursor") == null);

    // Explicit cell width/height + optional doNotMoveCursor
    const o_cells = try tp.emitIterm2Png(std.testing.allocator, &png_stub, .{
        .cols = 54,
        .rows = 22,
        .preserve_aspect = true,
    });
    defer std.testing.allocator.free(o_cells);
    try std.testing.expect(std.mem.startsWith(u8, o_cells, "\x1b]1337;File=inline=1;size=10;preserveAspectRatio=1;width=54;height=22:"));

    const o_nomove = try tp.emitIterm2Png(std.testing.allocator, &png_stub, .{
        .cols = 40,
        .rows = 12,
        .height_px = 216,
        .do_not_move_cursor = true,
    });
    defer std.testing.allocator.free(o_nomove);
    try std.testing.expect(std.mem.indexOf(u8, o_nomove, ";width=40;height=216px;doNotMoveCursor=1:") != null);

    // Invalid OSC 1337 params rejected
    try std.testing.expectError(error.InvalidGraphics, tp.emitIterm2Png(std.testing.allocator, &png_stub, .{ .width_px = 0 }));
    try std.testing.expectError(error.InvalidGraphics, tp.emitIterm2Png(std.testing.allocator, &png_stub, .{ .cols = 0 }));
    try std.testing.expectError(error.InvalidGraphics, tp.emitIterm2Png(std.testing.allocator, &png_stub, .{ .height_px = 0 }));
    try std.testing.expectError(error.InvalidGraphics, tp.emitIterm2Png(std.testing.allocator, &png_stub, .{ .rows = 0 }));
}

test "S04.2 acceptance: stale text_area_px clearing, VT ESC recovery/splits, and sizing property matrix" {
    const tg = @import("graphics/terminal_geom.zig");
    const ts = @import("graphics/terminal_size.zig");

    // 1. Overriding viewport or cell_px must clear stale text_area_px.
    const win_leg = tg.fromWindowsMetrics(0, 0, 79, 23, 9, 18);
    try std.testing.expectEqual(@as(?u32, 720), win_leg.text_area_px.?.width);
    const ov_vp = try tg.resolve(win_leg, .{ .cols = 120, .rows = 36 }, null);
    try std.testing.expectEqual(tg.Provenance.explicit, ov_vp.viewport.?.source);
    try std.testing.expectEqual(tg.Provenance.measured, ov_vp.cell_px.?.source);
    try std.testing.expect(ov_vp.text_area_px == null);

    const lx_raw = tg.fromWinsize(120, 36, 1080, 648, false);
    const ov_cp = try tg.resolve(lx_raw, null, .{ .width = 10, .height = 20 });
    try std.testing.expectEqual(tg.Provenance.measured, ov_cp.viewport.?.source);
    try std.testing.expectEqual(tg.Provenance.explicit, ov_cp.cell_px.?.source);
    try std.testing.expect(ov_cp.text_area_px == null);
    try std.testing.expect(ov_cp.pixel_trusted);

    // 2. VtStreamDecoder recovery on stray ESC, aborted CSI, invalid DA1, reset, and every split boundary.
    var dec: tg.VtStreamDecoder = .{};
    dec.feed("\x1b\x1b[6;18;9t\x1b[\x1b[4;648;1080t\x1b[?1;$c\x1b[?9999999c\x1b[?62;22c");
    dec.finish();
    try std.testing.expectEqual(@as(?u32, 18), dec.state.cell_px_h);
    try std.testing.expectEqual(@as(?u32, 9), dec.state.cell_px_w);
    try std.testing.expectEqual(@as(?u32, 648), dec.state.text_area_px_h);
    try std.testing.expectEqual(@as(?u32, 1080), dec.state.text_area_px_w);
    try std.testing.expect(dec.state.saw_da1);
    try std.testing.expectEqual(@as(u32, 2), dec.state.malformed_count);
    try std.testing.expectEqualStrings("\x1b\x1b[", dec.unmatchedSlice());

    dec.reset();
    try std.testing.expectEqual(@as(?u32, null), dec.state.cell_px_h);
    try std.testing.expect(!dec.state.saw_da1);
    try std.testing.expectEqual(@as(usize, 0), dec.unmatchedSlice().len);

    const multi = "a\x1b[4;400;800t\x1b[6;20;10t\x1b[8;20;80t\x1b[?2048;1$y\x1b[?62;c!";
    for (0..multi.len + 1) |split| {
        dec.reset();
        dec.feed(multi[0..split]);
        dec.feed(multi[split..]);
        dec.finish();
        try std.testing.expectEqual(@as(?u32, 400), dec.state.text_area_px_h);
        try std.testing.expectEqual(@as(?u32, 800), dec.state.text_area_px_w);
        try std.testing.expectEqual(@as(?u32, 20), dec.state.cell_px_h);
        try std.testing.expectEqual(@as(?u32, 10), dec.state.cell_px_w);
        try std.testing.expectEqual(@as(?u32, 20), dec.state.text_area_rows);
        try std.testing.expectEqual(@as(?u32, 80), dec.state.text_area_cols);
        try std.testing.expectEqual(@as(?u32, 1), dec.state.mode_2048_status);
        try std.testing.expect(dec.state.saw_da1);
        try std.testing.expectEqual(@as(u32, 0), dec.state.malformed_count);
        try std.testing.expectEqualStrings("a!", dec.unmatchedSlice());
    }

    // 3. Broad deterministic sizing property matrix (invariants over extremes).
    const imgs = [_][2]u32{
        .{ 1, 1 },
        .{ 1, 16_384 },
        .{ 16_384, 1 },
        .{ 16_384, 16_384 },
        .{ 560, 459 },
        .{ 960, 378 },
        .{ 360, 540 },
        .{ 640, 360 },
        .{ 1200, 1200 },
    };
    const vps = [_][2]u32{
        .{ 1, 1 },
        .{ 2, 2 },
        .{ 5, 4 },
        .{ 80, 24 },
        .{ 120, 36 },
        .{ 1000, 500 },
    };
    const cells = [_][2]f64{
        .{ 2.0, 4.0 },
        .{ 7.5, 15.25 },
        .{ 9.0, 18.0 },
        .{ 128.0, 256.0 },
    };
    const margins = [_]u32{ 0, 1, 2, 500 };

    for (imgs) |im| {
        for (vps) |vp| {
            for (cells) |cl| {
                const g = try tg.resolve(.{}, .{ .cols = vp[0], .rows = vp[1] }, .{ .width = cl[0], .height = cl[1] });
                for (margins) |mg| {
                    for ([_]bool{ false, true }) |allow_up| {
                        const plan = try ts.computePlacement(im[0], im[1], g, .{
                            .margin_rows = mg,
                            .allow_upscale = allow_up,
                        });
                        try std.testing.expect(plan.box_cols >= 1 and plan.box_cols <= plan.avail_cols);
                        try std.testing.expect(plan.box_rows >= 1 and plan.box_rows <= plan.avail_rows);
                        try std.testing.expect(plan.avail_cols <= vp[0] and plan.avail_rows <= vp[1]);
                        try std.testing.expect(std.math.isFinite(plan.content_px_w));
                        try std.testing.expect(std.math.isFinite(plan.content_px_h));
                        try std.testing.expect(std.math.isFinite(plan.box_aspect_delta_pct));
                        const src_ar = @as(f64, @floatFromInt(im[0])) / @as(f64, @floatFromInt(im[1]));
                        const content_ar = plan.content_px_w / plan.content_px_h;
                        try std.testing.expectApproxEqRel(src_ar, content_ar, 1e-9);
                        if (!allow_up) {
                            try std.testing.expect(!plan.content_upscaled);
                            try std.testing.expect(plan.content_px_w <= @as(f64, @floatFromInt(im[0])) + 1e-9);
                            try std.testing.expect(plan.content_px_h <= @as(f64, @floatFromInt(im[1])) + 1e-9);
                        }
                    }
                }
            }
        }
    }
}

test "S04.3 and S04.4 cursor reserve-before-place, placement delete, delete-all, and caller-owned IDs" {
    const tp = @import("graphics/terminal_proto.zig");
    const png_stub = [_]u8{ 0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a, 0x01, 0x02 };

    // S04.3: Kitty reserve-before-place wraps C=1 frame with exact rows reservation and return.
    const k_res = try tp.emitKittyReservedPng(std.testing.allocator, &png_stub, .{
        .image_id = 7,
        .placement_id = 3,
        .cols = 40,
        .rows = 4,
        .quiet = 1,
    });
    defer std.testing.allocator.free(k_res);
    try std.testing.expect(std.mem.startsWith(u8, k_res, "\r\n\r\n\r\n\r\n\x1b[4A\x1b_Ga=T,f=100,i=7,p=3,q=1,c=40,r=4,C=1,m=0;"));
    try std.testing.expect(std.mem.endsWith(u8, k_res, "\x1b\\\x1b[4B\r"));
    try std.testing.expectError(error.InvalidGraphics, tp.emitKittyReservedPng(std.testing.allocator, &png_stub, .{ .image_id = 1 }));
    try std.testing.expectError(error.InvalidGraphics, tp.emitKittyReservedPng(std.testing.allocator, &png_stub, .{ .image_id = 1, .rows = 501 }));

    // S04.3: Explicit WezTerm-only OSC 1337 reserve-before-place sets doNotMoveCursor=1.
    const i_res = try tp.emitIterm2ReservedPng(std.testing.allocator, &png_stub, .{
        .cols = 40,
        .rows = 3,
        .preserve_aspect = true,
    });
    defer std.testing.allocator.free(i_res);
    try std.testing.expect(std.mem.startsWith(u8, i_res, "\r\n\r\n\r\n\x1b[3A\x1b]1337;File=inline=1;size=10;preserveAspectRatio=1;width=40;height=3;doNotMoveCursor=1:"));
    try std.testing.expect(std.mem.endsWith(u8, i_res, "\x07\x1b[3B\r"));
    try std.testing.expectError(error.InvalidGraphics, tp.emitIterm2ReservedPng(std.testing.allocator, &png_stub, .{}));

    // B.1 S04: Explicit experimental ConPTY OSC 1337 reserve-before-place stays distinct from WezTerm mode.
    const c_res = try tp.emitIterm2ConptyReservedPng(std.testing.allocator, &png_stub, .{
        .cols = 63,
        .rows = 26,
        .preserve_aspect = true,
    });
    defer std.testing.allocator.free(c_res);
    const prefix26 = "\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\x1b[26A\x1b]1337;File=inline=1;size=10;preserveAspectRatio=1;width=63;height=26;doNotMoveCursor=1:";
    try std.testing.expect(std.mem.startsWith(u8, c_res, prefix26));
    try std.testing.expect(std.mem.endsWith(u8, c_res, "\x07\x1b[26B\r"));
    try std.testing.expectError(error.InvalidGraphics, tp.emitIterm2ConptyReservedPng(std.testing.allocator, &png_stub, .{}));
    try std.testing.expectError(error.InvalidGraphics, tp.emitIterm2ConptyReservedPng(std.testing.allocator, &png_stub, .{ .rows = 501 }));

    // S04.4: Kitty placement-level delete (d=i keeps image, d=I frees unreferenced) & delete-all (d=a / d=A).
    const dp_keep = try tp.emitKittyDeletePlacement(std.testing.allocator, 42, 7, false, 2);
    defer std.testing.allocator.free(dp_keep);
    try std.testing.expectEqualStrings("\x1b_Ga=d,d=i,i=42,p=7,q=2\x1b\\", dp_keep);

    const dp_free = try tp.emitKittyDeletePlacement(std.testing.allocator, 42, 7, true, 1);
    defer std.testing.allocator.free(dp_free);
    try std.testing.expectEqualStrings("\x1b_Ga=d,d=I,i=42,p=7,q=1\x1b\\", dp_free);

    const di_free = try tp.emitKittyDeletePlacement(std.testing.allocator, 42, null, true, 2);
    defer std.testing.allocator.free(di_free);
    try std.testing.expectEqualStrings("\x1b_Ga=d,d=I,i=42,q=2\x1b\\", di_free);

    const da_keep = try tp.emitKittyDeleteAll(std.testing.allocator, false, 2);
    defer std.testing.allocator.free(da_keep);
    try std.testing.expectEqualStrings("\x1b_Ga=d,d=a,q=2\x1b\\", da_keep);

    const da_free = try tp.emitKittyDeleteAll(std.testing.allocator, true, 0);
    defer std.testing.allocator.free(da_free);
    try std.testing.expectEqualStrings("\x1b_Ga=d,d=A,q=0\x1b\\", da_free);

    try std.testing.expectError(error.InvalidGraphics, tp.emitKittyDeletePlacement(std.testing.allocator, 0, 1, false, 2));
    try std.testing.expectError(error.InvalidGraphics, tp.emitKittyDeletePlacement(std.testing.allocator, 1, 0, false, 2));
    try std.testing.expectError(error.InvalidGraphics, tp.emitKittyDeleteAll(std.testing.allocator, false, 3));
}

test "C01: scales inversion, semantic_meta schema, binding, duplicate keys, matrix/scatter/telemetry hit-test, and malformed corpus" {
    const scales = @import("graphics/scales.zig");
    const sm = @import("graphics/semantic_meta.zig");

    // 1. Scale inversion across linear, log10, symlog, reversed ranges, and categorical BandScale.
    const lin = scales.ContinuousScale{ .kind = .linear, .domain_min = -10.0, .domain_max = 30.0, .range_min = 50.0, .range_max = 250.0 };
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), lin.unmap(100.0).?, 1e-12);
    try std.testing.expect(lin.unmap(49.9) == null);
    try std.testing.expect(lin.unmap(250.1) == null);

    const rev = scales.ContinuousScale{ .kind = .linear, .domain_min = 0.0, .domain_max = 100.0, .range_min = 300.0, .range_max = 100.0 };
    try std.testing.expectApproxEqAbs(@as(f64, 25.0), rev.unmap(250.0).?, 1e-12);

    const log_sc = scales.ContinuousScale{ .kind = .log10, .domain_min = 1.0, .domain_max = 1000.0, .range_min = 0.0, .range_max = 300.0 };
    try std.testing.expectApproxEqAbs(@as(f64, 10.0), log_sc.unmap(100.0).?, 1e-10);
    try std.testing.expectApproxEqAbs(@as(f64, 100.0), log_sc.unmap(200.0).?, 1e-9);

    const sym = scales.ContinuousScale{ .kind = .symlog, .domain_min = -1000.0, .domain_max = 1000.0, .range_min = 0.0, .range_max = 200.0, .linthresh = 1.0 };
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), sym.unmap(100.0).?, 1e-10);
    const sv = sym.map(-12.5).?;
    try std.testing.expectApproxEqAbs(@as(f64, -12.5), sym.unmap(sv).?, 1e-9);

    const band = scales.BandScale{ .count = 4, .range_min = 10.0, .range_max = 90.0 };
    try std.testing.expectEqual(@as(?usize, 0), band.indexAt(10.0));
    try std.testing.expectEqual(@as(?usize, 2), band.indexAt(55.0));
    try std.testing.expectEqual(@as(?usize, null), band.indexAt(90.0));

    // 2. Semantic metadata encode -> strict parseAndValidate -> binding -> hit-test (matrix, scatter, telemetry).
    const dummy_art = "fano-c01-dummy-png-bytes";
    const sha = sm.sha256Hex(dummy_art);
    const psha = sm.sha256Hex("c01-params");
    const mat_vals = [_]f64{ 1.5, -2.25, 3.0, 4.75, -5.5, 6.125 };
    const sx = [_]?f64{ 1.0, 2.0, null };
    const sy = [_]?f64{ 10.0, 100.0, 50.0 };
    const tsteps = [_]i64{ 0, 10, 20 };
    const tvals = [_]?f64{ 1.0, null, 0.25 };
    const regions = [_]sm.Region{
        .{
            .id = "rect_mat",
            .kind = .matrix,
            .rect_pt = .{ .x = 10, .y = 10, .w = 300, .h = 200 },
            .clip_pt = .{ .x = 10, .y = 10, .w = 300, .h = 200 },
            .x_axis = .{ .label = "col", .scale = .matrix_index, .reversed = false, .domain_min = 0, .domain_max = 3 },
            .y_axis = .{ .label = "row", .scale = .matrix_index, .reversed = false, .domain_min = 0, .domain_max = 2 },
            .value_kind = .exact_source,
            .matrix = .{ .rows = 2, .cols = 3, .values = &mat_vals },
        },
        .{
            .id = "scat",
            .kind = .scatter,
            .rect_pt = .{ .x = 320, .y = 10, .w = 200, .h = 200 },
            .clip_pt = .{ .x = 320, .y = 10, .w = 200, .h = 200 },
            .x_axis = .{ .label = "x", .scale = .linear, .reversed = false, .domain_min = 0, .domain_max = 4 },
            .y_axis = .{ .label = "y", .scale = .log10, .reversed = false, .domain_min = 1, .domain_max = 1000 },
            .value_kind = .exact_source,
            .scatter = .{ .obs_id_mode = .implicit_row, .count = 3, .x = &sx, .y = &sy, .missing_count = 1 },
        },
        .{
            .id = "telem",
            .kind = .telemetry,
            .rect_pt = .{ .x = 10, .y = 220, .w = 200, .h = 100 },
            .clip_pt = .{ .x = 10, .y = 220, .w = 200, .h = 100 },
            .x_axis = .{ .label = "step", .scale = .linear, .reversed = false, .domain_min = 0, .domain_max = 20 },
            .y_axis = .{ .label = "loss", .scale = .linear, .reversed = false, .domain_min = 0, .domain_max = 2 },
            .value_kind = .exact_source,
            .telemetry = .{ .count = 3, .aggregated = false, .steps = &tsteps, .values = &tvals, .missing_count = 1 },
        },
    };
    const encoded = try sm.encode(std.testing.allocator, .{
        .artifact_sha256 = sha,
        .artifact_bytes = dummy_art.len,
        .artifact_media_type = "image/png",
        .canvas = .{ .width_pt = 600, .height_pt = 400, .raster_w = 1200, .raster_h = 800, .point_to_pixel = 2.0 },
        .analysis_params_sha256 = psha,
        .regions = &regions,
    });
    defer std.testing.allocator.free(encoded);

    var parsed = try sm.parseAndValidate(std.testing.allocator, encoded, sha, dummy_art.len, "image/png");
    defer parsed.deinit();

    // Matrix hit: row=1, col=2 -> value 6.125
    const mh = sm.hitTestScenePt(parsed.value, 260.0, 160.0);
    try std.testing.expect(mh.hit and mh.row.? == 1 and mh.col.? == 2 and mh.value.? == 6.125);
    // Out of bounds
    try std.testing.expect(!sm.hitTestScenePt(parsed.value, 5.0, 5.0).hit);
    // Scatter exact obs_id=1 at (x=2.0, y=100.0 -> u=0.5, v_axis=2/3 -> pt_y=10+200/3)
    const sh = sm.hitTestScenePt(parsed.value, 420.0, 10.0 + 200.0 / 3.0);
    try std.testing.expect(sh.hit and sh.obs_id.? == 1 and sh.value_kind == .exact_source);
    // Telemetry missing gap at step=10
    const th = sm.hitTestScenePt(parsed.value, 110.0, 270.0);
    try std.testing.expect(th.hit and th.step.? == 10 and th.value_kind == .missing and th.value == null);

    // 3. Binding mismatch & malformed inputs rejected fail-closed
    var bad_sha = sha;
    bad_sha[0] = if (bad_sha[0] == 'a') 'b' else 'a';
    try std.testing.expectError(error.ArtifactHashMismatch, sm.parseAndValidate(std.testing.allocator, encoded, bad_sha, dummy_art.len, "image/png"));
    try std.testing.expectError(error.ArtifactLengthMismatch, sm.parseAndValidate(std.testing.allocator, encoded, sha, dummy_art.len + 1, "image/png"));
    try std.testing.expectError(error.ArtifactMediaTypeMismatch, sm.parseAndValidate(std.testing.allocator, encoded, sha, dummy_art.len, "image/svg+xml"));
    try std.testing.expectError(error.JsonDepthExceeded, sm.precheckJson("[[[[[[[[[[[[[[[[[1]]]]]]]]]]]]]]]]]"));
    try std.testing.expectError(error.MalformedJson, sm.precheckJson("{unbalanced"));
    try std.testing.expectError(error.InvalidUtf8, sm.precheckJson(&[_]u8{ '{', 0xFF, '}' }));
    const dup_json = "{\"schema_version\":\"fano-semantic-scene-1\",\"schema_version\":\"fano-semantic-scene-1\"}";
    try std.testing.expectError(error.DuplicateKey, sm.parseAndValidate(std.testing.allocator, dup_json, null, null, null));
}

test "dense matrix cell size at 85 mm is too narrow for annotations with padding" {
    // Geometry regression: verify cell size at 85mm width is too narrow for annotations.
    const w: f64 = 85.0 * 72.0 / 25.4;
    const margin: f64 = 18;
    const lbl_w: f64 = 26.0;
    const min_cell_padding: f64 = 4.0;
    const max_side: f64 = w - 2 * margin - lbl_w - 4;
    const cell_sz: f64 = max_side / 12.0;
    try std.testing.expect(cell_sz < 16.0);
    try std.testing.expect(cell_sz - min_cell_padding < 12.0);
}

test {
    _ = @import("matrix_tests.zig");
}
