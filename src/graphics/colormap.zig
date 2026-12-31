//! Backend-independent scientific colour-map subsystem (OKLab interpolation).
//! Maps scalar data, categories, and special states (missing, underflow, overflow,
//! non-positive on log10) to straight-alpha sRGB Rgba before scene construction.
//! Experimental default palettes — not a locked Fano brand palette.
const std = @import("std");
const color = @import("color.zig");

pub const Rgba = color.Rgba;

pub const Family = enum { sequential, diverging, cyclic, categorical };
pub const ScaleKind = enum { linear, log10, symlog };

pub const SampleKind = enum { in_domain, missing, below_domain, above_domain, non_positive };
pub const SampleResult = struct { rgba: Rgba, kind: SampleKind };

pub const Lab = struct { l: f64, a: f64, b: f64 };

fn srgbToLinear(c: f64) f64 {
    const x = std.math.clamp(c, 0.0, 1.0);
    return if (x <= 0.04045) x / 12.92 else std.math.pow(f64, (x + 0.055) / 1.055, 2.4);
}

fn linearToSrgb(c: f64) f64 {
    const x = std.math.clamp(c, 0.0, 1.0);
    return if (x <= 0.0031308) x * 12.92 else 1.055 * std.math.pow(f64, x, 1.0 / 2.4) - 0.055;
}

/// Convert straight sRGB [0,1] to OKLab (Ottosson 2020).
pub fn srgbToOklab(c: Rgba) Lab {
    const r = srgbToLinear(c.r);
    const g = srgbToLinear(c.g);
    const b = srgbToLinear(c.b);
    const l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b;
    const m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b;
    const s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b;
    const l_ = std.math.cbrt(l);
    const m_ = std.math.cbrt(m);
    const s_ = std.math.cbrt(s);
    return .{
        .l = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
        .a = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
        .b = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_,
    };
}

/// Convert OKLab to gamut-clamped straight sRGB [0,1].
pub fn oklabToSrgb(lab: Lab, alpha: f64) Rgba {
    const l_ = lab.l + 0.3963377774 * lab.a + 0.2158037573 * lab.b;
    const m_ = lab.l - 0.1055613458 * lab.a - 0.0638541728 * lab.b;
    const s_ = lab.l - 0.0894841775 * lab.a - 1.2914855480 * lab.b;
    const l = l_ * l_ * l_;
    const m = m_ * m_ * m_;
    const s = s_ * s_ * s_;
    const r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s;
    const g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s;
    const b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s;
    return .{
        .r = linearToSrgb(r),
        .g = linearToSrgb(g),
        .b = linearToSrgb(b),
        .a = std.math.clamp(alpha, 0.0, 1.0),
    };
}

pub fn luminance(c: Rgba) f64 {
    return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b;
}

pub fn toMono(c: Rgba) Rgba {
    const y = luminance(c);
    return .{ .r = y, .g = y, .b = y, .a = c.a };
}

fn hex(rgb: u24, alpha: f64) Rgba {
    return .{
        .r = @as(f64, @floatFromInt((rgb >> 16) & 0xff)) / 255.0,
        .g = @as(f64, @floatFromInt((rgb >> 8) & 0xff)) / 255.0,
        .b = @as(f64, @floatFromInt(rgb & 0xff)) / 255.0,
        .a = alpha,
    };
}

/// Experimental sequential palette: monotonically increasing lightness (light -> dark when inverted=false).
pub const sequential_stops = [_]Rgba{
    hex(0xf2f4f2, 1.0),
    hex(0xc4d8dc, 1.0),
    hex(0x7ca7b5, 1.0),
    hex(0x3a6f87, 1.0),
    hex(0x16384b, 1.0),
};

/// Experimental diverging palette: steel-blue (negative) -> neutral paper-grey (0) -> ochre-terracotta (positive).
pub const diverging_stops = [_]Rgba{
    hex(0x1f5a7a, 1.0),
    hex(0x78a5bf, 1.0),
    hex(0xf4f3ef, 1.0),
    hex(0xd6a063, 1.0),
    hex(0x8c4d19, 1.0),
};

/// Experimental cyclic palette: closed periodic loop (stop[0] == stop[last]).
pub const cyclic_stops = [_]Rgba{
    hex(0x2a4f6e, 1.0),
    hex(0x52889a, 1.0),
    hex(0xd8cbb2, 1.0),
    hex(0xa8643a, 1.0),
    hex(0x5b3b5c, 1.0),
    hex(0x2a4f6e, 1.0),
};

/// Restrained colourblind-aware categorical palette (6 slots, paired with marker shapes).
pub const categorical_palette = [_]Rgba{
    hex(0x21577a, 1.0), // steel blue
    hex(0xb86d29, 1.0), // ochre
    hex(0x3b7a57, 1.0), // muted forest
    hex(0x8a3d5a, 1.0), // plum
    hex(0x6b7278, 1.0), // slate grey
    hex(0x4b8ca3, 1.0), // teal
};

/// Explicit special-value swatches (distinct from domain endpoints).
pub const missing_swatch_light: Rgba = hex(0xdedbd4, 1.0);
pub const missing_swatch_dark: Rgba = hex(0x2c3338, 1.0);
pub const underflow_swatch: Rgba = hex(0x112533, 1.0);
pub const overflow_swatch: Rgba = hex(0x5c260d, 1.0);
pub const non_positive_swatch: Rgba = hex(0x6e4e6e, 1.0);

