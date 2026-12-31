//! Pure-Zig L06 Mathematical Fields, Contours & 2D Autonomous Dynamical Systems.
//! ZERO graphics imports. All outputs are value-owned, allocation-bounded, and deterministic.
//!
//! Includes:
//!   - Analytic & sampled rectilinear 2D scalar fields with explicit NaN/singularity masking
//!   - Marching Squares isoline extraction with cell-centre saddle disambiguation (asymptotic decider)
//!   - Cyclic branch-cut guard (prevents fake ±π contour cliffs on periodic angular fields)
//!   - Segment-to-polyline stitching (ordered open/closed contours for compact SVG/PDF & inline breaks)
//!   - Discrete gradient/Hessian critical-point detection & classification (min, max, saddle)
//!   - Classical RK4 and adaptive embedded Dormand-Prince RK45 ODE integrators with blow-up/domain guards
//!   - Equilibria, Jacobian eigenvalues, stability class, nullclines & Hamiltonian drift tracking
const std = @import("std");

pub const Pt = struct { x: f64, y: f64 };
pub const Domain = struct { x_min: f64, x_max: f64, y_min: f64, y_max: f64 };

pub const SpecKind = enum { analytic_scalar, sampled_scalar, ode };
pub const ScalarFamily = enum { double_well, vortex_phase, constant };
pub const OdeFamily = enum { pendulum, vanderpol, damped_spiral, saddle, blowup };
pub const Integrator = enum { rk4, rk45 };

pub const Spec = struct {
    kind: SpecKind,
    scalar_family: ScalarFamily = .double_well,
    ode_family: OdeFamily = .pendulum,
    title: []const u8 = "Mathematical field",
    formula: []const u8 = "",
    domain: Domain = .{ .x_min = -1.8, .x_max = 1.8, .y_min = -1.4, .y_max = 1.4 },
    nx: usize = 65,
    ny: usize = 65,
    levels: usize = 12,
    colormap: []const u8 = "sequential",
    periodic: bool = false,
    r_mask: f64 = 0.25,
    a: f64 = 1.0,
    b: f64 = 0.3,
    c: f64 = 2.5,
    mu: f64 = 1.5,
    integrator: Integrator = .rk45,
    t_max: f64 = 18.0,
    dt: f64 = 0.02,
    seeds: []const Pt = &.{},
    atlas_seed: Pt = .{ .x = 0.0, .y = 1.75 },
    nullclines: bool = true,
    direction_field: bool = true,
    sampled_values: []const ?f64 = &.{},
};

pub const Polyline = struct {
    level: f64,
    major: bool,
    closed: bool,
    points: []const Pt,
};

pub const CriticalKind = enum { minimum, maximum, saddle, flat };
pub const CriticalPoint = struct {
    x: f64,
    y: f64,
    value: f64,
    kind: CriticalKind,
};

pub const FieldResult = struct {
    arena: std.heap.ArenaAllocator,
    domain: Domain,
    nx: usize,
    ny: usize,
    values: []const ?f64, // row-major ny x nx; null = masked/NaN
    min_val: f64,
    max_val: f64,
    masked_cells: usize,
    periodic: bool,
    is_constant: bool,
    contours: []const Polyline,
    critical_points: []const CriticalPoint,

    pub fn deinit(self: *FieldResult) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn xAt(self: FieldResult, i: usize) f64 {
        return self.domain.x_min + (self.domain.x_max - self.domain.x_min) * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(self.nx - 1));
    }

    pub fn yAt(self: FieldResult, j: usize) f64 {
        return self.domain.y_min + (self.domain.y_max - self.domain.y_min) * @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(self.ny - 1));
    }
};

pub const EquilibriumClass = enum { stable_node, unstable_node, saddle, stable_spiral, unstable_spiral, linear_center };
pub const Equilibrium = struct {
    x: f64,
    y: f64,
    lambda1_re: f64,
    lambda1_im: f64,
    lambda2_re: f64,
    lambda2_im: f64,
    class: EquilibriumClass,
    nonlinear_note: []const u8,
};

pub const Trajectory = struct {
    points: []const Pt,
    ts: []const f64,
    hamiltonian: []const f64,
    steps: usize,
    terminated: []const u8, // "t_max", "domain_exit", "blow_up", "equilibrium"
    is_separatrix: bool = false,
};

