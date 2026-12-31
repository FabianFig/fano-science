//! C01 Authoritative Companion Semantic Metadata (`fano-semantic-scene-1`).
//! Pure Zig, zero C++ dependencies. Binds companion metadata to immutable
//! scientific artifacts via SHA-256, byte length, and media type.
//!
//! Security & Trust Semantics:
//!   - Matching artifact hashes prove BYTE IDENTITY ONLY, never authenticity,
//!     trust, or mathematical correctness.
//!   - Optional `semantic_content_sha256` self-hash is intentionally deferred in C01
//!     to avoid shipping an ambiguous non-RFC-8785 canonicalizer.
const std = @import("std");
const scales = @import("scales.zig");
const cmap = @import("colormap.zig");

pub const SCHEMA_VERSION = "fano-semantic-scene-1";
pub const COORD_SYSTEM = "scene_pt_top_left";

pub const Limits = struct {
    pub const max_serialized_bytes: usize = 32 * 1024 * 1024;
    pub const max_parsed_bytes: usize = 64 * 1024 * 1024;
    pub const max_json_depth: usize = 16;
    pub const max_regions: usize = 64;
    pub const max_observations: usize = 100_000;
    pub const max_matrix_dim: usize = 128;
    pub const max_matrix_elements: usize = max_matrix_dim * max_matrix_dim;
    pub const max_string_bytes: usize = 4096;
};

pub const RectPt = struct {
    x: f64,
    y: f64,
    w: f64,
    h: f64,

    pub fn isValid(self: RectPt) bool {
        return std.math.isFinite(self.x) and std.math.isFinite(self.y) and
            std.math.isFinite(self.w) and std.math.isFinite(self.h) and
            self.w > 0 and self.h > 0 and
            @abs(self.x) <= 10000 and @abs(self.y) <= 10000 and
            self.w <= 10000 and self.h <= 10000;
    }

    /// Inclusive low edge, exclusive high edge `[x, x+w) x [y, y+h)`.
    pub fn contains(self: RectPt, px: f64, py: f64) bool {
        return px >= self.x and px < self.x + self.w and py >= self.y and py < self.y + self.h;
    }
};

pub const AxisScaleKind = enum { linear, log10, symlog, categorical, matrix_index };
pub const RegionKind = enum { matrix, scatter, continuous_plot, telemetry, image, unsupported };
pub const ValueKind = enum {
    exact_source,
    exact_derived,
    interpolated,
    aggregated,
    estimated_coord,
    missing,
    unavailable,
    invalid,
};
pub const ObsIdMode = enum { implicit_row, explicit_u32, none };

pub const AxisSpec = struct {
    label: []const u8 = "",
    unit: ?[]const u8 = null,
    scale: AxisScaleKind,
    reversed: bool = false,
    domain_min: f64,
    domain_max: f64,
    linthresh: ?f64 = null,
    categories: ?[]const []const u8 = null,

    pub fn validate(self: AxisSpec) !void {
        if (!std.math.isFinite(self.domain_min) or !std.math.isFinite(self.domain_max)) return error.NonFiniteValue;
        if (self.domain_max <= self.domain_min) return error.InvalidScaleDomain;
        if (self.scale == .log10 and self.domain_min <= 0) return error.InvalidScaleDomain;
        if (self.scale == .symlog) {
            const lt = self.linthresh orelse return error.InvalidScaleDomain;
            if (!std.math.isFinite(lt) or lt <= 0) return error.InvalidScaleDomain;
        }
        if (self.scale == .categorical) {
            if (self.categories) |cats| {
                if (cats.len == 0 or cats.len > Limits.max_observations) return error.LimitExceeded;
            }
        }
        if (self.label.len > Limits.max_string_bytes) return error.StringTooLong;
        if (self.unit) |u| if (u.len > Limits.max_string_bytes) return error.StringTooLong;
    }

    /// Invert normalized coordinate `u` in [0, 1] into scientific data space (or category/matrix index).
    pub fn unmapNormalized(self: AxisSpec, u_in: f64) ?f64 {
        if (!std.math.isFinite(u_in) or u_in < 0.0 or u_in > 1.0) return null;
        const u = if (self.reversed) 1.0 - u_in else u_in;
        return switch (self.scale) {
            .linear => (scales.ContinuousScale{
                .kind = .linear,
                .domain_min = self.domain_min,
                .domain_max = self.domain_max,
                .range_min = 0,
                .range_max = 1,
            }).unmapNormalized(u),
            .log10 => (scales.ContinuousScale{
                .kind = .log10,
                .domain_min = self.domain_min,
                .domain_max = self.domain_max,
                .range_min = 0,
                .range_max = 1,
            }).unmapNormalized(u),
            .symlog => (scales.ContinuousScale{
                .kind = .symlog,
                .domain_min = self.domain_min,
                .domain_max = self.domain_max,
                .range_min = 0,
                .range_max = 1,
                .linthresh = self.linthresh orelse return null,
            }).unmapNormalized(u),
            .categorical, .matrix_index => blk: {
                const count_f = self.domain_max - self.domain_min;
                if (!std.math.isFinite(count_f) or count_f <= 0) return null;
                const count: usize = @intFromFloat(@round(count_f));
                if (count == 0) return null;
                const clamped_u = @min(u, std.math.nextAfter(f64, 1.0, 0.0));
                const idx = @min(count - 1, @as(usize, @intFromFloat(@floor(clamped_u * @as(f64, @floatFromInt(count))))));
                break :blk self.domain_min + @as(f64, @floatFromInt(idx));
            },
        };
    }

    pub fn mapNormalized(self: AxisSpec, data_val: f64) ?f64 {
        if (!std.math.isFinite(data_val)) return null;
        const t = switch (self.scale) {
            .linear => (scales.ContinuousScale{
                .kind = .linear,
                .domain_min = self.domain_min,
                .domain_max = self.domain_max,
                .range_min = 0,
                .range_max = 1,
            }).normalize(data_val) orelse return null,
            .log10 => (scales.ContinuousScale{
                .kind = .log10,
                .domain_min = self.domain_min,
                .domain_max = self.domain_max,
                .range_min = 0,
                .range_max = 1,
            }).normalize(data_val) orelse return null,
            .symlog => (scales.ContinuousScale{
                .kind = .symlog,
                .domain_min = self.domain_min,
                .domain_max = self.domain_max,
                .range_min = 0,
                .range_max = 1,
                .linthresh = self.linthresh orelse return null,
            }).normalize(data_val) orelse return null,
            .categorical, .matrix_index => (data_val + 0.5 - self.domain_min) / (self.domain_max - self.domain_min),
        };
        return if (self.reversed) 1.0 - t else t;
    }
};

