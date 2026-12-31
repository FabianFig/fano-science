//! L09 Stateful Interactive Scientific Session Engine.
//! Holds loaded dataset / field / image / live telemetry stream in bounded memory.
//! Supports both direct Zig API calls (for embedded Fano host integration) and
//! newline-delimited JSON-RPC pipe sessions (`fanosci-figure session`).
const std = @import("std");
const s = @import("scene.zig");
const fonts = @import("fonts.zig");
const color = @import("color.zig");
const exporter = @import("export.zig");
const pdf = @import("pdf.zig");
const tproto = @import("terminal_proto.zig");
const isci = @import("image_science.zig");
const ilay = @import("image_layout.zig");
const tsci = @import("telemetry_science.zig");
const tlay = @import("telemetry_layout.zig");
const fsci = @import("fields_science.zig");
const flay = @import("fields_layout.zig");

pub const max_appended_records: usize = 100_000;
pub const max_cmd_bytes: usize = 8 * 1024 * 1024;

pub const Kind = enum { none, image, telemetry, field };

pub const Viewport = struct {
    stretch: isci.StretchKind = .linear,
    colormap: ilay.ColormapChoice = .sequential,
    treatment: color.Treatment = .color,
    transect: ?isci.TransectSpec = null,
    roi: ?isci.RoiSpec = null,
    ema_alpha: ?f64 = null,
    y_scale: @import("colormap.zig").ScaleKind = .linear,
    x_min: ?f64 = null,
    x_max: ?f64 = null,
    y_min: ?f64 = null,
    y_max: ?f64 = null,
};

pub const ResizeState = struct {
    cols: u32 = 80,
    rows: u32 = 24,
    cell_px_w: u32 = 9,
    cell_px_h: u32 = 18,
    ground: color.Ground = .dark,
    composition: enum { publication, engraving, terminal, narrow } = .terminal,
    width_mm: f64 = 180,
    pixels: usize = 960,
};

pub const ActivePanel = struct {
    name: []const u8,
    rect_pt: s.Rect,
    data_x0: f64,
    data_x1: f64,
    data_y0: f64,
    data_y1: f64,
};

pub const InspectHit = struct {
    hit: bool = false,
    panel: ?[]const u8 = null,
    ix: ?u32 = null,
    iy: ?u32 = null,
    x: ?f64 = null,
    y: ?f64 = null,
    value: ?f64 = null,
    is_nan: bool = false,
    region_id: ?u32 = null,
    step: ?i64 = null,
};

pub const RenderResult = struct {
    bytes: []u8,
    width_pt: f64,
    height_pt: f64,
    pixels: usize,
    layout_ms: f64,
    render_ms: f64,
    encode_ms: f64,
    charged_bytes: usize,
};

