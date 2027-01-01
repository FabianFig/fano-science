const std = @import("std");
const csv = @import("input/csv.zig");
const stats = @import("science/stats.zig");
const schema = @import("input/schema.zig");
const display = @import("numeric_format.zig");
const presentation = @import("render.zig");
const io_util = @import("io_util.zig");
const t = std.testing;
const fixture = "label,x,missing,id\r\n\"a,\"\"b\"\"\r\nline\",1,,001\r\n雪,2,,002\r\nc,3,,003\r\nd,4,,004\r\n";

fn exercise(a: std.mem.Allocator) !void {
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(a);
    try source.appendSlice(a, fixture);
    var table = try csv.readTableFromBytes(a, source.items, .{});
    defer table.deinit();
    source.deinit(a);
    source = .empty;
    try t.expectEqual(@as(usize, 4), table.n_rows);
    try t.expectEqualStrings("a,\"b\"\r\nline", try table.at(0, 0));
    try t.expectEqualStrings("4", try table.at(3, 1));
    try t.expectError(error.TableIndex, table.at(4, 0));
    try t.expectError(error.TableIndex, table.at(0, 4));
    var result = try stats.inspectTable(a, table, 1, .{});
    defer result.deinit();
    // Reuse workspace after inspectTable returns: histogram/warnings must survive.
    const churn = try a.alloc(u8, 8192);
    defer a.free(churn);
    @memset(churn, 0xa5);
    try t.expectEqualStrings("identifier_preserved", result.value.warnings[0].code);
    const f = result.value.results.fields[1];
    try t.expectEqual(@as(?f64, 2.5), f.statistics.mean);
    try t.expectEqual(@as(?f64, 1.75), f.statistics.q1);
    try t.expectEqual(@as(?f64, 3.25), f.statistics.q3);
    try t.expectApproxEqRel(@sqrt(@as(f64, 5) / 3), f.statistics.sample_std.?, 1e-15);
    var sum: usize = 0;
    for (f.histogram.counts) |c| sum += c;
    try t.expectEqual(@as(usize, 4), sum);
    try t.expectEqual(@as(usize, 4), result.value.results.fields[2].n_missing);
    const encoded = try stats.serializeResult(a, result.value, 65536);
    defer a.free(encoded);
    var parsed = try std.json.parseFromSlice(std.json.Value, a, encoded, .{});
    defer parsed.deinit();
    try t.expectEqualStrings("native-l01-1", parsed.value.object.get("schema_version").?.string);
}