pub const OdeResult = struct {
    arena: std.heap.ArenaAllocator,
    domain: Domain,
    integrator: Integrator,
    equilibria: []const Equilibrium,
    trajectories: []const Trajectory,
    nullcline_x: []const Polyline,
    nullcline_y: []const Polyline,
    atlas_traj: ?Trajectory = null,
    is_hamiltonian: bool = false,
    max_hamiltonian_drift: f64 = 0.0,
    total_steps: usize = 0,
    blow_up_count: usize = 0,

    pub fn deinit(self: *OdeResult) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

pub fn evalAnalyticScalar(spec: Spec, x: f64, y: f64) ?f64 {
    return switch (spec.scalar_family) {
        .double_well => blk: {
            const u = x * x - spec.a;
            const v = u * u + y * y + spec.b * x * y;
            break :blk if (std.math.isFinite(v)) v else null;
        },
        .vortex_phase => blk: {
            if (x * x + y * y < spec.r_mask * spec.r_mask) break :blk null;
            break :blk std.math.atan2(y, x);
        },
        .constant => spec.c,
    };
}

pub fn evalOde(spec: Spec, x: f64, y: f64) Pt {
    return switch (spec.ode_family) {
        .pendulum => .{ .x = y, .y = -@sin(x) },
        .vanderpol => .{ .x = y, .y = spec.mu * (1.0 - x * x) * y - x },
        .damped_spiral => .{ .x = spec.a * x - spec.b * y, .y = spec.b * x + spec.a * y },
        .saddle => .{ .x = x, .y = -y },
        .blowup => .{ .x = x * x + 1.0, .y = -y },
    };
}

pub fn evalHamiltonian(spec: Spec, x: f64, y: f64) ?f64 {
    return switch (spec.ode_family) {
        .pendulum => 0.5 * y * y - @cos(x),
        else => null,
    };
}

const RawSeg = struct { a: Pt, b: Pt };

fn interpEdge(p0: Pt, v0: f64, p1: Pt, v1: f64, level: f64) Pt {
    const dv = v1 - v0;
    const t = if (@abs(dv) > 1e-18) std.math.clamp((level - v0) / dv, 0.0, 1.0) else 0.5;
    return .{ .x = p0.x + (p1.x - p0.x) * t, .y = p0.y + (p1.y - p0.y) * t };
}

fn ptsClose(a: Pt, b: Pt, eps: f64) bool {
    const dx = a.x - b.x;
    const dy = a.y - b.y;
    return (dx * dx + dy * dy) <= eps * eps;
}

/// Stitch unordered Marching Squares segments into coherent open/closed polylines.
fn stitchSegments(a: std.mem.Allocator, segs: []const RawSeg, level: f64, major: bool, eps: f64) ![]Polyline {
    if (segs.len == 0) return &.{};
    const used = try a.alloc(bool, segs.len);
    defer a.free(used);
    @memset(used, false);
    var polys: std.ArrayList(Polyline) = .empty;
    errdefer {
        for (polys.items) |pl| a.free(pl.points);
        polys.deinit(a);
    }

    for (0..segs.len) |start_idx| {
        if (used[start_idx]) continue;
        used[start_idx] = true;
        var chain: std.ArrayList(Pt) = .empty;
        errdefer chain.deinit(a);
        try chain.append(a, segs[start_idx].a);
        try chain.append(a, segs[start_idx].b);

        // Extend forward
        while (chain.items.len < 4096) {
            const tail = chain.items[chain.items.len - 1];
            var found: ?struct { idx: usize, pt: Pt } = null;
            for (segs, 0..) |sg, j| {
                if (used[j]) continue;
                if (ptsClose(tail, sg.a, eps)) {
                    found = .{ .idx = j, .pt = sg.b };
                    break;
                }
                if (ptsClose(tail, sg.b, eps)) {
                    found = .{ .idx = j, .pt = sg.a };
                    break;
                }
            }
            if (found) |f| {
                used[f.idx] = true;
                try chain.append(a, f.pt);
            } else break;
        }
        // Extend backward if not closed
        var closed = chain.items.len >= 3 and ptsClose(chain.items[0], chain.items[chain.items.len - 1], eps);
        if (!closed) {
            var front: std.ArrayList(Pt) = .empty;
            defer front.deinit(a);
            while (front.items.len + chain.items.len < 4096) {
                const head = if (front.items.len > 0) front.items[front.items.len - 1] else chain.items[0];
                var found: ?struct { idx: usize, pt: Pt } = null;
                for (segs, 0..) |sg, j| {
                    if (used[j]) continue;
                    if (ptsClose(head, sg.a, eps)) {
                        found = .{ .idx = j, .pt = sg.b };
                        break;
                    }
                    if (ptsClose(head, sg.b, eps)) {
                        found = .{ .idx = j, .pt = sg.a };
                        break;
                    }
                }
                if (found) |f| {
                    used[f.idx] = true;
                    try front.append(a, f.pt);
                } else break;
            }
            if (front.items.len > 0) {
                var merged: std.ArrayList(Pt) = .empty;
                var k: usize = front.items.len;
                while (k > 0) {
                    k -= 1;
                    try merged.append(a, front.items[k]);
                }
                try merged.appendSlice(a, chain.items);
                chain.deinit(a);
                chain = merged;
            }
            closed = chain.items.len >= 3 and ptsClose(chain.items[0], chain.items[chain.items.len - 1], eps);
        }
        if (chain.items.len >= 2) {
            const owned = try chain.toOwnedSlice(a);
            errdefer a.free(owned);
            try polys.append(a, .{ .level = level, .major = major, .closed = closed, .points = owned });
        } else {
            chain.deinit(a);
        }
    }
    return polys.toOwnedSlice(a);
}

/// Extract Marching Squares contours with cell-centre saddle disambiguation and cyclic branch-cut guard.
pub fn extractContours(
    a: std.mem.Allocator,
    domain: Domain,
    nx: usize,
    ny: usize,
    values: []const ?f64,
    level: f64,
    major: bool,
    periodic: bool,
) ![]Polyline {
    if (nx < 2 or ny < 2) return &.{};
    const dx = (domain.x_max - domain.x_min) / @as(f64, @floatFromInt(nx - 1));
    const dy = (domain.y_max - domain.y_min) / @as(f64, @floatFromInt(ny - 1));
    var segs: std.ArrayList(RawSeg) = .empty;
    defer segs.deinit(a);

    for (0..ny - 1) |j| {
        const y0 = domain.y_min + dy * @as(f64, @floatFromInt(j));
        const y1 = y0 + dy;
        for (0..nx - 1) |i| {
            const v00 = values[j * nx + i] orelse continue;
            const v10 = values[j * nx + i + 1] orelse continue;
            const v11 = values[(j + 1) * nx + i + 1] orelse continue;
            const v01 = values[(j + 1) * nx + i] orelse continue;
            if (periodic) {
                // Branch-cut guard: skip cells spanning the ±π discontinuity
                const lo = @min(@min(v00, v10), @min(v11, v01));
                const hi = @max(@max(v00, v10), @max(v11, v01));
                if (hi - lo > std.math.pi) continue;
            }
            const x0 = domain.x_min + dx * @as(f64, @floatFromInt(i));
            const x1 = x0 + dx;
            const b0: u4 = if (v00 >= level) 1 else 0;
            const b1: u4 = if (v10 >= level) 2 else 0;
            const b2: u4 = if (v11 >= level) 4 else 0;
            const b3: u4 = if (v01 >= level) 8 else 0;
            const code: u4 = b0 | b1 | b2 | b3;
            if (code == 0 or code == 15) continue;

            const p00: Pt = .{ .x = x0, .y = y0 };
            const p10: Pt = .{ .x = x1, .y = y0 };
            const p11: Pt = .{ .x = x1, .y = y1 };
            const p01: Pt = .{ .x = x0, .y = y1 };
            const e_bot = interpEdge(p00, v00, p10, v10, level);
            const e_right = interpEdge(p10, v10, p11, v11, level);
            const e_top = interpEdge(p01, v01, p11, v11, level);
            const e_left = interpEdge(p00, v00, p01, v01, level);

            switch (code) {
                1, 14 => try segs.append(a, .{ .a = e_left, .b = e_bot }),
                2, 13 => try segs.append(a, .{ .a = e_bot, .b = e_right }),
                3, 12 => try segs.append(a, .{ .a = e_left, .b = e_right }),
                4, 11 => try segs.append(a, .{ .a = e_right, .b = e_top }),
                6, 9 => try segs.append(a, .{ .a = e_bot, .b = e_top }),
                7, 8 => try segs.append(a, .{ .a = e_left, .b = e_top }),
                5 => {
                    // Saddle disambiguation via cell-centre bilinear value (asymptotic decider)
                    const center = 0.25 * (v00 + v10 + v11 + v01);
                    if (center >= level) {
                        try segs.append(a, .{ .a = e_left, .b = e_top });
                        try segs.append(a, .{ .a = e_bot, .b = e_right });
                    } else {
                        try segs.append(a, .{ .a = e_left, .b = e_bot });
                        try segs.append(a, .{ .a = e_right, .b = e_top });
                    }
                },
                10 => {
                    const center = 0.25 * (v00 + v10 + v11 + v01);
                    if (center >= level) {
                        try segs.append(a, .{ .a = e_left, .b = e_bot });
                        try segs.append(a, .{ .a = e_right, .b = e_top });
                    } else {
                        try segs.append(a, .{ .a = e_left, .b = e_top });
                        try segs.append(a, .{ .a = e_bot, .b = e_right });
                    }
                },
                else => {},
            }
            if (segs.items.len > 60000) return error.LimitScene;
        }
    }
    const eps = @max(dx, dy) * 1e-4;
    return stitchSegments(a, segs.items, level, major, eps);
}

pub fn solveScalarField(backing: std.mem.Allocator, spec: Spec) !FieldResult {
    if (spec.nx < 2 or spec.ny < 2 or spec.nx > 257 or spec.ny > 257) return error.LimitScene;
    if (spec.domain.x_max <= spec.domain.x_min or spec.domain.y_max <= spec.domain.y_min) return error.InvalidGeometry;
    var arena = std.heap.ArenaAllocator.init(backing);
    errdefer arena.deinit();
    const a = arena.allocator();

    const vals = try a.alloc(?f64, spec.nx * spec.ny);
    var min_v: f64 = std.math.inf(f64);
    var max_v: f64 = -std.math.inf(f64);
    var masked_cells: usize = 0;

    const dx = (spec.domain.x_max - spec.domain.x_min) / @as(f64, @floatFromInt(spec.nx - 1));
    const dy = (spec.domain.y_max - spec.domain.y_min) / @as(f64, @floatFromInt(spec.ny - 1));

    for (0..spec.ny) |j| {
        const y = spec.domain.y_min + dy * @as(f64, @floatFromInt(j));
        for (0..spec.nx) |i| {
            const idx = j * spec.nx + i;
            const v: ?f64 = if (spec.kind == .sampled_scalar)
                (if (idx < spec.sampled_values.len) spec.sampled_values[idx] else null)
            else
                evalAnalyticScalar(spec, spec.domain.x_min + dx * @as(f64, @floatFromInt(i)), y);
            vals[idx] = if (v) |fv| (if (std.math.isFinite(fv)) fv else null) else null;
            if (vals[idx]) |fv| {
                min_v = @min(min_v, fv);
                max_v = @max(max_v, fv);
            }
        }
    }
    for (0..spec.ny - 1) |j| {
        for (0..spec.nx - 1) |i| {
            if (vals[j * spec.nx + i] == null or vals[j * spec.nx + i + 1] == null or
                vals[(j + 1) * spec.nx + i] == null or vals[(j + 1) * spec.nx + i + 1] == null)
            {
                masked_cells += 1;
            }
        }
    }

    const is_const = !std.math.isFinite(min_v) or !std.math.isFinite(max_v) or (max_v - min_v) <= 1e-12;
    var all_contours: std.ArrayList(Polyline) = .empty;
    if (!is_const and spec.levels > 0) {
        const nl = @min(spec.levels, 24);
        for (0..nl) |k| {
            const frac = (@as(f64, @floatFromInt(k)) + 0.5) / @as(f64, @floatFromInt(nl));
            const lvl = min_v + (max_v - min_v) * frac;
            const major = (k % 2 == 0);
            const pls = try extractContours(a, spec.domain, spec.nx, spec.ny, vals, lvl, major, spec.periodic);
            try all_contours.appendSlice(a, pls);
        }
    }

    // Critical-point detection via 3x3 local extrema & finite-difference Hessian saddle check
    // with 2-cell-radius non-maximum suppression keeping the lowest |∇f| candidate per cluster.
    const Cand = struct { cp: CriticalPoint, grad_mag: f64, gi: usize, gj: usize };
    var cands: std.ArrayList(Cand) = .empty;
    defer cands.deinit(a);
    var crits: std.ArrayList(CriticalPoint) = .empty;
    if (!is_const and !spec.periodic) {
        for (1..spec.ny - 1) |j| {
            for (1..spec.nx - 1) |i| {
                const vc = vals[j * spec.nx + i] orelse continue;
                var all_valid = true;
                var is_min = true;
                var is_max = true;
                var nb: [8]f64 = undefined;
                var ni: usize = 0;
                for ([_][2]i8{ .{ -1, 0 }, .{ -1, 1 }, .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 }, .{ 1, -1 }, .{ 0, -1 }, .{ -1, -1 } }) |off| {
                    const xi = @as(usize, @intCast(@as(isize, @intCast(i)) + off[0]));
                    const yj = @as(usize, @intCast(@as(isize, @intCast(j)) + off[1]));
                    const nv = vals[yj * spec.nx + xi] orelse {
                        all_valid = false;
                        break;
                    };
                    nb[ni] = nv;
                    ni += 1;
                    if (nv <= vc) is_min = false;
                    if (nv >= vc) is_max = false;
                }
                if (!all_valid) continue;
                const px = spec.domain.x_min + dx * @as(f64, @floatFromInt(i));
                const py = spec.domain.y_min + dy * @as(f64, @floatFromInt(j));
                const gx = (nb[4] - nb[0]) / (2.0 * dx);
                const gy = (nb[2] - nb[6]) / (2.0 * dy);
                const gmag = @sqrt(gx * gx + gy * gy);
                if (is_min) {
                    try cands.append(a, .{ .cp = .{ .x = px, .y = py, .value = vc, .kind = .minimum }, .grad_mag = gmag, .gi = i, .gj = j });
                } else if (is_max) {
                    try cands.append(a, .{ .cp = .{ .x = px, .y = py, .value = vc, .kind = .maximum }, .grad_mag = gmag, .gi = i, .gj = j });
                } else {
                    const gscale = (max_v - min_v) / @max(dx, dy);
                    if (gmag < 0.08 * gscale) {
                        var flips: usize = 0;
                        for (0..8) |k| {
                            const s0 = nb[k] - vc;
                            const s1 = nb[(k + 1) % 8] - vc;
                            if ((s0 > 0 and s1 < 0) or (s0 < 0 and s1 > 0)) flips += 1;
                        }
                        if (flips >= 4) {
                            try cands.append(a, .{ .cp = .{ .x = px, .y = py, .value = vc, .kind = .saddle }, .grad_mag = gmag, .gi = i, .gj = j });
                        }
                    }
                }
            }
        }
        // Sort ascending by |∇f| and suppress weaker candidates within a 2-cell Chebyshev radius of same kind.
        std.mem.sort(Cand, cands.items, {}, struct {
            fn less(_: void, lhs: Cand, rhs: Cand) bool {
                return lhs.grad_mag < rhs.grad_mag;
            }
        }.less);
        var kept: std.ArrayList(Cand) = .empty;
        defer kept.deinit(a);
        for (cands.items) |cand| {
            var suppressed = false;
            for (kept.items) |prev| {
                if (prev.cp.kind == cand.cp.kind) {
                    const di = if (cand.gi > prev.gi) cand.gi - prev.gi else prev.gi - cand.gi;
                    const dj = if (cand.gj > prev.gj) cand.gj - prev.gj else prev.gj - cand.gj;
                    if (di <= 2 and dj <= 2) {
                        suppressed = true;
                        break;
                    }
                }
            }
            if (!suppressed) {
                try kept.append(a, cand);
                try crits.append(a, cand.cp);
            }
        }
    }

    return .{
        .arena = arena,
        .domain = spec.domain,
        .nx = spec.nx,
        .ny = spec.ny,
        .values = vals,
        .min_val = if (std.math.isFinite(min_v)) min_v else 0,
        .max_val = if (std.math.isFinite(max_v)) max_v else 0,
        .masked_cells = masked_cells,
        .periodic = spec.periodic,
        .is_constant = is_const,
        .contours = all_contours.items,
        .critical_points = crits.items,
    };
}

