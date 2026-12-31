//! L02 registers reuse L01 numerical formatting; no decomposition in rendering.
const std = @import("std");
const science = @import("matrix_science.zig");
const numbers = @import("numeric_format.zig");
const Options = @import("render.zig").Options;
const Sink = struct {
    a: std.mem.Allocator,
    bytes: std.ArrayList(u8) = .empty,
    width: usize,
    maximum: usize,
    fn line(self: *Sink, text: []const u8) !void {
        var it = std.unicode.Utf8View.initUnchecked(text).iterator();
        var start: usize = 0;
        var end: usize = 0;
        var count: usize = 0;
        while (it.nextCodepointSlice()) |glyph| {
            if (count == self.width) {
                try self.add(text[start..end]);
                try self.add("\n");
                start = end;
                count = 0;
            }
            end += glyph.len;
            count += 1;
        }
        try self.add(text[start..end]);
        try self.add("\n");
    }
    fn add(self: *Sink, text: []const u8) !void {
        if (self.bytes.items.len > self.maximum or text.len > self.maximum - self.bytes.items.len) return error.LimitOutputBytes;
        try self.bytes.appendSlice(self.a, text);
    }
    fn pair(self: *Sink, label: []const u8, v: ?f64) !void {
        var group = try numbers.format(self.a, &.{v}, @max(8, self.width - @min(label.len + 2, self.width - 8)));
        defer group.deinit();
        try self.line(try std.fmt.allocPrint(self.a, "{s}: {s}", .{ label, group.strings[0] }));
        if (group.note) |note| try self.line(note);
    }
};
pub fn structure(v: f64, scale: f64, unicode: bool) []const u8 {
    if (v == 0) return if (unicode) "·" else ".";
    const resolved = @abs(@as(f128, v)) >= @as(f128, scale) / 8;
    return if (v > 0) (if (resolved) (if (unicode) "⊕" else "+") else (if (unicode) "›" else ">")) else (if (resolved) (if (unicode) "⊖" else "-") else (if (unicode) "‹" else "<"));
}
pub fn render(backing: std.mem.Allocator, result: science.Result, options: Options, maximum: usize) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(backing);
    defer arena.deinit();
    const a = arena.allocator();
    var sink: Sink = .{ .a = a, .width = std.math.clamp(options.width, 1, 240), .maximum = maximum };
    if (sink.width < 40) {
        try sink.line("Width too narrow; use --width 40 or JSON.");
        return backing.dupe(u8, sink.bytes.items);
    }
    const r = result.results;
    const m = r.shape[0];
    const n = r.shape[1];
    try sink.line(try std.fmt.allocPrint(a, "Matrix investigation: {d} x {d}; binary64", .{ m, n }));
    const nr: usize = @min(m, 6);
    const nc: usize = @min(n, @max(1, @min(4, (sink.width - 8) / 18)));
    try sink.line(try std.fmt.allocPrint(a, "Entries window: rows 1..{d}/{d}, columns 1..{d}/{d}", .{ nr, m, nc, n }));
    const vals = try a.alloc(?f64, nr * nc);
    for (0..nr) |i| {
        for (0..nc) |j| vals[i * nc + j] = r.entries[i][j];
    }
    var group = try numbers.format(a, vals, 16);
    defer group.deinit();
    var header: std.ArrayList(u8) = .empty;
    try header.appendSlice(a, "row/col");
    var colwidths: [4]usize = .{ 1, 1, 1, 1 };
    for (0..nc) |j| {
        for (0..nr) |i| colwidths[j] = @max(colwidths[j], group.strings[i * nc + j].len);
    }
    for (0..nc) |j| {
        const label = try std.fmt.allocPrint(a, "{d}", .{j + 1});
        try header.appendNTimes(a, ' ', colwidths[j] + 2 - label.len);
        try header.appendSlice(a, label);
    }
    try sink.line(header.items);
    for (0..nr) |i| {
        var line: std.ArrayList(u8) = .empty;
        const label = try std.fmt.allocPrint(a, "{d}", .{i + 1});
        try line.appendNTimes(a, ' ', 7 - label.len);
        try line.appendSlice(a, label);
        for (0..nc) |j| {
            const cell = group.strings[i * nc + j];
            try line.appendNTimes(a, ' ', colwidths[j] + 2 - cell.len);
            try line.appendSlice(a, cell);
        }
        try sink.line(line.items);
    }
    if (group.note) |note| try sink.line(note);
    const scale = @max(@abs(r.element_range.min), @abs(r.element_range.max));
    if (options.graphical) {
        try sink.line("Structure window (same row/column indices):");
        for (0..nr) |i| {
            var line: std.ArrayList(u8) = .empty;
            try line.appendSlice(a, try std.fmt.allocPrint(a, "{d}: ", .{i + 1}));
            for (0..nc) |j| {
                try line.appendSlice(a, structure(r.entries[i][j], scale, options.unicode));
                try line.append(a, ' ');
            }
            try sink.line(line.items);
        }
        try sink.line(if (options.unicode) "· exact zero; ⊕/⊖ positive/negative; ›/‹ nonzero below max|entry|/8." else ". exact zero; +/- positive/negative; >/< nonzero below max|entry|/8.");
        try sink.pair("Structure scale max|entry|", scale);
    }
    try sink.pair("Element minimum", r.element_range.min);
    try sink.pair("Element maximum", r.element_range.max);
    try sink.pair("Frobenius norm", r.frobenius_norm);
    try sink.line("Singular values (descending; computed zeros distinct from threshold):");
    for (r.singular_values, 0..) |v, i| try sink.pair(try std.fmt.allocPrint(a, "  s[{d}]", .{i + 1}), v);
    try sink.line(try std.fmt.allocPrint(a, "Numerical rank: {d}/{d}; {s} tolerance", .{ r.numerical_rank, r.singular_values.len, r.rank_tolerance_source }));
    try sink.pair("Absolute rank threshold", r.rank_threshold);
    if (result.diagnostics.default_threshold_underflow) try sink.line("Default threshold rounds to binary64 zero; mathematical threshold is positive.");
    try sink.line(try std.fmt.allocPrint(a, "Computed zeros: {d}; positive below/equal threshold: {d}", .{ r.zero_singular_values, r.subthreshold_nonzero_singular_values }));
    try sink.line(try std.fmt.allocPrint(a, "Condition: {s}", .{r.condition.status}));
    try sink.pair("Condition estimate", r.condition.value);
    if (r.condition.log_value) |v| try sink.pair("Log condition", v);
    if (r.trace) |v| try sink.pair("Trace", v);
    if (r.determinant) |d| {
        try sink.line(try std.fmt.allocPrint(a, "Determinant: {s}; sign {d}", .{ d.status, d.sign }));
        try sink.pair("Log absolute determinant", d.log_abs);
        try sink.pair("Ordinary determinant", d.value);
        try sink.line("Computed factorization, not symbolic singularity or a rank test.");
    }
    if (r.eigen) |e| {
        try sink.line(try std.fmt.allocPrint(a, "Eigen: {s}; {s}", .{ e.solver, e.ordering }));
        for (e.eigenvalues, e.residuals, 0..) |z, res, i| {
            try sink.line(try std.fmt.allocPrint(a, "Eigenpair {d} (real + imag*i):", .{i + 1}));
            try sink.pair("  real", z.real);
            try sink.pair("  imag", z.imag);
            try sink.pair("  normalized residual", res);
        }
        try sink.line(e.sign_phase_note);
        try sink.line(e.basis_note);
        if (e.repeated_or_coincident) try sink.line("Repeated or numerically coincident eigenvalues: basis nonuniqueness.");
        if (result.diagnostics.eigen_residual_warning) try sink.line("Warning: normalized residual exceeds 1e-9.");
    }
    if (r.element) |e| {
        try sink.line(try std.fmt.allocPrint(a, "Exact element ({d},{d}); original source token:", .{ e.row, e.col }));
        try sink.line(try std.json.Stringify.valueAlloc(a, e.token, .{ .escape_unicode = true }));
        try sink.pair("Binary64 value", e.value);
    }
    if (result.diagnostics.input_rounds_to_zero > 0) try sink.line("Warning: nonzero source token(s) round to binary64 zero; exact tokens remain in JSON.");
    try sink.line("Entry window/display do not change science; full entries/tokens/factors in JSON.");
    try sink.line(try std.fmt.allocPrint(a, "Backend: {s}; one thread", .{result.provenance.backend}));
    return backing.dupe(u8, sink.bytes.items);
}
