const std = @import("std");
const builtin = @import("builtin");
const csv = @import("../input/csv.zig");
const metadata = @import("../input/schema.zig");

pub const Statistics = struct {
    min: ?f64 = null,
    q1: ?f64 = null,
    median: ?f64 = null,
    q3: ?f64 = null,
    max: ?f64 = null,
    mean: ?f64 = null,
    sample_std: ?f64 = null,
    pub fn jsonStringify(self: Statistics, s: *std.json.Stringify) !void {
        try s.beginObject();
        inline for (.{ "min", "q1", "median", "q3", "max", "mean", "sample_std" }) |key| {
            try s.objectField(key);
            try writeNumber(s, @field(self, key));
        }
        try s.endObject();
    }
};
pub const Histogram = struct {
    kind: []const u8 = "not_applicable",
    edges: []const f64 = &.{},
    counts: []const usize = &.{},
    peak_count: usize = 0,
    normalization: []const u8 = "count",
    membership: []const u8 = "",
    bin_count: usize = 0,
    value: ?f64 = null,
    pub fn jsonStringify(self: Histogram, s: *std.json.Stringify) !void {
        try s.beginObject();
        inline for (.{ "kind", "counts", "peak_count", "normalization", "membership", "bin_count" }) |key| {
            try s.objectField(key);
            try s.write(@field(self, key));
        }
        try s.objectField("edges");
        try s.beginArray();
        for (self.edges) |v| try writeNumber(s, v);
        try s.endArray();
        try s.objectField("value");
        try writeNumber(s, self.value);
        try s.endObject();
    }
};
pub const CategoryItem = struct { value: []const u8, count: usize };
pub const Categories = struct {
    items: []const CategoryItem = &.{},
    omitted_categories: usize = 0,
    omitted_observations: usize = 0,
    ordering: []const u8 = "count descending, Unicode codepoint order for ties",
    limit: usize = 10,
};
pub const UndefinedMap = struct {
    min: ?[]const u8 = null,
    q1: ?[]const u8 = null,
    median: ?[]const u8 = null,
    q3: ?[]const u8 = null,
    max: ?[]const u8 = null,
    mean: ?[]const u8 = null,
    sample_std: ?[]const u8 = null,
};
pub const FieldResult = struct {
    field_id: []const u8,
    name: []const u8,
    type: []const u8,
    type_origin: []const u8 = "inferred",
    unit: []const u8 = "unknown",
    missing_tokens: []const []const u8 = &.{""},
    n_total: usize,
    n_valid: usize,
    n_missing: usize,
    distinct: usize,
    statistics: Statistics = .{},
    undefined: UndefinedMap = .{},
    histogram: Histogram = .{},
    categories: Categories = .{},
};
pub const ExactField = struct {
    field_id: []const u8,
    name: []const u8,
    token: []const u8,
    value: std.json.Value,
    status: []const u8,
    type: []const u8,
    unit: []const u8 = "unknown",
    pub fn jsonStringify(self: ExactField, s: *std.json.Stringify) !void {
        try s.beginObject();
        inline for (.{ "field_id", "name", "token", "status", "type", "unit" }) |key| {
            try s.objectField(key);
            try s.write(@field(self, key));
        }
        try s.objectField("value");
        if (self.value == .float) try writeNumber(s, self.value.float) else try s.write(self.value);
        try s.endObject();
    }
};
pub const RowResult = struct { logical_record: usize, fields: []const ExactField };
pub const Warning = struct { code: []const u8, field_id: []const u8, message: []const u8 };
pub const EffectiveSchemaField = struct {
    field_id: []const u8,
    name: []const u8,
    type: []const u8,
    type_origin: []const u8 = "inferred",
    unit: []const u8 = "unknown",
    missing_tokens: []const []const u8 = &.{""},
};
pub const InspectResult = struct {
    schema_version: []const u8 = "native-l01-1",
    tool: []const u8 = "inspect",
    analysis: struct {
        input_format: []const u8 = "csv",
        row: ?usize,
        dtype: []const u8 = "float64",
        effective_schema: []const EffectiveSchemaField,
        definitions: struct {
            missing: []const u8 = "exact per-column tokens; empty always missing",
            distinct: []const u8 = "parsed values for numeric fields; exact tokens for text; missing excluded",
            sample_std_ddof: usize = 1,
            quantiles: struct { probabilities: []const f64 = &.{ 0.25, 0.5, 0.75 }, method: []const u8 = "linear" } = .{},
            histogram: []const u8 = "10 equal-width count bins; constant/empty special cases",
            selection: []const u8 = "all rows, per-column valid observations",
        } = .{},
        limits: csv.Limits,
    },
    inputs: csv.InputIdentity,
    results: struct { n_rows: usize, n_columns: usize, fields: []const FieldResult, row: ?RowResult },
    warnings: []const Warning,
    provenance: struct {
        tool_version: []const u8 = "0.2.1-alpha",
        implementation: []const u8 = "Zig",
        compiler: []const u8 = builtin.zig_version_string,
        platform: []const u8 = @tagName(builtin.os.tag),
        architecture: []const u8 = @tagName(builtin.cpu.arch),
        numerical_backend: []const u8 = "binary64 results; exact binary-sum mean, scaled compensated two-pass variance",
    } = .{},
};