pub const MatrixData = struct {
    rows: u32,
    cols: u32,
    orientation: []const u8 = "row_major_top_left",
    value_dtype: []const u8 = "float64",
    values: ?[]const f64 = null,
};

pub const ScatterData = struct {
    obs_id_mode: ObsIdMode = .implicit_row,
    count: usize,
    x: []const ?f64,
    y: []const ?f64,
    obs_ids: ?[]const u32 = null,
    missing_count: usize = 0,
};

pub const TelemetryData = struct {
    count: usize,
    aggregated: bool = false,
    steps: []const i64,
    values: []const ?f64,
    missing_count: usize = 0,
};

pub const Region = struct {
    id: []const u8,
    kind: RegionKind,
    rect_pt: RectPt,
    clip_pt: RectPt,
    x_axis: AxisSpec,
    y_axis: AxisSpec,
    value_kind: ValueKind,
    matrix: ?MatrixData = null,
    scatter: ?ScatterData = null,
    telemetry: ?TelemetryData = null,
    note: ?[]const u8 = null,
};

pub const Canvas = struct {
    width_pt: f64,
    height_pt: f64,
    raster_w: ?u32 = null,
    raster_h: ?u32 = null,
    point_to_pixel: ?f64 = null,
};

pub const Metadata = struct {
    schema_version: []const u8 = SCHEMA_VERSION,
    coord_system: []const u8 = COORD_SYSTEM,
    artifact_sha256: [64]u8,
    artifact_bytes: u64,
    artifact_media_type: []const u8,
    canvas: Canvas,
    analysis_params_sha256: [64]u8,
    dataset_id: ?[]const u8 = null,
    dataset_sha256: ?[64]u8 = null,
    object_id: ?[]const u8 = null,
    object_generation: ?u64 = null,
    regions: []const Region,
};

pub const BudgetState = struct {
    backing: std.mem.Allocator,
    limit: usize,
    live: usize = 0,
    peak: usize = 0,
    denied_count: usize = 0,

    pub fn allocator(self: *BudgetState) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }

    fn bAlloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *BudgetState = @ptrCast(@alignCast(ctx));
        const req = std.math.add(usize, self.live, len) catch {
            self.denied_count += 1;
            return null;
        };
        if (req > self.limit) {
            self.denied_count += 1;
            return null;
        }
        const ptr = self.backing.rawAlloc(len, alignment, ret_addr) orelse return null;
        self.live = req;
        if (self.live > self.peak) self.peak = self.live;
        return ptr;
    }

    fn bResize(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *BudgetState = @ptrCast(@alignCast(ctx));
        if (new_len <= buf.len) {
            if (!self.backing.rawResize(buf, alignment, new_len, ret_addr)) return false;
            self.live -= (buf.len - new_len);
            return true;
        }
        const req = std.math.add(usize, self.live, new_len - buf.len) catch {
            self.denied_count += 1;
            return false;
        };
        if (req > self.limit) {
            self.denied_count += 1;
            return false;
        }
        if (!self.backing.rawResize(buf, alignment, new_len, ret_addr)) return false;
        self.live = req;
        if (self.live > self.peak) self.peak = self.live;
        return true;
    }

    fn bRemap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *BudgetState = @ptrCast(@alignCast(ctx));
        const req_peak = std.math.add(usize, self.live, new_len) catch {
            self.denied_count += 1;
            return null;
        };
        if (req_peak > self.limit) {
            self.denied_count += 1;
            return null;
        }
        const ptr = self.backing.rawRemap(buf, alignment, new_len, ret_addr) orelse return null;
        self.live = (self.live -| buf.len) +| new_len;
        if (self.live > self.peak) self.peak = self.live;
        return ptr;
    }

    fn bFree(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *BudgetState = @ptrCast(@alignCast(ctx));
        self.backing.rawFree(buf, alignment, ret_addr);
        self.live -|= buf.len;
    }

    const vtable: std.mem.Allocator.VTable = .{
        .alloc = bAlloc,
        .resize = bResize,
        .remap = bRemap,
        .free = bFree,
    };
};

pub const ParsedMetadata = struct {
    backing: std.mem.Allocator,
    budget: ?*BudgetState = null,
    arena: std.heap.ArenaAllocator,
    value: Metadata,

    pub fn deinit(self: *ParsedMetadata) void {
        self.arena.deinit();
        if (self.budget) |bs| {
            self.backing.destroy(bs);
            self.budget = null;
        }
        self.* = undefined;
    }
};

pub const HitResult = struct {
    hit: bool = false,
    region_id: ?[]const u8 = null,
    value_kind: ValueKind = .invalid,
    row: ?u32 = null,
    col: ?u32 = null,
    obs_id: ?u32 = null,
    step: ?i64 = null,
    x: ?f64 = null,
    y: ?f64 = null,
    value: ?f64 = null,
};

pub fn sha256Hex(bytes: []const u8) [64]u8 {
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
    return std.fmt.bytesToHex(d, .lower);
}

fn isValidSha256Hex(s: []const u8) bool {
    if (s.len != 64) return false;
    for (s) |c| {
        if (!((c >= '0' and c <= '9') or (c >= 'a' and c <= 'f'))) return false;
    }
    return true;
}

