//! Standalone downstream Zig consumer proof (`fano-consumer-smoke`).
//! Imports ONLY the public `fano_sci` module — zero C++ headers, zero leaks under GPA.
const std = @import("std");
const fano_sci = @import("fano_sci");

pub fn main(init: std.process.Init) !void {
    const a = init.gpa;
    const io = init.io;
    const exedir = try std.process.executableDirPathAlloc(io, a);
    defer a.free(exedir);
    const font_dir = try std.fs.path.join(a, &.{ exedir, "fonts" });
    defer a.free(font_dir);

    var fs = try fano_sci.fonts.Fonts.init(a, io, font_dir);
    defer fs.deinit();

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

    const hit = sess.inspect(100, 120);
    _ = hit;

    const pdf_bytes = try sess.renderPdf("fano-consumer-smoke", 4 * 1024 * 1024);
    defer a.free(pdf_bytes);
    if (!std.mem.startsWith(u8, pdf_bytes, "%PDF-1.7")) return error.BadPdf;

    try std.Io.File.stdout().writeStreamingAll(io, "{\"status\":\"consumer_smoke_ok\",\"kitty_bytes\":");
    var buf: [32]u8 = undefined;
    const ns = try std.fmt.bufPrint(&buf, "{d}", .{apc.len});
    try std.Io.File.stdout().writeStreamingAll(io, ns);
    try std.Io.File.stdout().writeStreamingAll(io, ",\"pdf_bytes\":");
    const ps = try std.fmt.bufPrint(&buf, "{d}", .{pdf_bytes.len});
    try std.Io.File.stdout().writeStreamingAll(io, ps);
    try std.Io.File.stdout().writeStreamingAll(io, "}\n");
}
