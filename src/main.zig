//! Native bounded, noninteractive CSV inspection.
const std = @import("std");
const builtin = @import("builtin");
const csv = @import("input/csv.zig");
const schema = @import("input/schema.zig");
const stats = @import("science/stats.zig");
const render = @import("render.zig");
const metrics = @import("metrics.zig");
const build_options = @import("build_options");
const io_util = @import("io_util.zig");
const usage = "Usage: fanosci inspect INPUT|- [--schema PATH] [--delimiter comma|semicolon|tab] [--output-format text|json]\n" ++
    "       [--row N] [--render ascii|unicode|none] [--detail] [--width 1..240]\n" ++
    "       [--histogram-style braille|block] [--profile]\n" ++
    "       fanosci matrix INPUT|- [--input-format json|csv] [--output-format text|json]\n" ++
    "       [--rank-tol ABS] [--eigen [--symmetric]] [--element ROW,COL]\n" ++
    "       [--render ascii|unicode|none] [--width 1..240] [--profile]\n";

pub fn main(init: std.process.Init) u8 {
    run(init) catch |err| {
        var buf: [256]u8 = undefined;
        const message = std.fmt.bufPrint(&buf, "fanosci: {s}\n", .{@errorName(err)}) catch "fanosci: InternalError\n";
        io_util.writeText(init.io, std.Io.File.stderr(), message) catch {};
        if (err == error.Usage) io_util.writeText(init.io, std.Io.File.stderr(), usage) catch {};
        return exitStatus(err);
    };
    return 0;
}
fn exitStatus(err: anyerror) u8 {
    if (std.mem.startsWith(u8, @errorName(err), "Limit") or err == error.OutOfMemory) return 4;
    return switch (err) {
        error.InvalidMatrix, error.ElementOutOfRange, error.EigenRequiresSquare, error.SymmetryNotValidated => 2,
        error.NumericalFailure => 5,
        error.Usage, error.LocalPathRequired, error.InvalidUtf8, error.MissingHeader, error.InvalidHeader, error.InvalidCsv, error.BlankRecord, error.RaggedRecord, error.InvalidNumeric, error.RowOutOfRange, error.RegularFileRequired, error.InvalidSchema, error.SchemaUnknownColumn => 2,
        error.FileNotFound, error.AccessDenied, error.IsDir, error.NotDir, error.NameTooLong, error.ReadFailed, error.WriteFailed, error.InputOutput, error.FileBusy, error.SharingViolation, error.BadPathName => 3,
        error.Canceled => 130,
        else => 70,
    };
}
fn now(io: std.Io) i96 {
    return std.Io.Clock.awake.now(io).toNanoseconds();
}
pub fn detectedWidth(io: std.Io) !usize {
    const file = std.Io.File.stdout();
    if (!try file.isTty(io)) return 80;
    if (builtin.os.tag == .windows) {
        var info = std.os.windows.CONSOLE.USER_IO.GET_SCREEN_BUFFER_INFO;
        switch (try info.operate(io, file)) {
            .SUCCESS => if (info.Data.dwWindowSize.X > 0) return @min(240, @as(usize, @intCast(info.Data.dwWindowSize.X))),
            else => {},
        }
    } else if (builtin.os.tag == .linux) {
        var size: std.posix.winsize = .{ .row = 0, .col = 0, .xpixel = 0, .ypixel = 0 };
        const status = (try io.operate(.{ .device_io_control = .{ .file = file, .code = std.posix.T.IOCGWINSZ, .arg = &size } })).device_io_control;
        if (status >= 0 and size.col > 0) return @min(240, @as(usize, size.col));
    }
    return 80;
}
pub const readLocal = io_util.readLocal;
fn run(init: std.process.Init) !void {
    var allocation: metrics.Allocations = .{ .child = init.gpa };
    const a = allocation.allocator();
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, a);
    defer args.deinit();
    _ = args.skip();
    const command = args.next() orelse return error.Usage;
    if (std.mem.eql(u8, command, "--help") or std.mem.eql(u8, command, "-h")) {
        if (args.next() != null) return error.Usage;
        return io_util.writeText(init.io, std.Io.File.stdout(), usage);
    }
    if (std.mem.eql(u8, command, "--version")) {
        if (args.next() != null) return error.Usage;
        var vbuf: [128]u8 = undefined;
        const vstr = std.fmt.bufPrint(&vbuf, "fanosci {s} (Zig {s})\n", .{
            build_options.version,
            builtin.zig_version_string,
        }) catch return error.LimitOutputBytes;
        return io_util.writeText(init.io, std.Io.File.stdout(), vstr);
    }
    if (comptime build_options.matrix) {
        if (std.mem.eql(u8, command, "matrix")) return @import("matrix_cli.zig").run(init, &args, a, &allocation);
    }
    if (!std.mem.eql(u8, command, "inspect")) return error.Usage;
    const input = args.next() orelse return error.Usage;
    if (std.mem.eql(u8, input, "--help") or std.mem.eql(u8, input, "-h")) {
        if (args.next() != null) return error.Usage;
        return io_util.writeText(init.io, std.Io.File.stdout(), usage);
    }
    if (input.len == 0 or std.mem.startsWith(u8, input, "--")) return error.Usage;
    var output_json = false;
    var profile = false;
    var options: render.Options = .{};
    var metadata_path: ?[]const u8 = null;
    var delimiter: csv.Delimiter = .comma;
    var row: ?usize = null;
    var seen = std.StringHashMap(void).init(a);
    defer seen.deinit();
    var render_seen = false;
    var style_seen = false;
    while (args.next()) |option| {
        const entry = try seen.getOrPut(option);
        if (entry.found_existing) return error.Usage;
        if (std.mem.eql(u8, option, "--output-format")) {
            const format = args.next() orelse return error.Usage;
            if (std.mem.eql(u8, format, "json")) output_json = true else if (!std.mem.eql(u8, format, "text")) return error.Usage;
        } else if (std.mem.eql(u8, option, "--schema")) {
            metadata_path = args.next() orelse return error.Usage;
        } else if (std.mem.eql(u8, option, "--row")) {
            row = std.fmt.parseInt(usize, args.next() orelse return error.Usage, 10) catch return error.Usage;
            if (row.? == 0) return error.Usage;
        } else if (std.mem.eql(u8, option, "--width")) {
            options.width = std.fmt.parseInt(usize, args.next() orelse return error.Usage, 10) catch return error.Usage;
            if (options.width == 0 or options.width > 240) return error.Usage;
        } else if (std.mem.eql(u8, option, "--render")) {
            render_seen = true;
            const mode = args.next() orelse return error.Usage;
            if (std.mem.eql(u8, mode, "unicode")) options.unicode = true else if (std.mem.eql(u8, mode, "none")) options.graphical = false else if (!std.mem.eql(u8, mode, "ascii")) return error.Usage;
        } else if (std.mem.eql(u8, option, "--histogram-style")) {
            style_seen = true;
            const style = args.next() orelse return error.Usage;
            if (std.mem.eql(u8, style, "block")) options.block = true else if (!std.mem.eql(u8, style, "braille")) return error.Usage;
        } else if (std.mem.eql(u8, option, "--input-format")) {
            if (!std.mem.eql(u8, args.next() orelse return error.Usage, "csv")) return error.Usage;
        } else if (std.mem.eql(u8, option, "--delimiter")) {
            const dval = args.next() orelse return error.Usage;
            delimiter = std.meta.stringToEnum(csv.Delimiter, dval) orelse return error.Usage;
        } else if (std.mem.eql(u8, option, "--detail")) options.detail = true else if (std.mem.eql(u8, option, "--profile")) profile = true else return error.Usage;
    }
    if ((output_json and (render_seen or options.detail)) or (style_seen and !options.unicode)) return error.Usage;
    if (!output_json and !seen.contains("--width")) options.width = try detectedWidth(init.io);
    const limits: csv.Limits = .{};
    const started = now(init.io);
    var supplied: schema.Schema = .{};
    defer supplied.deinit();
    if (metadata_path) |path| {
        const bytes = readLocal(a, init.io, path, limits.metadata_bytes) catch |err| {
            if (err == error.LimitInputBytes) return error.LimitMetadataBytes;
            return err;
        };
        defer a.free(bytes);
        supplied = try schema.parse(a, bytes, limits);
    }
    const schema_done = now(init.io);
    const data = if (std.mem.eql(u8, input, "-")) try csv.readInputBytes(a, init.io, std.Io.File.stdin(), limits.input_bytes) else try readLocal(a, init.io, input, limits.input_bytes);
    defer a.free(data);
    const input_done = now(init.io);
    var table = try csv.readTableFromBytesWithDelimiter(a, data, limits, delimiter);
    defer table.deinit();
    const parse_done = now(init.io);
    var inspection = try stats.inspectWithSchema(a, table, row, limits, supplied);
    defer inspection.deinit();
    const science_done = now(init.io);
    const output = if (output_json) try stats.serializeResult(a, inspection.value, limits.output_bytes) else try render.render(a, inspection.value, options, limits.output_bytes);
    defer a.free(output);
    const encoding_done = now(init.io);
    if (output_json) {
        try std.Io.File.stdout().writeStreamingAll(init.io, output);
    } else {
        try io_util.writeText(init.io, std.Io.File.stdout(), output);
    }
    const write_done = now(init.io);
    if (profile) {
        const encoded = try std.json.Stringify.valueAlloc(a, .{
            .schema_ns = schema_done - started,
            .input_ns = input_done - schema_done,
            .parse_ns = parse_done - input_done,
            .science_ns = science_done - parse_done,
            .serialization_ns = if (output_json) encoding_done - science_done else 0,
            .format_and_render_ns = if (output_json) 0 else encoding_done - science_done,
            .write_ns = write_done - encoding_done,
            .total_operation_ns = write_done - started,
            .allocation_requests = allocation.requests,
            .requested_bytes = allocation.requested_bytes,
            .peak_live_requested_bytes = allocation.peak_bytes,
            .output_bytes = output.len,
        }, .{});
        defer a.free(encoded);
        try std.Io.File.stderr().writeStreamingAll(init.io, encoded);
        try std.Io.File.stderr().writeStreamingAll(init.io, "\n");
    }
}