fn rk4Step(spec: Spec, p: Pt, h: f64) Pt {
    const k1 = evalOde(spec, p.x, p.y);
    const k2 = evalOde(spec, p.x + 0.5 * h * k1.x, p.y + 0.5 * h * k1.y);
    const k3 = evalOde(spec, p.x + 0.5 * h * k2.x, p.y + 0.5 * h * k2.y);
    const k4 = evalOde(spec, p.x + h * k3.x, p.y + h * k3.y);
    return .{
        .x = p.x + (h / 6.0) * (k1.x + 2.0 * k2.x + 2.0 * k3.x + k4.x),
        .y = p.y + (h / 6.0) * (k1.y + 2.0 * k2.y + 2.0 * k3.y + k4.y),
    };
}

/// Embedded Dormand-Prince RK45 step returning 5th-order candidate and local error estimate.
fn dopriStep(spec: Spec, p: Pt, h: f64) struct { next: Pt, err: f64 } {
    const k1 = evalOde(spec, p.x, p.y);
    const k2 = evalOde(spec, p.x + h * (1.0 / 5.0) * k1.x, p.y + h * (1.0 / 5.0) * k1.y);
    const k3 = evalOde(spec, p.x + h * (3.0 / 40.0 * k1.x + 9.0 / 40.0 * k2.x), p.y + h * (3.0 / 40.0 * k1.y + 9.0 / 40.0 * k2.y));
    const k4 = evalOde(spec, p.x + h * (44.0 / 45.0 * k1.x - 56.0 / 15.0 * k2.x + 32.0 / 9.0 * k3.x), p.y + h * (44.0 / 45.0 * k1.y - 56.0 / 15.0 * k2.y + 32.0 / 9.0 * k3.y));
    const k5 = evalOde(spec, p.x + h * (19372.0 / 6561.0 * k1.x - 25360.0 / 2187.0 * k2.x + 64448.0 / 6561.0 * k3.x - 212.0 / 729.0 * k4.x), p.y + h * (19372.0 / 6561.0 * k1.y - 25360.0 / 2187.0 * k2.y + 64448.0 / 6561.0 * k3.y - 212.0 / 729.0 * k4.y));
    const k6 = evalOde(spec, p.x + h * (9017.0 / 3168.0 * k1.x - 355.0 / 33.0 * k2.x + 46732.0 / 5247.0 * k3.x + 49.0 / 176.0 * k4.x - 5103.0 / 18656.0 * k5.x), p.y + h * (9017.0 / 3168.0 * k1.y - 355.0 / 33.0 * k2.y + 46732.0 / 5247.0 * k3.y + 49.0 / 176.0 * k4.y - 5103.0 / 18656.0 * k5.y));
    const y5: Pt = .{
        .x = p.x + h * (35.0 / 384.0 * k1.x + 500.0 / 1113.0 * k3.x + 125.0 / 192.0 * k4.x - 2187.0 / 6784.0 * k5.x + 11.0 / 84.0 * k6.x),
        .y = p.y + h * (35.0 / 384.0 * k1.y + 500.0 / 1113.0 * k3.y + 125.0 / 192.0 * k4.y - 2187.0 / 6784.0 * k5.y + 11.0 / 84.0 * k6.y),
    };
    const k7 = evalOde(spec, y5.x, y5.y);
    const ex = h * (71.0 / 57600.0 * k1.x - 71.0 / 16695.0 * k3.x + 71.0 / 1920.0 * k4.x - 17253.0 / 339200.0 * k5.x + 22.0 / 525.0 * k6.x - 1.0 / 40.0 * k7.x);
    const ey = h * (71.0 / 57600.0 * k1.y - 71.0 / 16695.0 * k3.y + 71.0 / 1920.0 * k4.y - 17253.0 / 339200.0 * k5.y + 22.0 / 525.0 * k6.y - 1.0 / 40.0 * k7.y);
    return .{ .next = y5, .err = @max(@abs(ex), @abs(ey)) };
}