fn interpStops(stops: []const Rgba, t_raw: f64, treatment: color.Treatment) Rgba {
    const t = std.math.clamp(t_raw, 0.0, 1.0);
    if (stops.len == 0) return .{ .a = 1.0 };
    if (stops.len == 1) return if (treatment == .mono) toMono(stops[0]) else stops[0];
    const scaled = t * @as(f64, @floatFromInt(stops.len - 1));
    const idx = @min(stops.len - 2, @as(usize, @intFromFloat(@floor(scaled))));
    const frac = scaled - @as(f64, @floatFromInt(idx));
    const l0 = srgbToOklab(stops[idx]);
    const l1 = srgbToOklab(stops[idx + 1]);
    const mixed: Lab = .{
        .l = l0.l + (l1.l - l0.l) * frac,
        .a = l0.a + (l1.a - l0.a) * frac,
        .b = l0.b + (l1.b - l0.b) * frac,
    };
    const alpha = stops[idx].a + (stops[idx + 1].a - stops[idx].a) * frac;
    const out = oklabToSrgb(mixed, alpha);
    return if (treatment == .mono) toMono(out) else out;
}

pub fn sampleNormalized(family: Family, t: f64, treatment: color.Treatment) Rgba {
    return switch (family) {
        .sequential => interpStops(&sequential_stops, t, treatment),
        .diverging => interpStops(&diverging_stops, t, treatment),
        .cyclic => interpStops(&cyclic_stops, @mod(t, 1.0), treatment),
        .categorical => blk: {
            const idx = @as(usize, @intFromFloat(@floor(std.math.clamp(t, 0.0, 0.999999) * @as(f64, @floatFromInt(categorical_palette.len)))));
            const c = categorical_palette[idx % categorical_palette.len];
            break :blk if (treatment == .mono) toMono(c) else c;
        },
    };
}

pub fn categoricalColor(index: usize, treatment: color.Treatment) Rgba {
    const c = categorical_palette[index % categorical_palette.len];
    if (treatment == .mono) {
        // Spread grey levels cleanly across series so monochrome remains distinct alongside markers.
        const grays = [_]f64{ 0.14, 0.42, 0.28, 0.56, 0.68, 0.22 };
        const g = grays[index % grays.len];
        return .{ .r = g, .g = g, .b = g, .a = 1.0 };
    }
    return c;
}

pub fn symlogTransform(x: f64, linthresh: f64) f64 {
    const lt = if (std.math.isFinite(linthresh) and linthresh > 0) linthresh else 1.0;
    const ax = @abs(x);
    if (ax <= lt) return x / lt;
    const sgn: f64 = if (x < 0) -1.0 else 1.0;
    return sgn * (1.0 + @log10(ax / lt));
}

pub const ColorMap = struct {
    family: Family = .sequential,
    scale: ScaleKind = .linear,
    domain_min: f64 = 0.0,
    domain_max: f64 = 1.0,
    linthresh: f64 = 1.0,
    treatment: color.Treatment = .color,
    dark_ground: bool = false,

    pub fn mapValue(cm: ColorMap, x: f64) SampleResult {
        const miss = if (cm.dark_ground) missing_swatch_dark else missing_swatch_light;
        const wrap = struct {
            fn apply(c: Rgba, tr: color.Treatment) Rgba {
                return if (tr == .mono) toMono(c) else c;
            }
        }.apply;
        if (std.math.isNan(x)) return .{ .rgba = wrap(miss, cm.treatment), .kind = .missing };
        if (std.math.isInf(x)) {
            if (x < 0) return .{ .rgba = wrap(underflow_swatch, cm.treatment), .kind = .below_domain };
            return .{ .rgba = wrap(overflow_swatch, cm.treatment), .kind = .above_domain };
        }
        if (cm.scale == .log10 and x <= 0) {
            return .{ .rgba = wrap(non_positive_swatch, cm.treatment), .kind = .non_positive };
        }
        if (x < cm.domain_min) return .{ .rgba = wrap(underflow_swatch, cm.treatment), .kind = .below_domain };
        if (x > cm.domain_max) return .{ .rgba = wrap(overflow_swatch, cm.treatment), .kind = .above_domain };
        if (cm.domain_max <= cm.domain_min) return .{ .rgba = sampleNormalized(cm.family, 0.5, cm.treatment), .kind = .in_domain };
        const t = switch (cm.scale) {
            .linear => (x - cm.domain_min) / (cm.domain_max - cm.domain_min),
            .log10 => blk: {
                const lo = @log10(cm.domain_min);
                const hi = @log10(cm.domain_max);
                break :blk if (hi > lo) (@log10(x) - lo) / (hi - lo) else 0.5;
            },
            .symlog => blk: {
                const lo = symlogTransform(cm.domain_min, cm.linthresh);
                const hi = symlogTransform(cm.domain_max, cm.linthresh);
                break :blk if (hi > lo) (symlogTransform(x, cm.linthresh) - lo) / (hi - lo) else 0.5;
            },
        };
        return .{ .rgba = sampleNormalized(cm.family, t, cm.treatment), .kind = .in_domain };
    }
};
