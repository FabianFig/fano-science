const std = @import("std");
const matrix = @import("matrix_input.zig");
const science = @import("matrix_science.zig");
const codec = @import("matrix_json.zig");
const render = @import("matrix_render.zig");
const backend = @import("matrix_backend.zig");
test {
    _ = @import("tests.zig");
}
test "matrix tokens dimensions and checked flat indexing" {
    var s = try matrix.parse(std.testing.allocator, "[[-0,1e-310],[2,3]]", false, .{});
    defer s.deinit();
    try std.testing.expectEqual(@as(usize, 2), s.rows);
    try std.testing.expectEqualStrings("1e-310", s.tokens[try s.index(0, 1)]);
    try std.testing.expect(std.math.signbit(s.values[0]));
    try std.testing.expectError(error.ElementOutOfRange, s.index(2, 0));
    try std.testing.expectError(error.InvalidMatrix, matrix.parse(std.testing.allocator, "[[true]]", false, .{}));
    try std.testing.expectError(error.InvalidMatrix, matrix.parse(std.testing.allocator, "[[[1]]]", false, .{}));
    try std.testing.expectError(error.InvalidMatrix, matrix.parse(std.testing.allocator, "[[1],[2,3]]", false, .{}));
}
fn allocationWorkflow(a: std.mem.Allocator) !void {
    var s = try matrix.parse(a, "[[2,1],[1,2]]", false, .{});
    defer s.deinit();
    var r = try science.investigate(a, s, .{ .eigen = true, .symmetric = true }, null);
    defer r.deinit();
    const j = try codec.encode(a, r.value, 1024 * 1024);
    defer a.free(j);
    const t = try render.render(a, r.value, .{ .width = 60 }, 1024 * 1024);
    defer a.free(t);
}
test "matrix Zig-side exhaustive allocation failures and backend status" {
    try backend.check(backend.fano_backend_init());
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationWorkflow, .{});
    try std.testing.expectError(error.OutOfMemory, backend.check(1));
    try std.testing.expectError(error.NumericalFailure, backend.check(2));
}
test "matrix parser owns source and rendering leaves science unchanged" {
    const a = std.testing.allocator;
    const bytes = try a.dupe(u8, "[[2,1],[1,2]]");
    var s = try matrix.parse(a, bytes, false, .{});
    a.free(bytes);
    defer s.deinit();
    var r = try science.investigate(a, s, .{ .eigen = true }, null);
    defer r.deinit();
    const before = try codec.encode(a, r.value, 1024 * 1024);
    defer a.free(before);
    for ([_]usize{ 60, 80, 120, 200 }) |width| {
        const t = try render.render(a, r.value, .{ .width = width, .unicode = true }, 1024 * 1024);
        a.free(t);
    }
    const after = try codec.encode(a, r.value, 1024 * 1024);
    defer a.free(after);
    try std.testing.expectEqualSlices(u8, before, after);
    try std.testing.expectEqualStrings("<", render.structure(-1e-310, 1e308, false));
    try std.testing.expectEqualStrings(">", render.structure(1e-310, 1e308, false));
    try std.testing.expectEqualStrings(".", render.structure(-0.0, 1e308, false));
    try std.testing.expectError(error.LimitOutputBytes, codec.encode(a, r.value, 10));
}