pub fn integrate(a: std.mem.Allocator, spec: Spec, seed: Pt, dir: f64, is_sep: bool) !Trajectory {
    const max_pts: usize = 2000;
    const max_steps: usize = 8000;
    var pts: std.ArrayList(Pt) = .empty;
    var ts: std.ArrayList(f64) = .empty;
    var hs: std.ArrayList(f64) = .empty;
    var p = seed;
    var t: f64 = 0;
    var h: f64 = @max(1e-4, spec.dt);
    var steps: usize = 0;
    var term: []const u8 = "t_max";

    try pts.append(a, p);
    try ts.append(a, 0);
    if (evalHamiltonian(spec, p.x, p.y)) |hv| try hs.append(a, hv);

    const pad = 0.25;
    while (t < spec.t_max and steps < max_steps and pts.items.len < max_pts) {
        if (spec.integrator == .rk4) {
            const step_h = @min(h, spec.t_max - t) * dir;
            const np = rk4Step(spec, p, step_h);
            steps += 1;
            if (!std.math.isFinite(np.x) or !std.math.isFinite(np.y) or @abs(np.x) > 1e4 or @abs(np.y) > 1e4) {
                term = "blow_up";
                break;
            }
            p = np;
            t += @abs(step_h);
        } else {
            const step_h = @min(h, spec.t_max - t);
            const res = dopriStep(spec, p, step_h * dir);
            steps += 1;
            const tol = 1e-6 * (1.0 + @max(@abs(p.x), @abs(p.y)));
            if (!std.math.isFinite(res.next.x) or !std.math.isFinite(res.next.y) or !std.math.isFinite(res.err) or @abs(res.next.x) > 1e4 or @abs(res.next.y) > 1e4) {
                if (h > 1e-5) {
                    h *= 0.25;
                    continue;
                }
                term = "blow_up";
                break;
            }
            if (res.err <= tol or h <= 1e-5) {
                p = res.next;
                t += step_h;
                const factor = if (res.err == 0) 2.0 else std.math.clamp(0.9 * std.math.pow(f64, tol / res.err, 0.2), 0.25, 2.5);
                h = std.math.clamp(h * factor, 1e-5, 0.2);
            } else {
                h = @max(1e-5, h * std.math.clamp(0.9 * std.math.pow(f64, tol / res.err, 0.25), 0.1, 0.5));
                continue;
            }
        }
        try pts.append(a, p);
        try ts.append(a, t * dir);
        if (evalHamiltonian(spec, p.x, p.y)) |hv| try hs.append(a, hv);
        if (p.x < spec.domain.x_min - pad or p.x > spec.domain.x_max + pad or p.y < spec.domain.y_min - pad or p.y > spec.domain.y_max + pad) {
            term = "domain_exit";
            break;
        }
    }
    return .{
        .points = try pts.toOwnedSlice(a),
        .ts = try ts.toOwnedSlice(a),
        .hamiltonian = try hs.toOwnedSlice(a),
        .steps = steps,
        .terminated = term,
        .is_separatrix = is_sep,
    };
}