fn schemaFlow(a: std.mem.Allocator) !void {
    var meta = try schema.parse(a, "{\"schema_version\":\"draft-1\",\"columns\":{\"x\":{\"type\":\"float64\",\"unit\":\"m\\u00b2\",\"missing_tokens\":[\"NA\"]},\"id\":{\"type\":\"string\"},\"empty\":{\"type\":\"float64\"}}}", .{});
    defer meta.deinit();
    var table = try csv.readTableFromBytes(a, "id,x,empty\n001,1,\n002,NA,\n003,3,", .{});
    defer table.deinit();
    var result = try stats.inspectWithSchema(a, table, 2, .{}, meta);
    defer result.deinit();
    meta.deinit(); // Result copies schema metadata, it does not borrow it.
    try t.expectEqualStrings("m²", result.value.results.fields[1].unit);
    try t.expectEqual(@as(usize, 1), result.value.results.fields[1].n_missing);
    try t.expectEqual(@as(?f64, 2), result.value.results.fields[1].statistics.mean);
    try t.expectEqualStrings("empty", result.value.results.fields[2].histogram.kind);
    try t.expect(result.value.results.row.?.fields[1].value == .null);
    const before = try stats.serializeResult(a, result.value, 65536);
    defer a.free(before);
    const text = try presentation.render(a, result.value, .{ .unicode = true, .detail = true }, 65536);
    defer a.free(text);
    const after = try stats.serializeResult(a, result.value, 65536);
    defer a.free(after);
    try t.expectEqualStrings(before, after);
    try t.expect(std.mem.indexOf(u8, text, "m\\u00b2") != null);
}
test "schema ownership, declared population and renderer invariance" {
    try schemaFlow(t.allocator);
}
test "allocation failures through schema, scientific result and renderer" {
    try t.checkAllAllocationFailures(t.allocator, schemaFlow, .{});
}
test "schema syntax, duplicates and preparse limits" {
    for ([_][]const u8{
        "{\"schema_version\":\"draft-1\",\"columns\":{},\"columns\":{}}",
        "{\"schema_version\":\"draft-1\",\"columns\":{\"x\":{\"type\":\"float64\",\"missing_tokens\":[\"NA\",\"NA\"]}}}",
        "{\"schema_version\":\"draft-1\",\"columns\":{\"x\":{\"type\":\"float32\"}}}",
        "{\"schema_version\":\"draft-1\",\"columns\":NaN}",
        "{\"schema_version\":\"draft-1\",\"columns\":{\"x\":{\"type\":\"float64\",\"unit\":\"\"}}}",
    }) |text| try t.expectError(error.InvalidSchema, schema.parse(t.allocator, text, .{}));
    try t.expectError(error.LimitMetadataBytes, schema.parse(t.allocator, "{}", .{ .metadata_bytes = 1 }));
    try t.expectError(error.LimitMetadataDepth, schema.parse(t.allocator, "[[[]]]", .{ .depth = 2 }));
}
test "declared integer rounding uses exact binary64 integer, not display text" {
    var meta = try schema.parse(t.allocator, "{\"schema_version\":\"draft-1\",\"columns\":{\"x\":{\"type\":\"float64\"}}}", .{});
    defer meta.deinit();
    for ([_][]const u8{ "x\n1267650600228229401496703205376", "x\n1267650600228229400000000000000" }, 0..) |data, expected| {
        var table = try csv.readTableFromBytes(t.allocator, data, .{});
        defer table.deinit();
        var result = try stats.inspectWithSchema(t.allocator, table, 1, .{}, meta);
        defer result.deinit();
        try t.expectEqual(expected, result.value.warnings.len);
    }
}
test "independent scalar round trips and bounded group distinctions" {
    const values = [_]f64{ 0, -0.0, 1e-310, 1e-308, 1e308, 1.000001, 1.000002, 1.000003, 1.000004 };
    for (values) |v| {
        const text = try display.scalar(t.allocator, v);
        defer t.allocator.free(text);
        const back = try std.fmt.parseFloat(f64, text);
        try t.expectEqual(@as(u64, @bitCast(v)), @as(u64, @bitCast(back)));
    }
    var close = try display.format(t.allocator, &.{ 1.000001, 1.000002, 1.000003, 1.000004 }, 12);
    defer close.deinit();
    try t.expect(close.kind != .reduced);
    for (close.strings, 0..) |s, i| {
        try t.expect(s.len <= 12);
        for (close.strings[0..i]) |prev| try t.expect(!std.mem.eql(u8, s, prev));
    }
    var offset = try display.format(t.allocator, &.{ 1e12 + 0.0002, 1e12 + 0.0005 }, 9);
    defer offset.deinit();
    try t.expectEqual(display.Kind.offset, offset.kind);
    try t.expect(offset.offset != null and offset.note != null);
    var scaled = try display.format(t.allocator, &.{ 1e15, 2e15 }, 3);
    defer scaled.deinit();
    try t.expectEqual(display.Kind.scaled, scaled.kind);
    try t.expect(scaled.scale != null and scaled.note != null);
    var tiny = try display.format(t.allocator, &.{ 1e-310, 1e-308, 1e308, -0.0, 0.0 }, 24);
    defer tiny.deinit();
    try t.expect(tiny.kind != .reduced);
    for (tiny.strings[0..3]) |s| try t.expect((try std.fmt.parseFloat(f64, s)) != 0);
    var reduced = try display.format(t.allocator, &.{ 1e-310, -1e308 }, 1);
    defer reduced.deinit();
    try t.expectEqual(display.Kind.reduced, reduced.kind);
    try t.expect(reduced.note != null);
    for (reduced.strings) |s| try t.expect(s.len <= 1 and !std.mem.eql(u8, s, "0"));
}
test "physical Braille dots, zero separation and monotone quantization" {
    try t.expectEqual(@as(u21, 0x2800), presentation.braille(0, 0, 4));
    try t.expectEqual(@as(u21, 0x2840), presentation.braille(1, 0, 4));
    try t.expectEqual(@as(u21, 0x2880), presentation.braille(0, 1, 4));
    try t.expectEqual(@as(u21, 0x2844), presentation.braille(2, 0, 4));
    try t.expectEqual(@as(u21, 0x2846), presentation.braille(3, 0, 4));
    try t.expectEqual(@as(u21, 0x2847), presentation.braille(4, 0, 4));
    try t.expectEqual(@as(u21, 0x28ff), presentation.braille(4, 4, 4));
    var previous: usize = 0;
    for (0..101) |count| {
        const q = presentation.level(count, 100, 4);
        try t.expect(q >= previous and q <= 4);
        if (count > 0) try t.expect(q > 0);
        previous = q;
    }
}
test "representable extreme/tiny populations independently known" {
    for ([_][]const u8{ "x\n1e308\n1e308", "x\n1e308\n-1e308", "x\n1e-200\n2e-200", "x\n1e-310\n2e-310" }) |data| {
        var table = try csv.readTableFromBytes(t.allocator, data, .{});
        defer table.deinit();
        var result = try stats.inspectTable(t.allocator, table, null, .{});
        defer result.deinit();
        const f = result.value.results.fields[0];
        try t.expect(std.math.isFinite(f.statistics.mean.?));
        try t.expect(std.math.isFinite(f.statistics.sample_std.?));
        if (f.statistics.min != f.statistics.max) try t.expect(f.statistics.sample_std.? > 0);
    }
}
test "exact mean retains a tiny residual after extreme cancellation" {
    for ([_][]const u8{ "x\n1e308\n1e-310\n-1e308", "x\n1e308\n-1e-100\n1e-310\n1e-100\n-1e308" }) |data| {
        var table = try csv.readTableFromBytes(t.allocator, data, .{});
        defer table.deinit();
        var result = try stats.inspectTable(t.allocator, table, null, .{});
        defer result.deinit();
        const expected = @as(f64, 1e-310) / @as(f64, @floatFromInt(table.n_rows));
        const actual = result.value.results.fields[0].statistics.mean.?;
        try t.expect(actual != 0);
        try t.expect(@abs(actual - expected) <= 1e-323);
    }
}

