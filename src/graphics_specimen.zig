//! Development probe, not a parallel scientific command interface.
const std = @import("std");
const s = @import("graphics/scene.zig");
const fsmod = @import("graphics/fonts.zig");
const ex = @import("graphics/export.zig");
const numeric = @import("numeric_format.zig");
pub fn main(init: std.process.Init) !void {
    const a = init.gpa;
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, a);
    defer args.deinit();
    _ = args.skip();
    const dest = args.next() orelse return error.Usage;
    const dir = try std.process.executableDirPathAlloc(init.io, a);
    defer a.free(dir);
    const fd = try std.fs.path.join(a, &.{ dir, "fonts" });
    defer a.free(fd);
    var fonts = try fsmod.Fonts.init(a, init.io, fd);
    defer fonts.deinit();
    var b = try s.Builder.init(a, 480, 360, .{}, .{});
    defer b.deinit();
    const ink: s.Rgba = .{ .r = 0.12, .g = 0.12, .b = 0.12, .a = 1 };
    _ = try fonts.drawText(&b, "specimen title", "Native typography / scene probe", 0, 17, .{ .x = 18, .y = 28 }, ink);
    for (0..3) |font| {
        _ = try fonts.drawText(&b, "role specimen", if (font == 2) "A x = y  -1.25 x 10^2" else "A x = y   σ₁  λ₂  −1.25 × 10²", font, 12, .{ .x = 18, .y = 55 + @as(f64, @floatFromInt(font)) * 23 }, ink);
    }
    var row: f64 = 128;
    for ([_]f64{ 0, -0.0, 1e-310, 1e-308, 1e308, 1.000001, 1.000002 }) |v| {
        const t = try numeric.scalar(a, v);
        defer a.free(t);
        _ = try fonts.drawText(&b, "round-trip scalar", t, 2, 9, .{ .x = 18, .y = row }, ink);
        row += 15;
    }
    try b.poly("red half-alpha fill", &.{ .{ .x = 230, .y = 50 }, .{ .x = 330, .y = 50 }, .{ .x = 330, .y = 150 }, .{ .x = 230, .y = 150 } }, true, .{ .fill = .{ .r = 1, .a = 0.5 } }, null);
    try b.poly("blue half-alpha fill with independent green stroke", &.{ .{ .x = 280, .y = 100 }, .{ .x = 380, .y = 100 }, .{ .x = 380, .y = 200 }, .{ .x = 280, .y = 200 } }, true, .{ .fill = .{ .b = 1, .a = 0.5 }, .stroke = .{ .g = 0.5, .a = 0.8 }, .width = 2 }, null);
    for (0..4) |i| {
        const y = 260 + @as(f64, @floatFromInt(i)) * 18;
        try b.line("physical dash", .{ .x = 18, .y = y }, .{ .x = 190, .y = y }, .{ .stroke = ink, .width = 0.25 + @as(f64, @floatFromInt(i)) * 0.25, .dash = &.{ 3, 2 } }, null);
    }
    _ = try b.path("clipped cubic", &.{ .{ .op = 0, .x = 220, .y = 220 }, .{ .op = 3, .x = 250, .y = 400 }, .{ .op = 3, .x = 380, .y = 150 }, .{ .op = 1, .x = 460, .y = 340 } }, .{ .stroke = ink, .width = 0.5 }, .{ .x = 240, .y = 240, .w = 200, .h = 90 });
    _ = try b.path("quadratic with independent fill", &.{ .{ .op = 0, .x = 250, .y = 300 }, .{ .op = 2, .x = 320, .y = 200 }, .{ .op = 1, .x = 400, .y = 300 }, .{ .op = 4, .x = 0, .y = 0 } }, .{ .stroke = ink, .fill = .{ .r = 0.2, .g = 0.6, .b = 0.4, .a = 0.3 }, .width = 0.6 }, null);
    for ([_][]const u8{ "svg", "png" }) |ext| {
        const path = try std.fmt.allocPrint(a, "{s}.{s}", .{ dest, ext });
        defer a.free(path);
        const bytes = if (std.mem.eql(u8, ext, "svg")) try ex.svg(a, b.value(2), "Native probe <&\"'>", 16 * 1024 * 1024) else try ex.png(a, b.value(2), 960, 16 * 1024 * 1024);
        defer a.free(bytes);
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = bytes, .flags = .{ .exclusive = true } });
    }
}
