//! Isolated L03 executable. Existing qualified L01/L02 commands stay untouched.
const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const input = @import("matrix_input.zig");
const science = @import("matrix_science.zig");
const backend = @import("matrix_backend.zig");
const io_util = @import("io_util.zig");
const csv = @import("input/csv.zig");
const schema = @import("input/schema.zig");
const codec = @import("matrix_json.zig");
const figure = @import("graphics/figure.zig");
const layout = @import("graphics/layout.zig");
const fonts = @import("graphics/fonts.zig");
const exporter = @import("graphics/export.zig");
const pdf = @import("graphics/pdf.zig");
const specimen = @import("graphics/specimen.zig");
const color = @import("graphics/color.zig");
const cmap = @import("graphics/colormap.zig");
const stats_sci = @import("graphics/stats_science.zig");
const stats_layout = @import("graphics/stats_layout.zig");
const fields_sci = @import("graphics/fields_science.zig");
const fields_layout = @import("graphics/fields_layout.zig");
const telem_sci = @import("graphics/telemetry_science.zig");
const telem_layout = @import("graphics/telemetry_layout.zig");
const img_sci = @import("graphics/image_science.zig");
const img_layout = @import("graphics/image_layout.zig");
const tproto = @import("graphics/terminal_proto.zig");
const tgeom = @import("graphics/terminal_geom.zig");
const tsize = @import("graphics/terminal_size.zig");
const session_mod = @import("graphics/session.zig");
const sem_meta = @import("graphics/semantic_meta.zig");
const metrics = @import("graphics/allocations.zig");
const usage = "Usage: fanosci-figure matrix INPUT|- --figure transformation|typography-specimen [--inline kitty|iterm2] --export NEW.svg|NEW.png|NEW.pdf\n" ++
    "       fanosci-figure stats INPUT.csv|- --figure distribution|scatter|atlas [--inline kitty|iterm2] --export NEW.svg|NEW.png|NEW.pdf\n" ++
    "       fanosci-figure field INPUT.json|- --figure contour|phase|field-atlas [--inline kitty|iterm2] --export NEW.svg|NEW.png|NEW.pdf\n" ++
    "       fanosci-figure telemetry INPUT.jsonl|- --figure training-curve|sweep-atlas|solver-trace [--register] [--no-color] [--inline kitty|iterm2] [--export NEW.svg|NEW.png|NEW.pdf]\n" ++
    "       fanosci-figure telemetry INPUT.jsonl|- --register [--no-color] [--up-to-step N] [--max-records N] [--ema ALPHA]\n" ++
    "       fanosci-figure image INPUT.json|- --figure image-atlas|segmentation|image-compare [--stretch linear|percentile|log10|asinh] [--colormap sequential|diverging|cyclic|mono] [--inline kitty|iterm2] [--export NEW.svg|NEW.png|NEW.pdf]\n" ++
    "       fanosci-figure specimen [--width-mm 85|180] [--treatment mono|color] [--inline kitty|iterm2] [--export NEW.svg|NEW.png|NEW.pdf]\n" ++
    "       fanosci-figure colormap-specimen [--width-mm 85|180] [--treatment mono|color] [--inline kitty|iterm2] [--export NEW.svg|NEW.png|NEW.pdf]\n" ++
    "       fanosci-figure session [--font-dir PATH]  (newline-delimited JSON interactive session over stdin/stdout)\n" ++
    "       fanosci-figure delete --inline kitty (--image-id N [--placement-id M] | --all) [--hide-only] [--quiet 0|1|2]\n" ++
    "       fanosci-figure --help | -h | --version\n" ++
    "  [--input-format json|csv] [--eigen [--symmetric]] [--rank-tol ABS]\n" ++
    "  [--x COL] [--y COL] [--group COL] [--schema PATH] [--delimiter comma|semicolon|tab] [--max-points N] [--scale linear|log10|symlog] [--linthresh VAL] [--no-fit]\n" ++
    "  --no-fit hides the scatter plot's OLS reference line and retains all fit statistics (--no-ols is also accepted).\n" ++
    "  [--up-to-step N] [--max-records N] [--ema ALPHA] [--y-scale linear|log10|symlog]\n" ++
    "  [--composition publication|engraving|terminal|narrow] [--width-mm 85|180]\n" ++
    "  [--image-width-px 240..4096] [--background light|dark|transparent]\n" ++
    "  [--treatment mono|color] [--transparent-ink dark|light] [--title TEXT]\n" ++
    "  [--svg-text hybrid|outline|text] [--scene NEW.json] [--receipt NEW.json] [--semantic-meta NEW.json] [--font-dir PATH] [--profile] [--repeat 1..100]\n" ++
    "  [--fit-viewport [--geometry COLSxROWS] [--cell-px WxH] [--max-cols N] [--max-rows N] [--margin-rows N] [--allow-upscale]]\n" ++
    "  [--cursor-mode legacy|preserve|reserve-before|wezterm-reserve|conpty-reserve]\n" ++
    "  [--image-id N] [--placement-id N] [--quiet 0|1|2]  (Kitty only; defaults: i=1,p=1,q=2)\n" ++
    "Note: --fit-viewport requires --inline kitty|iterm2 and uses passive OS geometry only (never queries stdin).\n" ++
    "Note: --cursor-mode reserve-before requires --inline kitty --fit-viewport; wezterm-reserve and conpty-reserve require --inline iterm2 --fit-viewport (conpty-reserve also requires box_rows < viewport_rows).\n" ++
    "Note: combining --register and --inline emits the register text followed by the framed PNG payload.\n" ++
    "Note: when --inline is combined with --export, the --export path must end in .png.\n" ++
    "Outputs are created exclusively; existing files are never replaced.\n";
