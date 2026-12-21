const std = @import("std");
const Tensor = @import("tensor.zig").Tensor;
const getAllocator = @import("../mem_utils.zig").getAllocator;

pub const Factors = struct { u: *Tensor, s: *Tensor, vt: *Tensor };

fn dot(a: []const f64, b: []const f64) f64 {
    var sum: f64 = 0;
    for (a, b) |x, y| sum += x * y;
    return sum;
}

fn rotate(a: []f64, b: []f64, c: f64, s: f64) void {
    for (a, b) |*x, *y| {
        const old_x = x.*;
        x.* = c * old_x - s * y.*;
        y.* = s * old_x + c * y.*;
    }
}

/// The one-sided Jacobi sweeps orthogonalize the columns of work. The
/// corresponding right singular vectors accumulate in columns of rotations.
fn orthogonalize(work: []f64, rotations: []f64, rows: usize, cols: usize, floor: f64) !void {
    const tolerance = 8 * std.math.floatEps(f64);
    for (0..64) |_| {
        var changed = false;
        for (0..cols) |p| {
            for (p + 1..cols) |q| {
                const x = work[p * rows ..][0..rows];
                const y = work[q * rows ..][0..rows];
                const xx = dot(x, x);
                const yy = dot(y, y);
                if (xx <= floor or yy <= floor) continue;
                const xy = dot(x, y);
                if (@abs(xy) <= tolerance * @sqrt(xx) * @sqrt(yy)) continue;
                const zeta = (yy - xx) / (2 * xy);
                const sign: f64 = if (zeta < 0) -1 else 1;
                const t = sign / (@abs(zeta) + std.math.hypot(zeta, 1.0));
                const c = 1 / @sqrt(1 + t * t);
                rotate(x, y, c, c * t);
                if (rotations.len != 0) rotate(rotations[p * cols ..][0..cols], rotations[q * cols ..][0..cols], c, c * t);
                changed = true;
            }
        }
        if (!changed) return;
    }
    return error.NoConvergence;
}

fn descending(norms: []const f64, a: usize, b: usize) bool {
    return norms[a] > norms[b];
}

/// Choose an orthonormal complement for vectors with zero singular value.
fn completeColumn(column: []f64, basis: []const f64, index: usize, candidate: *usize) !void {
    const rows = column.len;
    for (0..rows) |_| {
        @memset(column, 0);
        column[candidate.*] = 1;
        candidate.* = (candidate.* + 1) % rows;
        for (0..2) |_| {
            for (0..index) |prior| {
                const previous = basis[prior * rows ..][0..rows];
                const projection = dot(previous, column);
                for (column, previous) |*value, component| value.* -= projection * component;
            }
        }
        const norm = @sqrt(dot(column, column));
        if (norm <= @sqrt(std.math.floatEps(f64))) continue;
        for (column) |*value| value.* /= norm;
        return;
    }
    return error.NumericalFailure;
}

pub fn decompose(source: *Tensor) !Factors {
    return compute(true, source);
}

pub fn singularValues(source: *Tensor) !*Tensor {
    return compute(false, source);
}

