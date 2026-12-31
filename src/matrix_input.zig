//! Bounded matrix tokens and binary64 entries share one owner; row-major index.
const std = @import("std");
const csv = @import("input/csv.zig");
pub const Source = struct {
    arena: std.heap.ArenaAllocator,
    rows: usize,
    cols: usize,
    values: []const f64,
    tokens: []const []const u8,
    format: []const u8,
    bytes: usize,
    sha256: [64]u8,
    parsed_underflows: usize,
    pub fn deinit(self: *Source) void {
        self.arena.deinit();
        self.* = undefined;
    }
    pub fn index(self: Source, row: usize, col: usize) !usize {
        if (row >= self.rows or col >= self.cols) return error.ElementOutOfRange;
        return row * self.cols + col;
    }
};
fn next(s: *std.json.Scanner) !std.json.Token {
    return s.next() catch |e| {
        if (e == error.OutOfMemory) return e;
        return error.InvalidMatrix;
    };
}
fn decimal(t: []const u8) bool {
    var i: usize = 0;
    if (t.len == 0) return false;
    if (t[i] == '+' or t[i] == '-') i += 1;
    var digits: usize = 0;
    while (i < t.len and std.ascii.isDigit(t[i])) : (i += 1) digits += 1;
    if (i < t.len and t[i] == '.') {
        i += 1;
        while (i < t.len and std.ascii.isDigit(t[i])) : (i += 1) digits += 1;
    }
    if (digits == 0) return false;
    if (i < t.len and (t[i] == 'e' or t[i] == 'E')) {
        i += 1;
        if (i < t.len and (t[i] == '+' or t[i] == '-')) i += 1;
        const start = i;
        while (i < t.len and std.ascii.isDigit(t[i])) : (i += 1) {}
        if (i == start) return false;
    }
    return i == t.len;
}
fn append(a: std.mem.Allocator, ts: *std.ArrayList([]const u8), vs: *std.ArrayList(f64), token: []const u8, underflows: *usize) !void {
    if (ts.items.len >= 16384) return error.LimitMatrixElements;
    const text = std.mem.trim(u8, token, " \t\r\n\x0b\x0c");
    if (!decimal(text)) return error.InvalidMatrix;
    const value = std.fmt.parseFloat(f64, text) catch return error.InvalidMatrix;
    if (!std.math.isFinite(value)) return error.InvalidMatrix;
    if (value == 0) {
        for (text) |c| {
            if (c == 'e' or c == 'E') break;
            if (c >= '1' and c <= '9') {
                underflows.* += 1;
                break;
            }
        }
    }
    try ts.append(a, token);
    try vs.append(a, value);
}
pub fn parse(backing: std.mem.Allocator, data: []const u8, is_csv: bool, limits: csv.Limits) !Source {
    if (data.len > limits.input_bytes) return error.LimitInputBytes;
    // Python CLI's preparse estimate, not a claimed process-memory limit.
    if (data.len > limits.allocation_bytes / 10) return error.LimitAllocation;
    if (!std.unicode.utf8ValidateSlice(data)) return error.InvalidUtf8;
    var arena = std.heap.ArenaAllocator.init(backing);
    errdefer arena.deinit();
    const a = arena.allocator();
    const owned = try a.dupe(u8, data);
    const text = if (std.mem.startsWith(u8, owned, "\xef\xbb\xbf")) owned[3..] else owned;
    var ts: std.ArrayList([]const u8) = .empty;
    var vs: std.ArrayList(f64) = .empty;
    var rows: usize = 0;
    var cols: usize = 0;
    var underflows: usize = 0;
    if (is_csv) {
        var cursor: usize = 0;
        var estimate: usize = 2 * data.len;
        while (cursor < text.len) {
            const start = cursor;
            while (cursor < text.len and text[cursor] != '\r' and text[cursor] != '\n') : (cursor += 1) {}
            const line = text[start..cursor];
            if (cursor < text.len) {
                const c = text[cursor];
                cursor += 1;
                if (c == '\r' and cursor < text.len and text[cursor] == '\n') cursor += 1;
            }
            if (line.len == 0) return error.InvalidMatrix;
            if (rows >= @min(128, limits.rows)) return error.LimitMatrixRows;
            var cells = std.mem.splitScalar(u8, line, ',');
            var count: usize = 0;
            while (cells.next()) |cell| {
                if (count >= @min(128, limits.columns)) return error.LimitMatrixColumns;
                estimate += 192 + 4 * cell.len;
                if (estimate > limits.allocation_bytes) return error.LimitAllocation;
                if (vs.items.len >= limits.cells) return error.LimitMatrixElements;
                try append(a, &ts, &vs, cell, &underflows);
                count += 1;
            }
            if (rows == 0) cols = count else if (count != cols) return error.InvalidMatrix;
            estimate += 64;
            if (estimate > limits.allocation_bytes) return error.LimitAllocation;
            rows += 1;
        }
    } else {
        var scan = std.json.Scanner.initCompleteInput(a, text);
        defer scan.deinit();
        if (try next(&scan) != .array_begin) return error.InvalidMatrix;
        while (true) {
            const row_token = try next(&scan);
            if (row_token == .array_end) break;
            if (row_token != .array_begin) return error.InvalidMatrix;
            if (rows >= @min(128, limits.rows)) return error.LimitMatrixRows;
            var count: usize = 0;
            while (true) {
                const t = try next(&scan);
                if (t == .array_end) break;
                if (t != .number) return error.InvalidMatrix;
                if (count >= @min(128, limits.columns)) return error.LimitMatrixColumns;
                if (vs.items.len >= limits.cells) return error.LimitMatrixElements;
                try append(a, &ts, &vs, t.number, &underflows);
                count += 1;
            }
            if (count == 0) return error.InvalidMatrix;
            if (rows == 0) cols = count else if (cols != count) return error.InvalidMatrix;
            rows += 1;
        }
        if (try next(&scan) != .end_of_document) return error.InvalidMatrix;
    }
    if (rows == 0 or cols == 0) return error.InvalidMatrix;
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &digest, .{});
    return .{ .arena = arena, .rows = rows, .cols = cols, .values = vs.items, .tokens = ts.items, .bytes = data.len, .sha256 = std.fmt.bytesToHex(digest, .lower), .format = if (is_csv) "csv" else "json", .parsed_underflows = underflows };
}
