//! Scientific figure specification: no font, pixel, palette or renderer dependency.
const std = @import("std");
const science = @import("../matrix_science.zig");
pub const Point = struct { x: f64, y: f64 };
pub const Model = struct {
    schema: []const u8 = "linear-transform-l03-1",
    matrix: [2][2]f64,
    basis: [2]Point,
    reference_circle: [257]Point,
    image_circle: ?[257]Point = null,
    singular_input: [2]Point,
    singular_output: [2]Point,
    eigen_directions: [2]?Point = .{ null, null },
    eigen_note: []const u8 = "Eigenvectors not requested",
    singular_note: []const u8,
    geometry_status: []const u8,
    domain: f64,
    extents: [2]f64 = .{ 1.25, 1.25 },
    orientation: c_int,
    unit_area: ?f64,
    pub fn apply(m: Model, p: Point) !Point {
        const x = @as(f128, m.matrix[0][0]) * p.x + @as(f128, m.matrix[0][1]) * p.y;
        const y = @as(f128, m.matrix[1][0]) * p.x + @as(f128, m.matrix[1][1]) * p.y;
        const q: Point = .{ .x = @floatCast(x), .y = @floatCast(y) };
        if (!std.math.isFinite(q.x) or !std.math.isFinite(q.y)) return error.UnrepresentableGeometry;
        return q;
    }
};
pub fn make(r: science.Result) !Model {
    if (r.results.shape[0] != 2 or r.results.shape[1] != 2) return error.FigureRequires2x2;
    const v = r.results;
    const a = v.entries;
    var m: Model = .{ .matrix = .{ .{ a[0][0], a[0][1] }, .{ a[1][0], a[1][1] } }, .basis = .{ .{ .x = a[0][0], .y = a[1][0] }, .{ .x = a[0][1], .y = a[1][1] } }, .reference_circle = undefined, .singular_input = undefined, .singular_output = undefined, .singular_note = "Principal directions from stored SVD; signs arbitrary", .geometry_status = "resolved", .domain = 1.4, .orientation = v.determinant.?.sign, .unit_area = if (v.determinant.?.value) |d| @abs(d) else null };
    for (0..257) |i| {
        const t = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / 256;
        m.reference_circle[i] = .{ .x = @cos(t), .y = @sin(t) };
    }
    for (0..2) |i| {
        m.singular_input[i] = .{ .x = v.singular_vectors.right[i][0], .y = v.singular_vectors.right[i][1] };
        m.singular_output[i] = .{ .x = v.singular_vectors.left[0][i] * v.singular_values[i], .y = v.singular_vectors.left[1][i] * v.singular_values[i] };
    }
    var largest: f64 = 0;
    for (a) |row| for (row) |x| {
        largest = @max(largest, @abs(x));
    };
    if (largest > 1e6 or (largest > 0 and largest < 1e-6)) m.geometry_status = "geometry omitted: coefficient scale outside bounded unscaled visual domain" else {
        var image_circle: [257]Point = undefined;
        var extent: f64 = 1;
        var ex: f64 = 1;
        var ey: f64 = 1;
        for (m.reference_circle, 0..) |p, i| {
            const q = try m.apply(p);
            image_circle[i] = q;
            extent = @max(extent, @max(@abs(q.x), @abs(q.y)));
            ex = @max(ex, @abs(q.x));
            ey = @max(ey, @abs(q.y));
        }
        m.image_circle = image_circle;
        m.domain = extent * 1.25;
        ex = @max(ex, ey / 1.2);
        ey = @max(ey, ex * 0.35);
        m.extents = .{ ex * 1.25, ey * 1.25 };
    }
    if (v.singular_values[0] == v.singular_values[1]) m.singular_note = "Equal singular values: principal directions nonunique; axes suppressed";
    if (v.eigen) |e| {
        if (e.repeated_or_coincident) m.eigen_note = "Repeated/near-coincident eigenvalues: canonical directions suppressed" else if (e.eigenvalues[0].imag != 0 or e.eigenvalues[1].imag != 0) m.eigen_note = "Complex eigenvalues: no real eigenvector directions" else {
            m.eigen_note = "Real right eigenvector lines; direction signs arbitrary";
            for (0..2) |i| {
                const ev = e.eigenvectors[i];
                var p: Point = .{ .x = ev[0].real, .y = ev[1].real };
                const norm = @sqrt(p.x * p.x + p.y * p.y);
                if (norm > 0) {
                    p.x /= norm;
                    p.y /= norm;
                    if (p.x < 0 or (p.x == 0 and p.y < 0)) {
                        p.x = -p.x;
                        p.y = -p.y;
                    }
                    m.eigen_directions[i] = p;
                }
            }
        }
    }
    return m;
}
