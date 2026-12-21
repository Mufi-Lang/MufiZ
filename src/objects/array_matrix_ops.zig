const std = @import("std");
const Tensor = @import("tensor.zig").Tensor;
const getAllocator = @import("../mem_utils.zig").getAllocator;

pub fn rref(source: *Tensor) !struct { matrix: *Tensor, pivots: *Tensor } {
    if (source.rank != 2) return error.DimensionMismatch;
    if (source.dtype != .float) return error.TypeMismatch;
    const rows = source.shape[0];
    const cols = source.shape[1];
    var scale: f64 = 0;
    for (source.data) |value| {
        if (!std.math.isFinite(value)) return error.InvalidArgument;
        scale = @max(scale, @abs(value));
    }
    const matrix = try Tensor.initChecked(source.shape);
    if (scale == 0) return .{ .matrix = matrix, .pivots = try Tensor.initChecked(&.{0}) };
    for (matrix.data, source.data) |*value, input| value.* = input / scale;
    const allocator = getAllocator();
    const pivots = try allocator.alloc(usize, @min(rows, cols));
    defer allocator.free(pivots);
    const tolerance = std.math.floatEps(f64) * @as(f64, @floatFromInt(@max(rows, cols)));
    var rank: usize = 0;
    for (0..cols) |col| {
        if (rank == rows) break;
        var best = rank;
        for (rank + 1..rows) |row| {
            if (@abs(matrix.data[row * cols + col]) > @abs(matrix.data[best * cols + col])) best = row;
        }
        const divisor = matrix.data[best * cols + col];
        if (@abs(divisor) <= tolerance) {
            for (rank..rows) |row| matrix.data[row * cols + col] = 0;
            continue;
        }

        const pivot_row = matrix.data[rank * cols ..][0..cols];
        if (rank != best) {
            for (pivot_row, matrix.data[best * cols ..][0..cols]) |*left, *right| {
                std.mem.swap(f64, left, right);
            }
        }
        for (pivot_row[col + 1 ..]) |*value| {
            value.* /= divisor;
            if (!std.math.isFinite(value.*)) return error.NumericalFailure;
        }
        pivot_row[col] = 1;
        for (0..rows) |row| {
            if (row == rank) continue;
            const target = matrix.data[row * cols ..][0..cols];
            const multiplier = target[col];
            target[col] = 0;
            for (target[col + 1 ..], pivot_row[col + 1 ..]) |*value, pivot_value| {
                value.* -= multiplier * pivot_value;
                if (!std.math.isFinite(value.*)) return error.NumericalFailure;
            }
        }
        pivots[rank] = col;
        rank += 1;
    }
    const indices = try Tensor.initChecked(&.{rank});
    for (indices.data, pivots[0..rank]) |*out, index| out.* = @floatFromInt(index);
    return .{ .matrix = matrix, .pivots = indices };
}

pub fn frobenius(source: *Tensor) !f64 {
    var result: f64 = 0;
    for (source.data) |value| {
        if (!std.math.isFinite(value)) return error.InvalidArgument;
        result = std.math.hypot(result, value);
    }
    if (!std.math.isFinite(result)) return error.NumericalFailure;
    return result;
}

pub fn trace(source: *Tensor) !f64 {
    if (source.rank != 2) return error.DimensionMismatch;
    const rows = source.shape[0];
    const cols = source.shape[1];
    var result: f64 = 0;
    for (0..@min(rows, cols)) |i| {
        const value = source.data[i * cols + i];
        if (!std.math.isFinite(value)) return error.InvalidArgument;
        result += value;
    }
    if (!std.math.isFinite(result)) return error.NumericalFailure;
    return result;
}
