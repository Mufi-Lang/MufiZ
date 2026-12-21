const std = @import("std");

pub const Layout = enum {
    row_major,
    column_major,

    fn index(comptime layout: Layout, row: usize, col: usize, rows: usize, cols: usize) usize {
        return switch (layout) {
            .row_major => row * cols + col,
            .column_major => col * rows + row,
        };
    }
};

/// Solve A X = B by eliminating A with partial pivoting. Both buffers are
/// caller-owned scratch space. On success, B holds X.
pub fn solve(
    comptime layout: Layout,
    coefficients: []f64,
    rhs: []f64,
    rows: usize,
    columns: usize,
    pivot_tolerance: f64,
) error{ InvalidArgument, SingularMatrix, NumericalFailure }!void {
    for (rhs) |value| {
        if (!std.math.isFinite(value)) return error.InvalidArgument;
    }

    _ = try eliminate(layout, coefficients, rhs, rows, columns, pivot_tolerance, null);

    var row = rows;
    while (row > 0) {
        row -= 1;
        const diagonal = coefficients[layout.index(row, row, rows, rows)];
        for (0..columns) |col| {
            const offset = layout.index(row, col, rows, columns);
            var total = rhs[offset];
            for (row + 1..rows) |j| {
                total -= coefficients[layout.index(row, j, rows, rows)] * rhs[layout.index(j, col, rows, columns)];
            }
            rhs[offset] = total / diagonal;
            if (!std.math.isFinite(rhs[offset])) return error.NumericalFailure;
        }
    }
}

/// Compute packed LU and the row permutation. The strict lower triangle
/// stores the multipliers, and the diagonal and upper triangle store U.
pub fn factorLU(
    comptime layout: Layout,
    coefficients: []f64,
    permutation: []usize,
    pivot_tolerance: f64,
) error{ InvalidArgument, SingularMatrix, NumericalFailure }!usize {
    for (permutation, 0..) |*row, index| row.* = index;
    return eliminate(layout, coefficients, &.{}, permutation.len, 0, pivot_tolerance, permutation);
}

fn eliminate(
    comptime layout: Layout,
    coefficients: []f64,
    rhs: []f64,
    rows: usize,
    columns: usize,
    pivot_tolerance: f64,
    permutation: ?[]usize,
) error{ InvalidArgument, SingularMatrix, NumericalFailure }!usize {
    for (coefficients) |value| {
        if (!std.math.isFinite(value)) return error.InvalidArgument;
    }
    var swaps: usize = 0;
    for (0..rows) |col| {
        var pivot = col;
        for (col + 1..rows) |row| {
            if (@abs(coefficients[layout.index(row, col, rows, rows)]) >
                @abs(coefficients[layout.index(pivot, col, rows, rows)])) pivot = row;
        }
        const diagonal = coefficients[layout.index(pivot, col, rows, rows)];
        if (diagonal == 0 or @abs(diagonal) < pivot_tolerance) return error.SingularMatrix;

        if (pivot != col) {
            const start: usize = if (permutation == null) col else 0;
            for (start..rows) |j| std.mem.swap(f64, &coefficients[layout.index(col, j, rows, rows)], &coefficients[layout.index(pivot, j, rows, rows)]);
            for (0..columns) |j| std.mem.swap(f64, &rhs[layout.index(col, j, rows, columns)], &rhs[layout.index(pivot, j, rows, columns)]);
            if (permutation) |order| std.mem.swap(usize, &order[col], &order[pivot]);
            swaps += 1;
        }

        for (col + 1..rows) |row| {
            const factor = coefficients[layout.index(row, col, rows, rows)] / diagonal;
            if (permutation != null) coefficients[layout.index(row, col, rows, rows)] = factor;
            if (factor == 0) continue;
            for (col + 1..rows) |j| {
                const offset = layout.index(row, j, rows, rows);
                coefficients[offset] -= factor * coefficients[layout.index(col, j, rows, rows)];
                if (!std.math.isFinite(coefficients[offset])) return error.NumericalFailure;
            }
            for (0..columns) |j| {
                const offset = layout.index(row, j, rows, columns);
                rhs[offset] -= factor * rhs[layout.index(col, j, rows, columns)];
                if (!std.math.isFinite(rhs[offset])) return error.NumericalFailure;
            }
        }
    }

    return swaps;
}

pub const CholeskyTolerance = struct {
    absolute_symmetry: f64 = 0,
    relative_symmetry: f64 = 0,
    minimum_diagonal: f64 = 0,
};

/// Factor a symmetric positive-definite matrix into a zero-initialized buffer.
pub fn cholesky(
    comptime layout: Layout,
    source: []const f64,
    lower: []f64,
    n: usize,
    tolerance: CholeskyTolerance,
) error{ InvalidArgument, MatrixNotPositiveDefinite, NumericalFailure }!void {
    for (source) |value| {
        if (!std.math.isFinite(value)) return error.InvalidArgument;
    }
    for (0..n) |row| {
        for (0..row) |col| {
            const a = source[layout.index(row, col, n, n)];
            const b = source[layout.index(col, row, n, n)];
            const allowed = @max(tolerance.absolute_symmetry, tolerance.relative_symmetry * @max(@abs(a), @abs(b)));
            if (@abs(a - b) > allowed) return error.MatrixNotPositiveDefinite;
        }
    }
    for (0..n) |row| {
        for (0..row + 1) |col| {
            const index = layout.index(row, col, n, n);
            var dot: f64 = 0;
            for (0..col) |k| {
                dot += lower[layout.index(row, k, n, n)] * lower[layout.index(col, k, n, n)];
            }
            const remainder = source[index] - dot;
            if (!std.math.isFinite(remainder)) return error.NumericalFailure;
            if (row == col) {
                if (remainder <= 0) return error.MatrixNotPositiveDefinite;
                lower[index] = @sqrt(remainder);
            } else {
                const diagonal = lower[layout.index(col, col, n, n)];
                if (diagonal < tolerance.minimum_diagonal) return error.MatrixNotPositiveDefinite;
                lower[index] = remainder / diagonal;
                if (!std.math.isFinite(lower[index])) return error.NumericalFailure;
            }
        }
    }
}