fn now(io: std.Io) i96 {
    return std.Io.Clock.awake.now(io).toNanoseconds();
}
pub fn main(init: std.process.Init) u8 {
    run(init) catch |err| {
        var buf: [300]u8 = undefined;
        const detail: []const u8 = switch (err) {
            error.LimitInputBytes => ": input exceeds the command's byte limit; see the CLI reference",
            error.LimitMetadataBytes => ": keep the CSV schema at or below 1 MiB",
            error.LimitRows => ": CSV exceeds 100,000 data rows",
            error.LimitColumns => ": CSV exceeds 128 columns",
            error.LimitCells => ": CSV exceeds 1,000,000 data cells",
            error.LimitFieldChars => ": CSV field exceeds 65,536 characters",
            error.LimitAllocation => ": CSV exceeds the parser's 256 MiB allocation estimate; reduce rows or columns",
            error.LimitFigureMemory => ": figure exceeds the 128 MiB live Zig allocation budget; reduce input rows or columns, or lower --max-points for dense scatter plots",
            error.LimitScene, error.LimitSceneMemory => ": figure exceeds scene limits; for scatter, lower --max-points",
            error.LimitOutputBytes => ": figure exceeds export size limits; reduce figure complexity",
            error.OutOfMemory => ": allocator could not reserve memory; reduce the input size or column count",
            else => "",
        };
        const msg = std.fmt.bufPrint(&buf, "fanosci-figure: {s}{s}\n", .{ @errorName(err), detail }) catch "fanosci-figure: failure\n";
        io_util.writeText(init.io, std.Io.File.stderr(), msg) catch {};
        if (err == error.Usage) io_util.writeText(init.io, std.Io.File.stderr(), usage) catch {};
        return exitStatus(err);
    };
    return 0;
}
fn exitStatus(err: anyerror) u8 {
    if (std.mem.startsWith(u8, @errorName(err), "Limit") or err == error.OutOfMemory) return 4;
    return switch (err) {
        error.Usage,
        error.InvalidMatrix,
        error.InvalidNumeric,
        error.InvalidHeader,
        error.MissingHeader,
        error.InvalidCsv,
        error.InvalidSchema,
        error.SchemaUnknownColumn,
        error.RaggedRecord,
        error.BlankRecord,
        error.InvalidUtf8,
        error.InvalidText,
        error.InvalidImage,
        error.InvalidGraphics,
        error.InvalidColor,
        error.InvalidPath,
        error.InvalidGeometry,
        error.InvalidFont,
        error.FontDirNotFound,
        error.InvalidViewport,
        error.InvalidSessionState,
        error.InvalidDisplayNumber,
        error.FigureRequires2x2,
        error.UnsupportedGlyph,
        error.UnsupportedTypography,
        error.UnsupportedCurveDash,
        error.LabelOutsideCanvas,
        error.FontPinMismatch,
        error.LocalPathRequired,
        error.RegularFileRequired,
        error.SymmetryNotValidated,
        error.EigenRequiresSquare,
        error.ColumnNotFound,
        error.NoNumericColumns,
        error.ElementOutOfRange,
        error.RowOutOfRange,
        error.TableIndex,
        error.UnrepresentableGeometry,
        error.UnresolvedStyle,
        error.SyntaxError,
        error.UnexpectedToken,
        error.InvalidNumber,
        error.Overflow,
        error.InvalidCharacter,
        error.InvalidEnumTag,
        error.DuplicateField,
        error.UnknownField,
        error.MissingField,
        error.LengthMismatch,
        error.UnexpectedEndOfInput,
        error.BufferUnderrun,
        => 2,
        error.NumericalFailure, error.GraphicsBackendFailure => 5,
        error.FileNotFound,
        error.AccessDenied,
        error.PathAlreadyExists,
        error.NotDir,
        error.IsDir,
        error.WriteFailed,
        error.NotOpenForWriting,
        error.ReadFailed,
        error.NoSpaceLeft,
        error.FileTooBig,
        error.NameTooLong,
        error.InputOutput,
        error.FileBusy,
        error.SharingViolation,
        error.BadPathName,
        => 3,
        error.Canceled => 130,
        else => 70,
    };
}
const InlineSizingOptions = struct {
    fit_viewport: bool = false,
    override_viewport: ?tgeom.CellBounds = null,
    override_cell_px: ?tgeom.CellPixelSize = null,
    size_opts: tsize.SizeOptions = .{},
    cursor_mode: tproto.CursorMode = .legacy,
    image_id: u32 = 1,
    placement_id: u32 = 1,
    quiet: u8 = 2,
};
fn parseCursorMode(val: []const u8) error{Usage}!tproto.CursorMode {
    if (std.mem.eql(u8, val, "legacy")) return .legacy;
    if (std.mem.eql(u8, val, "preserve")) return .preserve;
    if (std.mem.eql(u8, val, "reserve-before")) return .reserve_before;
    if (std.mem.eql(u8, val, "wezterm-reserve")) return .wezterm_reserve;
    if (std.mem.eql(u8, val, "conpty-reserve")) return .conpty_reserve;
    return error.Usage;
}
fn emitInline(a: std.mem.Allocator, io: std.Io, env_map: *const std.process.Environ.Map, ip: tproto.Protocol, inline_sizing: InlineSizingOptions, output: ?[]const u8, scene_path: ?[]const u8, scene_bytes: ?[]const u8, profile_bytes: ?[]const u8, register_bytes: ?[]const u8, png_bytes: []const u8, pixels: usize) !void {
    const framed = if (inline_sizing.fit_viewport) blk: {
        const dims = try tsize.parsePngDims(png_bytes);
        const base = tgeom.detectPassive(io, std.Io.File.stdout(), env_map);
        const resolved_geom = try tgeom.resolve(base, inline_sizing.override_viewport, inline_sizing.override_cell_px);
        const plan = try tsize.computePlacement(dims.width, dims.height, resolved_geom, inline_sizing.size_opts);
        break :blk switch (ip) {
            .kitty => switch (inline_sizing.cursor_mode) {
                .legacy => try tproto.emitKittyPng(a, png_bytes, .{
                    .image_id = inline_sizing.image_id,
                    .placement_id = inline_sizing.placement_id,
                    .quiet = inline_sizing.quiet,
                    .cols = plan.box_cols,
                    .rows = plan.box_rows,
                }),
                .preserve => try tproto.emitKittyPng(a, png_bytes, .{
                    .image_id = inline_sizing.image_id,
                    .placement_id = inline_sizing.placement_id,
                    .quiet = inline_sizing.quiet,
                    .cols = plan.box_cols,
                    .rows = plan.box_rows,
                    .cursor_policy = .preserve,
                }),
                .reserve_before => try tproto.emitKittyReservedPng(a, png_bytes, .{
                    .image_id = inline_sizing.image_id,
                    .placement_id = inline_sizing.placement_id,
                    .quiet = inline_sizing.quiet,
                    .cols = plan.box_cols,
                    .rows = plan.box_rows,
                }),
                .wezterm_reserve, .conpty_reserve => return error.Usage,
            },
            .iterm2 => switch (inline_sizing.cursor_mode) {
                .legacy => try tproto.emitIterm2Png(a, png_bytes, .{
                    .cols = plan.box_cols,
                    .rows = plan.box_rows,
                    .preserve_aspect = true,
                }),
                .wezterm_reserve => try tproto.emitIterm2ReservedPng(a, png_bytes, .{
                    .cols = plan.box_cols,
                    .rows = plan.box_rows,
                    .preserve_aspect = true,
                }),
                .conpty_reserve => blk_cr: {
                    // Inbox ConPTY clamps CSI <rows> B to the bottom viewport row; require at least 1 row below.
                    if (plan.box_rows >= plan.viewport.rows) return error.InvalidViewport;
                    break :blk_cr try tproto.emitIterm2ConptyReservedPng(a, png_bytes, .{
                        .cols = plan.box_cols,
                        .rows = plan.box_rows,
                        .preserve_aspect = true,
                    });
                },
                .preserve, .reserve_before => return error.Usage,
            },
        };
    } else switch (ip) {
        .kitty => try tproto.emitKittyPng(a, png_bytes, .{
            .image_id = inline_sizing.image_id,
            .placement_id = inline_sizing.placement_id,
            .quiet = inline_sizing.quiet,
            .cursor_policy = if (inline_sizing.cursor_mode == .preserve) .preserve else .default,
        }),
        .iterm2 => try tproto.emitIterm2Png(a, png_bytes, .{ .width_px = @intCast(pixels) }),
    };
    defer a.free(framed);
    // Finish file creation before emitting to independent streams. Once files
    // are complete, a stream failure must not roll them back after registration
    // text or part of an image may already have reached the terminal.
    if (output) |o| {
        try writeOutputs(io, o, png_bytes, scene_path, scene_bytes);
    } else if (scene_path) |sp| try writeNew(io, sp, scene_bytes.?);
    if (profile_bytes) |pb| try std.Io.File.stderr().writeStreamingAll(io, pb);
    if (register_bytes) |rb| try io_util.writeText(io, std.Io.File.stdout(), rb);
    try std.Io.File.stdout().writeStreamingAll(io, framed);
    // Only legacy mode appends a trailing newline; preserve/reserve modes own exact cursor position.
    if (inline_sizing.cursor_mode == .legacy) {
        try std.Io.File.stdout().writeStreamingAll(io, "\n");
    }
}
fn writeReceipt(io: std.Io, a: std.mem.Allocator, receipt_path: []const u8, command: []const u8, input_path: []const u8, output_path: ?[]const u8, exported: []const u8, inline_proto: ?tproto.Protocol, cursor_mode: tproto.CursorMode) !void {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(exported, &digest, .{});
    const out_sha = std.fmt.bytesToHex(digest, .lower);
    const out_sha_slice: []const u8 = &out_sha;
    const fmt: []const u8 = if (output_path) |op|
        (if (std.mem.endsWith(u8, op, ".pdf")) "pdf" else if (std.mem.endsWith(u8, op, ".svg")) "svg" else "png")
    else
        "png";
    const json = try codec.encode(a, .{
        .schema_version = "fano-artifact-receipt-1",
        .command = command,
        .input_path = input_path,
        .export_path = output_path,
        .export_format = fmt,
        .export_bytes = exported.len,
        .export_sha256 = out_sha_slice,
        .inline_protocol = if (inline_proto) |ip| @tagName(ip) else null,
        .cursor_mode = if (inline_proto != null) @tagName(cursor_mode) else null,
        .ownership = .{
            .exported_file_owner = "caller",
            .viewer_deletes_file = false,
            .inline_placement_deletes_file = false,
        },
    }, 1024 * 1024);
    defer a.free(json);
    try writeNew(io, receipt_path, json);
}
fn writeSemanticMetaFile(io: std.Io, a: std.mem.Allocator, meta_path: []const u8, meta: sem_meta.Metadata) !void {
    const json = try sem_meta.encode(a, meta);
    defer a.free(json);
    try writeNew(io, meta_path, json);
}
const PngDims = struct { w: ?u32 = null, h: ?u32 = null };
fn parsePngDimsOpt(png: []const u8) PngDims {
    if (tsize.parsePngDims(png)) |d| return .{ .w = d.width, .h = d.height } else |_| return .{};
}
fn writeOutputs(io: std.Io, output: []const u8, exported: []const u8, scene_path: ?[]const u8, scene_bytes: ?[]const u8) !void {
    try writeNew(io, output, exported);
    errdefer std.Io.Dir.cwd().deleteFile(io, output) catch {};
    if (scene_path) |sp| try writeNew(io, sp, scene_bytes.?);
}
fn writeNew(io: std.Io, path: []const u8, bytes: []const u8) !void {
    const file = try std.Io.Dir.cwd().createFile(io, path, .{ .exclusive = true });
    errdefer std.Io.Dir.cwd().deleteFile(io, path) catch {};
    defer file.close(io);
    try file.writeStreamingAll(io, bytes);
}
fn run(init: std.process.Init) !void {
    var alloc: metrics.Allocations = .{ .child = init.gpa };
    return runWithAllocator(init, &alloc) catch |err| {
        if (err == error.OutOfMemory and alloc.last_alloc_exceeded_limit) return error.LimitFigureMemory;
        return err;
    };
}