pub const Session = struct {
    a: std.mem.Allocator,
    fs: *const fonts.Fonts,
    kind: Kind = .none,
    figure: []const u8 = "",
    vp: Viewport = .{},
    rs: ResizeState = .{},
    last_width_pt: f64 = 0,
    last_height_pt: f64 = 0,
    last_scale: f64 = 1.0,
    active_panel: ?ActivePanel = null,

    image_data: ?isci.ImageData = null,
    telem_buf: std.ArrayList(u8) = .empty,
    telem_records: usize = 0,
    telem_data: ?tsci.TelemetryResult = null,
    field_arena: ?std.heap.ArenaAllocator = null,
    field_spec: ?fsci.Spec = null,
    field_data: ?fsci.FieldResult = null,

    pub fn init(a: std.mem.Allocator, fs: *const fonts.Fonts) Session {
        return .{ .a = a, .fs = fs };
    }

    pub fn deinit(self: *Session) void {
        self.reset();
        self.telem_buf.deinit(self.a);
        self.* = undefined;
    }

    pub fn reset(self: *Session) void {
        if (self.image_data) |*id| id.deinit();
        self.image_data = null;
        if (self.telem_data) |*td| td.deinit();
        self.telem_data = null;
        self.telem_buf.clearRetainingCapacity();
        self.telem_records = 0;
        if (self.field_data) |*fd| fd.deinit();
        self.field_data = null;
        self.field_spec = null;
        if (self.field_arena) |*fa| fa.deinit();
        self.field_arena = null;
        self.kind = .none;
        self.figure = "";
        self.active_panel = null;
        self.vp = .{};
    }

    pub fn loadImageJson(self: *Session, json_bytes: []const u8, figure: []const u8) !void {
        self.reset();
        const id = try isci.loadJson(self.a, json_bytes);
        self.image_data = id;
        self.kind = .image;
        self.figure = if (std.mem.eql(u8, figure, "segmentation"))
            "segmentation"
        else if (std.mem.eql(u8, figure, "image-compare"))
            "image-compare"
        else
            "image-atlas";
    }

    pub fn loadTelemetryJsonl(self: *Session, jsonl_bytes: []const u8, figure: []const u8) !void {
        self.reset();
        try self.telem_buf.appendSlice(self.a, jsonl_bytes);
        if (jsonl_bytes.len > 0 and jsonl_bytes[jsonl_bytes.len - 1] != '\n') {
            try self.telem_buf.append(self.a, '\n');
        }
        try self.reparseTelemetry();
        self.kind = .telemetry;
        self.figure = if (std.mem.eql(u8, figure, "sweep-atlas"))
            "sweep-atlas"
        else if (std.mem.eql(u8, figure, "solver-trace"))
            "solver-trace"
        else
            "training-curve";
    }

    pub fn appendTelemetryJsonl(self: *Session, line: []const u8) !void {
        if (self.kind != .telemetry) return error.InvalidSessionState;
        if (self.telem_records >= max_appended_records) return error.LimitSessionRecords;
        try self.telem_buf.appendSlice(self.a, line);
        if (line.len > 0 and line[line.len - 1] != '\n') try self.telem_buf.append(self.a, '\n');
        try self.reparseTelemetry();
    }

    fn reparseTelemetry(self: *Session) !void {
        const next = try tsci.parseJsonl(self.a, self.telem_buf.items, .{ .ema_alpha = self.vp.ema_alpha });
        if (self.telem_data) |*old| old.deinit();
        self.telem_data = next;
        self.telem_records = next.raw_records;
    }

    pub fn loadFieldJson(self: *Session, json_bytes: []const u8) !void {
        self.reset();
        var fa = std.heap.ArenaAllocator.init(self.a);
        errdefer fa.deinit();
        const spec = try flay.parseSpecJson(fa.allocator(), json_bytes);
        const fd = try fsci.solveScalarField(self.a, spec);
        self.field_arena = fa;
        self.field_spec = spec;
        self.field_data = fd;
        self.kind = .field;
        self.figure = "contour";
    }

    pub fn setViewport(self: *Session, vp: Viewport) !void {
        if (vp.x_min != null and vp.x_max != null and (vp.x_max.? <= vp.x_min.? or !std.math.isFinite(vp.x_min.?) or !std.math.isFinite(vp.x_max.?))) return error.InvalidViewport;
        if (vp.y_min != null and vp.y_max != null and (vp.y_max.? <= vp.y_min.? or !std.math.isFinite(vp.y_min.?) or !std.math.isFinite(vp.y_max.?))) return error.InvalidViewport;
        self.vp = vp;
        if (self.kind == .image) {
            if (self.image_data) |*id| {
                if (vp.roi) |roi| id.roi = roi;
                if (vp.transect) |tr| {
                    id.transect = tr;
                    id.transect_samples = try isci.sampleTransect(id.arena.allocator(), id.width, id.height, id.pixel_size_x, id.pixel_size_y, id.values, tr);
                }
            }
        }
    }

    pub fn resize(self: *Session, cols: u32, rows: u32, cell_px_w: u32, cell_px_h: u32, ground: color.Ground) void {
        const eff_cols = @max(@as(u32, 40), @min(@as(u32, 400), cols));
        const eff_cw = @max(@as(u32, 6), @min(@as(u32, 32), cell_px_w));
        const is_narrow = eff_cols <= 64;
        const target_px = std.math.clamp(@as(usize, eff_cols) * @as(usize, eff_cw), 480, 2048);
        self.rs = .{
            .cols = eff_cols,
            .rows = @max(@as(u32, 12), @min(@as(u32, 200), rows)),
            .cell_px_w = eff_cw,
            .cell_px_h = @max(@as(u32, 10), @min(@as(u32, 64), cell_px_h)),
            .ground = ground,
            .composition = if (is_narrow) .narrow else .terminal,
            .pixels = if (is_narrow) 560 else target_px,
        };
    }

    /// Resolve current scene and record active panel bounds for coordinate hit-testing (`inspect`).
    fn buildScene(self: *Session) !struct { builder: s.Builder, scale: f64 } {
        const pol: color.Policy = .{ .treatment = self.vp.treatment, .ground = self.rs.ground };
        switch (self.kind) {
            .image => {
                const id = if (self.image_data) |*p| p else return error.InvalidSessionState;
                const ic: ilay.Composition = switch (self.rs.composition) {
                    .publication => .publication,
                    .engraving => .engraving,
                    .terminal => .terminal,
                    .narrow => .narrow,
                };
                const res = if (std.mem.eql(u8, self.figure, "segmentation"))
                    try ilay.resolveSegmentation(self.a, self.fs, id, .{ .composition = ic, .width_mm = self.rs.width_mm, .pixels = self.rs.pixels, .policy = pol, .stretch = self.vp.stretch, .colormap = self.vp.colormap })
                else if (std.mem.eql(u8, self.figure, "image-compare"))
                    try ilay.resolveImageCompare(self.a, self.fs, id, .{ .composition = ic, .width_mm = self.rs.width_mm, .pixels = self.rs.pixels, .policy = pol, .stretch = self.vp.stretch, .colormap = self.vp.colormap })
                else
                    try ilay.resolveImageAtlas(self.a, self.fs, id, .{ .composition = ic, .width_mm = self.rs.width_mm, .pixels = self.rs.pixels, .policy = pol, .stretch = self.vp.stretch, .colormap = self.vp.colormap });
                const scale = @as(f64, @floatFromInt(self.rs.pixels)) / res.builder.width;
                self.last_width_pt = res.builder.width;
                self.last_height_pt = res.builder.height;
                self.last_scale = scale;
                if (res.builder.images.items.len > 0) {
                    const ir = res.builder.images.items[0].rect;
                    self.active_panel = .{
                        .name = "image",
                        .rect_pt = ir,
                        .data_x0 = 0,
                        .data_x1 = @as(f64, @floatFromInt(id.width)) * id.pixel_size_x,
                        .data_y0 = 0,
                        .data_y1 = @as(f64, @floatFromInt(id.height)) * id.pixel_size_y,
                    };
                }
                return .{ .builder = res.builder, .scale = scale };
            },
            .telemetry => {
                const td = self.telem_data orelse return error.InvalidSessionState;
                const tc: tlay.Composition = switch (self.rs.composition) {
                    .publication => .publication,
                    .engraving => .engraving,
                    .terminal => .terminal,
                    .narrow => .narrow,
                };
                const res = if (std.mem.eql(u8, self.figure, "sweep-atlas"))
                    try tlay.resolveSweepAtlas(self.a, self.fs, td, .{ .composition = tc, .width_mm = self.rs.width_mm, .pixels = self.rs.pixels, .policy = pol, .y_scale = self.vp.y_scale, .ema_alpha = self.vp.ema_alpha })
                else if (std.mem.eql(u8, self.figure, "solver-trace"))
                    try tlay.resolveSolverTrace(self.a, self.fs, td, .{ .composition = tc, .width_mm = self.rs.width_mm, .pixels = self.rs.pixels, .policy = pol, .y_scale = self.vp.y_scale, .ema_alpha = self.vp.ema_alpha })
                else
                    try tlay.resolveTrainingCurve(self.a, self.fs, td, .{ .composition = tc, .width_mm = self.rs.width_mm, .pixels = self.rs.pixels, .policy = pol, .y_scale = self.vp.y_scale, .ema_alpha = self.vp.ema_alpha });
                const scale = @as(f64, @floatFromInt(self.rs.pixels)) / res.builder.width;
                self.last_width_pt = res.builder.width;
                self.last_height_pt = res.builder.height;
                self.last_scale = scale;
                const left_pad: f64 = if (self.rs.composition == .narrow) 34 else 42;
                const margin: f64 = 20;
                self.active_panel = .{
                    .name = "telemetry",
                    .rect_pt = .{ .x = margin + left_pad, .y = 66, .w = res.builder.width - 2 * margin - left_pad - 6, .h = if (self.rs.composition == .narrow) 98 else 120 },
                    .data_x0 = @floatFromInt(td.step_min),
                    .data_x1 = @floatFromInt(@max(td.step_min + 1, td.step_max)),
                    .data_y0 = 0,
                    .data_y1 = 1,
                };
                return .{ .builder = res.builder, .scale = scale };
            },
            .field => {
                const spec = self.field_spec orelse return error.InvalidSessionState;
                const fd = self.field_data orelse return error.InvalidSessionState;
                const fc: flay.Composition = switch (self.rs.composition) {
                    .publication => .publication,
                    .engraving => .engraving,
                    .terminal => .terminal,
                    .narrow => .narrow,
                };
                const res = try flay.resolveContour(self.a, self.fs, spec, fd, .{ .composition = fc, .width_mm = self.rs.width_mm, .pixels = self.rs.pixels, .policy = pol });
                const scale = @as(f64, @floatFromInt(self.rs.pixels)) / res.builder.width;
                self.last_width_pt = res.builder.width;
                self.last_height_pt = res.builder.height;
                self.last_scale = scale;
                self.active_panel = .{
                    .name = "field",
                    .rect_pt = .{ .x = 58, .y = 66, .w = res.builder.width - 110, .h = 180 },
                    .data_x0 = spec.domain.x_min,
                    .data_x1 = spec.domain.x_max,
                    .data_y0 = spec.domain.y_min,
                    .data_y1 = spec.domain.y_max,
                };
                return .{ .builder = res.builder, .scale = scale };
            },
            .none => return error.InvalidSessionState,
        }
    }

    /// Scientific coordinate hit-testing (`px -> pt -> data`).
    pub fn inspect(self: *const Session, px_x: f64, px_y: f64) InspectHit {
        const panel = self.active_panel orelse return .{};
        if (self.last_scale <= 0) return .{};
        const pt_x = px_x / self.last_scale;
        const pt_y = px_y / self.last_scale;
        const r = panel.rect_pt;
        if (pt_x < r.x or pt_x > r.x + r.w or pt_y < r.y or pt_y > r.y + r.h or r.w <= 0 or r.h <= 0) {
            return .{ .hit = false, .panel = null };
        }
        const u = std.math.clamp((pt_x - r.x) / r.w, 0.0, 0.999999);
        const v = std.math.clamp((pt_y - r.y) / r.h, 0.0, 0.999999);
        switch (self.kind) {
            .image => {
                const id = if (self.image_data) |*p| p else return .{};
                const ix: u32 = @intFromFloat(@floor(u * @as(f64, @floatFromInt(id.width))));
                const iy: u32 = @intFromFloat(@floor(v * @as(f64, @floatFromInt(id.height))));
                const idx = @as(usize, iy) * @as(usize, id.width) + @as(usize, ix);
                const raw_v = id.values[idx];
                const reg_id: ?u32 = if (id.mask) |m| (if (m[idx] > 0) @as(u32, @intCast(m[idx])) else null) else null;
                return .{
                    .hit = true,
                    .panel = panel.name,
                    .ix = ix,
                    .iy = iy,
                    .x = (@as(f64, @floatFromInt(ix)) + 0.5) * id.pixel_size_x,
                    .y = (@as(f64, @floatFromInt(iy)) + 0.5) * id.pixel_size_y,
                    .value = raw_v,
                    .is_nan = (raw_v == null),
                    .region_id = reg_id,
                };
            },
            .telemetry => {
                const step_f = panel.data_x0 + u * (panel.data_x1 - panel.data_x0);
                const step_i: i64 = @intFromFloat(@round(step_f));
                var near_v: ?f64 = null;
                if (self.telem_data) |td| {
                    if (td.train_loss) |tl| {
                        var best_d: u64 = std.math.maxInt(u64);
                        for (tl.samples) |sm| {
                            const d = @abs(sm.step - step_i);
                            if (d < best_d) {
                                best_d = d;
                                near_v = sm.value;
                            }
                        }
                    }
                }
                return .{
                    .hit = true,
                    .panel = panel.name,
                    .step = step_i,
                    .x = @floatFromInt(step_i),
                    .value = near_v,
                    .is_nan = (near_v == null),
                };
            },
            .field => {
                const fx = panel.data_x0 + u * (panel.data_x1 - panel.data_x0);
                const fy = panel.data_y1 - v * (panel.data_y1 - panel.data_y0);
                var val: ?f64 = null;
                if (self.field_data) |fd| {
                    const gx: usize = @intFromFloat(@round(u * @as(f64, @floatFromInt(fd.nx - 1))));
                    const gy: usize = @intFromFloat(@round((1.0 - v) * @as(f64, @floatFromInt(fd.ny - 1))));
                    val = fd.values[@min(fd.values.len - 1, gy * fd.nx + gx)];
                }
                return .{
                    .hit = true,
                    .panel = panel.name,
                    .x = fx,
                    .y = fy,
                    .value = val,
                    .is_nan = (val == null or !std.math.isFinite(val.?)),
                };
            },
            .none => return .{},
        }
    }

    pub fn renderPng(self: *Session, io: ?std.Io, max_bytes: usize) !RenderResult {
        const t0 = if (io) |i| std.Io.Clock.awake.now(i).toNanoseconds() else 0;
        var built = try self.buildScene();
        defer built.builder.deinit();
        const t1 = if (io) |i| std.Io.Clock.awake.now(i).toNanoseconds() else 0;
        const val = built.builder.value(built.scale);
        var tm: exporter.Timings = .{};
        const png_bytes = try exporter.pngTimed(self.a, val, self.rs.pixels, max_bytes, io, &tm);
        const t2 = if (io) |i| std.Io.Clock.awake.now(i).toNanoseconds() else 0;
        return .{
            .bytes = png_bytes,
            .width_pt = val.width_pt,
            .height_pt = val.height_pt,
            .pixels = self.rs.pixels,
            .layout_ms = @as(f64, @floatFromInt(t1 - t0)) / 1e6,
            .render_ms = @as(f64, @floatFromInt(tm.raster_ns)) / 1e6,
            .encode_ms = @as(f64, @floatFromInt(tm.png_encode_ns + (t2 - t1 - tm.raster_ns - tm.png_encode_ns))) / 1e6,
            .charged_bytes = built.builder.charged,
        };
    }

    pub fn renderPdf(self: *Session, title: []const u8, max_bytes: usize) ![]u8 {
        var built = try self.buildScene();
        defer built.builder.deinit();
        const val = built.builder.value(null);
        return pdf.exportPdf(self.a, val, self.fs, .{ .title = title, .subject = "Fano Science interactive snapshot PDF" }, max_bytes);
    }

    pub fn renderKittyApc(self: *Session, io: ?std.Io, opts: tproto.KittyOptions) ![]u8 {
        const rr = try self.renderPng(io, opts.max_bytes);
        defer self.a.free(rr.bytes);
        return tproto.emitKittyPng(self.a, rr.bytes, opts);
    }

    pub fn renderIterm2Osc1337(self: *Session, io: ?std.Io, opts: tproto.Iterm2Options) ![]u8 {
        const rr = try self.renderPng(io, opts.max_bytes);
        defer self.a.free(rr.bytes);
        return tproto.emitIterm2Png(self.a, rr.bytes, opts);
    }
};

