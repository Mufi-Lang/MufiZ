const std = @import("std");
const Tensor = @import("tensor.zig").Tensor;
const getAllocator = @import("../mem_utils.zig").getAllocator;

const Factors = struct { values: *Tensor, vectors: *Tensor };

fn jacobi(matrix: []f64, vectors: []f64, n: usize) !void {
    const tolerance = 8 * std.math.floatEps(f64);
    for (0..64) |_| {
        var changed = false;
        for (0..n) |p| {
            for (p + 1..n) |q| {
                const pp = p * n + p;
                const qq = q * n + q;
                const off = matrix[p * n + q];
                if (@abs(off) <= tolerance) continue;

                const zeta = (matrix[qq] - matrix[pp]) / (2 * off);
                const sign: f64 = if (zeta < 0) -1 else 1;
                const t = sign / (@abs(zeta) + std.math.hypot(zeta, 1.0));
                const c = 1 / @sqrt(1 + t * t);
                const s = c * t;
                matrix[pp] -= t * off;
                matrix[qq] += t * off;
                matrix[p * n + q] = 0;
                matrix[q * n + p] = 0;

                for (0..n) |row| {
                    const vp = vectors[row * n + p];
                    const vq = vectors[row * n + q];
                    vectors[row * n + p] = c * vp - s * vq;
                    vectors[row * n + q] = s * vp + c * vq;
                    if (row == p or row == q) continue;

                    const a = matrix[row * n + p];
                    const b = matrix[row * n + q];
                    const ap = c * a - s * b;
                    const aq = s * a + c * b;
                    matrix[row * n + p] = ap;
                    matrix[p * n + row] = ap;
                    matrix[row * n + q] = aq;
                    matrix[q * n + row] = aq;
                }
                changed = true;
            }
        }
        if (!changed) return;
    }
    return error.NoConvergence;
}

const Diagonal = struct {
    matrix: []const f64,
    n: usize,

    fn ascending(self: Diagonal, left: usize, right: usize) bool {
        return self.matrix[left * self.n + left] < self.matrix[right * self.n + right];
    }
};

pub fn decompose(source: *Tensor) !Factors {
    if (source.dtype != .float) return error.TypeMismatch;
    if (source.rank != 2 or source.shape[0] != source.shape[1]) return error.DimensionMismatch;
    const n = source.shape[0];
    var scale: f64 = 0;
    for (source.data) |value| {
        if (!std.math.isFinite(value)) return error.InvalidArgument;
        scale = @max(scale, @abs(value));
    }

    const allocator = getAllocator();
    const work = try allocator.alloc(f64, source.size());
    defer allocator.free(work);
    const vectors = try allocator.alloc(f64, source.size());
    defer allocator.free(vectors);
    @memset(vectors, 0);
    const normalization = if (scale == 0) 1 else scale;

    for (0..n) |row| {
        vectors[row * n + row] = 1;
        work[row * n + row] = source.data[row * n + row] / normalization;
        for (0..row) |col| {
            const a = source.data[row * n + col];
            const b = source.data[col * n + row];
            if (@abs(a - b) > 1e-12 * @max(@abs(a), @abs(b))) return error.NotSymmetric;
            const average = 0.5 * (a / normalization) + 0.5 * (b / normalization);
            work[row * n + col] = average;
            work[col * n + row] = average;
        }
    }
    try jacobi(work, vectors, n);

    const order = try allocator.alloc(usize, n);
    defer allocator.free(order);
    for (order, 0..) |*entry, index| entry.* = index;
    std.mem.sort(usize, order, Diagonal{ .matrix = work, .n = n }, Diagonal.ascending);
    const values = try Tensor.initChecked(&.{n});
    const output = try Tensor.initChecked(source.shape);
    for (order, 0..) |col, index| {
        const eigenvalue = work[col * n + col] * scale;
        if (!std.math.isFinite(eigenvalue)) return error.NumericalFailure;
        values.data[index] = eigenvalue;
        for (0..n) |row| output.data[row * n + index] = vectors[row * n + col];
    }
    return .{ .values = values, .vectors = output };
}
