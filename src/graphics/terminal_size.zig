//! Pure deterministic terminal figure sizing independent of platform APIs and
//! protocol framing.
//!
//! `no_upscale` (default `true`, i.e. `allow_upscale = false`) applies to the
//! computed **display bounds** relative to source PNG pixel dimensions. It does
//! NOT change exported PNG raster pixels, scientific scenes, or publication
//! compositions. Because terminal cell grids are discrete integers, `ceil`
//! rounding and the minimum `1x1` cell floor can produce a cell bounding box
//! slightly larger than `content_px` (recorded separately in `PlacementPlan`).
const std = @import("std");
const geom = @import("terminal_geom.zig");

pub const max_source_image_px: u32 = 16_384;
pub const default_margin_cols: u32 = 0;
pub const default_margin_rows: u32 = 2;

pub const PngDims = struct {
    width: u32,
    height: u32,
};

/// Parse PNG width and height from the `IHDR` chunk using bounded checks.
pub fn parsePngDims(bytes: []const u8) error{InvalidImage}!PngDims {
    const sig = "\x89PNG\r\n\x1a\n";
    if (bytes.len < 24) return error.InvalidImage;
    if (!std.mem.eql(u8, bytes[0..8], sig)) return error.InvalidImage;
    const chunk_len = std.mem.readInt(u32, bytes[8..12], .big);
    if (chunk_len != 13) return error.InvalidImage;
    if (!std.mem.eql(u8, bytes[12..16], "IHDR")) return error.InvalidImage;
    const w = std.mem.readInt(u32, bytes[16..20], .big);
    const h = std.mem.readInt(u32, bytes[20..24], .big);
    if (w == 0 or h == 0 or w > max_source_image_px or h > max_source_image_px) {
        return error.InvalidImage;
    }
    return .{ .width = w, .height = h };
}

pub const SizeOptions = struct {
    max_cols: ?u32 = null,
    max_rows: ?u32 = null,
    margin_cols: u32 = default_margin_cols,
    margin_rows: u32 = default_margin_rows,
    allow_upscale: bool = false,
    require_trusted_pixels: bool = true,
};

pub const PlacementPlan = struct {
    src_px_w: u32,
    src_px_h: u32,
    viewport: geom.CellBounds,
    cell_px: geom.CellPixelSize,
    pixel_fallback_used: bool,
    avail_cols: u32,
    avail_rows: u32,
    /// Aspect-preserved display content size in pixels before cell rounding.
    content_px_w: f64,
    content_px_h: f64,
    /// Requested discrete cell bounding box (checked ceil-rounded, clamped).
    box_cols: u32,
    box_rows: u32,
    /// Ratio difference between cell bounding box and source image aspect ratio (%).
    /// Actual image content stays unstretched inside `box_cols x box_rows`.
    box_aspect_delta_pct: f64,
    /// True iff `content_px` exceeded `src_px` (only possible when `allow_upscale = true`).
    content_upscaled: bool,
};

/// Compute deterministic cell bounds for displaying a `(src_px_w x src_px_h)`
/// raster inside `geometry` without altering the source image pixels.
pub fn computePlacement(
    src_px_w: u32,
    src_px_h: u32,
    geometry: geom.Geometry,
    opts: SizeOptions,
) error{ InvalidImage, InvalidGeometry }!PlacementPlan {
    if (src_px_w == 0 or src_px_h == 0 or src_px_w > max_source_image_px or src_px_h > max_source_image_px) {
        return error.InvalidImage;
    }
    if (opts.max_cols) |mc| {
        if (mc < geom.min_cols or mc > geom.max_cols) return error.InvalidGeometry;
    }
    if (opts.max_rows) |mr| {
        if (mr < geom.min_rows or mr > geom.max_rows) return error.InvalidGeometry;
    }
    if (opts.margin_cols > geom.max_cols or opts.margin_rows > geom.max_rows) {
        return error.InvalidGeometry;
    }

    const vp = geometry.effectiveViewport();
    if (!vp.isValid()) return error.InvalidGeometry;
    const cell = geometry.effectiveCellPx(opts.require_trusted_pixels);
    if (!cell.isValid()) return error.InvalidGeometry;

    // Subtract margins with saturation and clamp to >= 1 cell so very narrow
    // terminals never underflow or divide by zero.
    const vp_cols_after_margin: u32 = @max(@as(u32, 1), vp.cols -| opts.margin_cols);
    const vp_rows_after_margin: u32 = @max(@as(u32, 1), vp.rows -| opts.margin_rows);
    const avail_cols: u32 = @min(vp_cols_after_margin, opts.max_cols orelse vp_cols_after_margin);
    const avail_rows: u32 = @min(vp_rows_after_margin, opts.max_rows orelse vp_rows_after_margin);

    const max_px_w = @as(f64, @floatFromInt(avail_cols)) * cell.width;
    const max_px_h = @as(f64, @floatFromInt(avail_rows)) * cell.height;
    if (!std.math.isFinite(max_px_w) or !std.math.isFinite(max_px_h) or max_px_w <= 0 or max_px_h <= 0) {
        return error.InvalidGeometry;
    }

    const img_w: f64 = @floatFromInt(src_px_w);
    const img_h: f64 = @floatFromInt(src_px_h);
    const fit_scale = @min(max_px_w / img_w, max_px_h / img_h);
    if (!std.math.isFinite(fit_scale) or fit_scale <= 0) return error.InvalidGeometry;

    const scale = if (opts.allow_upscale) fit_scale else @min(@as(f64, 1.0), fit_scale);
    const content_w = img_w * scale;
    const content_h = img_h * scale;
    if (!std.math.isFinite(content_w) or !std.math.isFinite(content_h)) return error.InvalidGeometry;

    // Checked ceil rounding (epsilon avoids +1 cell on exact floating-point divisions).
    const raw_cols_f = @ceil(@max(0.0, content_w / cell.width - 1e-6));
    const raw_rows_f = @ceil(@max(0.0, content_h / cell.height - 1e-6));
    if (!std.math.isFinite(raw_cols_f) or !std.math.isFinite(raw_rows_f)) return error.InvalidGeometry;

    const raw_cols: u32 = if (raw_cols_f >= @as(f64, @floatFromInt(avail_cols)))
        avail_cols
    else
        @max(@as(u32, 1), @as(u32, @intFromFloat(raw_cols_f)));
    const raw_rows: u32 = if (raw_rows_f >= @as(f64, @floatFromInt(avail_rows)))
        avail_rows
    else
        @max(@as(u32, 1), @as(u32, @intFromFloat(raw_rows_f)));

    const img_ar = img_w / img_h;
    const box_ar = (@as(f64, @floatFromInt(raw_cols)) * cell.width) /
        (@as(f64, @floatFromInt(raw_rows)) * cell.height);
    const delta_pct = if (std.math.isFinite(box_ar) and img_ar > 0)
        (box_ar - img_ar) / img_ar * 100.0
    else
        0.0;

    return .{
        .src_px_w = src_px_w,
        .src_px_h = src_px_h,
        .viewport = vp,
        .cell_px = cell,
        .pixel_fallback_used = (cell.source == .assumed),
        .avail_cols = avail_cols,
        .avail_rows = avail_rows,
        .content_px_w = content_w,
        .content_px_h = content_h,
        .box_cols = raw_cols,
        .box_rows = raw_rows,
        .box_aspect_delta_pct = delta_pct,
        .content_upscaled = scale > 1.0 + 1e-9,
    };
}