test "statistics, checked row-major indexing, JSON and result lifetime" {
    try exercise(t.allocator);
}
test "every allocation failure in CSV-to-JSON unwinds ownership" {
    try t.checkAllAllocationFailures(t.allocator, exercise, .{});
}
fn malformed(a: std.mem.Allocator) !void {
    var table = csv.readTableFromBytes(a, "a,b\n1,\"unterminated", .{}) catch |err| {
        if (err == error.InvalidCsv) return;
        return err;
    };
    defer table.deinit();
    return error.ExpectedMalformedRejection;
}
test "malformed partial table allocation failures" {
    try t.checkAllAllocationFailures(t.allocator, malformed, .{});
}
test "limits at parser admission" {
    try t.expectError(error.LimitInputBytes, csv.readTableFromBytes(t.allocator, "a\n1\n", .{ .input_bytes = 3 }));
    try t.expectError(error.LimitRows, csv.readTableFromBytes(t.allocator, "a\n1\n2\n", .{ .rows = 1 }));
    try t.expectError(error.LimitColumns, csv.readTableFromBytes(t.allocator, "a,b\n1,2", .{ .columns = 1 }));
    try t.expectError(error.LimitCells, csv.readTableFromBytes(t.allocator, "a,b\n1,2", .{ .cells = 1 }));
    try t.expectError(error.LimitFieldChars, csv.readTableFromBytes(t.allocator, "a\n雪雪", .{ .field_chars = 1 }));
    try t.expectError(error.LimitAllocation, csv.readTableFromBytes(t.allocator, "a\n1", .{ .allocation_bytes = 20 }));
    var table = try csv.readTableFromBytes(t.allocator, "a\n雪雪", .{ .field_chars = 2 });
    defer table.deinit();
    try t.expectEqualStrings("雪雪", try table.at(0, 0));
    try t.expectEqual(@as(usize, 4 * 8 + 256 + 4 + 64 + 192 + 8), table.allocation_estimate);
}
test "malformed CSV and headers" {
    try t.expectError(error.InvalidHeader, csv.readTableFromBytes(t.allocator, "\xc2\xa0\n1", .{}));
    const cases = .{ .{ "a,a\n1,2", error.InvalidHeader }, .{ "a\n\n", error.BlankRecord }, .{ "a,b\n1", error.RaggedRecord }, .{ "a\nx\"y", error.InvalidCsv }, .{ "a\n\"x\"y", error.InvalidCsv }, .{ "a\n\"x", error.InvalidCsv }, .{ "a\n\xff", error.InvalidUtf8 } };
    inline for (cases) |c| try t.expectError(c[1], csv.readTableFromBytes(t.allocator, c[0], .{}));
}
test "classification and identifiers" {
    try t.expect((try csv.classifyToken("001")).protected);
    try t.expect((try csv.classifyToken("9007199254740993")).protected);
    try t.expect(!(try csv.classifyToken("9007199254740992")).protected);
    try t.expectEqual(csv.TokenClass.nonfinite, (try csv.classifyToken("NaN")).class);
    try t.expectEqual(csv.TokenClass.nonfinite, (try csv.classifyToken("1e999")).class);
    try t.expectEqual(csv.TokenClass.underflow, (try csv.classifyToken("1e-999")).class);
    try t.expectEqual(csv.TokenClass.text, (try csv.classifyToken("   ")).class);
}
test "output rejection, singleton and numerical failure" {
    var table = try csv.readTableFromBytes(t.allocator, "x\n7", .{});
    defer table.deinit();
    var result = try stats.inspectTable(t.allocator, table, null, .{});
    defer result.deinit();
    try t.expectEqual(@as(?f64, null), result.value.results.fields[0].statistics.sample_std);
    try t.expectEqualStrings("constant", result.value.results.fields[0].histogram.kind);
    try t.expectError(error.LimitOutputBytes, stats.serializeResult(t.allocator, result.value, 10));
    for ([_][]const u8{ "x\n1.7e308\n-1.7e308", "x\n1.0\n1.0000000000000002" }) |data| {
        var extreme = try csv.readTableFromBytes(t.allocator, data, .{});
        defer extreme.deinit();
        try t.expectError(error.NumericalFailure, stats.inspectTable(t.allocator, extreme, null, .{}));
    }
}
test "S03.1 UTF-8 to UTF-16 chunk transcoding preserves BMP, Arabic, CJK, and surrogate pairs" {
    const sample = "Aσ₁−λ₂×10² μm °C █▁ 雪 تجربة \u{1D434}\u{1F642}";
    var expected: std.ArrayList(u16) = .empty;
    defer expected.deinit(t.allocator);
    // Reference UTF-16LE encoding
    var it = std.unicode.Utf8View.initUnchecked(sample).iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp <= 0xFFFF) {
            try expected.append(t.allocator, @intCast(cp));
        } else {
            const u = cp - 0x10000;
            try expected.append(t.allocator, @intCast(0xD800 + (u >> 10)));
            try expected.append(t.allocator, @intCast(0xDC00 + (u & 0x3FF)));
        }
    }
    // Transcode using a deliberately tiny buffer (3 u16s) to stress chunk boundaries & surrogate pairs
    var got: std.ArrayList(u16) = .empty;
    defer got.deinit(t.allocator);
    var tiny: [3]u16 = undefined;
    var off: usize = 0;
    while (off < sample.len) {
        const ch = io_util.encodeUtf16Chunk(sample[off..], &tiny);
        try t.expect(ch.in_used > 0 and ch.out_len > 0 and ch.out_len <= tiny.len);
        try got.appendSlice(t.allocator, tiny[0..ch.out_len]);
        off += ch.in_used;
    }
    try t.expectEqualSlices(u16, expected.items, got.items);

    // Ensure a 1-unit buffer never splits a non-BMP surrogate pair
    var single: [1]u16 = undefined;
    const sp = io_util.encodeUtf16Chunk("\u{1D434}", &single);
    try t.expectEqual(@as(usize, 0), sp.in_used);
    try t.expectEqual(@as(usize, 0), sp.out_len);

    // Ensure invalid UTF-8 stops cleanly without advancing
    var out_bad: [8]u16 = undefined;
    const bad = io_util.encodeUtf16Chunk("\xff\xfe", &out_bad);
    try t.expectEqual(@as(usize, 0), bad.in_used);
    try t.expectEqual(@as(usize, 0), bad.out_len);

    // Ensure truncated UTF-8, overlong encoding, and lone surrogate stop cleanly
    for ([_][]const u8{ "\xe2\x88", "\xf0\x9d\x90", "\xc0\xaf", "\xed\xa0\x80", "\x80" }) |invalid_bytes| {
        const res = io_util.encodeUtf16Chunk(invalid_bytes, &out_bad);
        try t.expectEqual(@as(usize, 0), res.in_used);
        try t.expectEqual(@as(usize, 0), res.out_len);
    }

    // Empty input & zero-capacity output buffer
    const empty_res = io_util.encodeUtf16Chunk("", &out_bad);
    try t.expectEqual(@as(usize, 0), empty_res.in_used);
    try t.expectEqual(@as(usize, 0), empty_res.out_len);
    var zero_buf: [0]u16 = .{};
    const zcap_res = io_util.encodeUtf16Chunk("A", &zero_buf);
    try t.expectEqual(@as(usize, 0), zcap_res.in_used);
    try t.expectEqual(@as(usize, 0), zcap_res.out_len);

    // Embedded NUL is encoded verbatim with exact length
    const with_nul = "a\x00雪\x00b";
    var nul_buf: [8]u16 = undefined;
    const nr = io_util.encodeUtf16Chunk(with_nul, &nul_buf);
    try t.expectEqual(with_nul.len, nr.in_used);
    try t.expectEqualSlices(u16, &.{ 'a', 0, 0x96EA, 0, 'b' }, nul_buf[0..nr.out_len]);
}