fn isValidMediaType(s: []const u8) bool {
    return std.mem.eql(u8, s, "image/png") or
        std.mem.eql(u8, s, "image/svg+xml") or
        std.mem.eql(u8, s, "application/pdf");
}

pub fn mediaTypeForPath(path: []const u8) []const u8 {
    if (std.ascii.endsWithIgnoreCase(path, ".png")) return "image/png";
    if (std.ascii.endsWithIgnoreCase(path, ".svg")) return "image/svg+xml";
    if (std.ascii.endsWithIgnoreCase(path, ".pdf")) return "application/pdf";
    return "application/octet-stream";
}

/// Pre-scan UTF-8 JSON for max nesting depth and balanced structure before full parsing.
pub fn precheckJson(bytes: []const u8) !void {
    if (bytes.len == 0) return error.EmptyMetadata;
    if (bytes.len > Limits.max_serialized_bytes) return error.MetadataTooLarge;
    if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidUtf8;

    var depth: usize = 0;
    var in_str = false;
    var esc = false;
    for (bytes) |c| {
        if (in_str) {
            if (esc) {
                esc = false;
            } else if (c == '\\') {
                esc = true;
            } else if (c == '"') {
                in_str = false;
            } else if (c < 0x20) {
                return error.InvalidControlChar;
            }
            continue;
        }
        switch (c) {
            '"' => in_str = true,
            '{', '[' => {
                depth += 1;
                if (depth > Limits.max_json_depth) return error.JsonDepthExceeded;
            },
            '}', ']' => {
                if (depth == 0) return error.MalformedJson;
                depth -= 1;
            },
            0...0x08, 0x0B, 0x0C, 0x0E...0x1F, 0x7F => return error.InvalidControlChar,
            else => {},
        }
    }
    if (in_str or depth != 0) return error.MalformedJson;
}

fn writeOptFloat(w: *std.Io.Writer, v: ?f64) !void {
    if (v) |fv| {
        if (!std.math.isFinite(fv)) {
            try w.writeAll("null");
        } else {
            const clean = if (fv == 0.0) @as(f64, 0.0) else fv;
            try w.print("{d}", .{clean});
        }
    } else {
        try w.writeAll("null");
    }
}

fn writeJsonStr(w: *std.Io.Writer, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |c| {
        switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            0...0x08, 0x0B, 0x0C, 0x0E...0x1F => try w.print("\\u{x:0>4}", .{c}),
            else => try w.writeByte(c),
        }
    }
    try w.writeByte('"');
}

fn writeAxisJson(w: *std.Io.Writer, ax: AxisSpec) !void {
    try w.writeAll("{\"label\":");
    try writeJsonStr(w, ax.label);
    if (ax.unit) |u| {
        try w.writeAll(",\"unit\":");
        try writeJsonStr(w, u);
    }
    try w.print(",\"scale\":\"{s}\",\"reversed\":{s},\"domain\":[{d},{d}]", .{
        @tagName(ax.scale),
        if (ax.reversed) "true" else "false",
        ax.domain_min,
        ax.domain_max,
    });
    if (ax.linthresh) |lt| try w.print(",\"linthresh\":{d}", .{lt});
    if (ax.categories) |cats| {
        try w.writeAll(",\"categories\":[");
        for (cats, 0..) |cat, i| {
            if (i > 0) try w.writeByte(',');
            try writeJsonStr(w, cat);
        }
        try w.writeByte(']');
    }
    try w.writeByte('}');
}