fn runWithAllocator(init: std.process.Init, alloc: *metrics.Allocations) !void {
    const a = alloc.allocator();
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
        var vbuf: [256]u8 = undefined;
        const vstr = std.fmt.bufPrint(&vbuf, "fanosci-figure {s} (Zig {s}; Blend2D 0.21.2; Eigen 5.0.1; native PDF 1.7; Kitty/OSC1337)\n", .{
            build_options.version,
            builtin.zig_version_string,
        }) catch return error.LimitOutputBytes;
        return io_util.writeText(init.io, std.Io.File.stdout(), vstr);
    }
    const is_matrix = std.mem.eql(u8, command, "matrix");
    const is_specimen_cmd = std.mem.eql(u8, command, "specimen");
    const is_stats_cmd = std.mem.eql(u8, command, "stats");
    const is_field_cmd = std.mem.eql(u8, command, "field");
    const is_telem_cmd = std.mem.eql(u8, command, "telemetry");
    const is_image_cmd = std.mem.eql(u8, command, "image");
    const is_session_cmd = std.mem.eql(u8, command, "session");
    const is_delete_cmd = std.mem.eql(u8, command, "delete");
    const is_cmap_cmd = std.mem.eql(u8, command, "colormap-specimen");
    if (!is_matrix and !is_specimen_cmd and !is_stats_cmd and !is_field_cmd and !is_telem_cmd and !is_image_cmd and !is_session_cmd and !is_delete_cmd and !is_cmap_cmd) return error.Usage;
    if (is_delete_cmd) {
        var del_proto: ?tproto.Protocol = null;
        var del_image_id: ?u32 = null;
        var del_placement_id: ?u32 = null;
        var del_all = false;
        var del_hide_only = false;
        var del_quiet: u8 = 2;
        var dseen = std.StringHashMap(void).init(a);
        defer dseen.deinit();
        while (args.next()) |arg| {
            const ent = try dseen.getOrPut(arg);
            if (ent.found_existing) return error.Usage;
            if (std.mem.eql(u8, arg, "--all")) {
                del_all = true;
                continue;
            }
            if (std.mem.eql(u8, arg, "--hide-only")) {
                del_hide_only = true;
                continue;
            }
            const val = args.next() orelse return error.Usage;
            if (std.mem.eql(u8, arg, "--inline")) {
                del_proto = std.meta.stringToEnum(tproto.Protocol, val) orelse return error.Usage;
            } else if (std.mem.eql(u8, arg, "--image-id")) {
                const id = std.fmt.parseInt(u32, val, 10) catch return error.Usage;
                if (id == 0) return error.InvalidGraphics;
                del_image_id = id;
            } else if (std.mem.eql(u8, arg, "--placement-id")) {
                const pid = std.fmt.parseInt(u32, val, 10) catch return error.Usage;
                if (pid == 0) return error.InvalidGraphics;
                del_placement_id = pid;
            } else if (std.mem.eql(u8, arg, "--quiet")) {
                const q = std.fmt.parseInt(u8, val, 10) catch return error.Usage;
                if (q > 2) return error.InvalidGraphics;
                del_quiet = q;
            } else return error.Usage;
        }
        if (del_proto != .kitty) return error.Usage;
        if (del_all and (del_image_id != null or del_placement_id != null)) return error.Usage;
        if (!del_all and del_image_id == null) return error.Usage;
        if (del_placement_id != null and del_image_id == null) return error.Usage;
        const seq = if (del_all)
            try tproto.emitKittyDeleteAll(a, !del_hide_only, del_quiet)
        else
            try tproto.emitKittyDeletePlacement(a, del_image_id.?, del_placement_id, !del_hide_only, del_quiet);
        defer a.free(seq);
        try std.Io.File.stdout().writeStreamingAll(init.io, seq);
        return;
    }
    const needs_path = is_matrix or is_stats_cmd or is_field_cmd or is_telem_cmd or is_image_cmd;
    const path: []const u8 = if (needs_path) blk: {
        const next_arg = args.next() orelse return error.Usage;
        if (std.mem.eql(u8, next_arg, "--help") or std.mem.eql(u8, next_arg, "-h")) {
            if (args.next() != null) return error.Usage;
            return io_util.writeText(init.io, std.Io.File.stdout(), usage);
        }
        // INPUT is positional: leading hyphens are valid filename characters.
        if (next_arg.len == 0) return error.Usage;
        break :blk next_arg;
    } else "";
    var inline_proto: ?tproto.Protocol = null;
    var inline_sizing: InlineSizingOptions = .{};
    var opts: science.Options = .{};
    var view: layout.Options = .{};
    var sview: stats_layout.Options = .{};
    var no_fit = false;
    var fview: fields_layout.Options = .{};
    var tview: telem_layout.Options = .{};
    var iview: img_layout.Options = .{};
    var topts: telem_sci.TelemetryOptions = .{};
    var stats_fig: ?stats_layout.FigureKind = null;
    var field_fig: ?fields_layout.FigureKind = null;
    var telem_fig: ?telem_layout.FigureKind = null;
    var image_fig: ?img_layout.FigureKind = null;
    var want_register = false;
    var no_color = false;
    var output: ?[]const u8 = null;
    var scene_path: ?[]const u8 = null;
    var receipt_path: ?[]const u8 = null;
    var semantic_meta_path: ?[]const u8 = null;
    var font_dir: ?[]const u8 = null;
    var is_csv = false;
    var requested = is_specimen_cmd or is_cmap_cmd or is_session_cmd;
    var is_typo_specimen = is_specimen_cmd;
    var profile = false;
    var repeat: usize = 1;
    var svg_text: exporter.SvgTextMode = .hybrid;
    var title: []const u8 = "Linear transformation";
    var title_set = false;
    var csv_delimiter: csv.Delimiter = .comma;
    var stats_schema_path: ?[]const u8 = null;
    var seen = std.StringHashMap(void).init(a);
    defer seen.deinit();
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            if (args.next() != null or seen.count() > 0 or needs_path) return error.Usage;
            return io_util.writeText(init.io, std.Io.File.stdout(), usage);
        }
        const entry = try seen.getOrPut(arg);
        if (entry.found_existing) return error.Usage;
        if (is_session_cmd and !std.mem.eql(u8, arg, "--font-dir")) return error.Usage;
        if (std.mem.eql(u8, arg, "--eigen")) {
            if (!is_matrix) return error.Usage;
            opts.eigen = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--symmetric")) {
            if (!is_matrix) return error.Usage;
            opts.symmetric = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--profile")) {
            profile = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--no-fit")) {
            if (!is_stats_cmd) return error.Usage;
            no_fit = true;
            sview.ols = false;
            continue;
        }
        if (std.mem.eql(u8, arg, "--no-ols")) {
            if (!is_stats_cmd) return error.Usage;
            sview.ols = false;
            continue;
        }
        if (std.mem.eql(u8, arg, "--register")) {
            if (!is_telem_cmd) return error.Usage;
            want_register = true;
            requested = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--no-color")) {
            if (!is_telem_cmd) return error.Usage;
            no_color = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--fit-viewport")) {
            inline_sizing.fit_viewport = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--allow-upscale")) {
            inline_sizing.size_opts.allow_upscale = true;
            continue;
        }
        const val = args.next() orelse return error.Usage;
        if (std.mem.eql(u8, arg, "--figure")) {
            if (is_stats_cmd) {
                stats_fig = std.meta.stringToEnum(stats_layout.FigureKind, val) orelse return error.Usage;
                requested = true;
            } else if (is_field_cmd) {
                field_fig = std.meta.stringToEnum(fields_layout.FigureKind, val) orelse return error.Usage;
                requested = true;
            } else if (is_telem_cmd) {
                telem_fig = std.meta.stringToEnum(telem_layout.FigureKind, val) orelse return error.Usage;
                requested = true;
            } else if (is_image_cmd) {
                image_fig = std.meta.stringToEnum(img_layout.FigureKind, val) orelse return error.Usage;
                requested = true;
            } else if (is_matrix and std.mem.eql(u8, val, "transformation")) {
                requested = true;
            } else if (is_matrix and std.mem.eql(u8, val, "typography-specimen")) {
                requested = true;
                is_typo_specimen = true;
            } else return error.Usage;
        } else if (std.mem.eql(u8, arg, "--stretch")) {
            if (!is_image_cmd) return error.Usage;
            iview.stretch = std.meta.stringToEnum(img_sci.StretchKind, val) orelse return error.Usage;
        } else if (std.mem.eql(u8, arg, "--colormap")) {
            if (!is_image_cmd) return error.Usage;
            iview.colormap = std.meta.stringToEnum(img_layout.ColormapChoice, val) orelse return error.Usage;
        } else if (std.mem.eql(u8, arg, "--inline")) {
            inline_proto = std.meta.stringToEnum(tproto.Protocol, val) orelse return error.Usage;
        } else if (std.mem.eql(u8, arg, "--geometry")) {
            inline_sizing.override_viewport = try tgeom.parseColsRows(val);
        } else if (std.mem.eql(u8, arg, "--cell-px")) {
            inline_sizing.override_cell_px = try tgeom.parseCellPx(val);
        } else if (std.mem.eql(u8, arg, "--max-cols")) {
            const mc = std.fmt.parseInt(u32, val, 10) catch return error.Usage;
            if (mc < tgeom.min_cols or mc > tgeom.max_cols) return error.InvalidGeometry;
            inline_sizing.size_opts.max_cols = mc;
        } else if (std.mem.eql(u8, arg, "--max-rows")) {
            const mr = std.fmt.parseInt(u32, val, 10) catch return error.Usage;
            if (mr < tgeom.min_rows or mr > tgeom.max_rows) return error.InvalidGeometry;
            inline_sizing.size_opts.max_rows = mr;
        } else if (std.mem.eql(u8, arg, "--margin-rows")) {
            const mgr = std.fmt.parseInt(u32, val, 10) catch return error.Usage;
            if (mgr > tgeom.max_rows) return error.InvalidGeometry;
            inline_sizing.size_opts.margin_rows = mgr;
        } else if (std.mem.eql(u8, arg, "--cursor-mode")) {
            inline_sizing.cursor_mode = try parseCursorMode(val);
        } else if (std.mem.eql(u8, arg, "--image-id")) {
            const id = std.fmt.parseInt(u32, val, 10) catch return error.Usage;
            if (id == 0) return error.InvalidGraphics;
            inline_sizing.image_id = id;
        } else if (std.mem.eql(u8, arg, "--placement-id")) {
            const pid = std.fmt.parseInt(u32, val, 10) catch return error.Usage;
            if (pid == 0) return error.InvalidGraphics;
            inline_sizing.placement_id = pid;
        } else if (std.mem.eql(u8, arg, "--quiet")) {
            const q = std.fmt.parseInt(u8, val, 10) catch return error.Usage;
            if (q > 2) return error.InvalidGraphics;
            inline_sizing.quiet = q;
        } else if (std.mem.eql(u8, arg, "--up-to-step")) {
            if (!is_telem_cmd) return error.Usage;
            topts.up_to_step = std.fmt.parseInt(i64, val, 10) catch return error.Usage;
        } else if (std.mem.eql(u8, arg, "--max-records")) {
            if (!is_telem_cmd) return error.Usage;
            topts.max_records = std.fmt.parseInt(usize, val, 10) catch return error.Usage;
        } else if (std.mem.eql(u8, arg, "--ema")) {
            if (!is_telem_cmd) return error.Usage;
            const alpha = std.fmt.parseFloat(f64, val) catch return error.Usage;
            if (!std.math.isFinite(alpha) or alpha <= 0 or alpha > 1) return error.Usage;
            topts.ema_alpha = alpha;
            tview.ema_alpha = alpha;
        } else if (std.mem.eql(u8, arg, "--y-scale")) {
            if (!is_telem_cmd) return error.Usage;
            tview.y_scale = std.meta.stringToEnum(cmap.ScaleKind, val) orelse return error.Usage;
        } else if (std.mem.eql(u8, arg, "--x")) {
            if (!is_stats_cmd) return error.Usage;
            sview.col_x = val;
        } else if (std.mem.eql(u8, arg, "--y")) {
            if (!is_stats_cmd) return error.Usage;
            sview.col_y = val;
        } else if (std.mem.eql(u8, arg, "--group")) {
            if (!is_stats_cmd) return error.Usage;
            sview.group_col = val;
        } else if (std.mem.eql(u8, arg, "--schema")) {
            if (!is_stats_cmd) return error.Usage;
            stats_schema_path = val;
        } else if (std.mem.eql(u8, arg, "--delimiter")) {
            if (!is_stats_cmd) return error.Usage;
            csv_delimiter = std.meta.stringToEnum(csv.Delimiter, val) orelse return error.Usage;
        } else if (std.mem.eql(u8, arg, "--max-points")) {
            if (!is_stats_cmd) return error.Usage;
            const mp = std.fmt.parseInt(usize, val, 10) catch return error.Usage;
            if (mp == 0) return error.Usage;
            sview.max_points = mp;
        } else if (std.mem.eql(u8, arg, "--scale")) {
            if (!is_stats_cmd) return error.Usage;
            sview.scale = std.meta.stringToEnum(cmap.ScaleKind, val) orelse return error.Usage;
        } else if (std.mem.eql(u8, arg, "--linthresh")) {
            if (!is_stats_cmd) return error.Usage;
            sview.linthresh = std.fmt.parseFloat(f64, val) catch return error.Usage;
            if (!std.math.isFinite(sview.linthresh) or sview.linthresh <= 0) return error.Usage;
        } else if (std.mem.eql(u8, arg, "--svg-text")) {
            svg_text = std.meta.stringToEnum(exporter.SvgTextMode, val) orelse return error.Usage;
        } else if (std.mem.eql(u8, arg, "--export")) output = val else if (std.mem.eql(u8, arg, "--scene")) scene_path = val else if (std.mem.eql(u8, arg, "--receipt")) receipt_path = val else if (std.mem.eql(u8, arg, "--semantic-meta")) semantic_meta_path = val else if (std.mem.eql(u8, arg, "--font-dir")) font_dir = val else if (std.mem.eql(u8, arg, "--title")) {
            if (val.len > 256) return error.LimitText;
            title = val;
            title_set = true;
        } else if (std.mem.eql(u8, arg, "--rank-tol")) {
            if (!is_matrix) return error.Usage;
            opts.rank_tol = std.fmt.parseFloat(f64, val) catch return error.Usage;
            if (!std.math.isFinite(opts.rank_tol.?) or opts.rank_tol.? < 0) return error.Usage;
        } else if (std.mem.eql(u8, arg, "--composition")) view.composition = std.meta.stringToEnum(layout.Composition, val) orelse return error.Usage else if (std.mem.eql(u8, arg, "--treatment")) view.policy.treatment = std.meta.stringToEnum(color.Treatment, val) orelse return error.Usage else if (std.mem.eql(u8, arg, "--background")) view.policy.ground = std.meta.stringToEnum(color.Ground, val) orelse return error.Usage else if (std.mem.eql(u8, arg, "--transparent-ink")) {
            if (std.mem.eql(u8, val, "dark")) view.policy.transparent_ink_dark = true else if (!std.mem.eql(u8, val, "light")) return error.Usage;
        } else if (std.mem.eql(u8, arg, "--width-mm")) {
            view.width_mm = std.fmt.parseFloat(f64, val) catch return error.Usage;
            if (view.width_mm != 85 and view.width_mm != 180) return error.Usage;
        } else if (std.mem.eql(u8, arg, "--image-width-px")) {
            view.pixels = std.fmt.parseInt(usize, val, 10) catch return error.Usage;
            if (view.pixels < 240 or view.pixels > 4096) return error.LimitPixels;
        } else if (std.mem.eql(u8, arg, "--repeat")) {
            repeat = std.fmt.parseInt(usize, val, 10) catch return error.Usage;
            if (repeat == 0 or repeat > 100) return error.Usage;
        } else if (std.mem.eql(u8, arg, "--input-format")) {
            if (!is_matrix) return error.Usage;
            if (std.mem.eql(u8, val, "csv")) is_csv = true else if (!std.mem.eql(u8, val, "json")) return error.Usage;
        } else return error.Usage;
    }
    if (!requested or (!want_register and !is_session_cmd and inline_proto == null and output == null) or (opts.symmetric and !opts.eigen)) return error.Usage;
    if (no_color and !want_register) return error.Usage;
    const any_sizing_detail = inline_sizing.override_viewport != null or
        inline_sizing.override_cell_px != null or
        inline_sizing.size_opts.max_cols != null or
        inline_sizing.size_opts.max_rows != null or
        seen.contains("--margin-rows") or
        inline_sizing.size_opts.allow_upscale;
    if (inline_sizing.fit_viewport and inline_proto == null) return error.Usage;
    if (any_sizing_detail and !inline_sizing.fit_viewport) return error.Usage;
    const any_kitty_id = seen.contains("--image-id") or seen.contains("--placement-id") or seen.contains("--quiet");
    if (any_kitty_id and inline_proto != .kitty) return error.Usage;
    if (seen.contains("--cursor-mode") and inline_proto == null) return error.Usage;
    if (inline_sizing.cursor_mode == .preserve and inline_proto != .kitty) return error.Usage;
    if (inline_sizing.cursor_mode == .reserve_before and (inline_proto != .kitty or !inline_sizing.fit_viewport)) return error.Usage;
    if (inline_sizing.cursor_mode == .wezterm_reserve and (inline_proto != .iterm2 or !inline_sizing.fit_viewport)) return error.Usage;
    if (inline_sizing.cursor_mode == .conpty_reserve and (inline_proto != .iterm2 or !inline_sizing.fit_viewport)) return error.Usage;
    if (want_register and inline_proto == null and output == null and scene_path != null) return error.Usage;
    if (is_telem_cmd and telem_fig == null and (inline_proto != null or output != null or scene_path != null)) return error.Usage;
    if (want_register and telem_fig == null and scene_path != null) return error.Usage;
    try exporter.validateText(title);
    if (view.composition == .narrow and !seen.contains("--image-width-px")) view.pixels = 560;
    if ((view.composition == .narrow or view.composition == .terminal) and seen.contains("--width-mm")) return error.Usage;
    if (view.composition == .terminal and view.pixels < 800) return error.Usage;
    if (view.composition == .narrow and view.pixels < 480) return error.LimitPixels;
    const out = output orelse "";
    const is_png = std.mem.endsWith(u8, out, ".png");
    const is_pdf = std.mem.endsWith(u8, out, ".pdf");
    const is_svg = std.mem.endsWith(u8, out, ".svg");
    if (output != null) {
        if (!is_png and !is_pdf and !is_svg) return error.Usage;
        if (inline_proto != null and !is_png) return error.Usage;
    }
    if (semantic_meta_path) |smp| {
        if (!is_matrix and !is_stats_cmd and !is_telem_cmd) return error.Usage;
        if (output == null) return error.Usage;
        if (std.mem.eql(u8, smp, output.?)) return error.Usage;
        if (scene_path != null and std.mem.eql(u8, smp, scene_path.?)) return error.Usage;
        if (receipt_path != null and std.mem.eql(u8, smp, receipt_path.?)) return error.Usage;
    }
    if (seen.contains("--svg-text") and (inline_proto != null or !is_svg)) return error.Usage;
    if (!want_register and !is_session_cmd and inline_proto == null and !is_png and !is_pdf and !is_svg) return error.Usage;
    const begin = now(init.io);
    const resolved_font_dir = try fonts.discoverDir(a, init.io, font_dir, init.environ_map);
    defer a.free(resolved_font_dir);
    var fs = try fonts.Fonts.init(a, init.io, resolved_font_dir);
    defer fs.deinit();

    if (is_session_cmd) {
        try session_mod.runPipe(a, init.io, &fs);
        return;
    }

    if (is_image_cmd) {
        const jbytes = if (std.mem.eql(u8, path, "-")) try csv.readInputBytes(a, init.io, std.Io.File.stdin(), 32 * 1024 * 1024) else try io_util.readLocal(a, init.io, path, 32 * 1024 * 1024);
        defer a.free(jbytes);
        const t0 = now(init.io);
        var idata = try img_sci.loadJson(a, jbytes);
        defer idata.deinit();
        iview.composition = switch (view.composition) {
            .publication => .publication,
            .engraving => .engraving,
            .terminal => .terminal,
            .narrow => .narrow,
        };
        iview.width_mm = view.width_mm;
        iview.pixels = view.pixels;
        iview.policy = view.policy;
        const fig_kind = image_fig orelse return error.Usage;
        var res = switch (fig_kind) {
            .@"image-atlas" => try img_layout.resolveImageAtlas(a, &fs, &idata, iview),
            .segmentation => try img_layout.resolveSegmentation(a, &fs, &idata, iview),
            .@"image-compare" => try img_layout.resolveImageCompare(a, &fs, &idata, iview),
        };
        defer res.deinit();
        const scene = res.builder.value(if (inline_proto != null or is_png) @as(f64, @floatFromInt(view.pixels)) / res.builder.width else null);
        const exported = if (inline_proto != null or is_png)
            try exporter.png(a, scene, view.pixels, 64 * 1024 * 1024)
        else if (is_pdf)
            try pdf.exportPdf(a, scene, &fs, .{ .title = title, .subject = "Fano Science image & spatial analysis" }, 64 * 1024 * 1024)
        else
            try exporter.svgModeFonts(a, scene, &fs, title, 32 * 1024 * 1024, svg_text);
        defer a.free(exported);
        const screen = view.composition == .terminal or view.composition == .narrow;
        const cfg = .{ .composition = view.composition, .figure = @tagName(fig_kind), .stretch = @tagName(iview.stretch), .colormap = @tagName(iview.colormap), .width_mm = if (screen) @as(?f64, null) else view.width_mm, .pixels = if (inline_proto != null or is_png) @as(?usize, view.pixels) else null, .policy = view.policy, .svg_text = @tagName(svg_text) };
        const prov = .{ .title = title, .renderer = "Blend2D 0.21.2 / Fano native PDF 1.7", .fonts = fonts.names, .font_sha256 = fonts.hashes, .configuration = cfg };
        const scene_bytes = if (scene_path != null) try codec.encode(a, .{
            .figure = @tagName(fig_kind),
            .width = idata.width,
            .height = idata.height,
            .pixel_size_x = idata.pixel_size_x,
            .pixel_size_y = idata.pixel_size_y,
            .unit = idata.unit,
            .stats_a = idata.stats_a,
            .diff_stats = idata.diff_stats,
            .region_count = idata.regions.len,
            .regions = idata.regions,
            .transect_samples = idata.transect_samples,
            .image_count = scene.images.len,
            .point_to_pixel = scene.point_to_pixel,
            .width_pt = scene.width_pt,
            .height_pt = scene.height_pt,
            .provenance = prov,
        }, 64 * 1024 * 1024) else null;
        defer if (scene_bytes) |e| a.free(e);
        var pbuf: [1024]u8 = undefined;
        const profile_bytes: ?[]const u8 = if (profile) blk: {
            var pw = std.Io.Writer.fixed(&pbuf);
            try std.json.Stringify.value(.{ .total_operation_ns = now(init.io) - t0, .scene_charged_bytes = res.builder.charged }, .{}, &pw);
            try pw.writeByte('\n');
            break :blk pw.buffered();
        } else null;
        if (inline_proto) |ip| {
            try emitInline(a, init.io, init.environ_map, ip, inline_sizing, output, scene_path, scene_bytes, profile_bytes, null, exported, view.pixels);
            if (receipt_path) |rp| try writeReceipt(init.io, a, rp, command, path, output, exported, ip, inline_sizing.cursor_mode);
            return;
        }
        const summary = try codec.encode(a, .{
            .status = "complete",
            .figure = @tagName(fig_kind),
            .width = idata.width,
            .height = idata.height,
            .region_count = idata.regions.len,
            .valid_pixels = idata.stats_a.valid_count,
            .masked_pixels = idata.stats_a.masked_count,
            .image_count = scene.images.len,
            .output = out,
            .bytes = exported.len,
            .width_pt = scene.width_pt,
            .height_pt = scene.height_pt,
            .provenance = prov,
        }, 64 * 1024 * 1024);
        defer a.free(summary);
        try writeOutputs(init.io, out, exported, scene_path, scene_bytes);
        if (receipt_path) |rp| try writeReceipt(init.io, a, rp, command, path, output, exported, null, .legacy);
        if (profile_bytes) |pb| try std.Io.File.stderr().writeStreamingAll(init.io, pb);
        try std.Io.File.stdout().writeStreamingAll(init.io, summary);
        return;
    }

    if (is_telem_cmd) {
        const jbytes = if (std.mem.eql(u8, path, "-")) try csv.readInputBytes(a, init.io, std.Io.File.stdin(), 32 * 1024 * 1024) else try io_util.readLocal(a, init.io, path, 32 * 1024 * 1024);
        defer a.free(jbytes);
        const t0 = now(init.io);
        var tr = try telem_sci.parseJsonl(a, jbytes, topts);
        defer tr.deinit();
        const reg_bytes: ?[]u8 = if (want_register) try telem_layout.emitRegister(a, tr, !no_color, 80) else null;
        defer if (reg_bytes) |rb| a.free(rb);
        if (want_register and inline_proto == null and output == null) {
            if (profile) {
                var pbuf: [1024]u8 = undefined;
                var pw = std.Io.Writer.fixed(&pbuf);
                try std.json.Stringify.value(.{ .total_operation_ns = now(init.io) - t0, .scene_charged_bytes = @as(usize, 0) }, .{}, &pw);
                try pw.writeByte('\n');
                try std.Io.File.stderr().writeStreamingAll(init.io, pw.buffered());
            }
            try io_util.writeText(init.io, std.Io.File.stdout(), reg_bytes.?);
            return;
        }
        tview.composition = switch (view.composition) {
            .publication => .publication,
            .engraving => .engraving,
            .terminal => .terminal,
            .narrow => .narrow,
        };
        tview.width_mm = view.width_mm;
        tview.pixels = view.pixels;
        tview.policy = view.policy;
        const fig_kind = telem_fig orelse return error.Usage;
        var res = switch (fig_kind) {
            .@"training-curve" => try telem_layout.resolveTrainingCurve(a, &fs, tr, tview),
            .@"sweep-atlas" => try telem_layout.resolveSweepAtlas(a, &fs, tr, tview),
            .@"solver-trace" => try telem_layout.resolveSolverTrace(a, &fs, tr, tview),
        };
        defer res.deinit();
        const scene = res.builder.value(if (inline_proto != null or is_png) @as(f64, @floatFromInt(view.pixels)) / res.builder.width else null);
        const exported = if (inline_proto != null or is_png)
            try exporter.png(a, scene, view.pixels, 64 * 1024 * 1024)
        else if (is_pdf)
            try pdf.exportPdf(a, scene, &fs, .{ .title = title, .subject = "Fano Science computational telemetry" }, 64 * 1024 * 1024)
        else
            try exporter.svgModeFonts(a, scene, &fs, title, 32 * 1024 * 1024, svg_text);
        defer a.free(exported);
        const screen = view.composition == .terminal or view.composition == .narrow;
        const cfg = .{ .composition = view.composition, .figure = @tagName(fig_kind), .width_mm = if (screen) @as(?f64, null) else view.width_mm, .pixels = if (inline_proto != null or is_png) @as(?usize, view.pixels) else null, .policy = view.policy, .svg_text = @tagName(svg_text) };
        const prov = .{ .title = title, .renderer = "Blend2D 0.21.2 / Fano native PDF 1.7", .fonts = fonts.names, .font_sha256 = fonts.hashes, .configuration = cfg };
        const scene_bytes = if (scene_path != null) try codec.encode(a, .{ .figure = @tagName(fig_kind), .raw_records = tr.raw_records, .step_min = tr.step_min, .step_max = tr.step_max, .run_count = tr.run_count, .duplicate_steps = tr.duplicate_steps, .unsorted_steps = tr.unsorted_steps, .train_loss = tr.train_loss, .grad_norm = tr.grad_norm, .residual_norm = tr.residual_norm, .groups = tr.groups, .scene = scene, .provenance = prov }, 64 * 1024 * 1024) else null;
        defer if (scene_bytes) |e| a.free(e);
        var pbuf: [1024]u8 = undefined;
        const profile_bytes: ?[]const u8 = if (profile) blk: {
            var pw = std.Io.Writer.fixed(&pbuf);
            try std.json.Stringify.value(.{ .total_operation_ns = now(init.io) - t0, .scene_charged_bytes = res.builder.charged }, .{}, &pw);
            try pw.writeByte('\n');
            break :blk pw.buffered();
        } else null;
        if (inline_proto) |ip| {
            try emitInline(a, init.io, init.environ_map, ip, inline_sizing, output, scene_path, scene_bytes, profile_bytes, reg_bytes, exported, view.pixels);
            if (receipt_path) |rp| try writeReceipt(init.io, a, rp, command, path, output, exported, ip, inline_sizing.cursor_mode);
            return;
        }
        try writeOutputs(init.io, out, exported, scene_path, scene_bytes);
        if (receipt_path) |rp| try writeReceipt(init.io, a, rp, command, path, output, exported, null, .legacy);
        if (semantic_meta_path) |smp| {
            const pdims: PngDims = if (is_png) parsePngDimsOpt(exported) else .{};
            var meta_arena = std.heap.ArenaAllocator.init(a);
            defer meta_arena.deinit();
            const ma = meta_arena.allocator();
            var regs: std.ArrayList(sem_meta.Region) = .empty;
            for (res.panels) |pm| {
                const rect = sem_meta.RectPt{ .x = pm.rect.x, .y = pm.rect.y, .w = pm.rect.w, .h = pm.rect.h };
                const clip = sem_meta.RectPt{ .x = pm.clip.x, .y = pm.clip.y, .w = pm.clip.w, .h = pm.clip.h };
                if (!rect.isValid() or !clip.isValid() or pm.x_domain[1] <= pm.x_domain[0] or pm.y_domain[1] <= pm.y_domain[0]) continue;
                const ser_opt: ?@import("graphics/telemetry_science.zig").SeriesSummary = switch (pm.role) {
                    .train_loss => tr.train_loss,
                    .val_loss => tr.val_loss,
                    .aux => tr.grad_norm orelse tr.lr,
                    .residual_norm => tr.residual_norm,
                    .aggregate_only => null,
                };
                if (ser_opt) |ser| {
                    const steps = try ma.alloc(i64, ser.samples.len);
                    const vals = try ma.alloc(?f64, ser.samples.len);
                    var miss: usize = 0;
                    for (ser.samples, 0..) |sm, idx| {
                        steps[idx] = sm.step;
                        vals[idx] = sm.value;
                        if (sm.value == null) miss += 1;
                    }
                    try regs.append(ma, .{
                        .id = pm.id,
                        .kind = .telemetry,
                        .rect_pt = rect,
                        .clip_pt = clip,
                        .x_axis = .{ .label = if (pm.role == .residual_norm) "iteration k" else "step", .scale = sem_meta.scaleKindFromColormap(pm.x_scale), .reversed = false, .domain_min = pm.x_domain[0], .domain_max = pm.x_domain[1] },
                        .y_axis = .{ .label = pm.id, .scale = sem_meta.scaleKindFromColormap(pm.y_scale), .reversed = false, .domain_min = pm.y_domain[0], .domain_max = pm.y_domain[1], .linthresh = if (pm.y_scale == .symlog) 1.0 else null },
                        .value_kind = if (pm.aggregated) .aggregated else .exact_source,
                        .telemetry = .{ .count = ser.samples.len, .aggregated = pm.aggregated, .steps = steps, .values = vals, .missing_count = miss },
                    });
                } else {
                    try regs.append(ma, .{
                        .id = pm.id,
                        .kind = .continuous_plot,
                        .rect_pt = rect,
                        .clip_pt = clip,
                        .x_axis = .{ .label = "step", .scale = sem_meta.scaleKindFromColormap(pm.x_scale), .reversed = false, .domain_min = pm.x_domain[0], .domain_max = pm.x_domain[1] },
                        .y_axis = .{ .label = pm.id, .scale = sem_meta.scaleKindFromColormap(pm.y_scale), .reversed = false, .domain_min = pm.y_domain[0], .domain_max = pm.y_domain[1], .linthresh = if (pm.y_scale == .symlog) 1.0 else null },
                        .value_kind = .aggregated,
                        .note = "Aggregate summary panel; coordinate inspection only (no raw samples).",
                    });
                }
            }
            const ema_norm: ?f64 = if (topts.ema_alpha) |ev| (if (ev == 0.0) @as(f64, 0.0) else ev) else null;
            const params_desc = try std.fmt.allocPrint(ma, "fano-params-v1|cmd=telemetry|fig={s}|y_scale={s}|up_to_step={?}|max_records={d}|ema={?}", .{
                @tagName(fig_kind), @tagName(tview.y_scale), topts.up_to_step, topts.max_records, ema_norm,
            });
            try writeSemanticMetaFile(init.io, a, smp, .{
                .artifact_sha256 = sem_meta.sha256Hex(exported),
                .artifact_bytes = exported.len,
                .artifact_media_type = sem_meta.mediaTypeForPath(out),
                .canvas = .{ .width_pt = scene.width_pt, .height_pt = scene.height_pt, .raster_w = pdims.w, .raster_h = pdims.h, .point_to_pixel = scene.point_to_pixel },
                .analysis_params_sha256 = sem_meta.sha256Hex(params_desc),
                .dataset_sha256 = sem_meta.sha256Hex(jbytes),
                .regions = regs.items,
            });
        }
        if (profile_bytes) |pb| try std.Io.File.stderr().writeStreamingAll(init.io, pb);
        if (reg_bytes) |rb| {
            try io_util.writeText(init.io, std.Io.File.stdout(), rb);
            return;
        }
        const summary = try codec.encode(a, .{ .status = "complete", .figure = @tagName(fig_kind), .raw_records = tr.raw_records, .output = out, .bytes = exported.len, .width_pt = scene.width_pt, .height_pt = scene.height_pt, .provenance = prov }, 64 * 1024 * 1024);
        defer a.free(summary);
        try std.Io.File.stdout().writeStreamingAll(init.io, summary);
        return;
    }

    if (is_field_cmd) {
        fview.composition = switch (view.composition) {
            .publication => .publication,
            .engraving => .engraving,
            .terminal => .terminal,
            .narrow => .narrow,
        };
        fview.width_mm = view.width_mm;
        fview.pixels = view.pixels;
        fview.policy = view.policy;
        const fig_kind = field_fig orelse return error.Usage;
        const json_bytes = if (std.mem.eql(u8, path, "-")) try csv.readInputBytes(a, init.io, std.Io.File.stdin(), 8 * 1024 * 1024) else try io_util.readLocal(a, init.io, path, 8 * 1024 * 1024);
        defer a.free(json_bytes);
        var spec_arena = std.heap.ArenaAllocator.init(a);
        defer spec_arena.deinit();
        const spec = try fields_layout.parseSpecJson(spec_arena.allocator(), json_bytes);
        const t_solve0 = now(init.io);
        var resolved: fields_layout.Resolved = undefined;
        var scene_extra_h_drift: f64 = 0;
        var scene_masked: usize = 0;
        var scene_contours: usize = 0;
        var scene_crits: usize = 0;
        var scene_steps: usize = 0;
        var scene_blowups: usize = 0;
        if (fig_kind == .contour) {
            var fr = try fields_sci.solveScalarField(a, spec);
            defer fr.deinit();
            scene_masked = fr.masked_cells;
            scene_contours = fr.contours.len;
            scene_crits = fr.critical_points.len;
            const t_lay = now(init.io);
            resolved = try fields_layout.resolveContour(a, &fs, spec, fr, fview);
            _ = t_lay;
            const scene = resolved.builder.value(if (inline_proto != null or is_png) @as(f64, @floatFromInt(view.pixels)) / resolved.builder.width else null);
            defer resolved.deinit();
            const exported = if (inline_proto != null or is_png)
                try exporter.png(a, scene, view.pixels, 64 * 1024 * 1024)
            else if (is_pdf)
                try pdf.exportPdf(a, scene, &fs, .{ .title = title, .subject = "Fano Science scalar field contour" }, 64 * 1024 * 1024)
            else
                try exporter.svgModeFonts(a, scene, &fs, title, 32 * 1024 * 1024, svg_text);
            defer a.free(exported);
            const screen = view.composition == .terminal or view.composition == .narrow;
            const cfg = .{ .composition = view.composition, .figure = @tagName(fig_kind), .width_mm = if (screen) @as(?f64, null) else view.width_mm, .pixels = if (inline_proto != null or is_png) @as(?usize, view.pixels) else null, .policy = view.policy, .svg_text = @tagName(svg_text) };
            const prov = .{ .title = title, .renderer = "Blend2D 0.21.2 / Fano native PDF 1.7", .fonts = fonts.names, .font_sha256 = fonts.hashes, .configuration = cfg };
            const scene_bytes = if (scene_path != null) try codec.encode(a, .{ .figure = @tagName(fig_kind), .equal_aspect = true, .masked_cells = scene_masked, .contour_count = scene_contours, .critical_count = scene_crits, .contours = fr.contours, .critical_points = fr.critical_points, .scene = scene, .provenance = prov }, 64 * 1024 * 1024) else null;
            defer if (scene_bytes) |e| a.free(e);
            var pbuf: [1024]u8 = undefined;
            const profile_bytes: ?[]const u8 = if (profile) blk: {
                var pw = std.Io.Writer.fixed(&pbuf);
                try std.json.Stringify.value(.{ .total_operation_ns = now(init.io) - t_solve0, .scene_charged_bytes = resolved.builder.charged }, .{}, &pw);
                try pw.writeByte('\n');
                break :blk pw.buffered();
            } else null;
            if (inline_proto) |ip| {
                try emitInline(a, init.io, init.environ_map, ip, inline_sizing, output, scene_path, scene_bytes, profile_bytes, null, exported, view.pixels);
                return;
            }
            const summary = try codec.encode(a, .{ .status = "complete", .figure = @tagName(fig_kind), .masked_cells = scene_masked, .contour_count = scene_contours, .critical_count = scene_crits, .output = out, .bytes = exported.len, .width_pt = scene.width_pt, .height_pt = scene.height_pt, .provenance = prov }, 64 * 1024 * 1024);
            defer a.free(summary);
            try writeOutputs(init.io, out, exported, scene_path, scene_bytes);
            if (profile_bytes) |pb| try std.Io.File.stderr().writeStreamingAll(init.io, pb);
            try std.Io.File.stdout().writeStreamingAll(init.io, summary);
            return;
        } else {
            var ode = try fields_sci.solveOdeSystem(a, spec);
            defer ode.deinit();
            scene_extra_h_drift = ode.max_hamiltonian_drift;
            scene_steps = ode.total_steps;
            scene_blowups = ode.blow_up_count;
            resolved = if (fig_kind == .phase)
                try fields_layout.resolvePhase(a, &fs, spec, ode, fview)
            else
                try fields_layout.resolveFieldAtlas(a, &fs, spec, ode, fview);
            defer resolved.deinit();
            const scene = resolved.builder.value(if (inline_proto != null or is_png) @as(f64, @floatFromInt(view.pixels)) / resolved.builder.width else null);
            const exported = if (inline_proto != null or is_png)
                try exporter.png(a, scene, view.pixels, 64 * 1024 * 1024)
            else if (is_pdf)
                try pdf.exportPdf(a, scene, &fs, .{ .title = title, .subject = "Fano Science dynamical system" }, 64 * 1024 * 1024)
            else
                try exporter.svgModeFonts(a, scene, &fs, title, 32 * 1024 * 1024, svg_text);
            defer a.free(exported);
            const screen = view.composition == .terminal or view.composition == .narrow;
            const cfg = .{ .composition = view.composition, .figure = @tagName(fig_kind), .width_mm = if (screen) @as(?f64, null) else view.width_mm, .pixels = if (inline_proto != null or is_png) @as(?usize, view.pixels) else null, .policy = view.policy, .svg_text = @tagName(svg_text) };
            const prov = .{ .title = title, .renderer = "Blend2D 0.21.2 / Fano native PDF 1.7", .fonts = fonts.names, .font_sha256 = fonts.hashes, .configuration = cfg };
            const scene_bytes = if (scene_path != null) try codec.encode(a, .{ .figure = @tagName(fig_kind), .equal_aspect = true, .integrator = @tagName(ode.integrator), .total_steps = scene_steps, .blow_up_count = scene_blowups, .max_hamiltonian_drift = scene_extra_h_drift, .equilibria = ode.equilibria, .atlas_traj = ode.atlas_traj, .scene = scene, .provenance = prov }, 64 * 1024 * 1024) else null;
            defer if (scene_bytes) |e| a.free(e);
            var pbuf: [1024]u8 = undefined;
            const profile_bytes: ?[]const u8 = if (profile) blk: {
                var pw = std.Io.Writer.fixed(&pbuf);
                try std.json.Stringify.value(.{ .total_operation_ns = now(init.io) - t_solve0, .scene_charged_bytes = resolved.builder.charged }, .{}, &pw);
                try pw.writeByte('\n');
                break :blk pw.buffered();
            } else null;
            if (inline_proto) |ip| {
                try emitInline(a, init.io, init.environ_map, ip, inline_sizing, output, scene_path, scene_bytes, profile_bytes, null, exported, view.pixels);
                return;
            }
            const summary = try codec.encode(a, .{ .status = "complete", .figure = @tagName(fig_kind), .total_steps = scene_steps, .blow_up_count = scene_blowups, .max_hamiltonian_drift = scene_extra_h_drift, .output = out, .bytes = exported.len, .width_pt = scene.width_pt, .height_pt = scene.height_pt, .provenance = prov }, 64 * 1024 * 1024);
            defer a.free(summary);
            try writeOutputs(init.io, out, exported, scene_path, scene_bytes);
            if (profile_bytes) |pb| try std.Io.File.stderr().writeStreamingAll(init.io, pb);
            try std.Io.File.stdout().writeStreamingAll(init.io, summary);
            return;
        }
    }

    if (is_cmap_cmd) {
        sview.composition = switch (view.composition) {
            .publication => .publication,
            .engraving => .engraving,
            .terminal => .terminal,
            .narrow => .narrow,
        };
        sview.width_mm = view.width_mm;
        sview.pixels = view.pixels;
        sview.policy = view.policy;
        var res = try stats_layout.resolveColormapSpecimen(a, &fs, sview);
        defer res.deinit();
        const scene = res.builder.value(if (inline_proto != null or is_png) @as(f64, @floatFromInt(view.pixels)) / res.builder.width else null);
        var rt: exporter.Timings = .{};
        const exported = if (inline_proto != null or is_png)
            try exporter.pngTimed(a, scene, view.pixels, 64 * 1024 * 1024, init.io, &rt)
        else if (is_pdf)
            try pdf.exportPdf(a, scene, &fs, .{ .title = title, .subject = "Fano Science colour-map & scale specimen" }, 64 * 1024 * 1024)
        else
            try exporter.svgModeFonts(a, scene, &fs, title, 32 * 1024 * 1024, svg_text);
        defer a.free(exported);
        const config_provenance = .{ .composition = "colormap-specimen", .width_mm = view.width_mm, .pixels = if (inline_proto != null or is_png) @as(?usize, view.pixels) else null, .policy = view.policy, .svg_text = @tagName(svg_text) };
        const provenance = .{ .title = title, .renderer = "Blend2D 0.21.2 / Fano native PDF 1.7", .fonts = fonts.names, .font_sha256 = fonts.hashes, .configuration = config_provenance };
        const scene_bytes = if (scene_path != null) try codec.encode(a, .{ .figure = "colormap-specimen", .scene = scene, .provenance = provenance }, 64 * 1024 * 1024) else null;
        defer if (scene_bytes) |e| a.free(e);
        var pbuf: [256]u8 = undefined;
        const profile_bytes = if (profile) try std.fmt.bufPrint(&pbuf, "{{\"total_operation_ns\":{d},\"scene_charged_bytes\":{d}}}\n", .{ now(init.io) - begin, res.builder.charged }) else null;
        if (inline_proto) |ip| {
            try emitInline(a, init.io, init.environ_map, ip, inline_sizing, output, scene_path, scene_bytes, profile_bytes, null, exported, view.pixels);
            return;
        }
        const summary = try codec.encode(a, .{ .status = "complete", .output = out, .bytes = exported.len, .width_pt = scene.width_pt, .height_pt = scene.height_pt, .provenance = provenance }, 64 * 1024 * 1024);
        defer a.free(summary);
        try writeOutputs(init.io, out, exported, scene_path, scene_bytes);
        if (profile_bytes) |pb| try std.Io.File.stderr().writeStreamingAll(init.io, pb);
        try std.Io.File.stdout().writeStreamingAll(init.io, summary);
        return;
    }

    if (is_stats_cmd) {
        sview.composition = switch (view.composition) {
            .publication => .publication,
            .engraving => .engraving,
            .terminal => .terminal,
            .narrow => .narrow,
        };
        sview.width_mm = view.width_mm;
        sview.pixels = view.pixels;
        sview.policy = view.policy;
        sview.title = if (title_set) title else null;
        const fig_kind = stats_fig orelse return error.Usage;
        if ((sview.max_points != null or no_fit) and fig_kind != .scatter) return error.Usage;
        const limits: csv.Limits = .{};
        var t_read: i96 = undefined;
        var supplied_schema: schema.Schema = .{};
        defer supplied_schema.deinit();
        var table = blk: {
            const csv_bytes = if (std.mem.eql(u8, path, "-")) try csv.readInputBytes(a, init.io, std.Io.File.stdin(), limits.input_bytes) else try io_util.readLocal(a, init.io, path, limits.input_bytes);
            defer a.free(csv_bytes);
            t_read = now(init.io);
            if (stats_schema_path) |sp| {
                const sbytes = io_util.readLocal(a, init.io, sp, limits.metadata_bytes) catch |err| {
                    if (err == error.LimitInputBytes) return error.LimitMetadataBytes;
                    return err;
                };
                defer a.free(sbytes);
                supplied_schema = try schema.parse(a, sbytes, limits);
            }
            break :blk try csv.readTableFromBytesWithDelimiter(a, csv_bytes, limits, csv_delimiter);
        };
        defer table.deinit();
        const t_parse = now(init.io);
        var analysis = try stats_sci.analyzeWithSchema(a, table, sview.group_col, supplied_schema);
        defer analysis.deinit();
        const t_stats = now(init.io);
        var res = switch (fig_kind) {
            .distribution => try stats_layout.resolveDistribution(a, &fs, analysis, sview),
            .scatter => try stats_layout.resolveScatter(a, &fs, analysis, sview),
            .atlas => try stats_layout.resolveAtlas(a, &fs, analysis, sview),
        };
        defer res.deinit();
        const t_layout = now(init.io);
        const scene = res.builder.value(if (inline_proto != null or is_png) @as(f64, @floatFromInt(view.pixels)) / res.builder.width else null);
        const figure_title = if (scene.text.len > 0) scene.text[0].value else title;
        var times: [100]i96 = undefined;
        var render_times: [100]exporter.Timings = undefined;
        var exported: ?[]u8 = null;
        defer if (exported) |e| a.free(e);
        for (0..repeat) |i| {
            const t0 = now(init.io);
            if (exported) |e| a.free(e);
            exported = null;
            exported = if (inline_proto != null or is_png)
                try exporter.pngTimed(a, scene, view.pixels, 64 * 1024 * 1024, init.io, &render_times[i])
            else if (is_pdf)
                try pdf.exportPdf(a, scene, &fs, .{ .title = figure_title, .subject = "Fano Science statistical figure" }, 64 * 1024 * 1024)
            else
                try exporter.svgModeFonts(a, scene, &fs, figure_title, 32 * 1024 * 1024, svg_text);
            times[i] = now(init.io) - t0;
            if (!is_png and inline_proto == null) render_times[i] = .{};
        }
        const t_exp = now(init.io);
        const screen = view.composition == .terminal or view.composition == .narrow;
        const config_provenance = .{ .composition = view.composition, .figure = @tagName(fig_kind), .scale = @tagName(sview.scale), .width_mm = if (screen) @as(?f64, null) else view.width_mm, .pixels = if (inline_proto != null or is_png) @as(?usize, view.pixels) else null, .policy = view.policy, .svg_text = @tagName(svg_text) };
        const provenance = .{ .title = figure_title, .input_sha256 = analysis.source_sha256, .renderer = "Blend2D 0.21.2 static pipelines; serial; no JIT; native PDF 1.7", .fonts = fonts.names, .font_sha256 = fonts.hashes, .configuration = config_provenance };
        const scene_bytes = if (scene_path != null) try codec.encode(a, .{ .figure = @tagName(fig_kind), .scientific = analysis.inspection.value, .corr_pearson = analysis.corr_pearson, .corr_status = analysis.corr_status, .corr_paired = analysis.corr_paired, .panels = res.panels, .scene = scene, .provenance = provenance }, 64 * 1024 * 1024) else null;
        defer if (scene_bytes) |e| a.free(e);
        if (inline_proto) |ip| {
            var pbuf: [32768]u8 = undefined;
            const profile_bytes: ?[]const u8 = if (profile) blk: {
                var pw = std.Io.Writer.fixed(&pbuf);
                try std.json.Stringify.value(.{ .input_ns = t_read - begin, .parse_ns = t_parse - t_read, .stats_ns = t_stats - t_parse, .layout_ns = t_layout - t_stats, .export_ns = t_exp - t_layout, .export_repeats_ns = times[0..repeat], .total_operation_ns = t_exp - begin, .allocation_requests = alloc.requests, .peak_live_requested_bytes = alloc.peak_bytes, .scene_charged_bytes = res.builder.charged }, .{}, &pw);
                try pw.writeByte('\n');
                break :blk pw.buffered();
            } else null;
            try emitInline(a, init.io, init.environ_map, ip, inline_sizing, output, scene_path, scene_bytes, profile_bytes, null, exported.?, view.pixels);
            if (receipt_path) |rp| try writeReceipt(init.io, a, rp, command, path, output, exported.?, ip, inline_sizing.cursor_mode);
            return;
        }
        const summary = try codec.encode(a, .{ .status = "complete", .figure = @tagName(fig_kind), .rows = analysis.table_rows, .numeric_columns = analysis.numeric.len, .scatter_sampling = res.scatter_meta, .output = out, .bytes = exported.?.len, .width_pt = scene.width_pt, .height_pt = scene.height_pt, .provenance = provenance }, 64 * 1024 * 1024);
        defer a.free(summary);
        try writeOutputs(init.io, out, exported.?, scene_path, scene_bytes);
        if (receipt_path) |rp| try writeReceipt(init.io, a, rp, command, path, output, exported.?, null, .legacy);
        if (semantic_meta_path) |smp| {
            const pdims: PngDims = if (is_png) parsePngDimsOpt(exported.?) else .{};
            var meta_arena = std.heap.ArenaAllocator.init(a);
            defer meta_arena.deinit();
            const ma = meta_arena.allocator();
            var regs: std.ArrayList(sem_meta.Region) = .empty;
            for (res.panels) |pr| {
                const xs_sc: sem_meta.AxisScaleKind = if (pr.x_scale) |sk| sem_meta.scaleKindFromColormap(sk) else .linear;
                const ys_sc: sem_meta.AxisScaleKind = if (pr.y_scale) |sk| sem_meta.scaleKindFromColormap(sk) else .linear;
                const xd = pr.x_domain orelse [2]f64{ 0.0, 1.0 };
                const yd = pr.y_domain orelse [2]f64{ 0.0, 1.0 };
                const rect = sem_meta.RectPt{ .x = pr.rect.x, .y = pr.rect.y, .w = pr.rect.w, .h = pr.rect.h };
                if (!rect.isValid() or xd[1] <= xd[0] or yd[1] <= yd[0]) continue;
                var scat_opt: ?sem_meta.ScatterData = null;
                if (fig_kind == .scatter and analysis.numeric.len >= 2) {
                    const cx_i: usize = if (sview.col_x) |cx| blk: {
                        for (analysis.numeric, 0..) |nc, idx| if (std.mem.eql(u8, nc.name, cx)) break :blk idx;
                        break :blk 0;
                    } else 0;
                    const cy_i: usize = if (sview.col_y) |cy| blk: {
                        for (analysis.numeric, 0..) |nc, idx| if (std.mem.eql(u8, nc.name, cy)) break :blk idx;
                        break :blk 1;
                    } else 1;
                    const xc = analysis.numeric[cx_i];
                    const yc = analysis.numeric[cy_i];
                    const cnt = @min(xc.values.len, yc.values.len);
                    if (cnt <= sem_meta.Limits.max_observations) {
                        const x_arr = try ma.alloc(?f64, cnt);
                        const y_arr = try ma.alloc(?f64, cnt);
                        var miss_c: usize = 0;
                        for (0..cnt) |row_i| {
                            x_arr[row_i] = if (xc.values[row_i]) |v| (if (std.math.isFinite(v)) v else null) else null;
                            y_arr[row_i] = if (yc.values[row_i]) |v| (if (std.math.isFinite(v)) v else null) else null;
                            if (x_arr[row_i] == null or y_arr[row_i] == null) miss_c += 1;
                        }
                        scat_opt = .{
                            .obs_id_mode = .implicit_row,
                            .count = cnt,
                            .x = x_arr,
                            .y = y_arr,
                            .missing_count = miss_c,
                        };
                    }
                }
                try regs.append(ma, .{
                    .id = pr.id,
                    .kind = if (scat_opt != null) .scatter else .continuous_plot,
                    .rect_pt = rect,
                    .clip_pt = rect,
                    .x_axis = .{ .label = "x", .scale = xs_sc, .reversed = false, .domain_min = xd[0], .domain_max = xd[1], .linthresh = if (xs_sc == .symlog) sview.linthresh else null },
                    .y_axis = .{ .label = "y", .scale = ys_sc, .reversed = false, .domain_min = yd[0], .domain_max = yd[1], .linthresh = if (ys_sc == .symlog) sview.linthresh else null },
                    .value_kind = if (scat_opt != null) .exact_source else .estimated_coord,
                    .scatter = scat_opt,
                });
            }
            var dsha: [64]u8 = undefined;
            @memcpy(&dsha, analysis.source_sha256[0..64]);
            const lt_norm: f64 = if (sview.linthresh == 0.0) 0.0 else sview.linthresh;
            const params_desc = try std.fmt.allocPrint(ma, "fano-params-v1|cmd=stats|fig={s}|x={s}|y={s}|group={s}|scale={s}|linthresh={d}", .{
                @tagName(fig_kind), sview.col_x orelse "", sview.col_y orelse "", sview.group_col orelse "", @tagName(sview.scale), lt_norm,
            });
            const psha = sem_meta.sha256Hex(params_desc);
            try writeSemanticMetaFile(init.io, a, smp, .{
                .artifact_sha256 = sem_meta.sha256Hex(exported.?),
                .artifact_bytes = exported.?.len,
                .artifact_media_type = sem_meta.mediaTypeForPath(out),
                .canvas = .{ .width_pt = scene.width_pt, .height_pt = scene.height_pt, .raster_w = pdims.w, .raster_h = pdims.h, .point_to_pixel = scene.point_to_pixel },
                .analysis_params_sha256 = psha,
                .dataset_sha256 = dsha,
                .regions = regs.items,
            });
        }
        const t_done = now(init.io);
        if (profile) {
            var pbuf: [32768]u8 = undefined;
            var pw = std.Io.Writer.fixed(&pbuf);
            try std.json.Stringify.value(.{ .input_ns = t_read - begin, .parse_ns = t_parse - t_read, .stats_ns = t_stats - t_parse, .layout_ns = t_layout - t_stats, .export_ns = t_exp - t_layout, .export_repeats_ns = times[0..repeat], .sidecar_and_write_ns = t_done - t_exp, .total_operation_ns = t_done - begin, .allocation_requests = alloc.requests, .peak_live_requested_bytes = alloc.peak_bytes, .scene_charged_bytes = res.builder.charged }, .{}, &pw);
            try pw.writeByte('\n');
            try std.Io.File.stderr().writeStreamingAll(init.io, pw.buffered());
        }
        try std.Io.File.stdout().writeStreamingAll(init.io, summary);
        return;
    }

    if (is_typo_specimen) {
        var sb = try specimen.resolve(a, &fs, .{ .width_mm = view.width_mm, .policy = view.policy });
        defer sb.deinit();
        const scene = sb.value(if (inline_proto != null or is_png) @as(f64, @floatFromInt(view.pixels)) / sb.width else null);
        var rt: exporter.Timings = .{};
        const exported = if (inline_proto != null or is_png)
            try exporter.pngTimed(a, scene, view.pixels, 64 * 1024 * 1024, init.io, &rt)
        else if (is_pdf)
            try pdf.exportPdf(a, scene, &fs, .{ .title = title, .subject = "Fano Science typography & math specimen" }, 64 * 1024 * 1024)
        else
            try exporter.svgModeFonts(a, scene, &fs, title, 32 * 1024 * 1024, svg_text);
        defer a.free(exported);
        const config_provenance = .{ .composition = "typography-specimen", .width_mm = view.width_mm, .pixels = if (inline_proto != null or is_png) @as(?usize, view.pixels) else null, .policy = view.policy };
        const provenance = .{ .title = title, .renderer = "Blend2D 0.21.2 / Fano native PDF 1.7", .fonts = fonts.names, .font_sha256 = fonts.hashes, .configuration = config_provenance, .svg_text = @tagName(svg_text) };
        const scene_bytes = if (scene_path != null) try codec.encode(a, .{ .scene = scene, .provenance = provenance }, 64 * 1024 * 1024) else null;
        defer if (scene_bytes) |e| a.free(e);
        var pbuf: [256]u8 = undefined;
        const profile_bytes = if (profile) try std.fmt.bufPrint(&pbuf, "{{\"total_operation_ns\":{d},\"scene_charged_bytes\":{d}}}\n", .{ now(init.io) - begin, sb.charged }) else null;
        if (inline_proto) |ip| {
            try emitInline(a, init.io, init.environ_map, ip, inline_sizing, output, scene_path, scene_bytes, profile_bytes, null, exported, view.pixels);
            return;
        }
        const summary = try codec.encode(a, .{ .status = "complete", .output = out, .bytes = exported.len, .width_pt = scene.width_pt, .height_pt = scene.height_pt, .provenance = provenance }, 64 * 1024 * 1024);
        defer a.free(summary);
        try writeOutputs(init.io, out, exported, scene_path, scene_bytes);
        if (profile_bytes) |pb| try std.Io.File.stderr().writeStreamingAll(init.io, pb);
        try std.Io.File.stdout().writeStreamingAll(init.io, summary);
        return;
    }

    const bytes = if (std.mem.eql(u8, path, "-")) try csv.readInputBytes(a, init.io, std.Io.File.stdin(), 8 * 1024 * 1024) else try io_util.readLocal(a, init.io, path, 8 * 1024 * 1024);
    defer a.free(bytes);
    const consumed = now(init.io);
    var source = try input.parse(a, bytes, is_csv, .{});
    defer source.deinit();
    if (source.rows != 2 or source.cols != 2) return error.FigureRequires2x2;
    const parsed = now(init.io);
    try backend.check(backend.fano_backend_init());
    var result = try science.investigate(a, source, opts, init.io);
    defer result.deinit();
    const computed = now(init.io);
    const model = try figure.make(result.value);
    const modeled = now(init.io);
    const loaded = now(init.io);
    var resolved = try layout.resolve(a, &fs, model, result.value, view);
    defer resolved.deinit();
    const laid = now(init.io);
    const scene = resolved.builder.value(if (inline_proto != null or is_png) @as(f64, @floatFromInt(view.pixels)) / resolved.builder.width else null);
    var times: [100]i96 = undefined;
    var render_times: [100]exporter.Timings = undefined;
    var foreign_used: [100]u64 = undefined;
    var foreign_reserved: [100]u64 = undefined;
    var exported: ?[]u8 = null;
    defer if (exported) |e| a.free(e);
    for (0..repeat) |i| {
        const t = now(init.io);
        if (exported) |e| a.free(e);
        exported = null;
        exported = if (inline_proto != null or is_png)
            try exporter.pngTimed(a, scene, view.pixels, 64 * 1024 * 1024, init.io, &render_times[i])
        else if (is_pdf)
            try pdf.exportPdf(a, scene, &fs, .{ .title = title, .subject = "Fano Science linear transformation" }, 64 * 1024 * 1024)
        else
            try exporter.svgModeFonts(a, scene, &fs, title, 32 * 1024 * 1024, svg_text);
        times[i] = now(init.io) - t;
        if (!is_png and inline_proto == null) render_times[i] = .{};
        @import("graphics/native.zig").fg_memory(&foreign_used[i], &foreign_reserved[i]);
    }
    const rendered = now(init.io);
    const screen = view.composition == .terminal or view.composition == .narrow;
    const config_provenance = .{ .composition = view.composition, .width_mm = if (screen) @as(?f64, null) else view.width_mm, .pixels = if (inline_proto != null or is_png) @as(?usize, view.pixels) else null, .policy = view.policy, .svg_text = @tagName(svg_text) };
    const provenance = .{ .title = title, .input_sha256 = result.value.inputs.sha256, .numerical_backend = result.value.provenance.backend, .renderer = "Blend2D 0.21.2 static pipelines; serial; no JIT; native PDF 1.7", .fonts = fonts.names, .font_sha256 = fonts.hashes, .configuration = config_provenance, .glyph_policy = "pinned outlines + positioned glyph runs; no fallback" };
    const scene_bytes = if (scene_path != null) try codec.encode(a, .{ .model = model, .scientific = result.value, .views = resolved.views, .scene = scene, .provenance = provenance }, 64 * 1024 * 1024) else null;
    defer if (scene_bytes) |e| a.free(e);
    if (inline_proto) |ip| {
        var profile_buf: [32768]u8 = undefined;
        const profile_bytes: ?[]const u8 = if (profile) blk: {
            var profile_writer = std.Io.Writer.fixed(&profile_buf);
            try std.json.Stringify.value(.{ .input_ns = consumed - begin, .parse_ns = parsed - consumed, .science_ns = computed - parsed, .decomposition_ns = result.backend_ns, .postprocess_ns = result.post_ns, .model_ns = modeled - computed, .fonts_ns = loaded - modeled, .layout_and_outline_ns = laid - loaded, .export_ns = rendered - laid, .export_repeats_ns = times[0..repeat], .render_repeats = render_times[0..repeat], .foreign_pool_used = foreign_used[0..repeat], .foreign_pool_reserved = foreign_reserved[0..repeat], .total_operation_ns = rendered - begin, .allocation_requests = alloc.requests, .peak_live_requested_bytes = alloc.peak_bytes, .scene_charged_bytes = resolved.builder.charged }, .{}, &profile_writer);
            try profile_writer.writeByte('\n');
            break :blk profile_writer.buffered();
        } else null;
        try emitInline(a, init.io, init.environ_map, ip, inline_sizing, output, scene_path, scene_bytes, profile_bytes, null, exported.?, view.pixels);
        if (receipt_path) |rp| try writeReceipt(init.io, a, rp, command, path, output, exported.?, ip, inline_sizing.cursor_mode);
        return;
    }
    const summary = try codec.encode(a, .{ .status = "complete", .scientific = result.value, .output = out, .bytes = exported.?.len, .width_pt = scene.width_pt, .height_pt = scene.height_pt, .geometry_status = model.geometry_status, .provenance = provenance }, 64 * 1024 * 1024);
    defer a.free(summary);
    try writeOutputs(init.io, out, exported.?, scene_path, scene_bytes);
    if (receipt_path) |rp| try writeReceipt(init.io, a, rp, command, path, output, exported.?, null, .legacy);
    if (semantic_meta_path) |smp| {
        const pdims: PngDims = if (is_png) parsePngDimsOpt(exported.?) else .{};
        var meta_arena = std.heap.ArenaAllocator.init(a);
        defer meta_arena.deinit();
        const ma = meta_arena.allocator();
        var regs: std.ArrayList(sem_meta.Region) = .empty;
        for (resolved.views, 0..) |ov, vi| {
            const v = ov orelse continue;
            const rect = sem_meta.RectPt{ .x = v.rect.x, .y = v.rect.y, .w = v.rect.w, .h = v.rect.h };
            if (!rect.isValid() or !std.math.isFinite(v.domain) or v.domain <= 0) continue;
            const y_dom = v.domain * v.rect.h / v.rect.w;
            try regs.append(ma, .{
                .id = if (vi == 0) "reference_space" else "transformed_space",
                .kind = .continuous_plot,
                .rect_pt = rect,
                .clip_pt = rect,
                .x_axis = .{ .label = "x", .scale = .linear, .reversed = false, .domain_min = -v.domain, .domain_max = v.domain },
                .y_axis = .{ .label = "y", .scale = .linear, .reversed = false, .domain_min = -y_dom, .domain_max = y_dom },
                .value_kind = .estimated_coord,
                .note = "2x2 transformation plane; exact matrix values stored in matrix region metadata when emitted.",
            });
        }
        var dsha: [64]u8 = undefined;
        @memcpy(&dsha, result.value.inputs.sha256[0..64]);
        const rt_norm: ?f64 = if (opts.rank_tol) |rv| (if (rv == 0.0) @as(f64, 0.0) else rv) else null;
        const params_desc = try std.fmt.allocPrint(ma, "fano-params-v1|cmd=matrix|fig=transformation|eigen={}|symmetric={}|rank_tol={?}", .{
            opts.eigen, opts.symmetric, rt_norm,
        });
        try writeSemanticMetaFile(init.io, a, smp, .{
            .artifact_sha256 = sem_meta.sha256Hex(exported.?),
            .artifact_bytes = exported.?.len,
            .artifact_media_type = sem_meta.mediaTypeForPath(out),
            .canvas = .{ .width_pt = scene.width_pt, .height_pt = scene.height_pt, .raster_w = pdims.w, .raster_h = pdims.h, .point_to_pixel = scene.point_to_pixel },
            .analysis_params_sha256 = sem_meta.sha256Hex(params_desc),
            .dataset_sha256 = dsha,
            .regions = regs.items,
        });
    }
    const written = now(init.io);
    if (profile) {
        var profile_buf: [32768]u8 = undefined;
        var profile_writer = std.Io.Writer.fixed(&profile_buf);
        try std.json.Stringify.value(.{ .input_ns = consumed - begin, .parse_ns = parsed - consumed, .science_ns = computed - parsed, .decomposition_ns = result.backend_ns, .postprocess_ns = result.post_ns, .model_ns = modeled - computed, .fonts_ns = loaded - modeled, .layout_and_outline_ns = laid - loaded, .export_ns = rendered - laid, .export_repeats_ns = times[0..repeat], .render_repeats = render_times[0..repeat], .foreign_pool_used = foreign_used[0..repeat], .foreign_pool_reserved = foreign_reserved[0..repeat], .sidecar_and_write_ns = written - rendered, .total_operation_ns = written - begin, .allocation_requests = alloc.requests, .peak_live_requested_bytes = alloc.peak_bytes, .scene_charged_bytes = resolved.builder.charged }, .{}, &profile_writer);
        try profile_writer.writeByte('\n');
        try std.Io.File.stderr().writeStreamingAll(init.io, profile_writer.buffered());
    }
    try std.Io.File.stdout().writeStreamingAll(init.io, summary);
}
