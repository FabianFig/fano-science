//! Reusable coordinate scales and nice tick generators for statistical & atlas plots.
//! Rejects nonfinite domain/range inputs and never emits nonfinite scene coordinates.
const std = @import("std");
const colormap = @import("colormap.zig");

pub const ScaleKind = colormap.ScaleKind;

pub const ContinuousScale = struct {
    kind: ScaleKind = .linear,
    domain_min: f64,
    domain_max: f64,
    range_min: f64,
    range_max: f64,
    linthresh: f64 = 1.0,

    pub fn validate(s: ContinuousScale) !void {
        if (!std.math.isFinite(s.domain_min) or !std.math.isFinite(s.domain_max) or
            !std.math.isFinite(s.range_min) or !std.math.isFinite(s.range_max))
        {
            return error.InvalidGeometry;
        }
        if (s.domain_max <= s.domain_min) return error.InvalidGeometry;
        if (s.kind == .log10 and s.domain_min <= 0) return error.InvalidGeometry;
        if (s.kind == .symlog and (!std.math.isFinite(s.linthresh) or s.linthresh <= 0)) return error.InvalidGeometry;
    }

    pub fn normalize(s: ContinuousScale, x: f64) ?f64 {
        if (!std.math.isFinite(x)) return null;
        return switch (s.kind) {
            .linear => (x - s.domain_min) / (s.domain_max - s.domain_min),
            .log10 => blk: {
                if (x <= 0 or s.domain_min <= 0) break :blk null;
                const lo = @log10(s.domain_min);
                const hi = @log10(s.domain_max);
                if (hi <= lo) break :blk null;
                break :blk (@log10(x) - lo) / (hi - lo);
            },
            .symlog => blk: {
                const lo = colormap.symlogTransform(s.domain_min, s.linthresh);
                const hi = colormap.symlogTransform(s.domain_max, s.linthresh);
                if (hi <= lo) break :blk null;
                break :blk (colormap.symlogTransform(x, s.linthresh) - lo) / (hi - lo);
            },
        };
    }

    pub fn map(s: ContinuousScale, x: f64) ?f64 {
        const t = s.normalize(x) orelse return null;
        const y = s.range_min + t * (s.range_max - s.range_min);
        if (!std.math.isFinite(y)) return null;
        return y;
    }

    /// Invert a normalized coordinate `u` in [0, 1] back into scientific data space.
    /// Returns null for out-of-range, non-finite, or degenerate domains/scales.
    pub fn unmapNormalized(s: ContinuousScale, u: f64) ?f64 {
        if (!std.math.isFinite(u) or u < 0.0 or u > 1.0) return null;
        s.validate() catch return null;
        const val = switch (s.kind) {
            .linear => s.domain_min + u * (s.domain_max - s.domain_min),
            .log10 => blk: {
                if (s.domain_min <= 0 or s.domain_max <= 0) return null;
                const lo = @log10(s.domain_min);
                const hi = @log10(s.domain_max);
                if (!std.math.isFinite(lo) or !std.math.isFinite(hi) or hi <= lo) return null;
                break :blk std.math.pow(f64, 10.0, lo + u * (hi - lo));
            },
            .symlog => blk: {
                const lo = colormap.symlogTransform(s.domain_min, s.linthresh);
                const hi = colormap.symlogTransform(s.domain_max, s.linthresh);
                if (!std.math.isFinite(lo) or !std.math.isFinite(hi) or hi <= lo) return null;
                const target = lo + u * (hi - lo);
                if (@abs(target) <= 1.0) {
                    break :blk target * s.linthresh;
                } else {
                    const sign: f64 = if (target < 0) -1.0 else 1.0;
                    break :blk sign * s.linthresh * std.math.pow(f64, 10.0, @abs(target) - 1.0);
                }
            },
        };
        return if (std.math.isFinite(val)) val else null;
    }

    /// Invert a screen/scene coordinate `pos` within `[range_min, range_max]` (supports reversed ranges).
    pub fn unmap(s: ContinuousScale, pos: f64) ?f64 {
        if (!std.math.isFinite(pos)) return null;
        const span = s.range_max - s.range_min;
        if (!std.math.isFinite(span) or span == 0) return null;
        const u = (pos - s.range_min) / span;
        if (!std.math.isFinite(u) or u < 0.0 or u > 1.0) return null;
        return s.unmapNormalized(u);
    }

    /// Generate up to `max_ticks` clean tick values within [domain_min, domain_max].
    pub fn ticks(s: ContinuousScale, a: std.mem.Allocator, max_ticks: usize) ![]f64 {
        try s.validate();
        var out: std.ArrayList(f64) = .empty;
        errdefer out.deinit(a);
        const cap = @max(2, max_ticks);
        switch (s.kind) {
            .linear => {
                const span = s.domain_max - s.domain_min;
                const rough = span / @as(f64, @floatFromInt(cap - 1));
                const exp10 = @floor(@log10(rough));
                const base = std.math.pow(f64, 10.0, exp10);
                const frac = rough / base;
                const step_factor: f64 = if (frac <= 1.0) 1.0 else if (frac <= 2.0) 2.0 else if (frac <= 5.0) 5.0 else 10.0;
                const step = step_factor * base;
                if (!std.math.isFinite(step) or step <= 0) {
                    try out.append(a, s.domain_min);
                    try out.append(a, s.domain_max);
                    return out.toOwnedSlice(a);
                }
                const start_idx = @ceil(s.domain_min / step - 1e-12);
                const end_idx = @floor(s.domain_max / step + 1e-12);
                var k = start_idx;
                while (k <= end_idx and out.items.len < cap + 4) : (k += 1.0) {
                    const val = k * step;
                    const clean = if (@abs(val) < step * 1e-12) 0.0 else val;
                    if (std.math.isFinite(clean)) try out.append(a, clean);
                }
            },
            .log10 => {
                const lo = @ceil(@log10(s.domain_min) - 1e-12);
                const hi = @floor(@log10(s.domain_max) + 1e-12);
                const count = hi - lo + 1.0;
                const stride: f64 = if (count > @as(f64, @floatFromInt(cap))) @ceil(count / @as(f64, @floatFromInt(cap))) else 1.0;
                var e = lo;
                while (e <= hi and out.items.len < cap + 4) : (e += stride) {
                    const val = std.math.pow(f64, 10.0, e);
                    if (std.math.isFinite(val)) try out.append(a, val);
                }
            },
            .symlog => {
                if (s.domain_min <= 0 and s.domain_max >= 0) try out.append(a, 0.0);
                const max_abs = @max(@abs(s.domain_min), @abs(s.domain_max));
                const max_exp = @floor(@log10(@max(max_abs, s.linthresh)));
                const min_exp = @ceil(@log10(s.linthresh));
                const span_e = @max(1.0, max_exp - min_exp + 1.0);
                const stride: f64 = if (span_e * 2.0 > @as(f64, @floatFromInt(cap))) @ceil((span_e * 2.0) / @as(f64, @floatFromInt(cap))) else 1.0;
                var e = min_exp;
                while (e <= max_exp and out.items.len < cap + 6) : (e += stride) {
                    const v = std.math.pow(f64, 10.0, e);
                    if (std.math.isFinite(v)) {
                        if (-v >= s.domain_min and -v <= s.domain_max) try out.append(a, -v);
                        if (v >= s.domain_min and v <= s.domain_max) try out.append(a, v);
                    }
                }
                std.mem.sort(f64, out.items, {}, struct {
                    fn less(_: void, lhs: f64, rhs: f64) bool {
                        return lhs < rhs;
                    }
                }.less);
            },
        }
        if (out.items.len == 0) {
            try out.append(a, s.domain_min);
            try out.append(a, s.domain_max);
        }
        return out.toOwnedSlice(a);
    }
};

