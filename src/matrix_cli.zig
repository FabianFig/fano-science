const std = @import("std");
const app = @import("main.zig");
const csv = @import("input/csv.zig");
const input = @import("matrix_input.zig");
const science = @import("matrix_science.zig");
const backend = @import("matrix_backend.zig");
const render = @import("matrix_render.zig");
const codec = @import("matrix_json.zig");
const metrics = @import("metrics.zig");
fn now(io: std.Io) i96 {
    return std.Io.Clock.awake.now(io).toNanoseconds();
}
pub fn run(init: std.process.Init, args: *std.process.Args.Iterator, a: std.mem.Allocator, allocation: *metrics.Allocations) !void {
    const path = args.next() orelse return error.Usage;
    if (path.len == 0 or std.mem.startsWith(u8, path, "--")) return error.Usage;
    var opts: science.Options = .{};
    var view: @import("render.zig").Options = .{};
    var is_csv = false;
    var json = false;
    var profile = false;
    var render_seen = false;
    var seen = std.StringHashMap(void).init(a);
    defer seen.deinit();
    while (args.next()) |arg| {
        const e = try seen.getOrPut(arg);
        if (e.found_existing) return error.Usage;
        if (std.mem.eql(u8, arg, "--eigen")) opts.eigen = true else if (std.mem.eql(u8, arg, "--symmetric")) opts.symmetric = true else if (std.mem.eql(u8, arg, "--profile")) profile = true else if (std.mem.eql(u8, arg, "--rank-tol")) {
            opts.rank_tol = std.fmt.parseFloat(f64, args.next() orelse return error.Usage) catch return error.Usage;
            if (!std.math.isFinite(opts.rank_tol.?) or opts.rank_tol.? < 0) return error.Usage;
        } else if (std.mem.eql(u8, arg, "--element")) {
            const spec = args.next() orelse return error.Usage;
            var parts = std.mem.splitScalar(u8, spec, ',');
            const r = std.fmt.parseInt(usize, parts.next().?, 10) catch return error.Usage;
            const c = std.fmt.parseInt(usize, parts.next() orelse return error.Usage, 10) catch return error.Usage;
            if (r == 0 or c == 0 or parts.next() != null) return error.Usage;
            opts.element = .{ r, c };
        } else if (std.mem.eql(u8, arg, "--input-format")) {
            const f = args.next() orelse return error.Usage;
            if (std.mem.eql(u8, f, "csv")) is_csv = true else if (!std.mem.eql(u8, f, "json")) return error.Usage;
        } else if (std.mem.eql(u8, arg, "--output-format")) {
            const f = args.next() orelse return error.Usage;
            if (std.mem.eql(u8, f, "json")) json = true else if (!std.mem.eql(u8, f, "text")) return error.Usage;
        } else if (std.mem.eql(u8, arg, "--width")) {
            view.width = std.fmt.parseInt(usize, args.next() orelse return error.Usage, 10) catch return error.Usage;
            if (view.width == 0 or view.width > 240) return error.Usage;
        } else if (std.mem.eql(u8, arg, "--render")) {
            render_seen = true;
            const f = args.next() orelse return error.Usage;
            if (std.mem.eql(u8, f, "unicode")) view.unicode = true else if (std.mem.eql(u8, f, "none")) view.graphical = false else if (!std.mem.eql(u8, f, "ascii")) return error.Usage;
        } else return error.Usage;
    }
    if ((json and render_seen) or (opts.symmetric and !opts.eigen)) return error.Usage;
    if (!json and !seen.contains("--width")) view.width = try app.detectedWidth(init.io);
    const limits: csv.Limits = .{};
    const started = now(init.io);
    const data = if (std.mem.eql(u8, path, "-")) try csv.readInputBytes(a, init.io, std.Io.File.stdin(), limits.input_bytes) else try app.readLocal(a, init.io, path, limits.input_bytes);
    defer a.free(data);
    const consumed = now(init.io);
    var source = try input.parse(a, data, is_csv, limits);
    defer source.deinit();
    const parsed = now(init.io);
    try backend.check(backend.fano_backend_init());
    const initialized = now(init.io);
    var result = try science.investigate(a, source, opts, init.io);
    defer result.deinit();
    const computed = now(init.io);
    const output = if (json) try codec.encode(a, result.value, limits.output_bytes) else try render.render(a, result.value, view, limits.output_bytes);
    defer a.free(output);
    const encoded = now(init.io);
    if (json) {
        try std.Io.File.stdout().writeStreamingAll(init.io, output);
    } else {
        try @import("io_util.zig").writeText(init.io, std.Io.File.stdout(), output);
    }
    const written = now(init.io);
    if (profile) {
        const p = try std.json.Stringify.valueAlloc(a, .{ .input_ns = consumed - started, .parse_ns = parsed - consumed, .backend_init_ns = initialized - parsed, .decomposition_ns = result.backend_ns, .postprocess_ns = result.post_ns, .science_ns = computed - initialized, .serialization_ns = if (json) encoded - computed else 0, .format_and_render_ns = if (json) 0 else encoded - computed, .write_ns = written - encoded, .total_operation_ns = written - started, .allocation_requests = allocation.requests, .peak_live_requested_bytes = allocation.peak_bytes, .requested_bytes = allocation.requested_bytes, .output_bytes = output.len }, .{});
        defer a.free(p);
        try std.Io.File.stderr().writeStreamingAll(init.io, p);
        try std.Io.File.stderr().writeStreamingAll(init.io, "\n");
    }
}