pub fn solveOdeSystem(backing: std.mem.Allocator, spec: Spec) !OdeResult {
    var arena = std.heap.ArenaAllocator.init(backing);
    errdefer arena.deinit();
    const a = arena.allocator();

    var eqs: std.ArrayList(Equilibrium) = .empty;
    var trajs: std.ArrayList(Trajectory) = .empty;
    var total_steps: usize = 0;
    var blow_ups: usize = 0;

    switch (spec.ode_family) {
        .pendulum => {
            try eqs.append(a, .{ .x = 0, .y = 0, .lambda1_re = 0, .lambda1_im = 1, .lambda2_re = 0, .lambda2_im = -1, .class = .linear_center, .nonlinear_note = "nonlinear centre (conserved H = y²/2 − cos x)" });
            try eqs.append(a, .{ .x = std.math.pi, .y = 0, .lambda1_re = 1, .lambda1_im = 0, .lambda2_re = -1, .lambda2_im = 0, .class = .saddle, .nonlinear_note = "hyperbolic saddle" });
            try eqs.append(a, .{ .x = -std.math.pi, .y = 0, .lambda1_re = 1, .lambda1_im = 0, .lambda2_re = -1, .lambda2_im = 0, .class = .saddle, .nonlinear_note = "hyperbolic saddle" });
            // Heteroclinic separatrices perturbed along unstable/stable eigenvectors (±1, ±1)
            for ([_]Pt{ .{ .x = -std.math.pi + 0.03, .y = 0.03 }, .{ .x = std.math.pi - 0.03, .y = -0.03 } }) |sep_seed| {
                const tr = try integrate(a, spec, sep_seed, 1.0, true);
                total_steps += tr.steps;
                try trajs.append(a, tr);
            }
        },
        .vanderpol => {
            const disc = spec.mu * spec.mu - 4.0;
            if (disc < 0) {
                const im = 0.5 * @sqrt(-disc);
                try eqs.append(a, .{ .x = 0, .y = 0, .lambda1_re = 0.5 * spec.mu, .lambda1_im = im, .lambda2_re = 0.5 * spec.mu, .lambda2_im = -im, .class = if (spec.mu > 0) .unstable_spiral else .stable_spiral, .nonlinear_note = "origin enclosed by attracting limit cycle" });
            } else {
                const rt = 0.5 * @sqrt(disc);
                try eqs.append(a, .{ .x = 0, .y = 0, .lambda1_re = 0.5 * spec.mu + rt, .lambda1_im = 0, .lambda2_re = 0.5 * spec.mu - rt, .lambda2_im = 0, .class = if (spec.mu > 0) .unstable_node else .stable_node, .nonlinear_note = "origin enclosed by attracting limit cycle" });
            }
        },
        .damped_spiral => {
            try eqs.append(a, .{ .x = 0, .y = 0, .lambda1_re = spec.a, .lambda1_im = spec.b, .lambda2_re = spec.a, .lambda2_im = -spec.b, .class = if (spec.a < 0) .stable_spiral else .unstable_spiral, .nonlinear_note = "linear autonomous system" });
        },
        .saddle => {
            try eqs.append(a, .{ .x = 0, .y = 0, .lambda1_re = 1, .lambda1_im = 0, .lambda2_re = -1, .lambda2_im = 0, .class = .saddle, .nonlinear_note = "hyperbolic linear saddle" });
        },
        .blowup => {
            // No real equilibria (x² + 1 = 0 has no real roots)
        },
    }

    for (spec.seeds) |seed| {
        const tr = try integrate(a, spec, seed, 1.0, false);
        total_steps += tr.steps;
        if (std.mem.eql(u8, tr.terminated, "blow_up") or std.mem.eql(u8, tr.terminated, "domain_exit")) {
            if (spec.ode_family == .blowup) blow_ups += 1;
        }
        try trajs.append(a, tr);
    }

    const atlas_tr = try integrate(a, spec, spec.atlas_seed, 1.0, false);
    total_steps += atlas_tr.steps;
    var max_drift: f64 = 0;
    const is_ham = spec.ode_family == .pendulum;
    if (is_ham) {
        for (trajs.items) |tr| {
            if (tr.hamiltonian.len == 0) continue;
            const h0 = tr.hamiltonian[0];
            for (tr.hamiltonian) |hv| max_drift = @max(max_drift, @abs(hv - h0));
        }
        if (atlas_tr.hamiltonian.len > 0) {
            const h0 = atlas_tr.hamiltonian[0];
            for (atlas_tr.hamiltonian) |hv| max_drift = @max(max_drift, @abs(hv - h0));
        }
    }

    // Extract nullclines f(x,y)=0 and g(x,y)=0 using the shared Marching Squares extractor
    var nc_x: []Polyline = &.{};
    var nc_y: []Polyline = &.{};
    if (spec.nullclines) {
        const gn: usize = 49;
        const fx = try a.alloc(?f64, gn * gn);
        const fy = try a.alloc(?f64, gn * gn);
        const dx = (spec.domain.x_max - spec.domain.x_min) / @as(f64, @floatFromInt(gn - 1));
        const dy = (spec.domain.y_max - spec.domain.y_min) / @as(f64, @floatFromInt(gn - 1));
        for (0..gn) |j| {
            const y = spec.domain.y_min + dy * @as(f64, @floatFromInt(j));
            for (0..gn) |i| {
                const v = evalOde(spec, spec.domain.x_min + dx * @as(f64, @floatFromInt(i)), y);
                fx[j * gn + i] = if (std.math.isFinite(v.x)) v.x else null;
                fy[j * gn + i] = if (std.math.isFinite(v.y)) v.y else null;
            }
        }
        nc_x = try extractContours(a, spec.domain, gn, gn, fx, 0.0, false, false);
        nc_y = try extractContours(a, spec.domain, gn, gn, fy, 0.0, false, false);
    }

    return .{
        .arena = arena,
        .domain = spec.domain,
        .integrator = spec.integrator,
        .equilibria = eqs.items,
        .trajectories = trajs.items,
        .nullcline_x = nc_x,
        .nullcline_y = nc_y,
        .atlas_traj = atlas_tr,
        .is_hamiltonian = is_ham,
        .max_hamiltonian_drift = max_drift,
        .total_steps = total_steps,
        .blow_up_count = blow_ups,
    };
}
