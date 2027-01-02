const std = @import("std");

pub const InputIdentity = struct { format: []const u8 = "csv", sha256: []const u8, bytes: usize };

/// Owns decoded tokens, labels and identity in its arena. Independent of source bytes.
/// No allocator obtained during construction escapes the function.
pub const Table = struct {
    arena: std.heap.ArenaAllocator,
    names: []const []const u8,
    tokens: []const []const u8,
    n_rows: usize,
    source: InputIdentity,
    allocation_estimate: usize,

    pub fn at(self: Table, row: usize, col: usize) ![]const u8 {
        if (row >= self.n_rows or col >= self.names.len) return error.TableIndex;
        return self.tokens[row * self.names.len + col];
    }
    pub fn deinit(self: *Table) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

pub const TokenClass = enum { numeric, text, nonfinite, underflow };
pub const TokenInfo = struct { class: TokenClass, value: f64, protected: bool };
const TWO_POW_53 = "9007199254740992";
pub const Limits = struct {
    input_bytes: usize = 32 * 1024 * 1024,
    rows: usize = 100_000,
    columns: usize = 128,
    cells: usize = 1_000_000,
    field_chars: usize = 65_536,
    metadata_bytes: usize = 1024 * 1024,
    depth: usize = 16,
    allocation_bytes: usize = 256 * 1024 * 1024,
    output_bytes: usize = 64 * 1024 * 1024,
};

/// Consumes at most maximum + 1 bytes, including the byte proving overflow.
/// The returned snapshot is owned by the caller. Not a streaming table parser.
pub fn readInputBytes(a: std.mem.Allocator, io: std.Io, file: std.Io.File, maximum: usize) ![]u8 {
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(a);
    var chunk: [65536]u8 = undefined;
    while (true) {
        const remaining = maximum - bytes.items.len;
        const n = file.readStreaming(io, &.{chunk[0..@min(chunk.len, remaining + 1)]}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        if (n == 0) continue;
        if (n > remaining) return error.LimitInputBytes;
        try bytes.appendSlice(a, chunk[0..n]);
    }
    return bytes.toOwnedSlice(a);
}

fn charge(estimate: *usize, amount: usize, maximum: usize) !void {
    if (estimate.* > maximum or amount > maximum - estimate.*) return error.LimitAllocation;
    estimate.* += amount;
}

pub const Delimiter = enum {
    comma,
    semicolon,
    tab,

    pub fn byte(self: Delimiter) u8 {
        return switch (self) {
            .comma => ',',
            .semicolon => ';',
            .tab => '\t',
        };
    }
};

pub fn readTableFromBytes(backing: std.mem.Allocator, data: []const u8, limits: Limits) !Table {
    return readTableFromBytesWithDelimiter(backing, data, limits, .comma);
}

pub fn readTableFromBytesWithDelimiter(backing: std.mem.Allocator, data: []const u8, limits: Limits, delimiter: Delimiter) !Table {
    const delim = delimiter.byte();
    if (data.len > limits.input_bytes) return error.LimitInputBytes;
    const text = if (std.mem.startsWith(u8, data, "\xef\xbb\xbf")) data[3..] else data;
    if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidUtf8;
    if (text.len == 0) return error.MissingHeader;
    var arena = std.heap.ArenaAllocator.init(backing);
    errdefer arena.deinit();
    const a = arena.allocator();
    var names: std.ArrayList([]const u8) = .empty;
    // Keep growable storage off the token arena. Interleaved arena allocations
    // prevented freeing the previous slice storage each time the table grew.
    var tokens: std.ArrayList([]const u8) = .empty;
    defer tokens.deinit(backing);
    var field: std.ArrayList(u8) = .empty;
    defer field.deinit(backing);
    var estimate: usize = 0;
    if (data.len > limits.allocation_bytes / 4) return error.LimitAllocation;
    try charge(&estimate, 4 * data.len, limits.allocation_bytes);
    var header = true;
    var rows: usize = 0;
    var col: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        // Admit record and field before accumulating storage.
        if (col == 0 and !header) {
            if (rows >= limits.rows) return error.LimitRows;
            if (names.items.len > limits.cells or rows >= limits.cells / names.items.len) return error.LimitCells;
            try charge(&estimate, 64, limits.allocation_bytes);
        }
        if (col >= limits.columns) return error.LimitColumns;
        if (!header and col >= names.items.len) return error.RaggedRecord;
        if (text[i] == '\r' or text[i] == '\n') return if (header) error.MissingHeader else error.BlankRecord;
        try charge(&estimate, if (header) 256 else 192, limits.allocation_bytes);
        field.clearRetainingCapacity();
        var chars: usize = 0;
        const quoted = text[i] == '"';
        if (quoted) i += 1;
        var closed = !quoted;
        while (i < text.len) {
            const c = text[i];
            if (quoted) {
                if (c == '"') {
                    if (i + 1 < text.len and text[i + 1] == '"') {
                        i += 1;
                    } else {
                        i += 1;
                        closed = true;
                        break;
                    }
                }
            } else {
                if (c == delim or c == '\r' or c == '\n') break;
                if (c == '"') return error.InvalidCsv;
            }
            if ((c & 0xc0) != 0x80) {
                if (chars >= limits.field_chars) return error.LimitFieldChars;
                chars += 1;
                try charge(&estimate, 4, limits.allocation_bytes);
            }
            try field.append(backing, c);
            i += 1;
        }
        if (!closed) return error.InvalidCsv;
        if (i < text.len and text[i] != delim and text[i] != '\r' and text[i] != '\n') return error.InvalidCsv;
        const token = try a.dupe(u8, field.items);
        if (header) {
            if (blankHeader(token)) return error.InvalidHeader;
            for (names.items) |name| {
                if (std.mem.eql(u8, token, name)) return error.InvalidHeader;
            }
            try names.append(a, token);
        } else try tokens.append(backing, token);
        col += 1;
        if (i < text.len and text[i] == delim) {
            i += 1;
            // A trailing comma creates an empty final field, including at EOF.
            if (i == text.len or text[i] == '\r' or text[i] == '\n') {
                if (col >= limits.columns) return error.LimitColumns;
                if (header) return error.InvalidHeader;
                if (col >= names.items.len) return error.RaggedRecord;
                try charge(&estimate, 192, limits.allocation_bytes);
                try tokens.append(backing, "");
                col += 1;
            } else continue;
        }
        if (!header and col != names.items.len) return error.RaggedRecord;
        if (header) header = false else rows += 1;
        col = 0;
        if (i < text.len and text[i] == '\r') {
            i += 1;
            if (i < text.len and text[i] == '\n') i += 1;
        } else if (i < text.len and text[i] == '\n') i += 1;
    }
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &hash, .{});
    const hex = std.fmt.bytesToHex(hash, .lower);
    const owned_names = try names.toOwnedSlice(a);
    const owned_tokens = try a.dupe([]const u8, tokens.items);
    const hash_text = try a.dupe(u8, &hex);
    return .{ .arena = arena, .names = owned_names, .tokens = owned_tokens, .n_rows = rows, .source = .{ .sha256 = hash_text, .bytes = data.len }, .allocation_estimate = estimate };
}