/// Execute a single JSON-RPC command line against `sess` and return a JSON response line (with trailing `\n`).
pub fn handleJsonCommand(a: std.mem.Allocator, io: std.Io, sess: *Session, line: []const u8) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const z = arena.allocator();
    const parsed = std.json.parseFromSlice(std.json.Value, z, line, .{}) catch {
        return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"MalformedJson\"}}\n", .{});
    };
    if (parsed.value != .object) return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"InvalidCommand\"}}\n", .{});
    const obj = parsed.value.object;
    const cmd_v = obj.get("cmd") orelse return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"MissingCmd\"}}\n", .{});
    if (cmd_v != .string) return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"InvalidCmd\"}}\n", .{});
    const cmd = cmd_v.string;

    if (std.mem.eql(u8, cmd, "reset")) {
        sess.reset();
        return std.fmt.allocPrint(a, "{{\"ok\":true,\"cmd\":\"reset\"}}\n", .{});
    } else if (std.mem.eql(u8, cmd, "close")) {
        sess.reset();
        return std.fmt.allocPrint(a, "{{\"ok\":true,\"cmd\":\"close\"}}\n", .{});
    } else if (std.mem.eql(u8, cmd, "load")) {
        const kind_s = if (obj.get("kind")) |v| (if (v == .string) v.string else "") else "";
        const fig_s = if (obj.get("figure")) |v| (if (v == .string) v.string else "") else "";
        const data_path = if (obj.get("path")) |v| (if (v == .string) v.string else "") else "";
        if (data_path.len == 0) return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"MissingPath\"}}\n", .{});
        const bytes = @import("../io_util.zig").readLocal(z, io, data_path, 32 * 1024 * 1024) catch |err| {
            return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"{s}\"}}\n", .{@errorName(err)});
        };
        if (std.mem.eql(u8, kind_s, "image")) {
            sess.loadImageJson(bytes, fig_s) catch |err| return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"{s}\"}}\n", .{@errorName(err)});
        } else if (std.mem.eql(u8, kind_s, "telemetry")) {
            sess.loadTelemetryJsonl(bytes, fig_s) catch |err| return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"{s}\"}}\n", .{@errorName(err)});
        } else if (std.mem.eql(u8, kind_s, "field")) {
            sess.loadFieldJson(bytes) catch |err| return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"{s}\"}}\n", .{@errorName(err)});
        } else {
            return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"UnsupportedKind\"}}\n", .{});
        }
        return std.fmt.allocPrint(a, "{{\"ok\":true,\"cmd\":\"load\",\"kind\":\"{s}\",\"figure\":\"{s}\"}}\n", .{ @tagName(sess.kind), sess.figure });
    } else if (std.mem.eql(u8, cmd, "resize")) {
        const cols: u32 = if (obj.get("cols")) |v| (if (v == .integer) @intCast(@max(40, v.integer)) else 80) else 80;
        const rows: u32 = if (obj.get("rows")) |v| (if (v == .integer) @intCast(@max(12, v.integer)) else 24) else 24;
        const cw: u32 = if (obj.get("cell_px_w")) |v| (if (v == .integer) @intCast(@max(6, v.integer)) else 9) else 9;
        const ch: u32 = if (obj.get("cell_px_h")) |v| (if (v == .integer) @intCast(@max(10, v.integer)) else 18) else 18;
        const bg_s = if (obj.get("background")) |v| (if (v == .string) v.string else "dark") else "dark";
        const bg = std.meta.stringToEnum(color.Ground, bg_s) orelse .dark;
        sess.resize(cols, rows, cw, ch, bg);
        return std.fmt.allocPrint(a, "{{\"ok\":true,\"cmd\":\"resize\",\"cols\":{d},\"pixels\":{d},\"composition\":\"{s}\"}}\n", .{ sess.rs.cols, sess.rs.pixels, @tagName(sess.rs.composition) });
    } else if (std.mem.eql(u8, cmd, "viewport")) {
        var vp = sess.vp;
        if (obj.get("stretch")) |v| if (v == .string) {
            vp.stretch = std.meta.stringToEnum(isci.StretchKind, v.string) orelse return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"InvalidStretch\"}}\n", .{});
        };
        if (obj.get("treatment")) |v| if (v == .string) {
            vp.treatment = std.meta.stringToEnum(color.Treatment, v.string) orelse return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"InvalidTreatment\"}}\n", .{});
        };
        if (obj.get("x_min")) |v| if (v == .float) {
            vp.x_min = v.float;
        } else if (v == .integer) {
            vp.x_min = @floatFromInt(v.integer);
        };
        if (obj.get("x_max")) |v| if (v == .float) {
            vp.x_max = v.float;
        } else if (v == .integer) {
            vp.x_max = @floatFromInt(v.integer);
        };
        sess.setViewport(vp) catch |err| return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"{s}\"}}\n", .{@errorName(err)});
        return std.fmt.allocPrint(a, "{{\"ok\":true,\"cmd\":\"viewport\",\"stretch\":\"{s}\",\"treatment\":\"{s}\"}}\n", .{ @tagName(sess.vp.stretch), @tagName(sess.vp.treatment) });
    } else if (std.mem.eql(u8, cmd, "append")) {
        const rec_v = obj.get("record") orelse return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"MissingRecord\"}}\n", .{});
        const rec_s = std.json.Stringify.valueAlloc(z, rec_v, .{}) catch return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"SerializeError\"}}\n", .{});
        sess.appendTelemetryJsonl(rec_s) catch |err| return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"{s}\"}}\n", .{@errorName(err)});
        return std.fmt.allocPrint(a, "{{\"ok\":true,\"cmd\":\"append\",\"records\":{d}}}\n", .{sess.telem_records});
    } else if (std.mem.eql(u8, cmd, "inspect")) {
        const px_x: f64 = if (obj.get("px_x")) |v| (if (v == .float) v.float else if (v == .integer) @floatFromInt(v.integer) else -1) else -1;
        const px_y: f64 = if (obj.get("px_y")) |v| (if (v == .float) v.float else if (v == .integer) @floatFromInt(v.integer) else -1) else -1;
        const hit = sess.inspect(px_x, px_y);
        return std.json.Stringify.valueAlloc(a, .{
            .ok = true,
            .cmd = "inspect",
            .hit = hit.hit,
            .panel = hit.panel,
            .ix = hit.ix,
            .iy = hit.iy,
            .x = hit.x,
            .y = hit.y,
            .value = hit.value,
            .is_nan = hit.is_nan,
            .region_id = hit.region_id,
            .step = hit.step,
        }, .{}) catch return error.OutOfMemory;
    } else if (std.mem.eql(u8, cmd, "render")) {
        const out_path = if (obj.get("export")) |v| (if (v == .string) v.string else "") else "";
        const rr = sess.renderPng(io, 32 * 1024 * 1024) catch |err| return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"{s}\"}}\n", .{@errorName(err)});
        defer a.free(rr.bytes);
        if (out_path.len > 0) {
            const f = std.Io.Dir.cwd().createFile(io, out_path, .{ .exclusive = true }) catch |err| {
                return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"{s}\"}}\n", .{@errorName(err)});
            };
            defer f.close(io);
            try f.writeStreamingAll(io, rr.bytes);
        }
        return std.fmt.allocPrint(a, "{{\"ok\":true,\"cmd\":\"render\",\"bytes\":{d},\"pixels\":{d},\"layout_ms\":{d:.3},\"render_ms\":{d:.3},\"encode_ms\":{d:.3},\"charged_bytes\":{d}}}\n", .{
            rr.bytes.len, rr.pixels, rr.layout_ms, rr.render_ms, rr.encode_ms, rr.charged_bytes,
        });
    }
    return std.fmt.allocPrint(a, "{{\"ok\":false,\"error\":\"UnknownCommand\"}}\n", .{});
}

/// Run an interactive newline-delimited JSON session loop over stdin/stdout.
pub fn runPipe(a: std.mem.Allocator, io: std.Io, fs: *const fonts.Fonts) !void {
    var sess = Session.init(a, fs);
    defer sess.deinit();
    const stdin = std.Io.File.stdin();
    const stdout = std.Io.File.stdout();
    const all = try @import("../input/csv.zig").readInputBytes(a, io, stdin, max_cmd_bytes);
    defer a.free(all);
    var lines = std.mem.splitScalar(u8, all, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0) continue;
        const resp = try handleJsonCommand(a, io, &sess, line);
        defer a.free(resp);
        try stdout.writeStreamingAll(io, resp);
        if (resp.len > 0 and resp[resp.len - 1] != '\n') try stdout.writeStreamingAll(io, "\n");
        if (std.mem.indexOf(u8, resp, "\"cmd\":\"close\"") != null) break;
    }
}