fn compute(comptime vectors: bool, source: *Tensor) !(if (vectors) Factors else *Tensor) {
    if (source.dtype != .float) return error.TypeMismatch;
    if (source.rank != 2) return error.DimensionMismatch;
    const m = source.shape[0];
    const n = source.shape[1];
    const wide = m < n;
    const rows = @max(m, n);
    const k = @min(m, n);
    var scale: f64 = 0;
    for (source.data) |value| {
        if (!std.math.isFinite(value)) return error.InvalidArgument;
        scale = @max(scale, @abs(value));
    }
    const allocator = getAllocator();
    const work = try allocator.alloc(f64, source.size());
    defer allocator.free(work);
    const rotations = try allocator.alloc(f64, if (vectors) k * k else 0);
    defer allocator.free(rotations);
    @memset(rotations, 0);

    var max_energy: f64 = 0;
    for (0..k) |col| {
        if (vectors) rotations[col * k + col] = 1;
        const column = work[col * rows ..][0..rows];
        for (column, 0..) |*value, row| {
            const source_index = if (wide) col * n + row else row * n + col;
            value.* = if (scale == 0) 0 else source.data[source_index] / scale;
        }
        max_energy = @max(max_energy, dot(column, column));
    }
    const relative_tolerance = std.math.floatEps(f64) * @as(f64, @floatFromInt(rows));
    const cutoff = @sqrt(max_energy) * relative_tolerance;
    try orthogonalize(work, rotations, rows, k, cutoff * cutoff);

    const norms = try allocator.alloc(f64, k);
    defer allocator.free(norms);
    const order = try allocator.alloc(usize, k);
    defer allocator.free(order);
    for (norms, order, 0..) |*norm, *entry, col| {
        const column = work[col * rows ..][0..rows];
        norm.* = @sqrt(dot(column, column));
        entry.* = col;
    }
    std.mem.sort(usize, order, @as([]const f64, norms), descending);

    const s = try Tensor.initChecked(&.{k});
    for (order, s.data) |col, *value| {
        if (norms[col] <= cutoff) continue;
        value.* = scale * norms[col];
        if (!std.math.isFinite(value.*)) return error.NumericalFailure;
    }
    if (!vectors) return s;

    const basis = try allocator.alloc(f64, source.size());
    defer allocator.free(basis);
    const u = try Tensor.initChecked(&.{ m, k });
    const vt = try Tensor.initChecked(&.{ k, n });
    var candidate: usize = 0;
    for (order, 0..) |col, rank| {
        const norm = norms[col];
        const column = basis[rank * rows ..][0..rows];
        if (norm > cutoff) {
            for (column, work[col * rows ..][0..rows]) |*out, value| out.* = value / norm;
        } else {
            try completeColumn(column, basis, rank, &candidate);
        }
        const rotation = rotations[col * k ..][0..k];
        if (wide) {
            for (rotation, 0..) |value, row| u.data[row * k + rank] = value;
            @memcpy(vt.data[rank * n ..][0..n], column);
        } else {
            for (column, 0..) |value, row| u.data[row * k + rank] = value;
            @memcpy(vt.data[rank * n ..][0..n], rotation);
        }
    }
    return .{ .u = u, .s = s, .vt = vt };
}

pub fn validateCutoff(cutoff: f64) error{InvalidCutoff}!void {
    if (!std.math.isFinite(cutoff) or cutoff < 0 or cutoff > 1) return error.InvalidCutoff;
}

pub fn retainedCount(values: []const f64, relative_cutoff: f64) usize {
    if (values.len == 0) return 0;
    const cutoff = relative_cutoff * values[0];
    var count: usize = 0;
    while (count < values.len and values[count] > cutoff) : (count += 1) {}
    return count;
}

pub fn pseudoInverse(source: *Tensor, relative_cutoff: f64) !*Tensor {
    try validateCutoff(relative_cutoff);
    const factors = try decompose(source);
    const m = source.shape[0];
    const n = source.shape[1];
    const values = factors.s.data;
    const k = values.len;
    const result = try Tensor.initChecked(&.{ n, m });
    if (k == 0 or values[0] == 0) return result;

    const retained = retainedCount(values, relative_cutoff);

    // V * diag(1/S) * U^T, using only retained singular directions.
    for (0..n) |row| {
        for (0..m) |col| {
            var sum: f64 = 0;
            for (0..retained) |component| {
                const v = factors.vt.data[component * n + row];
                const u = factors.u.data[col * k + component];
                sum += (v * u) / values[component];
            }
            if (!std.math.isFinite(sum)) return error.NumericalFailure;
            result.data[row * m + col] = sum;
        }
    }
    return result;
}