test "S03.1 writeUtf16Stream handles partial writes, untouched failure fallback, and post-write failure" {
    const Sink = struct {
        mode: enum { partial_ok, fail_first, fail_after_partial, fail_second_chunk, bogus_count, api_error, bogus_first },
        calls: usize = 0,
        max_step: usize = 2,
        out: std.ArrayList(u16) = .empty,
        a: std.mem.Allocator,

        fn write(self: *@This(), chunk: []const u16) error{WriteFailed}!usize {
            self.calls += 1;
            switch (self.mode) {
                .api_error => return error.WriteFailed,
                .bogus_first => return chunk.len + 1,
                .partial_ok => {
                    const take = @min(self.max_step, chunk.len);
                    self.out.appendSlice(self.a, chunk[0..take]) catch return 0;
                    return take;
                },
                .fail_first => return 0,
                .fail_after_partial => {
                    if (self.calls == 1) {
                        const take = @min(@as(usize, 2), chunk.len);
                        self.out.appendSlice(self.a, chunk[0..take]) catch return 0;
                        return take;
                    }
                    return 0;
                },
                .fail_second_chunk => {
                    if (self.calls == 1) {
                        self.out.appendSlice(self.a, chunk) catch return 0;
                        return chunk.len;
                    }
                    return 0;
                },
                .bogus_count => {
                    if (self.calls == 1) {
                        self.out.appendSlice(self.a, chunk[0..1]) catch return 0;
                        return 1;
                    }
                    return chunk.len + 1;
                },
            }
        }
    };

    const msg = "A\u{1D434}\x00雪B";
    var buf: [3]u16 = undefined;

    // The API may split a surrogate pair; retry from the next code unit exactly.
    var s1: Sink = .{ .mode = .partial_ok, .a = t.allocator };
    defer s1.out.deinit(t.allocator);
    try t.expect(try io_util.writeUtf16Stream(msg, &buf, &s1, Sink.write));
    try t.expectEqualSlices(u16, &.{ 'A', 0xD835, 0xDC34, 0, 0x96EA, 'B' }, s1.out.items);
    try t.expect(s1.calls >= 3);

    // Failure before any output returns false (safe raw fallback)
    var s2: Sink = .{ .mode = .fail_first, .a = t.allocator };
    defer s2.out.deinit(t.allocator);
    try t.expect(!(try io_util.writeUtf16Stream(msg, &buf, &s2, Sink.write)));
    try t.expectEqual(@as(usize, 0), s2.out.items.len);

    // Failure after partial write returns error.WriteFailed (no duplicate fallback!)
    var s3: Sink = .{ .mode = .fail_after_partial, .a = t.allocator };
    defer s3.out.deinit(t.allocator);
    try t.expectError(error.WriteFailed, io_util.writeUtf16Stream(msg, &buf, &s3, Sink.write));

    // Failure on second chunk returns error.WriteFailed (no mixed UTF-16/UTF-8!)
    var s4: Sink = .{ .mode = .fail_second_chunk, .a = t.allocator };
    defer s4.out.deinit(t.allocator);
    try t.expectError(error.WriteFailed, io_util.writeUtf16Stream(msg, &buf, &s4, Sink.write));

    // Bogus written count > rem.len returns error.WriteFailed
    var s5: Sink = .{ .mode = .bogus_count, .a = t.allocator };
    defer s5.out.deinit(t.allocator);
    try t.expectError(error.WriteFailed, io_util.writeUtf16Stream(msg, &buf, &s5, Sink.write));

    // Empty input returns true without invoking write_fn
    var s6: Sink = .{ .mode = .fail_first, .a = t.allocator };
    defer s6.out.deinit(t.allocator);
    try t.expect(try io_util.writeUtf16Stream("", &buf, &s6, Sink.write));
    try t.expectEqual(@as(usize, 0), s6.calls);

    for ([_]Sink{ .{ .mode = .api_error, .a = t.allocator }, .{ .mode = .bogus_first, .a = t.allocator } }) |initial| {
        var sink = initial;
        defer sink.out.deinit(t.allocator);
        try t.expectError(error.WriteFailed, io_util.writeUtf16Stream(msg, &buf, &sink, Sink.write));
    }
    var s7: Sink = .{ .mode = .partial_ok, .max_step = 1, .a = t.allocator };
    defer s7.out.deinit(t.allocator);
    var large: [4096]u16 = undefined;
    const tail = "\u{1F642}雪\x00";
    var boundary: [4095 + tail.len]u8 = @splat('a');
    @memcpy(boundary[4095..], tail);
    try t.expect(try io_util.writeUtf16Stream(&boundary, &large, &s7, Sink.write));
    try t.expectEqual(@as(usize, 4099), s7.out.items.len);
    try t.expectEqualSlices(u16, &.{ 0xD83D, 0xDE42, 0x96EA, 0 }, s7.out.items[4095..]);
}

