const std = @import("std");
const Tensor = @import("tensor.zig").Tensor;
const getAllocator = @import("../mem_utils.zig").getAllocator;

const Factor = struct {
    data: []f64,
    diagonal: []f64,
    rows: usize,
    cols: usize,

    fn init(source: *Tensor) !Factor {
        if (source.dtype != .float) return error.TypeMismatch;
        if (source.rank != 2 or source.shape[0] < source.shape[1]) return error.DimensionMismatch;
        const rows = source.shape[0];
        const cols = source.shape[1];
        const allocator = getAllocator();
        const data = try allocator.dupe(f64, source.data);
        errdefer allocator.free(data);
        const diagonal = try allocator.alloc(f64, cols);
        errdefer allocator.free(diagonal);
        const factor: Factor = .{ .data = data, .diagonal = diagonal, .rows = rows, .cols = cols };

        var scale: f64 = 0;
        for (data) |value| {
            if (!std.math.isFinite(value)) return error.InvalidArgument;
            scale = @max(scale, @abs(value));
        }
        const relative_tolerance = std.math.floatEps(f64) * @as(f64, @floatFromInt(rows));
        for (0..cols) |col| {
            var norm: f64 = 0;
            for (col..rows) |row| norm = std.math.hypot(norm, data[row * cols + col]);
            if (!std.math.isFinite(norm)) return error.NumericalFailure;
            if (norm == 0 or norm / scale <= relative_tolerance) return error.RankDeficient;

            const sign: f64 = if (data[col * cols + col] < 0) -1 else 1;
            diagonal[col] = -sign * norm;
            for (col..rows) |row| data[row * cols + col] /= norm;
            data[col * cols + col] += sign;
            try factor.apply(col, data, cols, col + 1);
        }
        return factor;
    }

    fn deinit(self: Factor) void {
        const allocator = getAllocator();
        allocator.free(self.diagonal);
        allocator.free(self.data);
    }

    /// Apply the stored Householder reflector to the target columns.
    fn apply(self: Factor, pivot: usize, target: []f64, columns: usize, start: usize) !void {
        const weight = 1 / @abs(self.data[pivot * self.cols + pivot]);
        for (start..columns) |col| {
            var dot: f64 = 0;
            for (pivot..self.rows) |row| {
                dot += self.data[row * self.cols + pivot] * target[row * columns + col];
            }
            const projection = weight * dot;
            for (pivot..self.rows) |row| {
                const offset = row * columns + col;
                target[offset] -= self.data[row * self.cols + pivot] * projection;
                if (!std.math.isFinite(target[offset])) return error.NumericalFailure;
            }
        }
    }
};

pub fn decompose(source: *Tensor) !struct { q: *Tensor, r: *Tensor } {
    const factor = try Factor.init(source);
    defer factor.deinit();

    const q = try Tensor.initChecked(&.{ factor.rows, factor.cols });
    const r = try Tensor.initChecked(&.{ factor.cols, factor.cols });
    for (0..factor.cols) |row| {
        q.data[row * factor.cols + row] = 1;
        r.data[row * factor.cols + row] = factor.diagonal[row];
        const start = row * factor.cols + row + 1;
        const end = (row + 1) * factor.cols;
        @memcpy(r.data[start..end], factor.data[start..end]);
    }

    var pivot = factor.cols;
    while (pivot > 0) {
        pivot -= 1;
        try factor.apply(pivot, q.data, factor.cols, pivot);
    }
    return .{ .q = q, .r = r };
}

pub fn leastSquares(source: *Tensor, rhs: *Tensor) !*Tensor {
    if (source.dtype != .float or rhs.dtype != .float) return error.TypeMismatch;
    if (source.rank != 2 or rhs.rank > 2 or rhs.shape[0] != source.shape[0]) return error.DimensionMismatch;
    const factor = try Factor.init(source);
    defer factor.deinit();

    const columns = if (rhs.rank == 1) 1 else rhs.shape[1];
    const allocator = getAllocator();
    const transformed = try allocator.dupe(f64, rhs.data);
    defer allocator.free(transformed);
    for (transformed) |value| {
        if (!std.math.isFinite(value)) return error.InvalidArgument;
    }
    for (0..factor.cols) |pivot| try factor.apply(pivot, transformed, columns, 0);

    var row = factor.cols;
    while (row > 0) {
        row -= 1;
        for (0..columns) |col| {
            const offset = row * columns + col;
            var value = transformed[offset];
            for (row + 1..factor.cols) |j| {
                value -= factor.data[row * factor.cols + j] * transformed[j * columns + col];
            }
            transformed[offset] = value / factor.diagonal[row];
            if (!std.math.isFinite(transformed[offset])) return error.NumericalFailure;
        }
    }

    const shape = [_]usize{ factor.cols, columns };
    const result = try Tensor.initChecked(shape[0..rhs.rank]);
    @memcpy(result.data, transformed[0..result.size()]);
    return result;
}

/// Solve the least-squares problem from a previously computed reduced QR.
pub fn solveFactors(q: *Tensor, r: *Tensor, rhs: *Tensor) !*Tensor {
    if (q.dtype != .float or r.dtype != .float or rhs.dtype != .float) return error.TypeMismatch;
    if (q.rank != 2 or r.rank != 2 or rhs.rank > 2) return error.DimensionMismatch;
    const rows = q.shape[0];
    const cols = q.shape[1];
    if (rows < cols or r.shape[0] != cols or r.shape[1] != cols or rhs.shape[0] != rows)
        return error.DimensionMismatch;

    for (q.data) |value| {
        if (!std.math.isFinite(value)) return error.InvalidArgument;
    }
    for (rhs.data) |value| {
        if (!std.math.isFinite(value)) return error.InvalidArgument;
    }

    const columns = if (rhs.rank == 1) 1 else rhs.shape[1];
    const shape = [_]usize{ cols, columns };
    const result = try Tensor.initChecked(shape[0..rhs.rank]);
    for (0..cols) |row| {
        for (0..columns) |column| {
            var total: f64 = 0;
            for (0..rows) |sample| {
                total += q.data[sample * cols + row] * rhs.data[sample * columns + column];
            }
            if (!std.math.isFinite(total)) return error.NumericalFailure;
            result.data[row * columns + column] = total;
        }
    }

    @import("linear_solve.zig").solveTriangular(.row_major, r.data, result.data, cols, columns, false, false) catch |err| switch (err) {
        error.SingularMatrix => return error.RankDeficient,
        else => return err,
    };
    return result;
}