/// Deterministically encode validated semantic metadata JSON.
pub fn encode(a: std.mem.Allocator, meta: Metadata) ![]u8 {
    if (!std.mem.eql(u8, meta.schema_version, SCHEMA_VERSION)) return error.UnsupportedSchema;
    if (!std.mem.eql(u8, meta.coord_system, COORD_SYSTEM)) return error.InvalidCoordSystem;
    if (!isValidMediaType(meta.artifact_media_type)) return error.InvalidMediaType;
    if (meta.artifact_bytes == 0) return error.InvalidArtifactBinding;
    if (meta.regions.len > Limits.max_regions) return error.LimitExceeded;

    var aw: std.Io.Writer.Allocating = .init(a);
    errdefer aw.deinit();
    const w = &aw.writer;

    try w.writeAll("{\"schema_version\":\"");
    try w.writeAll(SCHEMA_VERSION);
    try w.writeAll("\",\"coord_system\":\"");
    try w.writeAll(COORD_SYSTEM);
    try w.print("\",\"artifact_sha256\":\"{s}\",\"artifact_bytes\":{d},\"artifact_media_type\":\"{s}\"", .{
        meta.artifact_sha256,
        meta.artifact_bytes,
        meta.artifact_media_type,
    });
    try w.print(",\"canvas\":{{\"width_pt\":{d},\"height_pt\":{d}", .{ meta.canvas.width_pt, meta.canvas.height_pt });
    if (meta.canvas.raster_w) |rw| try w.print(",\"raster_w\":{d}", .{rw});
    if (meta.canvas.raster_h) |rh| try w.print(",\"raster_h\":{d}", .{rh});
    if (meta.canvas.point_to_pixel) |p2p| try w.print(",\"point_to_pixel\":{d}", .{p2p});
    try w.print("}},\"analysis_params_sha256\":\"{s}\"", .{meta.analysis_params_sha256});
    if (meta.dataset_id) |did| {
        try w.writeAll(",\"dataset_id\":");
        try writeJsonStr(w, did);
    }
    if (meta.dataset_sha256) |dsha| try w.print(",\"dataset_sha256\":\"{s}\"", .{dsha});
    if (meta.object_id) |oid| {
        try w.writeAll(",\"object_id\":");
        try writeJsonStr(w, oid);
    }
    if (meta.object_generation) |g| {
        try w.print(",\"object_generation\":{d}", .{g});
    } else {
        try w.writeAll(",\"object_generation\":null");
    }

    try w.writeAll(",\"regions\":[");
    for (meta.regions, 0..) |reg, ri| {
        if (!reg.rect_pt.isValid() or !reg.clip_pt.isValid()) return error.InvalidRegionGeometry;
        try reg.x_axis.validate();
        try reg.y_axis.validate();
        if (ri > 0) try w.writeByte(',');
        try w.writeAll("{\"id\":");
        try writeJsonStr(w, reg.id);
        try w.print(",\"kind\":\"{s}\",\"rect_pt\":{{\"x\":{d},\"y\":{d},\"w\":{d},\"h\":{d}}},\"clip_pt\":{{\"x\":{d},\"y\":{d},\"w\":{d},\"h\":{d}}},\"x_axis\":", .{
            @tagName(reg.kind),
            reg.rect_pt.x, reg.rect_pt.y, reg.rect_pt.w, reg.rect_pt.h,
            reg.clip_pt.x, reg.clip_pt.y, reg.clip_pt.w, reg.clip_pt.h,
        });
        try writeAxisJson(w, reg.x_axis);
        try w.writeAll(",\"y_axis\":");
        try writeAxisJson(w, reg.y_axis);
        try w.print(",\"value_kind\":\"{s}\"", .{@tagName(reg.value_kind)});
        if (reg.matrix) |mx| {
            if (mx.rows == 0 or mx.cols == 0 or mx.rows > Limits.max_matrix_dim or mx.cols > Limits.max_matrix_dim) return error.InvalidMatrix;
            const total = std.math.mul(usize, mx.rows, mx.cols) catch return error.Overflow;
            try w.print(",\"matrix\":{{\"rows\":{d},\"cols\":{d},\"orientation\":\"{s}\",\"value_dtype\":\"{s}\"", .{
                mx.rows, mx.cols, mx.orientation, mx.value_dtype,
            });
            if (mx.values) |vals| {
                if (vals.len != total) return error.InvalidMatrix;
                try w.writeAll(",\"values\":[");
                for (vals, 0..) |v, i| {
                    if (!std.math.isFinite(v)) return error.NonFiniteValue;
                    if (i > 0) try w.writeByte(',');
                    const clean = if (v == 0.0) @as(f64, 0.0) else v;
                    try w.print("{d}", .{clean});
                }
                try w.writeByte(']');
            }
            try w.writeByte('}');
        }
        if (reg.scatter) |sc| {
            if (sc.count > Limits.max_observations or sc.x.len != sc.count or sc.y.len != sc.count) return error.InvalidScatter;
            if (sc.obs_ids) |oids| if (oids.len != sc.count) return error.InvalidScatter;
            try w.print(",\"scatter\":{{\"obs_id_mode\":\"{s}\",\"count\":{d},\"missing_count\":{d},\"x\":[", .{
                @tagName(sc.obs_id_mode), sc.count, sc.missing_count,
            });
            for (sc.x, 0..) |xv, i| {
                if (i > 0) try w.writeByte(',');
                try writeOptFloat(w, xv);
            }
            try w.writeAll("],\"y\":[");
            for (sc.y, 0..) |yv, i| {
                if (i > 0) try w.writeByte(',');
                try writeOptFloat(w, yv);
            }
            try w.writeByte(']');
            if (sc.obs_ids) |oids| {
                try w.writeAll(",\"obs_ids\":[");
                for (oids, 0..) |id, i| {
                    if (i > 0) try w.writeByte(',');
                    try w.print("{d}", .{id});
                }
                try w.writeByte(']');
            }
            try w.writeByte('}');
        }
        if (reg.telemetry) |tl| {
            if (tl.count > Limits.max_observations or tl.steps.len != tl.count or tl.values.len != tl.count) return error.InvalidTelemetry;
            try w.print(",\"telemetry\":{{\"count\":{d},\"aggregated\":{s},\"missing_count\":{d},\"steps\":[", .{
                tl.count, if (tl.aggregated) "true" else "false", tl.missing_count,
            });
            for (tl.steps, 0..) |st, i| {
                if (i > 0) try w.writeByte(',');
                try w.print("{d}", .{st});
            }
            try w.writeAll("],\"values\":[");
            for (tl.values, 0..) |tv, i| {
                if (i > 0) try w.writeByte(',');
                try writeOptFloat(w, tv);
            }
            try w.writeAll("]}");
        }
        if (reg.note) |n| {
            if (n.len > Limits.max_string_bytes) return error.StringTooLong;
            try w.writeAll(",\"note\":");
            try writeJsonStr(w, n);
        }
        try w.writeByte('}');
    }
    try w.writeAll("]}");

    const bytes = try aw.toOwnedSlice();
    if (bytes.len > Limits.max_serialized_bytes) {
        a.free(bytes);
        return error.MetadataTooLarge;
    }
    return bytes;
}

fn asFiniteFloat(v: std.json.Value) !f64 {
    const f: f64 = switch (v) {
        .float => |fl| fl,
        .integer => |i| @floatFromInt(i),
        else => return error.InvalidType,
    };
    if (!std.math.isFinite(f)) return error.NonFiniteValue;
    return f;
}

fn asOptFiniteFloat(v: std.json.Value) !?f64 {
    return if (v == .null) null else try asFiniteFloat(v);
}

fn checkAllowedKeys(obj: std.json.ObjectMap, allowed: []const []const u8) !void {
    var it = obj.iterator();
    while (it.next()) |e| {
        var found = false;
        for (allowed) |ak| {
            if (std.mem.eql(u8, e.key_ptr.*, ak)) {
                found = true;
                break;
            }
        }
        if (!found) return error.UnknownField;
    }
}

fn parseRectPt(v: std.json.Value) !RectPt {
    if (v != .object) return error.InvalidRegionGeometry;
    try checkAllowedKeys(v.object, &.{ "x", "y", "w", "h" });
    const r = RectPt{
        .x = try asFiniteFloat(v.object.get("x") orelse return error.MissingField),
        .y = try asFiniteFloat(v.object.get("y") orelse return error.MissingField),
        .w = try asFiniteFloat(v.object.get("w") orelse return error.MissingField),
        .h = try asFiniteFloat(v.object.get("h") orelse return error.MissingField),
    };
    if (!r.isValid()) return error.InvalidRegionGeometry;
    return r;
}

