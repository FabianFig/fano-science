const std = @import("std");
pub const Vertex = extern struct { op: u32, x: f64, y: f64 };
pub const Rect = extern struct { x: f64, y: f64, w: f64, h: f64 };
pub const Rgba = @import("color.zig").Rgba;
pub const TextMetrics = extern struct { advance: f64, x0: f64, y0: f64, x1: f64, y1: f64, vertices: usize };
pub const Glyph = extern struct { gid: u32, cluster: u32, x_offset: f64, y_offset: f64, x_advance: f64, y_advance: f64 };
pub extern fn fg_font_open([*]const u8, usize, *?*anyopaque) c_int;
pub extern fn fg_font_close(?*anyopaque) void;
pub extern fn fg_text(?*anyopaque, [*]const u8, usize, f64, *TextMetrics, *?*anyopaque) c_int;
pub extern fn fg_text_glyphs(?*anyopaque, [*]const u8, usize, f64, *TextMetrics, [*]Glyph, usize, *usize, *?*anyopaque) c_int;
pub extern fn fg_glyph_outline(?*anyopaque, u32, f64, *?*anyopaque, *usize) c_int;
pub extern fn fg_outline_copy(?*anyopaque, [*]Vertex, usize) c_int;
pub extern fn fg_outline_close(?*anyopaque) void;
pub extern fn fg_image_open(c_int, c_int, f64, *?*anyopaque) c_int;
pub extern fn fg_draw(?*anyopaque, [*]const Vertex, usize, Rgba, Rgba, f64, c_int, c_int, [*]const f64, usize, ?*const Rect) c_int;
pub extern fn fg_draw_image(?*anyopaque, [*]const u8, usize, c_int, c_int, Rect, c_int, ?*const Rect) c_int;
pub extern fn fg_png(?*anyopaque, *[*]const u8, *usize) c_int;
pub extern fn fg_image_close(?*anyopaque) void;
pub extern fn fg_memory(*u64, *u64) void;
pub fn check(rc: c_int) !void {
    return switch (rc) {
        0 => {},
        1 => error.OutOfMemory,
        2 => error.InvalidGraphics,
        3 => error.UnsupportedGlyph,
        else => error.GraphicsBackendFailure,
    };
}