/// Owns result arrays. Labels, tokens, category strings and identity borrow Table.
/// Table must outlive Inspection. Scratch never escapes its field iteration.
pub const Inspection = struct {
    arena: std.heap.ArenaAllocator,
    value: InspectResult,
    pub fn deinit(self: *Inspection) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

pub fn inspectTable(backing: std.mem.Allocator, table: csv.Table, row: ?usize, limits: csv.Limits) !Inspection {
    return inspectWithSchema(backing, table, row, limits, .{});
}
pub fn inspectWithSchema(backing: std.mem.Allocator, table: csv.Table, row: ?usize, limits: csv.Limits, supplied: metadata.Schema) !Inspection {
    for (supplied.columns) |spec| {
        var found = false;
        for (table.names) |name| {
            if (std.mem.eql(u8, name, spec.name)) found = true;
        }
        if (!found) return error.SchemaUnknownColumn;
    }
    if (row) |r| {
        if (r == 0 or r > table.n_rows) return error.RowOutOfRange;
    }
    var arena = std.heap.ArenaAllocator.init(backing);
    errdefer arena.deinit();
    const a = arena.allocator();
    const fields = try a.alloc(FieldResult, table.names.len);
    const schema = try a.alloc(EffectiveSchemaField, table.names.len);
    var warnings: std.ArrayList(Warning) = .empty;
    for (table.names, 0..) |name, col| {
        var scratch = std.heap.ArenaAllocator.init(backing);
        defer scratch.deinit();
        const tmp = scratch.allocator();
        const spec = supplied.find(name);
        const missing = try a.alloc([]const u8, spec.missing.len);
        for (spec.missing, missing) |m, *owned| owned.* = try a.dupe(u8, m);
        const unit = try a.dupe(u8, spec.unit);
        var clean: std.ArrayList([]const u8) = .empty;
        var kinds: [4]bool = @splat(false);
        var protected = false;
        for (0..table.n_rows) |r| {
            const token = try table.at(r, col);
            if (metadata.isMissing(token, missing)) continue;
            try clean.append(tmp, token);
            if (spec.dtype != null and std.mem.eql(u8, spec.dtype.?, "string")) continue;
            const info = try csv.classifyToken(token);
            if (spec.dtype != null and info.class != .numeric) return error.InvalidNumeric;
            kinds[@backingInt(info.class)] = true;
            protected = protected or info.protected;
        }
        const id = try std.fmt.allocPrint(a, "f{d:0>3}", .{col + 1});
        const text = kinds[@backingInt(csv.TokenClass.text)];
        const invalid = kinds[@backingInt(csv.TokenClass.nonfinite)] or kinds[@backingInt(csv.TokenClass.underflow)];
        if (spec.dtype == null and !text and invalid) return error.InvalidNumeric;
        const dtype: []const u8 = if (spec.dtype) |declared| try a.dupe(u8, declared) else if (clean.items.len == 0) "unknown" else if (text or protected) "string" else "float64";
        var f: FieldResult = .{ .field_id = id, .name = name, .type = dtype, .n_total = table.n_rows, .n_valid = clean.items.len, .n_missing = table.n_rows - clean.items.len, .distinct = 0 };
        f.unit = unit;
        f.missing_tokens = missing;
        f.type_origin = if (spec.dtype != null) "declared" else "inferred";
        if (spec.dtype == null and protected) try warnings.append(a, .{ .code = "identifier_preserved", .field_id = id, .message = "Leading-zero or large integer identifiers retained as text" });
        if (spec.dtype == null and text and (kinds[0] or invalid)) try warnings.append(a, .{ .code = "mixed_type", .field_id = id, .message = "Mixed numeric/text column retained as text; no numeric subset analyzed" });
        if (std.mem.eql(u8, dtype, "float64")) {
            const values = try tmp.alloc(f64, clean.items.len);
            for (clean.items, values) |token, *v| v.* = (try csv.classifyToken(token)).value;
            const summary = try numericSummary(a, tmp, values);
            f.statistics = summary.stats;
            if (values.len == 0) {
                f.undefined = .{ .min = "no_valid_observations", .q1 = "no_valid_observations", .median = "no_valid_observations", .q3 = "no_valid_observations", .max = "no_valid_observations", .mean = "no_valid_observations", .sample_std = "no_valid_observations" };
            } else f.undefined.sample_std = if (values.len < 2) "insufficient_n_for_ddof_1" else null;
            if (spec.dtype != null) {
                var rounded: usize = 0;
                for (clean.items, values) |token, value| if (integerRounded(token, value)) {
                    rounded += 1;
                };
                if (rounded > 0) try warnings.append(a, .{ .code = "integer_rounded", .field_id = id, .message = try std.fmt.allocPrint(a, "{d} integer tokens rounded by declared float64 conversion; original tokens retained", .{rounded}) });
            }
            f.histogram = summary.hist;
            f.distinct = summary.distinct;
        } else {
            var freq = std.StringHashMap(usize).init(tmp);
            for (clean.items) |token| {
                const e = try freq.getOrPut(token);
                if (!e.found_existing) e.value_ptr.* = 0;
                e.value_ptr.* += 1;
            }
            const entries = try tmp.alloc(CategoryItem, freq.count());
            var it = freq.iterator();
            var n: usize = 0;
            while (it.next()) |e| : (n += 1) entries[n] = .{ .value = e.key_ptr.*, .count = e.value_ptr.* };
            std.mem.sort(CategoryItem, entries, {}, categoryLess);
            f.distinct = entries.len;
            f.categories.items = try a.dupe(CategoryItem, entries[0..@min(entries.len, 10)]);
            f.categories.omitted_categories = entries.len - f.categories.items.len;
            for (entries[f.categories.items.len..]) |e| f.categories.omitted_observations += e.count;
            const reason: []const u8 = if (clean.items.len == 0) "no_valid_observations" else "not_numeric";
            f.undefined = .{ .min = reason, .q1 = reason, .median = reason, .q3 = reason, .max = reason, .mean = reason, .sample_std = reason };
        }
        fields[col] = f;
        schema[col] = .{ .field_id = id, .name = name, .type = dtype, .type_origin = f.type_origin, .unit = unit, .missing_tokens = missing };
    }
    var exact: ?RowResult = null;
    if (row) |r| {
        const entries = try a.alloc(ExactField, fields.len);
        for (fields, entries, 0..) |f, *entry, col| {
            const token = try table.at(r - 1, col);
            const is_missing = metadata.isMissing(token, f.missing_tokens);
            var value: std.json.Value = if (is_missing) .null else if (std.mem.eql(u8, f.type, "float64"))
                .{ .float = (try csv.classifyToken(token)).value }
            else
                .{ .string = token };
            if (value == .float and value.float == 0 and std.math.signbit(value.float)) value = .{ .number_string = "-0.0" };
            entry.* = .{ .field_id = f.field_id, .name = f.name, .token = token, .value = value, .status = if (is_missing) "missing" else "observed", .type = f.type, .unit = f.unit };
        }
        exact = .{ .logical_record = r, .fields = entries };
    }
    const owned_warnings = try warnings.toOwnedSlice(a);
    return .{ .arena = arena, .value = .{
        .analysis = .{ .row = row, .effective_schema = schema, .limits = limits },
        .inputs = table.source,
        .results = .{ .n_rows = table.n_rows, .n_columns = fields.len, .fields = fields, .row = exact },
        .warnings = owned_warnings,
    } };
}

fn categoryLess(_: void, a: CategoryItem, b: CategoryItem) bool {
    return if (a.count != b.count) a.count > b.count else std.mem.order(u8, a.value, b.value) == .lt;
}

// Zig's normal JSON float writer emits -0, which some consumers parse as integer
// zero. Use the standard JSON number-string facility for the one signed-zero case.
fn writeNumber(s: *std.json.Stringify, value: ?f64) !void {
    if (value) |v| {
        if (!std.math.isFinite(v)) return error.WriteFailed;
        if (v == 0 and std.math.signbit(v)) return s.write(std.json.Value{ .number_string = "-0.0" });
        // Explicit scientific notation keeps a binary64 quantity a floating
        // token for readers that otherwise interpret integer-looking JSON as
        // an arbitrary-precision integer (notably above 2**53).
        var buf: [64]u8 = undefined;
        const text = std.fmt.float.render(&buf, v, .{}) catch return error.WriteFailed;
        return s.write(std.json.Value{ .number_string = text });
    }
    try s.write(@as(?f64, null));
}
pub const NumericSummaryResult = struct { stats: Statistics, hist: Histogram, distinct: usize };
fn numericSummary(a: std.mem.Allocator, tmp: std.mem.Allocator, values: []const f64) !NumericSummaryResult {
    const n = values.len;
    if (n == 0) return .{ .stats = .{}, .hist = .{ .kind = "empty" }, .distinct = 0 };
    const sorted = try tmp.dupe(f64, values);
    std.mem.sort(f64, sorted, {}, std.sort.asc(f64));
    const lo = sorted[0];
    const hi = sorted[n - 1];
    var distinct: usize = 1;
    for (sorted[1..], sorted[0 .. n - 1]) |v, prev| {
        if (v != prev) distinct += 1;
    }
    // Exact integer summation avoids overflow and cancellation/underflow across
    // the entire binary64 exponent range; only the final mean is rounded.
    const scale = @max(@abs(lo), @abs(hi));
    const mean = if (lo == hi) lo else try exactMean(values);
    const normalized_mean = if (scale == 0) 0 else mean / scale;
    var sd: ?f64 = null;
    if (n >= 2) {
        var squares: f64 = 0;
        var square_compensation: f64 = 0;
        for (values) |v| {
            const raw_delta = v - mean;
            const d = if (scale == 0) 0 else if (std.math.isFinite(raw_delta)) raw_delta / scale else v / scale - normalized_mean;
            const term = d * d - square_compensation;
            const next = squares + term;
            square_compensation = (next - squares) - term;
            squares = next;
        }
        sd = @sqrt(squares / @as(f64, @floatFromInt(n - 1))) * scale;
        if (!std.math.isFinite(sd.?) or (lo != hi and sd.? == 0)) return error.NumericalFailure;
    }
    var q: [3]f64 = undefined;
    for ([_]f64{ 0.25, 0.5, 0.75 }, 0..) |p, k| {
        const pos = @as(f64, @floatFromInt(n - 1)) * p;
        const left: usize = @intFromFloat(pos);
        const right = @min(left + 1, n - 1);
        const fraction = pos - @as(f64, @floatFromInt(left));
        const delta = sorted[right] - sorted[left];
        q[k] = if (sorted[left] == sorted[right]) sorted[left] else if (!std.math.isFinite(delta)) (1 - fraction) * sorted[left] + fraction * sorted[right] else if (fraction >= 0.5) sorted[right] - (1 - fraction) * delta else sorted[left] + fraction * delta;
        if (!std.math.isFinite(q[k])) return error.NumericalFailure;
    }
    var hist: Histogram = .{};
    if (lo == hi) {
        const edges = try a.alloc(f64, 1);
        edges[0] = lo;
        const counts = try a.alloc(usize, 1);
        counts[0] = n;
        hist = .{ .kind = "constant", .edges = edges, .counts = counts, .peak_count = n, .membership = "all valid observations equal value", .bin_count = 1, .value = lo };
    } else {
        const step = (hi - lo) / 10;
        if (step <= 0) return error.NumericalFailure;
        const edges = try a.alloc(f64, 11);
        for (edges, 0..) |*edge, k| {
            const t = @as(f64, @floatFromInt(k)) / 10;
            edge.* = if (std.math.isFinite(step)) lo + @as(f64, @floatFromInt(k)) * step else (1 - t) * lo + t * hi;
        }
        edges[0] = lo;
        edges[10] = hi;
        for (edges[1..], edges[0..10]) |edge, prev| {
            if (!std.math.isFinite(edge) or edge <= prev) return error.NumericalFailure;
        }
        const counts = try a.alloc(usize, 10);
        @memset(counts, 0);
        for (values) |v| {
            var bin: usize = 0;
            while (bin < 9 and v >= edges[bin + 1]) bin += 1;
            counts[bin] += 1;
        }
        var peak: usize = 0;
        for (counts) |count| peak = @max(peak, count);
        hist = .{ .kind = "equal_width", .edges = edges, .counts = counts, .peak_count = peak, .membership = "[left,right), last bin [left,right]", .bin_count = 10 };
    }
    return .{ .stats = .{ .min = lo, .q1 = q[0], .median = q[1], .q3 = q[2], .max = hi, .mean = mean, .sample_std = sd }, .hist = hist, .distinct = distinct };
}

/// Count using std JSON before allocating exactly sized serialized output.
/// The caller owns the returned bytes, including its final newline.
pub fn serializeResult(a: std.mem.Allocator, r: InspectResult, maximum: usize) ![]u8 {
    var scratch: [4096]u8 = undefined;
    var counter = std.Io.Writer.Discarding.init(&scratch);
    try std.json.Stringify.value(r, .{ .escape_unicode = true }, &counter.writer);
    const size = counter.fullCount();
    if (size >= maximum) return error.LimitOutputBytes;
    const bytes = try a.alloc(u8, @intCast(size + 1));
    errdefer a.free(bytes);
    var writer = std.Io.Writer.fixed(bytes);
    try std.json.Stringify.value(r, .{ .escape_unicode = true }, &writer);
    try writer.writeByte('\n');
    return bytes;
}

fn integerRounded(token: []const u8, value: f64) bool {
    var t = std.mem.trim(u8, token, " \t\r\n\x0b\x0c");
    if (t.len > 0 and (t[0] == '+' or t[0] == '-')) t = t[1..];
    if (t.len == 0) return false;
    for (t) |c| if (c < '0' or c > '9') return false;
    while (t.len > 1 and t[0] == '0') t = t[1..];
    var buf: [400]u8 = undefined;
    const exact = std.fmt.bufPrint(&buf, "{d}", .{@as(u1024, @intFromFloat(@abs(value)))}) catch return true;
    return !std.mem.eql(u8, t, exact);
}

// A finite binary64 is an integer multiple of 2^-1074. The largest term
// needs 2098 bits. Even usize-max observations fit a signed 2176-bit sum on
// our 64-bit targets; the CSV bound of 100000 rows leaves much more margin.
// f128 here rounds the exact sum/n before final binary64 conversion; it has
// enough exponent range for every accumulator and subnormal mean.
fn exactMean(values: []const f64) !f64 {
    var sum: i2176 = 0;
    for (values) |v| {
        const bits: u64 = @bitCast(v);
        const exponent = (bits >> 52) & 0x7ff;
        const fraction = bits & 0x000f_ffff_ffff_ffff;
        const significand = if (exponent == 0) fraction else fraction | 0x0010_0000_0000_0000;
        const shift: u12 = @intCast(if (exponent == 0) 0 else exponent - 1);
        const term = @as(i2176, significand) << shift;
        sum += if (bits >> 63 != 0) -term else term;
    }
    const widened = (@as(f128, @floatFromInt(sum)) / @as(f128, @floatFromInt(values.len))) * @as(f128, 0x1p-1074);
    const mean: f64 = @floatCast(widened);
    if (!std.math.isFinite(mean) or (sum != 0 and mean == 0)) return error.NumericalFailure;
    return mean;
}