// Python str.strip() header emptiness, including Unicode whitespace. Labels
// themselves remain untrimmed, as in the reference implementation.
fn blankHeader(token: []const u8) bool {
    var it = std.unicode.Utf8View.initUnchecked(token).iterator();
    while (it.nextCodepoint()) |c| {
        switch (c) {
            0x09...0x0d, 0x1c...0x20, 0x85, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000 => {},
            else => return false,
        }
    }
    return true;
}

pub fn classifyToken(token: []const u8) !TokenInfo {
    const s = trimWhitespace(token);
    if (s.len == 0) {
        return TokenInfo{ .class = .text, .value = 0, .protected = false };
    }

    if (isNonfinite(s)) {
        return TokenInfo{ .class = .nonfinite, .value = 0.0, .protected = false };
    }

    if (!isNumericGrammar(s)) {
        return TokenInfo{ .class = .text, .value = 0.0, .protected = false };
    }

    const num = std.fmt.parseFloat(f64, s) catch return error.InvalidNumeric;
    if (!std.math.isFinite(num)) return .{ .class = .nonfinite, .value = 0, .protected = false };
    if (num == 0.0 and containsNonzeroSignificand(s)) {
        return TokenInfo{ .class = .underflow, .value = 0.0, .protected = false };
    }

    var protected: bool = false;
    if (isIntegerGrammar(s)) {
        const digits = stripSign(s);
        if (digits.len > 1 and digits[0] == '0') {
            protected = true;
        } else if (absGreaterThan2Pow53(digits)) {
            protected = true;
        }
    }

    return TokenInfo{ .class = .numeric, .value = num, .protected = protected };
}