pub fn niceLinearDomain(min_v: f64, max_v: f64, pad_frac: f64) struct { lo: f64, hi: f64 } {
    if (!std.math.isFinite(min_v) or !std.math.isFinite(max_v)) return .{ .lo = -1, .hi = 1 };
    if (max_v <= min_v) {
        const delta = if (@abs(min_v) > 0) @abs(min_v) * 0.1 else 1.0;
        return .{ .lo = min_v - delta, .hi = max_v + delta };
    }
    const span = max_v - min_v;
    const pad = span * pad_frac;
    return .{ .lo = min_v - pad, .hi = max_v + pad };
}

pub const BandScale = struct {
    count: usize,
    range_min: f64,
    range_max: f64,
    padding: f64 = 0.08,

    pub fn bandWidth(self: BandScale) f64 {
        if (self.count == 0) return 0;
        const step = (self.range_max - self.range_min) / @as(f64, @floatFromInt(self.count));
        return step * (1.0 - self.padding);
    }

    pub fn start(self: BandScale, index: usize) f64 {
        if (self.count == 0) return self.range_min;
        const step = (self.range_max - self.range_min) / @as(f64, @floatFromInt(self.count));
        return self.range_min + (@as(f64, @floatFromInt(index)) + self.padding * 0.5) * step;
    }

    pub fn center(self: BandScale, index: usize) f64 {
        return self.start(index) + self.bandWidth() * 0.5;
    }

    /// Invert a coordinate inside `[range_min, range_max)` back to a discrete band index.
    pub fn indexAt(self: BandScale, pos: f64) ?usize {
        if (self.count == 0 or !std.math.isFinite(pos)) return null;
        const span = self.range_max - self.range_min;
        if (!std.math.isFinite(span) or span == 0) return null;
        const u = (pos - self.range_min) / span;
        if (!std.math.isFinite(u) or u < 0.0 or u >= 1.0) return null;
        return @min(self.count - 1, @as(usize, @intFromFloat(@floor(u * @as(f64, @floatFromInt(self.count))))));
    }
};
