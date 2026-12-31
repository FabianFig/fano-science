//! Noninteractive registers. Every distribution consumes stored counts.
//! Metadata is escaped ASCII even in Unicode mode; no grapheme/width guesses.
const std = @import("std");
const stats = @import("science/stats.zig");
const number = @import("numeric_format.zig");
pub const Options = struct { width: usize = 80, unicode: bool = false, graphical: bool = true, detail: bool = false, block: bool = false };
pub fn level(count: usize, peak: usize, levels: usize) usize {
    return if (count == 0 or peak == 0) 0 else (count * levels + peak - 1) / peak;
}
pub fn braille(left: usize, right: usize, peak: usize) u21 {
    var bits: u8 = 0;
    const positions = [2][4]u3{ .{ 6, 2, 1, 0 }, .{ 7, 5, 4, 3 } };
    for ([_]usize{ left, right }, positions) |count, dots| {
        for (dots[0..level(count, peak, 4)]) |dot| bits |= @as(u8, 1) << dot;
    }
    return 0x2800 + @as(u21, bits);
}
pub fn marks(a: std.mem.Allocator, h: stats.Histogram, options: Options) ![]const u8 {
    if (!options.graphical) return "not drawn";
    if (!std.mem.eql(u8, h.kind, "equal_width")) return h.kind;
    var bytes: std.ArrayList(u8) = .empty;
    if (!options.unicode) {
        for (h.counts) |c| try bytes.append(a, @as(u8, @intCast(level(c, h.peak_count, 9))) + '0');
    } else if (options.block) {
        const blocks = [_]u21{ 0x00b7, 0x2581, 0x2582, 0x2583, 0x2584, 0x2585, 0x2586, 0x2587, 0x2588 };
        for (h.counts) |c| {
            var buf: [4]u8 = undefined;
            const n = try std.unicode.utf8Encode(blocks[level(c, h.peak_count, 8)], &buf);
            try bytes.appendSlice(a, buf[0..n]);
        }
    } else {
        var i: usize = 0;
        while (i < h.counts.len) : (i += 2) {
            var buf: [4]u8 = undefined;
            const n = try std.unicode.utf8Encode(braille(h.counts[i], if (i + 1 < h.counts.len) h.counts[i + 1] else 0, h.peak_count), &buf);
            try bytes.appendSlice(a, buf[0..n]);
        }
    }
    return bytes.toOwnedSlice(a);
}
const Sink = struct {
    a: std.mem.Allocator,
    bytes: std.ArrayList(u8) = .empty,
    width: usize,
    maximum: usize,
    fn line(self: *Sink, text: []const u8) !void {
        // All non-ASCII glyphs reaching this sink are controlled distribution
        // glyphs (one cell under the documented ordinary terminal convention).
        if (text.len == 0) return self.add("\n");
        var it = std.unicode.Utf8View.initUnchecked(text).iterator();
        var start: usize = 0;
        var end: usize = 0;
        var cell_count: usize = 0;
        while (it.nextCodepointSlice()) |glyph| {
            if (cell_count == self.width) {
                try self.add(text[start..end]);
                try self.add("\n");
                start = end;
                cell_count = 0;
            }
            end += glyph.len;
            cell_count += 1;
        }
        try self.add(text[start..end]);
        try self.add("\n");
    }
    fn add(self: *Sink, s: []const u8) !void {
        if (self.bytes.items.len > self.maximum or s.len > self.maximum - self.bytes.items.len) return error.LimitOutputBytes;
        try self.bytes.appendSlice(self.a, s);
    }
};
fn escaped(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    const json = try std.json.Stringify.valueAlloc(a, text, .{ .escape_unicode = true });
    return json[1 .. json.len - 1];
}
fn fmt(a: std.mem.Allocator, comptime pattern: []const u8, args: anytype) ![]const u8 {
    return std.fmt.allocPrint(a, pattern, args);
}
fn cells(s: []const u8) usize {
    return std.unicode.utf8CountCodepoints(s) catch unreachable;
}
fn tableLine(a: std.mem.Allocator, row: []const []const u8, widths: []const usize, _: bool) ![]const u8 {
    var line: std.ArrayList(u8) = .empty;
    for (row, widths, 0..) |s, w, col| {
        if (col > 0) try line.appendSlice(a, "  ");
        if (col != 0) try line.appendNTimes(a, ' ', w - cells(s));
        try line.appendSlice(a, s);
        if (col == 0) try line.appendNTimes(a, ' ', w - cells(s));
    }
    return line.toOwnedSlice(a);
}
pub fn render(backing: std.mem.Allocator, result: stats.InspectResult, options: Options, maximum: usize) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(backing);
    defer arena.deinit();
    const a = arena.allocator();
    var sink: Sink = .{ .a = a, .width = std.math.clamp(options.width, 1, 240), .maximum = maximum };
    if (sink.width < 40) {
        try sink.line("Width too narrow for scientific registers; use --width 40 or larger, or --output-format json.");
        return backing.dupe(u8, sink.bytes.items);
    }
    try sink.line(try fmt(a, "CSV inspection: {d} records, {d} fields", .{ result.results.n_rows, result.results.n_columns }));
    if (options.unicode) try sink.line("Unicode marks; metadata escaped for cell safety.");
    const rows = try a.alloc([]const []const u8, result.results.fields.len);
    const notes = try a.alloc(?[]const u8, rows.len);
    var widths = [_]usize{ 12, 5, 7, 2, 6, 2, 4, 4 };
    const headings = [_][]const u8{ "field [unit]", "valid", "missing", "q1", "median", "q3", "bins", "peak" };
    var total: usize = 0;
    for (result.results.fields, 0..) |f, i| {
        notes[i] = null;
        const label = try fmt(a, "{s} {s} [{s}]", .{ f.field_id, try escaped(a, f.name), try escaped(a, f.unit) });
        const row = try a.alloc([]const u8, 8);
        row[0] = label;
        row[1] = try fmt(a, "{d}", .{f.n_valid});
        row[2] = try fmt(a, "{d}", .{f.n_missing});
        if (std.mem.eql(u8, f.type, "float64")) {
            var group = try number.format(a, &.{ f.statistics.q1, f.statistics.median, f.statistics.q3 }, 12);
            defer group.deinit();
            for (group.strings, row[3..6]) |s, *dest| dest.* = try a.dupe(u8, s);
            notes[i] = if (group.note) |note| try a.dupe(u8, note) else null;
            row[6] = if (options.graphical) try marks(a, f.histogram, options) else "-";
            row[7] = try fmt(a, "{d}", .{f.histogram.peak_count});
        } else {
            row[3] = "-";
            row[4] = "-";
            row[5] = "-";
            row[6] = f.type;
            row[7] = "-";
        }
        rows[i] = row;
        for (row, &widths) |s, *w| w.* = @max(w.*, cells(s));
    }
    for (widths) |w| total += w;
    total += 14;
    if (!options.detail and total <= sink.width) {
        try sink.line(try tableLine(a, &headings, &widths, true));
        for (rows, result.results.fields, notes, 0..) |row, f, note, i| {
            if (options.unicode and options.block and options.graphical and i > 0) {
                // A short graph-only dotted baseline separates touching full-height
                // block rows; no full-register blank rows or wide decorative rule.
                var separator: std.ArrayList(u8) = .empty;
                for (widths[0..6]) |w| try separator.appendNTimes(a, ' ', w + 2);
                try separator.appendNTimes(a, '.', widths[6]);
                try sink.line(separator.items);
            }
            try sink.line(try tableLine(a, row, &widths, false));
            if (note) |n| try sink.line(try fmt(a, "{s} display: {s}", .{ f.field_id, n }));
        }
    } else if (!options.detail) {
        try sink.line("Compact fallback: field registers (--detail for all statistics).");
        for (rows, result.results.fields, notes) |row, f, note| {
            try sink.line(row[0]);
            try sink.line(try fmt(a, "  valid {s}; missing {s}", .{ row[1], row[2] }));
            if (std.mem.eql(u8, f.type, "float64")) {
                try sink.line(try fmt(a, "  q1 {s}; median {s}; q3 {s}", .{ row[3], row[4], row[5] }));
                if (options.graphical) try sink.line(try fmt(a, "  bins [{s}]; peak {s}", .{ row[6], row[7] }));
                if (note) |n| try sink.line(try fmt(a, "  display: {s}", .{n}));
            }
        }
    }
    for (result.results.fields) |f| {
        const numeric = std.mem.eql(u8, f.type, "float64");
        if (options.detail or !numeric) {
            try sink.line(try fmt(a, "{s} {s} [{s}] - {s}, {s}", .{ f.field_id, try escaped(a, f.name), try escaped(a, f.unit), f.type, f.type_origin }));
            try sink.line(try fmt(a, "  valid {d}/{d}; missing {d}; distinct {d}", .{ f.n_valid, f.n_total, f.n_missing, f.distinct }));
        }
        if (numeric and options.detail) {
            var group = try number.format(a, &.{ f.statistics.min, f.statistics.q1, f.statistics.median, f.statistics.q3, f.statistics.max, f.statistics.mean, f.statistics.sample_std }, 12);
            defer group.deinit();
            const keys = [_][]const u8{ "min", "q1", "median", "q3", "max", "mean", "sample SD" };
            for (keys, group.strings) |key, value| try sink.line(try fmt(a, "  {s: >9}  {s: >12}", .{ key, value }));
            if (group.note) |note| try sink.line(try fmt(a, "  display: {s}", .{note}));
            try sink.line(try fmt(a, "  histogram [{s}]; peak {d}; count normalization", .{ try marks(a, f.histogram, options), f.histogram.peak_count }));
            var counts: std.ArrayList(u8) = .empty;
            for (f.histogram.counts) |c| try counts.appendSlice(a, try fmt(a, " {d}", .{c}));
            try sink.line(try fmt(a, "  exact bin counts:{s}", .{counts.items}));
            try sink.line("  quartiles: linear (n-1)*p; sample SD: ddof=1");
            if (f.undefined.sample_std) |reason| try sink.line(try fmt(a, "  sample SD undefined: {s}", .{reason}));
        } else if (!numeric) {
            const limit = if (options.detail) f.categories.items.len else @min(f.categories.items.len, 3);
            var omitted = f.categories.omitted_observations;
            for (f.categories.items[limit..]) |item| omitted += item.count;
            for (f.categories.items[0..limit]) |item| try sink.line(try fmt(a, "  {d}/{d}  \"{s}\"", .{ item.count, f.n_valid, try escaped(a, item.value) }));
            const omitted_categories = f.categories.omitted_categories + f.categories.items.len - limit;
            if (omitted_categories > 0) try sink.line(try fmt(a, "  omitted: {d} categories, {d} observations", .{ omitted_categories, omitted }));
        }
    }
    if (result.results.row) |row| {
        try sink.line(try fmt(a, "Exact logical data record {d}:", .{row.logical_record}));
        for (row.fields) |f| {
            try sink.line(try fmt(a, "{s} {s} [{s}]: {s}, {s}", .{ f.field_id, try escaped(a, f.name), try escaped(a, f.unit), f.type, f.status }));
            try sink.line(try fmt(a, "  token \"{s}\"", .{try escaped(a, f.token)}));
            const value = if (f.value == .float) try number.scalar(a, f.value.float) else try std.json.Stringify.valueAlloc(a, f.value, .{ .escape_unicode = true });
            try sink.line(try fmt(a, "  value {s}", .{value}));
        }
    }
    if (options.graphical) try sink.line(if (!options.unicode) "Bins: digits 0..9 = ceil(9*count/peak); 0=empty." else if (options.block) "Blocks: dot=0; 8 heights=ceil(8*count/peak); dotted row separators." else "Braille: 2 bins/cell; each half 0..4 dots bottom-up; ceil(4*count/peak).");
    try sink.line("Histograms: counts, per-field stored range/peak; missing excluded.");
    try sink.line("Display is rounded; JSON/--row retains exact tokens and binary64 values.");
    for (result.warnings) |warning| try sink.line(try fmt(a, "{s} {s}: {s}", .{ warning.field_id, warning.code, warning.message }));
    if (options.detail) try sink.line(try fmt(a, "Source SHA-256: {s}", .{result.inputs.sha256}));
    return backing.dupe(u8, sink.bytes.items);
}