fn hasControlChar(s: []const u8) bool {
    for (s) |c| {
        if (c < 0x20 or c == 0x7F) return true;
    }
    return false;
}

fn checkValidString(s: []const u8, allow_empty: bool) !void {
    if (!allow_empty and s.len == 0) return error.InvalidString;
    if (s.len > Limits.max_string_bytes) return error.InvalidString;
    if (hasControlChar(s)) return error.InvalidControlChar;
}

fn parseAxis(a: std.mem.Allocator, v: std.json.Value) !AxisSpec {
    if (v != .object) return error.InvalidAxis;
    const o = v.object;
    try checkAllowedKeys(o, &.{ "label", "unit", "scale", "reversed", "domain", "linthresh", "categories" });
    const lbl_v = o.get("label") orelse return error.MissingField;
    if (lbl_v != .string) return error.InvalidString;
    try checkValidString(lbl_v.string, true);
    const unit_s: ?[]const u8 = if (o.get("unit")) |uv| blk: {
        if (uv == .null) break :blk null;
        if (uv != .string) return error.InvalidString;
        try checkValidString(uv.string, true);
        break :blk try a.dupe(u8, uv.string);
    } else null;
    const sc_v = o.get("scale") orelse return error.MissingField;
    if (sc_v != .string) return error.InvalidAxis;
    const scale_k = std.meta.stringToEnum(AxisScaleKind, sc_v.string) orelse return error.InvalidAxis;
    const rev_v = o.get("reversed") orelse return error.MissingField;
    if (rev_v != .bool) return error.InvalidAxis;
    const dom_v = o.get("domain") orelse return error.MissingField;
    if (dom_v != .array or dom_v.array.items.len != 2) return error.InvalidScaleDomain;
    const d0 = try asFiniteFloat(dom_v.array.items[0]);
    const d1 = try asFiniteFloat(dom_v.array.items[1]);
    const lt: ?f64 = if (o.get("linthresh")) |lv| (if (lv == .null) null else try asFiniteFloat(lv)) else null;
    var cats: ?[]const []const u8 = null;
    if (o.get("categories")) |cv| {
        if (cv != .array or cv.array.items.len == 0 or cv.array.items.len > Limits.max_observations) return error.InvalidAxis;
        const arr = try a.alloc([]const u8, cv.array.items.len);
        for (cv.array.items, 0..) |ci, i| {
            if (ci != .string) return error.InvalidString;
            try checkValidString(ci.string, false);
            arr[i] = try a.dupe(u8, ci.string);
        }
        cats = arr;
    }
    const spec = AxisSpec{
        .label = try a.dupe(u8, lbl_v.string),
        .unit = unit_s,
        .scale = scale_k,
        .reversed = rev_v.bool,
        .domain_min = d0,
        .domain_max = d1,
        .linthresh = lt,
        .categories = cats,
    };
    try spec.validate();
    return spec;
}

/// Strictly parse, validate (rejecting duplicate keys, unknown fields, bad UTF-8,
/// deep nesting, non-finite values, and mismatched counts), and optionally verify
/// artifact SHA-256 + byte length + media type binding.
pub fn parseAndValidate(
    backing: std.mem.Allocator,
    bytes: []const u8,
    expected_sha256: ?[64]u8,
    expected_bytes: ?u64,
    expected_media_type: ?[]const u8,
) !ParsedMetadata {
    return parseAndValidateWithLimit(backing, bytes, expected_sha256, expected_bytes, expected_media_type, Limits.max_parsed_bytes);
}

