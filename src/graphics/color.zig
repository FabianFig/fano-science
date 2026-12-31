//! Scientific role mapping lives here, never in a raster/SVG backend.
const std = @import("std");
pub const Rgba = extern struct {
    r: f64 = 0,
    g: f64 = 0,
    b: f64 = 0,
    a: f64 = 0,
    pub fn validate(c: Rgba) !void {
        inline for (.{ "r", "g", "b", "a" }) |key| {
            const v = @field(c, key);
            if (!std.math.isFinite(v) or v < 0 or v > 1) return error.InvalidColor;
        }
    }
};
pub const Treatment = enum { mono, color };
pub const Ground = enum { light, dark, transparent };
pub const Intent = enum { categorical, sequential, diverging, cyclic }; // Extensible intent, not an implemented map catalogue.
pub const Role = enum { ink, muted, grid, reference, image, eigen, area };
pub const Policy = struct {
    treatment: Treatment = .mono,
    ground: Ground = .light,
    transparent_ink_dark: bool = false,
    pub fn dark(p: Policy) bool {
        return p.ground == .dark or (p.ground == .transparent and !p.transparent_ink_dark);
    }
    pub fn background(p: Policy) Rgba {
        return switch (p.ground) {
            .transparent => .{},
            .light => .{ .r = 1, .g = 1, .b = 1, .a = 1 },
            .dark => .{ .r = 0.025, .g = 0.035, .b = 0.045, .a = 1 },
        };
    }
    pub fn get(p: Policy, role: Role) Rgba {
        const d = p.dark();
        const ink: Rgba = if (d) .{ .r = 0.91, .g = 0.92, .b = 0.91, .a = 1 } else .{ .r = 0.10, .g = 0.12, .b = 0.13, .a = 1 };
        var result: Rgba = switch (role) {
            .ink => ink,
            .muted => if (d) .{ .r = 0.69, .g = 0.72, .b = 0.73, .a = 1 } else .{ .r = 0.36, .g = 0.39, .b = 0.40, .a = 1 },
            .grid => if (d) .{ .r = 0.41, .g = 0.47, .b = 0.50, .a = 0.42 } else .{ .r = 0.58, .g = 0.62, .b = 0.64, .a = 0.42 },
            .reference => if (d) .{ .r = 0.72, .g = 0.74, .b = 0.74, .a = 0.80 } else .{ .r = 0.42, .g = 0.45, .b = 0.46, .a = 0.80 },
            .image => if (p.treatment == .mono) ink else if (d) .{ .r = 0.45, .g = 0.74, .b = 0.89, .a = 1 } else .{ .r = 0.13, .g = 0.34, .b = 0.49, .a = 1 },
            .eigen => if (p.treatment == .mono) ink else if (d) .{ .r = 0.88, .g = 0.72, .b = 0.46, .a = 0.85 } else .{ .r = 0.49, .g = 0.31, .b = 0.13, .a = 0.85 },
            .area => blk: {
                var c = p.get(.image);
                c.a = if (d) 0.10 else 0.055;
                break :blk c;
            },
        };
        if (p.treatment == .mono) {
            const gray = 0.2126 * result.r + 0.7152 * result.g + 0.0722 * result.b;
            result.r = gray;
            result.g = gray;
            result.b = gray;
        }
        return result;
    }
};
/// Source-over on straight-alpha sRGB channels, matching SVG color-interpolation=sRGB.
/// This is compositing, not a promise of linear-light scientific-map interpolation.
pub fn over(s: Rgba, d: Rgba) Rgba {
    const a = s.a + d.a * (1 - s.a);
    if (a == 0) return .{};
    return .{ .r = (s.r * s.a + d.r * d.a * (1 - s.a)) / a, .g = (s.g * s.a + d.g * d.a * (1 - s.a)) / a, .b = (s.b * s.a + d.b * d.a * (1 - s.a)) / a, .a = a };
}