fn trimWhitespace(s: []const u8) []const u8 {
    var start: usize = 0;
    var end: usize = s.len;
    while (start < end and isWsChar(s[start])) start += 1;
    while (end > start and isWsChar(s[end - 1])) end -= 1;
    return s[start..end];
}

fn isWsChar(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n' or c == '\x0b' or c == '\x0c';
}

fn isNonfinite(s: []const u8) bool {
    var i: usize = 0;
    if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
    const rest = s[i..];
    return std.ascii.eqlIgnoreCase(rest, "nan") or std.ascii.eqlIgnoreCase(rest, "inf") or std.ascii.eqlIgnoreCase(rest, "infinity");
}

fn isNumericGrammar(s: []const u8) bool {
    var i: usize = 0;
    if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;

    var saw_digit: bool = false;
    var saw_dot: bool = false;

    if (i < s.len and s[i] == '.') {
        saw_dot = true;
        i += 1;
    }
    while (i < s.len and s[i] >= '0' and s[i] <= '9') {
        saw_digit = true;
        i += 1;
    }
    if (i < s.len and s[i] == '.' and !saw_dot) {
        saw_dot = true;
        i += 1;
        while (i < s.len and s[i] >= '0' and s[i] <= '9') {
            saw_digit = true;
            i += 1;
        }
    }
    if (!saw_digit) return false;

    if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
        i += 1;
        if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
        var exp_digits: bool = false;
        while (i < s.len and s[i] >= '0' and s[i] <= '9') {
            exp_digits = true;
            i += 1;
        }
        if (!exp_digits) return false;
    }

    return i == s.len;
}

fn isIntegerGrammar(s: []const u8) bool {
    var i: usize = 0;
    if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
    if (i >= s.len or s[i] < '0' or s[i] > '9') return false;
    while (i < s.len and s[i] >= '0' and s[i] <= '9') i += 1;
    return i == s.len;
}

fn stripSign(s: []const u8) []const u8 {
    if (s.len > 0 and (s[0] == '+' or s[0] == '-')) return s[1..];
    return s;
}

fn containsNonzeroSignificand(s: []const u8) bool {
    var i: usize = 0;
    if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
    while (i < s.len) {
        if (s[i] >= '1' and s[i] <= '9') return true;
        if (s[i] == 'e' or s[i] == 'E') break;
        i += 1;
    }
    return false;
}

fn absGreaterThan2Pow53(digits: []const u8) bool {
    var dstart: usize = 0;
    while (dstart < digits.len and digits[dstart] == '0') dstart += 1;
    const sig = digits[dstart..];
    if (sig.len == 0) return false;
    if (sig.len > TWO_POW_53.len) return true;
    if (sig.len < TWO_POW_53.len) return false;
    for (sig, TWO_POW_53) |s, t| {
        if (s != t) return s > t;
    }
    return false;
}