pub fn parseAndValidateWithLimit(
    backing: std.mem.Allocator,
    bytes: []const u8,
    expected_sha256: ?[64]u8,
    expected_bytes: ?u64,
    expected_media_type: ?[]const u8,
    parse_limit: usize,
) !ParsedMetadata {
    try precheckJson(bytes);
    const bs = try backing.create(BudgetState);
    errdefer backing.destroy(bs);
    bs.* = .{ .backing = backing, .limit = parse_limit };
    var arena = std.heap.ArenaAllocator.init(bs.allocator());
    errdefer arena.deinit();
    const a = arena.allocator();

    // Parse with duplicate_field_behavior = .@"error" to reject duplicate JSON keys!
    const root_val = std.json.parseFromSliceLeaky(std.json.Value, a, bytes, .{
        .duplicate_field_behavior = .@"error",
        .allocate = .alloc_always,
    }) catch |err| {
        if (bs.denied_count > 0 or err == error.OutOfMemory) return error.LimitExceeded;
        return if (err == error.DuplicateField) error.DuplicateKey else error.MalformedJson;
    };
    if (root_val != .object) return error.InvalidSchema;
    const o = root_val.object;
    try checkAllowedKeys(o, &.{
        "schema_version",
        "coord_system",
        "artifact_sha256",
        "artifact_bytes",
        "artifact_media_type",
        "canvas",
        "analysis_params_sha256",
        "dataset_id",
        "dataset_sha256",
        "object_id",
        "object_generation",
        "regions",
    });

    const sv = o.get("schema_version") orelse return error.MissingField;
    if (sv != .string or !std.mem.eql(u8, sv.string, SCHEMA_VERSION)) return error.UnsupportedSchema;
    const cs = o.get("coord_system") orelse return error.MissingField;
    if (cs != .string or !std.mem.eql(u8, cs.string, COORD_SYSTEM)) return error.InvalidCoordSystem;
    const asha = o.get("artifact_sha256") orelse return error.MissingField;
    if (asha != .string or !isValidSha256Hex(asha.string)) return error.InvalidArtifactBinding;
    const ab_v = o.get("artifact_bytes") orelse return error.MissingField;
    if (ab_v != .integer or ab_v.integer <= 0) return error.InvalidArtifactBinding;
    const ab: u64 = @intCast(ab_v.integer);
    const mt_v = o.get("artifact_media_type") orelse return error.MissingField;
    if (mt_v != .string or !isValidMediaType(mt_v.string)) return error.InvalidMediaType;
    const psha = o.get("analysis_params_sha256") orelse return error.MissingField;
    if (psha != .string or !isValidSha256Hex(psha.string)) return error.InvalidArtifactBinding;

    var sha_arr: [64]u8 = undefined;
    @memcpy(&sha_arr, asha.string);
    var psha_arr: [64]u8 = undefined;
    @memcpy(&psha_arr, psha.string);

    if (expected_sha256) |es| {
        if (!std.mem.eql(u8, &sha_arr, &es)) return error.ArtifactHashMismatch;
    }
    if (expected_bytes) |eb| {
        if (ab != eb) return error.ArtifactLengthMismatch;
    }
    if (expected_media_type) |em| {
        if (!std.mem.eql(u8, mt_v.string, em)) return error.ArtifactMediaTypeMismatch;
    }

    const cv_v = o.get("canvas") orelse return error.MissingField;
    if (cv_v != .object) return error.InvalidSchema;
    try checkAllowedKeys(cv_v.object, &.{ "width_pt", "height_pt", "raster_w", "raster_h", "point_to_pixel" });
    const cw = try asFiniteFloat(cv_v.object.get("width_pt") orelse return error.MissingField);
    const ch = try asFiniteFloat(cv_v.object.get("height_pt") orelse return error.MissingField);
    if (cw <= 0 or ch <= 0 or cw > 10000 or ch > 10000) return error.InvalidRegionGeometry;
    const rw: ?u32 = if (cv_v.object.get("raster_w")) |v| (if (v == .integer and v.integer > 0 and v.integer <= 16384) @intCast(v.integer) else return error.InvalidSchema) else null;
    const rh: ?u32 = if (cv_v.object.get("raster_h")) |v| (if (v == .integer and v.integer > 0 and v.integer <= 16384) @intCast(v.integer) else return error.InvalidSchema) else null;
    const p2p: ?f64 = if (cv_v.object.get("point_to_pixel")) |v| blk: {
        const f = try asFiniteFloat(v);
        if (f <= 0) return error.InvalidSchema;
        break :blk f;
    } else null;

    const regs_v = o.get("regions") orelse return error.MissingField;
    if (regs_v != .array or regs_v.array.items.len > Limits.max_regions) return error.LimitExceeded;
    const regs = try a.alloc(Region, regs_v.array.items.len);
    for (regs_v.array.items, 0..) |rv, ri| {
        if (rv != .object) return error.InvalidSchema;
        const ro = rv.object;
        try checkAllowedKeys(ro, &.{ "id", "kind", "rect_pt", "clip_pt", "x_axis", "y_axis", "value_kind", "matrix", "scatter", "telemetry", "note" });
        const id_v = ro.get("id") orelse return error.MissingField;
        if (id_v != .string) return error.InvalidString;
        try checkValidString(id_v.string, false);
        const kind_v = ro.get("kind") orelse return error.MissingField;
        if (kind_v != .string) return error.InvalidSchema;
        const kind = std.meta.stringToEnum(RegionKind, kind_v.string) orelse return error.InvalidSchema;
        const vk_v = ro.get("value_kind") orelse return error.MissingField;
        if (vk_v != .string) return error.InvalidSchema;
        const vk = std.meta.stringToEnum(ValueKind, vk_v.string) orelse return error.InvalidSchema;

        var mat_opt: ?MatrixData = null;
        if (ro.get("matrix")) |mv| {
            if (mv != .object) return error.InvalidMatrix;
            const mo = mv.object;
            try checkAllowedKeys(mo, &.{ "rows", "cols", "orientation", "value_dtype", "values" });
            if (mo.get("orientation")) |ov| {
                if (ov != .string or !std.mem.eql(u8, ov.string, "row_major_top_left")) return error.InvalidMatrix;
            }
            if (mo.get("value_dtype")) |dtv| {
                if (dtv != .string or !std.mem.eql(u8, dtv.string, "float64")) return error.InvalidMatrix;
            }
            const r_i = (mo.get("rows") orelse return error.MissingField);
            const c_i = (mo.get("cols") orelse return error.MissingField);
            if (r_i != .integer or c_i != .integer or r_i.integer <= 0 or c_i.integer <= 0) return error.InvalidMatrix;
            if (r_i.integer > Limits.max_matrix_dim or c_i.integer > Limits.max_matrix_dim) return error.LimitExceeded;
            const rows_u: u32 = @intCast(r_i.integer);
            const cols_u: u32 = @intCast(c_i.integer);
            const total = std.math.mul(usize, rows_u, cols_u) catch return error.Overflow;
            var vals_opt: ?[]const f64 = null;
            if (mo.get("values")) |vv| {
                if (vv == .array) {
                    if (vv.array.items.len != total) return error.InvalidMatrix;
                    const arr = try a.alloc(f64, total);
                    for (vv.array.items, 0..) |item, idx| arr[idx] = try asFiniteFloat(item);
                    vals_opt = arr;
                } else if (vv != .null) return error.InvalidMatrix;
            }
            mat_opt = .{
                .rows = rows_u,
                .cols = cols_u,
                .values = vals_opt,
            };
        }

        var scat_opt: ?ScatterData = null;
        if (ro.get("scatter")) |sv_o| {
            if (sv_o != .object) return error.InvalidScatter;
            const so = sv_o.object;
            try checkAllowedKeys(so, &.{ "obs_id_mode", "count", "missing_count", "x", "y", "obs_ids" });
            const cnt_v = so.get("count") orelse return error.MissingField;
            if (cnt_v != .integer or cnt_v.integer < 0) return error.InvalidScatter;
            const cnt: usize = @intCast(cnt_v.integer);
            if (cnt > Limits.max_observations) return error.LimitExceeded;
            const mode_v = so.get("obs_id_mode") orelse return error.MissingField;
            if (mode_v != .string) return error.InvalidScatter;
            const mode = std.meta.stringToEnum(ObsIdMode, mode_v.string) orelse return error.InvalidScatter;
            const xv = so.get("x") orelse return error.MissingField;
            const yv = so.get("y") orelse return error.MissingField;
            if (xv != .array or yv != .array or xv.array.items.len != cnt or yv.array.items.len != cnt) return error.InvalidScatter;
            const xs = try a.alloc(?f64, cnt);
            const ys = try a.alloc(?f64, cnt);
            var miss_c: usize = 0;
            for (0..cnt) |idx| {
                xs[idx] = try asOptFiniteFloat(xv.array.items[idx]);
                ys[idx] = try asOptFiniteFloat(yv.array.items[idx]);
                if (xs[idx] == null or ys[idx] == null) miss_c += 1;
            }
            if (so.get("missing_count")) |mcv| {
                if (mcv != .integer or mcv.integer < 0 or @as(u64, @intCast(mcv.integer)) != miss_c) return error.InvalidScatter;
            }
            var oids_opt: ?[]const u32 = null;
            if (so.get("obs_ids")) |ov| {
                if (ov != .array or ov.array.items.len != cnt) return error.InvalidScatter;
                const oarr = try a.alloc(u32, cnt);
                var seen_ids: std.AutoHashMapUnmanaged(u32, void) = .empty;
                try seen_ids.ensureTotalCapacity(a, @intCast(cnt));
                for (ov.array.items, 0..) |oi, idx| {
                    if (oi != .integer or oi.integer < 0 or oi.integer > std.math.maxInt(u32)) return error.InvalidScatter;
                    const id_u: u32 = @intCast(oi.integer);
                    if (seen_ids.contains(id_u)) return error.InvalidScatter;
                    seen_ids.putAssumeCapacity(id_u, {});
                    oarr[idx] = id_u;
                }
                oids_opt = oarr;
            } else if (mode == .explicit_u32) {
                return error.InvalidScatter;
            }
            scat_opt = .{
                .obs_id_mode = mode,
                .count = cnt,
                .x = xs,
                .y = ys,
                .obs_ids = oids_opt,
                .missing_count = miss_c,
            };
        }

        var tel_opt: ?TelemetryData = null;
        if (ro.get("telemetry")) |tv_o| {
            if (tv_o != .object) return error.InvalidTelemetry;
            const to = tv_o.object;
            try checkAllowedKeys(to, &.{ "count", "aggregated", "missing_count", "steps", "values" });
            const cnt_v = to.get("count") orelse return error.MissingField;
            if (cnt_v != .integer or cnt_v.integer < 0) return error.InvalidTelemetry;
            const cnt: usize = @intCast(cnt_v.integer);
            if (cnt > Limits.max_observations) return error.LimitExceeded;
            const st_v = to.get("steps") orelse return error.MissingField;
            const vl_v = to.get("values") orelse return error.MissingField;
            if (st_v != .array or vl_v != .array or st_v.array.items.len != cnt or vl_v.array.items.len != cnt) return error.InvalidTelemetry;
            const steps = try a.alloc(i64, cnt);
            const vals = try a.alloc(?f64, cnt);
            var miss_c: usize = 0;
            for (0..cnt) |idx| {
                if (st_v.array.items[idx] != .integer) return error.InvalidTelemetry;
                steps[idx] = st_v.array.items[idx].integer;
                vals[idx] = try asOptFiniteFloat(vl_v.array.items[idx]);
                if (vals[idx] == null) miss_c += 1;
            }
            if (to.get("missing_count")) |mcv| {
                if (mcv != .integer or mcv.integer < 0 or @as(u64, @intCast(mcv.integer)) != miss_c) return error.InvalidTelemetry;
            }
            const agg_v = to.get("aggregated");
            tel_opt = .{
                .count = cnt,
                .aggregated = if (agg_v != null and agg_v.? == .bool) agg_v.?.bool else false,
                .steps = steps,
                .values = vals,
                .missing_count = miss_c,
            };
        }

        // Enforce kind <-> representation payload consistency.
        if (kind == .matrix and (mat_opt == null or scat_opt != null or tel_opt != null)) return error.InvalidSchema;
        if (kind == .scatter and (scat_opt == null or mat_opt != null or tel_opt != null)) return error.InvalidSchema;
        if (kind == .telemetry and (tel_opt == null or mat_opt != null or scat_opt != null)) return error.InvalidSchema;
        if (kind == .continuous_plot and (mat_opt != null or scat_opt != null or tel_opt != null)) return error.InvalidSchema;

        const note_s: ?[]const u8 = if (ro.get("note")) |nv| blk: {
            if (nv == .null) break :blk null;
            if (nv != .string) return error.InvalidString;
            try checkValidString(nv.string, true);
            break :blk try a.dupe(u8, nv.string);
        } else null;

        regs[ri] = .{
            .id = try a.dupe(u8, id_v.string),
            .kind = kind,
            .rect_pt = try parseRectPt(ro.get("rect_pt") orelse return error.MissingField),
            .clip_pt = try parseRectPt(ro.get("clip_pt") orelse return error.MissingField),
            .x_axis = try parseAxis(a, ro.get("x_axis") orelse return error.MissingField),
            .y_axis = try parseAxis(a, ro.get("y_axis") orelse return error.MissingField),
            .value_kind = vk,
            .matrix = mat_opt,
            .scatter = scat_opt,
            .telemetry = tel_opt,
            .note = note_s,
        };
    }

    var ds_sha: ?[64]u8 = null;
    if (o.get("dataset_sha256")) |v| {
        if (v != .null) {
            if (v != .string or !isValidSha256Hex(v.string)) return error.InvalidArtifactBinding;
            var buf: [64]u8 = undefined;
            @memcpy(&buf, v.string);
            ds_sha = buf;
        }
    }
    const ds_id: ?[]const u8 = if (o.get("dataset_id")) |v| blk: {
        if (v == .null) break :blk null;
        if (v != .string) return error.InvalidString;
        try checkValidString(v.string, false);
        break :blk try a.dupe(u8, v.string);
    } else null;
    const obj_id: ?[]const u8 = if (o.get("object_id")) |v| blk: {
        if (v == .null) break :blk null;
        if (v != .string) return error.InvalidString;
        try checkValidString(v.string, false);
        break :blk try a.dupe(u8, v.string);
    } else null;
    const obj_gen: ?u64 = if (o.get("object_generation")) |v| (if (v == .null) null else if (v == .integer and v.integer >= 0) @intCast(v.integer) else return error.InvalidSchema) else null;

    return .{
        .backing = backing,
        .budget = bs,
        .arena = arena,
        .value = .{
            .artifact_sha256 = sha_arr,
            .artifact_bytes = ab,
            .artifact_media_type = try a.dupe(u8, mt_v.string),
            .canvas = .{ .width_pt = cw, .height_pt = ch, .raster_w = rw, .raster_h = rh, .point_to_pixel = p2p },
            .analysis_params_sha256 = psha_arr,
            .dataset_id = ds_id,
            .dataset_sha256 = ds_sha,
            .object_id = obj_id,
            .object_generation = obj_gen,
            .regions = regs,
        },
    };
}