test "csv delimiters comma semicolon tab and token preservation" {
    const a = std.testing.allocator;
    var t_semi = try csv.readTableFromBytesWithDelimiter(a, "a;\"b;c\"\r\n1.50;\"x\"\"y\"\r\n2.00;\r\n", .{}, .semicolon);
    defer t_semi.deinit();
    try std.testing.expectEqual(@as(usize, 2), t_semi.n_rows);
    try std.testing.expectEqualStrings("b;c", t_semi.names[1]);
    try std.testing.expectEqualStrings("1.50", try t_semi.at(0, 0));
    try std.testing.expectEqualStrings("x\"y", try t_semi.at(0, 1));
    try std.testing.expectEqualStrings("", try t_semi.at(1, 1));

    var t_tab = try csv.readTableFromBytesWithDelimiter(a, "α\tβ\n10\t20\n", .{}, .tab);
    defer t_tab.deinit();
    try std.testing.expectEqual(@as(usize, 1), t_tab.n_rows);
    try std.testing.expectEqualStrings("α", t_tab.names[0]);
    try std.testing.expectEqualStrings("20", try t_tab.at(0, 1));

    var t_def = try csv.readTableFromBytes(a, "x,y\n1,2\n", .{});
    defer t_def.deinit();
    try std.testing.expectEqualStrings("2", try t_def.at(0, 1));

    try std.testing.expectError(error.RaggedRecord, csv.readTableFromBytesWithDelimiter(a, "a;b\n1;2;3\n", .{}, .semicolon));
    try std.testing.expectError(error.InvalidCsv, csv.readTableFromBytesWithDelimiter(a, "a;b\n\"unterminated;2\n", .{}, .semicolon));
}
