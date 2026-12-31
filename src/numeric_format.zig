//! Presentation only: bounded numeric cells with interpretation attached.
const std = @import("std");
pub const Kind = enum { exact, fixed, scientific, scaled, offset, reduced };
pub const Group = struct {
    arena: std.heap.ArenaAllocator,
    strings: []const []const u8,
    kind: Kind,
    note: ?[]const u8 = null,
    scale: ?f64 = null,
    offset: ?f64 = null,
    pub fn deinit(self: *Group) void {
        self.arena.deinit();
        self.* = undefined;
    }
};
pub fn scalar(a: std.mem.Allocator, v: f64) ![]const u8 {
    if (!std.math.isFinite(v)) return error.InvalidDisplayNumber;
    var dec: [400]u8 = undefined;
    var sci: [64]u8 = undefined;
    const d = try std.fmt.float.render(&dec, v, .{ .mode = .decimal });
    const s = try std.fmt.float.render(&sci, v, .{});
    return a.dupe(u8, if (d.len <= s.len) d else s);
}
fn same(a: f64, b: f64) bool {
    return a == b and std.math.signbit(a) == std.math.signbit(b);
}
fn valid(values: []const ?f64, strings: []const []const u8, width: usize, gap: ?f128, scale: f64, offset: f64) bool {
    for (values, strings, 0..) |value, text, i| {
        if (text.len > width) return false;
        if (value) |v| {
            const shown = std.fmt.parseFloat(f64, text) catch return false;
            const back = @as(f128, shown) * @as(f128, scale) + @as(f128, offset);
            if (v != 0 and (back == 0 or (back < 0) != (v < 0))) return false;
            if (v == 0 and offset == 0 and std.math.signbit(shown) != std.math.signbit(v)) return false;
            if (gap) |g| {
                if (@abs(back - @as(f128, v)) > g / 4) return false;
            }
            for (values[0..i], strings[0..i]) |prev, prev_text| {
                if (prev) |p| {
                    if (!same(v, p) and std.mem.eql(u8, text, prev_text)) return false;
                }
            }
        }
    }
    return true;
}
fn trial(a: std.mem.Allocator, values: []const ?f64, mode: std.fmt.float.Mode, precision: ?usize, scale: f64, offset: f64) ![]const []const u8 {
    const strings = try a.alloc([]const u8, values.len);
    for (values, strings) |value, *text| {
        if (value) |v| {
            var buf: [400]u8 = undefined;
            const transformed = if (offset != 0) v - offset else v / scale;
            if (!std.math.isFinite(transformed)) {
                text.* = "?";
                continue;
            }
            const s = std.fmt.float.render(&buf, transformed, .{ .mode = mode, .precision = precision }) catch {
                text.* = "?";
                continue;
            };
            text.* = try a.dupe(u8, s);
        } else text.* = "NA";
    }
    return strings;
}
pub fn format(backing: std.mem.Allocator, values: []const ?f64, requested_width: usize) !Group {
    const width = std.math.clamp(requested_width, 1, 240);
    var arena = std.heap.ArenaAllocator.init(backing);
    errdefer arena.deinit();
    const a = arena.allocator();
    var gap: ?f128 = null;
    var max_abs: f64 = 0;
    var base: f64 = 0;
    var first = true;
    var all_same = true;
    for (values, 0..) |value, i| {
        if (value) |v| {
            if (!std.math.isFinite(v)) return error.InvalidDisplayNumber;
            if (first) {
                base = v;
                first = false;
            } else if (!same(base, v)) {
                all_same = false;
            }
            max_abs = @max(max_abs, @abs(v));
            for (values[0..i]) |prev| if (prev) |p| {
                const delta = @abs(@as(f128, v) - @as(f128, p));
                if (delta > 0 and (gap == null or delta < gap.?)) gap = delta;
            };
        }
    }
    const exact = try a.alloc([]const u8, values.len);
    for (values, exact) |v, *s| s.* = if (v) |number| try scalar(a, number) else "NA";
    if (all_same and valid(values, exact, width, gap, 1, 0)) return .{ .arena = arena, .strings = exact, .kind = .exact };
    if (all_same) {
        for (0..17) |attempt| {
            const strings = try trial(a, values, .scientific, 16 - attempt, 1, 0);
            if (valid(values, strings, width, gap, 1, 0)) return .{ .arena = arena, .strings = strings, .kind = .reduced, .note = "scalar rounded to fit; exact value in JSON/--row" };
        }
    }
    for (0..18) |precision| {
        const strings = try trial(a, values, .decimal, precision, 1, 0);
        if (valid(values, strings, width, gap, 1, 0)) return .{ .arena = arena, .strings = strings, .kind = .fixed };
    }
    for (0..17) |precision| {
        const strings = try trial(a, values, .scientific, precision, 1, 0);
        if (valid(values, strings, width, gap, 1, 0)) return .{ .arena = arena, .strings = strings, .kind = .scientific };
    }
    if (max_abs > 0) {
        var buf: [64]u8 = undefined;
        const s = try std.fmt.float.render(&buf, max_abs, .{});
        if (std.mem.indexOfScalar(u8, s, 'e')) |pos| {
            const exponent = std.fmt.parseInt(i32, s[pos + 1 ..], 10) catch 0;
            // Avoid subnormal powers and overflow; scientific notation handles them.
            if (exponent >= -307 and exponent <= 308) {
                const scale = std.math.pow(f64, 10, @as(f64, @floatFromInt(exponent)));
                for (0..18) |precision| {
                    const strings = try trial(a, values, .decimal, precision, scale, 0);
                    if (valid(values, strings, width, gap, scale, 0)) {
                        const note = try std.fmt.allocPrint(a, "common scale 1e{d}: value = shown * scale", .{exponent});
                        return .{ .arena = arena, .strings = strings, .kind = .scaled, .note = note, .scale = scale };
                    }
                }
            }
        }
    }
    if (base != 0) {
        for (0..18) |precision| {
            const strings = try trial(a, values, .decimal, precision, 1, base);
            if (valid(values, strings, width, gap, 1, base)) {
                const base_text = try scalar(a, base);
                const note = try std.fmt.allocPrint(a, "offset {s}: value = offset + shown", .{base_text});
                return .{ .arena = arena, .strings = strings, .kind = .offset, .note = note, .offset = base };
            }
        }
    }
    // Reduced resolution is explicit. A '?' replaces an unrepresentable cell;
    // never substitute zero for a nonzero magnitude or erase a negative sign.
    const reduced = try a.alloc([]const u8, values.len);
    for (values, reduced) |v, *text| {
        text.* = if (v == null and width >= 2) "NA" else "?";
        if (v) |value| {
            for (0..17) |attempt| {
                var buf: [64]u8 = undefined;
                const s = try std.fmt.float.render(&buf, value, .{ .precision = 16 - attempt });
                const back = std.fmt.parseFloat(f64, s) catch continue;
                if (s.len <= width and std.math.isFinite(back) and (value == 0 or back != 0) and std.math.signbit(back) == std.math.signbit(value)) {
                    text.* = try a.dupe(u8, s);
                    break;
                }
            }
        }
    }
    return .{ .arena = arena, .strings = reduced, .kind = .reduced, .note = "REDUCED display resolution; ? = cannot fit; distinct values may share cells; exact values in JSON/--row" };
}
