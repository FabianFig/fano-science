const std = @import("std");
const csv = @import("csv.zig");
pub const Column = struct {
    name: []const u8,
    dtype: ?[]const u8 = null,
    unit: []const u8 = "unknown",
    missing: []const []const u8 = &.{""},
};
pub const Schema = struct {
    arena: ?std.heap.ArenaAllocator = null,
    columns: []const Column = &.{},
    pub fn deinit(self: *Schema) void {
        if (self.arena) |*arena| arena.deinit();
        self.* = .{};
    }
    pub fn find(self: Schema, name: []const u8) Column {
        for (self.columns) |c| if (std.mem.eql(u8, c.name, name)) return c;
        return .{ .name = name };
    }
};
fn string(v: std.json.Value, limit: usize, nonempty: bool) ![]const u8 {
    if (v != .string) return error.InvalidSchema;
    if ((nonempty and v.string.len == 0) or try std.unicode.utf8CountCodepoints(v.string) > limit) return error.InvalidSchema;
    return v.string;
}
pub fn parse(backing: std.mem.Allocator, bytes: []const u8, limits: csv.Limits) !Schema {
    if (bytes.len > limits.metadata_bytes) return error.LimitMetadataBytes;
    const text = if (std.mem.startsWith(u8, bytes, "\xef\xbb\xbf")) bytes[3..] else bytes;
    if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidSchema;
    var depth: usize = 0;
    var quoted = false;
    var escaped = false;
    for (text) |c| {
        if (quoted) {
            if (escaped) escaped = false else if (c == '\\') escaped = true else if (c == '"') quoted = false;
        } else if (c == '"') {
            quoted = true;
        } else if (c == '{' or c == '[') {
            depth += 1;
            if (depth > limits.depth) return error.LimitMetadataDepth;
        } else if (c == '}' or c == ']') {
            if (depth == 0) return error.InvalidSchema;
            depth -= 1;
        }
    }
    var arena = std.heap.ArenaAllocator.init(backing);
    errdefer arena.deinit();
    const a = arena.allocator();
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{ .allocate = .alloc_always, .duplicate_field_behavior = .@"error" }) catch |err| {
        if (err == error.OutOfMemory) return err;
        return error.InvalidSchema;
    };
    if (root != .object or root.object.count() != 2) return error.InvalidSchema;
    const version = root.object.get("schema_version") orelse return error.InvalidSchema;
    if (version != .string or !std.mem.eql(u8, version.string, "draft-1")) return error.InvalidSchema;
    const cols = root.object.get("columns") orelse return error.InvalidSchema;
    if (cols != .object) return error.InvalidSchema;
    if (cols.object.count() > limits.columns) return error.LimitColumns;
    const columns = try a.alloc(Column, cols.object.count());
    var it = cols.object.iterator();
    var n: usize = 0;
    while (it.next()) |entry| : (n += 1) {
        const name = try string(.{ .string = entry.key_ptr.* }, limits.field_chars, true);
        const obj = entry.value_ptr.*;
        if (obj != .object) return error.InvalidSchema;
        for (obj.object.keys()) |key| {
            if (!std.mem.eql(u8, key, "type") and !std.mem.eql(u8, key, "unit") and !std.mem.eql(u8, key, "missing_tokens")) return error.InvalidSchema;
        }
        const dtype = try string(obj.object.get("type") orelse return error.InvalidSchema, limits.field_chars, true);
        if (!std.mem.eql(u8, dtype, "string") and !std.mem.eql(u8, dtype, "float64")) return error.InvalidSchema;
        const unit = try string(obj.object.get("unit") orelse .{ .string = "unknown" }, limits.field_chars, true);
        var missing: std.ArrayList([]const u8) = .empty;
        try missing.append(a, "");
        if (obj.object.get("missing_tokens")) |value| {
            if (value != .array or value.array.items.len > 128) return error.InvalidSchema;
            for (value.array.items, 0..) |v, idx| {
                const token = try string(v, limits.field_chars, false);
                for (value.array.items[0..idx]) |prev| {
                    if (prev == .string and std.mem.eql(u8, token, prev.string)) return error.InvalidSchema;
                }
                if (token.len != 0) try missing.append(a, token);
            }
        }
        columns[n] = .{ .name = name, .dtype = dtype, .unit = unit, .missing = try missing.toOwnedSlice(a) };
    }
    return .{ .arena = arena, .columns = columns };
}
pub fn isMissing(token: []const u8, missing: []const []const u8) bool {
    for (missing) |m| if (std.mem.eql(u8, token, m)) return true;
    return false;
}
