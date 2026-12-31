//! Standard JSON serializer with explicit binary64 scientific tokens, as in L01.
const std = @import("std");
pub fn Scientific(comptime T: type) type {
    return struct {
        value: T,
        pub fn jsonStringify(self: @This(), s: *std.json.Stringify) std.json.Stringify.Error!void {
            try write(s, self.value);
        }
    };
}
fn write(s: *std.json.Stringify, v: anytype) std.json.Stringify.Error!void {
    const T = @TypeOf(v);
    switch (@typeInfo(T)) {
        .float => {
            if (!std.math.isFinite(v)) return error.WriteFailed;
            var buf: [64]u8 = undefined;
            const text = if (v == 0 and std.math.signbit(v)) "-0.0" else std.fmt.float.render(&buf, v, .{}) catch return error.WriteFailed;
            try s.write(std.json.Value{ .number_string = text });
        },
        .optional => if (v) |x| try write(s, x) else try s.write(null),
        .array => {
            try s.beginArray();
            for (v) |x| try write(s, x);
            try s.endArray();
        },
        .pointer => |p| {
            if (p.size != .slice or p.child == u8) {
                try s.write(v);
            } else {
                try s.beginArray();
                for (v) |x| try write(s, x);
                try s.endArray();
            }
        },
        .@"struct" => {
            try s.beginObject();
            inline for (@typeInfo(T).@"struct".field_names) |name| {
                try s.objectField(name);
                try write(s, @field(v, name));
            }
            try s.endObject();
        },
        else => try s.write(v),
    }
}
pub fn encode(a: std.mem.Allocator, value: anytype, maximum: usize) ![]u8 {
    const Wrapped = Scientific(@TypeOf(value));
    var count: std.Io.Writer.Discarding = .init(&.{});
    try std.json.Stringify.value(Wrapped{ .value = value }, .{ .escape_unicode = true }, &count.writer);
    if (count.count >= maximum) return error.LimitOutputBytes;
    const bytes = try a.alloc(u8, @intCast(count.count + 1));
    errdefer a.free(bytes);
    var w = std.Io.Writer.fixed(bytes);
    try std.json.Stringify.value(Wrapped{ .value = value }, .{ .escape_unicode = true }, &w);
    try w.writeByte('\n');
    return bytes;
}