/// Authoritative coordinate inversion & scientific hit test in scene points (`scene_pt_top_left`).
pub fn hitTestScenePt(meta: Metadata, pt_x: f64, pt_y: f64) HitResult {
    if (!std.math.isFinite(pt_x) or !std.math.isFinite(pt_y)) return .{};
    for (meta.regions) |reg| {
        if (!reg.clip_pt.contains(pt_x, pt_y) or !reg.rect_pt.contains(pt_x, pt_y)) continue;
        const u = (pt_x - reg.rect_pt.x) / reg.rect_pt.w;
        const v_top = (pt_y - reg.rect_pt.y) / reg.rect_pt.h;
        if (reg.kind == .matrix) {
            if (reg.matrix) |mx| {
                const col_f = reg.x_axis.unmapNormalized(u) orelse return .{ .hit = false, .value_kind = .invalid };
                const row_f = reg.y_axis.unmapNormalized(v_top) orelse return .{ .hit = false, .value_kind = .invalid };
                const col_i: u32 = @intFromFloat(std.math.clamp(@floor(col_f), 0.0, @as(f64, @floatFromInt(mx.cols - 1))));
                const row_i: u32 = @intFromFloat(std.math.clamp(@floor(row_f), 0.0, @as(f64, @floatFromInt(mx.rows - 1))));
                const idx = @as(usize, row_i) * @as(usize, mx.cols) + @as(usize, col_i);
                const val = if (mx.values) |vs| vs[idx] else null;
                return .{
                    .hit = true,
                    .region_id = reg.id,
                    .value_kind = if (val != null) reg.value_kind else .unavailable,
                    .row = row_i,
                    .col = col_i,
                    .x = @floatFromInt(col_i),
                    .y = @floatFromInt(row_i),
                    .value = val,
                };
            }
        }
        const v_axis = 1.0 - v_top;
        const xd = reg.x_axis.unmapNormalized(u) orelse return .{ .hit = false, .value_kind = .invalid };
        const yd = reg.y_axis.unmapNormalized(v_axis) orelse return .{ .hit = false, .value_kind = .invalid };

        if (reg.kind == .telemetry) {
            if (reg.telemetry) |tl| if (tl.count > 0) {
                var best_i: usize = 0;
                var best_d: f64 = std.math.inf(f64);
                for (tl.steps, 0..) |st, i| {
                    const d = @abs(@as(f64, @floatFromInt(st)) - xd);
                    if (d < best_d) {
                        best_d = d;
                        best_i = i;
                    }
                }
                const tv = tl.values[best_i];
                return .{
                    .hit = true,
                    .region_id = reg.id,
                    .value_kind = if (tv == null) .missing else if (tl.aggregated) .aggregated else reg.value_kind,
                    .step = tl.steps[best_i],
                    .x = @floatFromInt(tl.steps[best_i]),
                    .y = yd,
                    .value = tv,
                };
            };
        }

        if (reg.kind == .scatter) {
            if (reg.scatter) |sc| if (sc.count > 0) {
                // Nearest observation inside normalized tolerance (deterministic tie-break: lowest obs_id).
                var best_i: ?usize = null;
                var best_d2: f64 = 0.025 * 0.025;
                var best_oid: u32 = std.math.maxInt(u32);
                for (0..sc.count) |i| {
                    const sx = sc.x[i] orelse continue;
                    const sy = sc.y[i] orelse continue;
                    const nu = reg.x_axis.mapNormalized(sx) orelse continue;
                    const nv = reg.y_axis.mapNormalized(sy) orelse continue;
                    const du = nu - u;
                    const dv = nv - v_axis;
                    const d2 = du * du + dv * dv;
                    const oid: u32 = if (sc.obs_ids) |oids| oids[i] else @intCast(i);
                    if (d2 < best_d2 or (d2 == best_d2 and oid < best_oid)) {
                        best_d2 = d2;
                        best_oid = oid;
                        best_i = i;
                    }
                }
                if (best_i) |bi| {
                    return .{
                        .hit = true,
                        .region_id = reg.id,
                        .value_kind = .exact_source,
                        .obs_id = best_oid,
                        .x = sc.x[bi],
                        .y = sc.y[bi],
                    };
                }
            };
        }

        return .{
            .hit = true,
            .region_id = reg.id,
            .value_kind = .estimated_coord,
            .x = xd,
            .y = yd,
        };
    }
    return .{};
}

/// Convert artifact raster pixels into scene points and hit-test.
pub fn hitTestRasterPx(meta: Metadata, img_x: f64, img_y: f64) HitResult {
    const p2p = meta.canvas.point_to_pixel orelse return .{};
    if (!std.math.isFinite(p2p) or p2p <= 0) return .{};
    return hitTestScenePt(meta, img_x / p2p, img_y / p2p);
}

pub fn scaleKindFromColormap(k: cmap.ScaleKind) AxisScaleKind {
    return switch (k) {
        .linear => .linear,
        .log10 => .log10,
        .symlog => .symlog,
    };
}
