//! External Zig package consumer integration example (S06A).
//! Imports ONLY `@import("fano_sci")` via `build.zig.zon` path dependency.
//! Zero private C ABI imports, zero executable entry-point imports, zero leaks under GPA.
const std = @import("std");
const fano_sci = @import("fano_sci");

pub fn main(init: std.process.Init) !void {
    const a = init.gpa;
    const io = init.io;

    // Predictable font discovery: adjacent fonts/ or FANO_SCI_FONT_DIR (never CWD or system fallback).
    const font_dir = try fano_sci.discoverFontDir(a, io, null, init.environ_map);
    defer a.free(font_dir);
    try fano_sci.validateFontDir(a, io, font_dir);

    var fs = try fano_sci.fonts.Fonts.init(a, io, font_dir);
    defer fs.deinit();

    // 1. Dataset CSV inspection + correlation matrix.
    const csv_data = "x,y\n1.0,2.0\n2.0,4.0\n3.0,6.0\n4.0,\n";
    var table = try fano_sci.csv.readTableFromBytes(a, csv_data, .{});
    defer table.deinit();
    var analysis = try fano_sci.stats_science.analyze(a, table, null);
    defer analysis.deinit();
    if (analysis.table_rows != 4 or analysis.numeric.len != 2) return error.BadCsvSummary;
    const r01 = analysis.corr_pearson[1] orelse return error.MissingCorrelation;
    if (@abs(r01 - 1.0) > 1e-12) return error.BadCorrelation;

    // 2. Matrix computation (Eigen-backed SVD + LU + eigen).
    const mat_json = "[[2,0],[0,3]]";
    var mat_src = try fano_sci.matrix_input.parse(a, mat_json, false, .{});
    defer mat_src.deinit();
    try fano_sci.matrix_backend.check(fano_sci.matrix_backend.fano_backend_init());
    var inv = try fano_sci.matrix_science.investigate(a, mat_src, .{ .eigen = true, .symmetric = true }, io);
    defer inv.deinit();
    if (inv.value.results.numerical_rank != 2) return error.BadMatrixRank;
    const det = inv.value.results.determinant orelse return error.MissingDet;
    if (@abs(det.value.? - 6.0) > 1e-12) return error.BadDeterminant;

    // 3. Scene generation + PNG/SVG/PDF export.
    const model = try fano_sci.figure.make(inv.value);
    var resolved = try fano_sci.layout.resolve(a, &fs, model, inv.value, .{ .composition = .narrow, .pixels = 560 });
    defer resolved.deinit();
    const mat_scene = resolved.builder.value(560.0 / resolved.builder.width);
    const png_bytes = try fano_sci.exportPng(a, mat_scene, 560, 16 * 1024 * 1024);
    defer a.free(png_bytes);
    const svg_bytes = try fano_sci.exportSvg(a, mat_scene, &fs, "external-consumer", 16 * 1024 * 1024, .hybrid);
    defer a.free(svg_bytes);
    const pdf_mat = try fano_sci.exportPdf(a, mat_scene, &fs, .{ .title = "external-consumer", .subject = "S06A matrix" }, 16 * 1024 * 1024);
    defer a.free(pdf_mat);
    if (!std.mem.startsWith(u8, png_bytes, "\x89PNG\r\n\x1a\n")) return error.BadPng;
    if (std.mem.indexOf(u8, svg_bytes, "<svg") == null) return error.BadSvg;
    if (!std.mem.startsWith(u8, pdf_mat, "%PDF-1.7")) return error.BadPdf;

    // 4. Session + Kitty inline protocol generation.
    var sess = fano_sci.Session.init(a, &fs);
    defer sess.deinit();
    const sample_img =
        "{\"name\":\"consumer-demo\",\"width\":6,\"height\":6,\"pixel_size_x\":1.0,\"pixel_size_y\":1.0,\"unit\":\"um\"," ++
        "\"values\":[[10,20,30,40,50,60],[15,25,35,45,55,65],[20,30,100,90,40,30],[10,20,95,85,35,25],[5,15,25,35,45,55],[0,10,20,30,40,50]]," ++
        "\"mask\":[[0,0,0,0,0,0],[0,0,0,0,0,0],[0,0,1,1,0,0],[0,0,1,1,0,0],[0,0,0,0,0,0],[0,0,0,0,0,0]]," ++
        "\"transect\":{\"x0\":0,\"y0\":2,\"x1\":5,\"y1\":2}}";

    try sess.loadImageJson(sample_img, "segmentation");
    sess.resize(60, 24, 9, 18, .transparent);

    const apc = try sess.renderKittyApc(io, .{ .image_id = 42, .cols = 60 });
    defer a.free(apc);
    if (apc.len == 0 or !std.mem.startsWith(u8, apc, "\x1b_Ga=T,f=100,i=42")) return error.BadKittyFrame;

    const pdf_bytes = try sess.renderPdf("fano-consumer-smoke", 4 * 1024 * 1024);
    defer a.free(pdf_bytes);
    if (!std.mem.startsWith(u8, pdf_bytes, "%PDF-1.7")) return error.BadPdf;

    var buf: [384]u8 = undefined;
    const out = try std.fmt.bufPrint(&buf, "{{\"status\":\"external_consumer_ok\",\"csv_pearson_r\":{d:.6},\"matrix_det\":{d:.6},\"png_bytes\":{d},\"svg_bytes\":{d},\"matrix_pdf_bytes\":{d},\"kitty_bytes\":{d},\"pdf_bytes\":{d}}}\n", .{
        r01, det.value.?, png_bytes.len, svg_bytes.len, pdf_mat.len, apc.len, pdf_bytes.len,
    });
    try std.Io.File.stdout().writeStreamingAll(io, out);
}
