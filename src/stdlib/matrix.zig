const Tensor = object_h.Tensor;
const std = @import("std");
const execution = @import("../execution.zig");
const stdlib_core = @import("../stdlib_core.zig");
const Value = @import("../value.zig").Value;
const object_h = @import("../object.zig");
const MatrixOps = @import("../objects/matrix.zig").MatrixOps;

const DefineFunction = stdlib_core.DefineFunction;
const ParamSpec = stdlib_core.ParamSpec;

// === Implementation Functions ===

const Dimensions = struct { rows: usize, cols: usize };

fn checkedDimensions(rows: i32, cols: i32) ?Dimensions {
    if (rows <= 0 or cols <= 0) {
        _ = stdlib_core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Matrix dimensions must be positive, got {d} by {d}.", .{ rows, cols });
        return null;
    }
    const dimensions: Dimensions = .{ .rows = @intCast(rows), .cols = @intCast(cols) };
    if (dimensions.rows > std.math.maxInt(usize) / @sizeOf(f64) / dimensions.cols) {
        _ = stdlib_core.diagnosticError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Matrix dimensions {d} by {d} exceed the addressable range.", .{ rows, cols });
        return null;
    }
    return dimensions;
}

fn createMatrix(argc: i32, args: [*]Value, comptime constructor: anytype) Value {
    const rows = args[0].as_int();
    const dims = checkedDimensions(rows, if (argc == 1) rows else args[1].as_int()) orelse return Value.init_nil();
    return Value.init_obj(@ptrCast(constructor(dims.rows, dims.cols)));
}

fn eye_impl(argc: i32, args: [*]Value) Value {
    const rows = args[0].as_int();
    const dims = checkedDimensions(rows, if (argc == 1) rows else args[1].as_int()) orelse return Value.init_nil();
    const result = MatrixOps.zeros(dims.rows, dims.cols);
    for (0..@min(dims.rows, dims.cols)) |i| result.set(i, i, 1.0);
    return Value.init_obj(@ptrCast(result));
}

fn ones_impl(argc: i32, args: [*]Value) Value {
    return createMatrix(argc, args, MatrixOps.ones);
}

fn zeros_impl(argc: i32, args: [*]Value) Value {
    return createMatrix(argc, args, MatrixOps.zeros);
}

fn rand_impl(argc: i32, args: [*]Value) Value {
    return createMatrix(argc, args, MatrixOps.rand);
}

fn randn_impl(argc: i32, args: [*]Value) Value {
    return createMatrix(argc, args, MatrixOps.randn);
}

fn requireFinite(matrix: *Tensor) bool {
    if (execution.active == null) return true;
    for (matrix.data) |value| {
        if (!std.math.isFinite(value)) {
            _ = stdlib_core.diagnosticError(error.NumericalFailure, "NUMERICAL_FAILURE", "This matrix operation requires finite entries.", .{});
            return false;
        }
    }
    return true;
}

fn transpose_impl(_: i32, args: [*]Value) Value {
    const matrix = args[0].as_matrix();
    const result = matrix.matrixTranspose();
    return Value.init_obj(@ptrCast(result));
}

fn det_impl(_: i32, args: [*]Value) Value {
    const matrix = args[0].as_matrix();
    if (!requireFinite(matrix)) return Value.init_nil();
    const det_val = matrix.det();
    if (det_val == null) {
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Matrix must be square for determinant calculation", .{});
    }
    if (execution.active != null and !std.math.isFinite(det_val.?))
        return stdlib_core.diagnosticError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "The determinant exceeds the supported numeric range.", .{});
    return Value.init_double(det_val.?);
}

fn inv_impl(_: i32, args: [*]Value) Value {
    const matrix = args[0].as_matrix();
    if (matrix.rows != matrix.cols)
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Inversion requires a square matrix.", .{});
    if (!requireFinite(matrix)) return Value.init_nil();
    const result = matrix.inv();
    if (result == null) {
        return stdlib_core.diagnosticError(error.SingularMatrix, "SINGULAR_MATRIX", "Matrix is singular and cannot be inverted.", .{});
    }
    return Value.init_obj(@ptrCast(result.?));
}

fn trace_impl(_: i32, args: [*]Value) Value {
    const matrix = args[0].as_matrix();
    const trace_val = matrix.trace();
    return Value.init_double(trace_val);
}

fn size_impl(_: i32, args: [*]Value) Value {
    const matrix = args[0].as_matrix();
    const dims = matrix.matrixSize();
    // Return as a 1x2 matrix [rows, cols]
    const result = MatrixOps.init(1, 2);
    result.set(0, 0, @floatFromInt(dims[0]));
    result.set(0, 1, @floatFromInt(dims[1]));
    return Value.init_obj(@ptrCast(result));
}

fn norm_impl(_: i32, args: [*]Value) Value {
    const matrix = args[0].as_matrix();
    const norm_val = matrix.frobeniusNorm();
    return Value.init_double(norm_val);
}

const MatrixIndex = struct { row: usize, col: usize };

fn checkedIndex(matrix: *Tensor, row: i32, col: i32) ?MatrixIndex {
    if (row < 0 or col < 0 or row >= matrix.rows or col >= matrix.cols) {
        _ = stdlib_core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Matrix index ({d}, {d}) is outside a {d} by {d} matrix.", .{ row, col, matrix.rows, matrix.cols });
        return null;
    }
    return .{ .row = @intCast(row), .col = @intCast(col) };
}

fn matrix_get_impl(_: i32, args: [*]Value) Value {
    const matrix = args[0].as_matrix();
    const index = checkedIndex(matrix, args[1].as_int(), args[2].as_int()) orelse return Value.init_nil();
    return Value.init_double(matrix.get(index.row, index.col));
}

fn matrix_set_impl(_: i32, args: [*]Value) Value {
    const matrix = args[0].as_matrix();
    const index = checkedIndex(matrix, args[1].as_int(), args[2].as_int()) orelse return Value.init_nil();
    matrix.set(index.row, index.col, args[3].as_num_double());
    return args[0];
}

fn flatten_impl(_: i32, args: [*]Value) Value {
    const matrix = args[0].as_matrix();
    const flat_vector = matrix.toFlat();
    return Value.init_obj(@ptrCast(flat_vector));
}

fn horzcat_impl(_: i32, args: [*]Value) Value {
    const matrix1 = args[0].as_matrix();
    const matrix2 = args[1].as_matrix();
    const result = matrix1.horzcat(matrix2);

    if (result == null) {
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Matrices must have the same number of rows for horizontal concatenation", .{});
    }

    return Value.init_obj(@ptrCast(result.?));
}

fn vertcat_impl(_: i32, args: [*]Value) Value {
    const matrix1 = args[0].as_matrix();
    const matrix2 = args[1].as_matrix();
    const result = matrix1.vertcat(matrix2);

    if (result == null) {
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Matrices must have the same number of columns for vertical concatenation", .{});
    }

    return Value.init_obj(@ptrCast(result.?));
}

fn matrix_create_impl(_: i32, args: [*]Value) Value {
    const vector = args[0].as_fvec();
    const dims = checkedDimensions(args[1].as_int(), args[2].as_int()) orelse return Value.init_nil();
    const rows = dims.rows;
    const cols = dims.cols;

    if (vector.count != rows * cols) {
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Vector size does not match matrix dimensions", .{});
    }

    const matrix = MatrixOps.init(rows, cols);

    // Copy data from vector to matrix (column-major order)
    for (0..rows) |i| {
        for (0..cols) |j| {
            const vector_index = j * rows + i; // Column-major indexing
            matrix.set(i, j, vector.data[vector_index]);
        }
    }

    return Value.init_obj(@ptrCast(matrix));
}

fn reshape_impl(_: i32, args: [*]Value) Value {
    const matrix = args[0].as_matrix();
    const dims = checkedDimensions(args[1].as_int(), args[2].as_int()) orelse return Value.init_nil();
    const new_rows = dims.rows;
    const new_cols = dims.cols;

    if (matrix.rows * matrix.cols != new_rows * new_cols) {
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Number of elements must remain the same when reshaping", .{});
    }

    const result = MatrixOps.init(new_rows, new_cols);

    // Copy data maintaining column-major order
    for (0..matrix.rows * matrix.cols) |i| {
        const old_pos = matrix.indexToRowCol(i);
        const new_i = i % new_rows;
        const new_j = i / new_rows;
        result.set(new_i, new_j, matrix.get(old_pos.row, old_pos.col));
    }

    return Value.init_obj(@ptrCast(result));
}

fn rref_impl(_: i32, args: [*]Value) Value {
    const matrix = args[0].as_matrix();
    const result = matrix.rref();
    return Value.init_obj(@ptrCast(result));
}

fn rank_impl(_: i32, args: [*]Value) Value {
    const matrix = args[0].as_matrix();
    const rank_val = matrix.matrixRank();
    return Value.init_int(@intCast(rank_val));
}

fn lu_impl(_: i32, args: [*]Value) Value {
    const matrix = args[0].as_matrix();
    if (matrix.rows != matrix.cols)
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "LU decomposition requires a square matrix.", .{});
    if (!requireFinite(matrix)) return Value.init_nil();
    const res = matrix.luDecomposition();
    if (res == null) {
        return stdlib_core.diagnosticError(error.SingularMatrix, "SINGULAR_MATRIX", "The coefficient matrix is singular.", .{});
    }

    const htable = object_h.HashTable.init();

    const l_str = object_h.copyString("L", 1);
    const u_str = object_h.copyString("U", 1);
    const p_str = object_h.copyString("P", 1);

    _ = htable.put(l_str, Value.init_obj(@ptrCast(res.?.l)));
    _ = htable.put(u_str, Value.init_obj(@ptrCast(res.?.u)));
    _ = htable.put(p_str, Value.init_obj(@ptrCast(res.?.p)));

    return Value.init_obj(@ptrCast(htable));
}

fn solve_impl(_: i32, args: [*]Value) Value {
    const a = args[0].as_matrix();
    const b = args[1].as_matrix();

    if (a.rows != a.cols or a.rows != b.rows)
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "solve() requires a square coefficient matrix and matching right-hand rows.", .{});
    const x = a.matrixSolveChecked(b) catch |err| switch (err) {
        error.SingularMatrix => return stdlib_core.diagnosticError(error.SingularMatrix, "SINGULAR_MATRIX", "The coefficient matrix is singular.", .{}),
        error.OutOfMemory => return stdlib_core.diagnosticError(error.OutOfMemory, "OUT_OF_MEMORY", "Could not allocate the linear solve workspace.", .{}),
        error.NumericalFailure => return stdlib_core.diagnosticError(error.NumericalFailure, "NUMERICAL_FAILURE", "A linear solve produced a non-finite intermediate or result.", .{}),
        error.InvalidArgument => return stdlib_core.diagnosticError(error.NumericalFailure, "NUMERICAL_FAILURE", "This matrix operation requires finite entries.", .{}),
        error.DimensionMismatch => unreachable,
    };
    return Value.init_obj(@ptrCast(x));
}

fn qr_impl(_: i32, args: [*]Value) Value {
    const a = args[0].as_matrix();

    if (execution.active != null and a.rows < a.cols)
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "QR decomposition needs at least as many rows as columns.", .{});
    if (!requireFinite(a)) return Value.init_nil();
    const qr_result = a.qrDecomposition();
    if (qr_result == null) {
        return stdlib_core.diagnosticError(error.RankDeficient, "RANK_DEFICIENT", "Matrix must have full column rank for QR decomposition", .{});
    }

    const qr_decomp = qr_result.?;

    const htable = object_h.HashTable.init();

    const q_str = object_h.copyString("Q", 1);
    const r_str = object_h.copyString("R", 1);

    _ = htable.put(q_str, Value.init_obj(@ptrCast(qr_decomp.Q)));
    _ = htable.put(r_str, Value.init_obj(@ptrCast(qr_decomp.R)));

    return Value.init_obj(@ptrCast(htable));
}

fn eig_impl(_: i32, args: [*]Value) Value {
    const a = args[0].as_matrix();

    if (a.rows != a.cols)
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Eigendecomposition requires a square matrix.", .{});
    if (!requireFinite(a)) return Value.init_nil();
    if (execution.active != null and !a.isSymmetric())
        return stdlib_core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "eig() requires a symmetric matrix.", .{});
    const eig_result = a.eigenDecomposition();
    if (eig_result == null) {
        return stdlib_core.diagnosticError(error.NumericalFailure, "NUMERICAL_FAILURE", "Eigendecomposition failed.", .{});
    }

    const eig_decomp = eig_result.?;

    const htable = object_h.HashTable.init();

    const vals_str = object_h.copyString("eigenvalues", 11);
    const vecs_str = object_h.copyString("eigenvectors", 12);

    _ = htable.put(vals_str, Value.init_obj(@ptrCast(eig_decomp.eigenvalues)));
    _ = htable.put(vecs_str, Value.init_obj(@ptrCast(eig_decomp.eigenvectors)));

    return Value.init_obj(@ptrCast(htable));
}

fn svd_impl(_: i32, args: [*]Value) Value {
    const a = args[0].as_matrix();

    if (!requireFinite(a)) return Value.init_nil();
    const svd_result = a.svdDecomposition();
    if (svd_result == null) {
        return stdlib_core.diagnosticError(error.NumericalFailure, "NUMERICAL_FAILURE", "SVD decomposition failed", .{});
    }

    const svd_decomp = svd_result.?;

    const htable = object_h.HashTable.init();

    const u_str = object_h.copyString("U", 1);
    const s_str = object_h.copyString("S", 1);
    const v_str = object_h.copyString("V", 1);

    _ = htable.put(u_str, Value.init_obj(@ptrCast(svd_decomp.U)));
    _ = htable.put(s_str, Value.init_obj(@ptrCast(svd_decomp.singularValues)));
    _ = htable.put(v_str, Value.init_obj(@ptrCast(svd_decomp.V)));

    return Value.init_obj(@ptrCast(htable));
}

fn condNumber_impl(_: i32, args: [*]Value) Value {
    const a = args[0].as_matrix();
    if (execution.active != null and a.rows != a.cols)
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "condNumber() requires a square matrix.", .{});
    if (!requireFinite(a)) return Value.init_nil();
    const kappa = a.conditionNumber();
    return Value.init_double(kappa);
}

fn cholesky_impl(_: i32, args: [*]Value) Value {
    const a = args[0].as_matrix();

    if (a.rows != a.cols)
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Cholesky decomposition requires a square matrix.", .{});
    if (!requireFinite(a)) return Value.init_nil();
    const chol_result = a.choleskyDecomposition();
    if (chol_result == null) {
        return stdlib_core.diagnosticError(error.MatrixNotPositiveDefinite, "MATRIX_NOT_POSITIVE_DEFINITE", "Cholesky decomposition requires a symmetric positive-definite matrix.", .{});
    }

    const chol_decomp = chol_result.?;

    const htable = object_h.HashTable.init();

    const l_str = object_h.copyString("L", 1);
    _ = htable.put(l_str, Value.init_obj(@ptrCast(chol_decomp.L)));

    return Value.init_obj(@ptrCast(htable));
}

// === Parameter Specifications ===

const SizeParam = &[_]ParamSpec{.{ .name = "size", .type = .int }};
const TwoSizeParams = &[_]ParamSpec{
    .{ .name = "rows", .type = .int },
    .{ .name = "cols", .type = .int },
};
const MatrixParam = &[_]ParamSpec{.{ .name = "matrix", .type = .matrix }};
const TwoMatrixParams = &[_]ParamSpec{
    .{ .name = "matrix1", .type = .matrix },
    .{ .name = "matrix2", .type = .matrix },
};
const MatrixIndexParams = &[_]ParamSpec{
    .{ .name = "matrix", .type = .matrix },
    .{ .name = "row", .type = .int },
    .{ .name = "col", .type = .int },
};
const MatrixSetParams = &[_]ParamSpec{
    .{ .name = "matrix", .type = .matrix },
    .{ .name = "row", .type = .int },
    .{ .name = "col", .type = .int },
    .{ .name = "value", .type = .number },
};
const MatrixCreateParams = &[_]ParamSpec{
    .{ .name = "data", .type = .float_vector },
    .{ .name = "rows", .type = .int },
    .{ .name = "cols", .type = .int },
};
const MatrixReshapeParams = &[_]ParamSpec{
    .{ .name = "matrix", .type = .matrix },
    .{ .name = "rows", .type = .int },
    .{ .name = "cols", .type = .int },
};

// Flexible parameter specs for functions that accept 1 or 2 arguments
const SizeOrTwoSizeParams = &[_]ParamSpec{
    .{ .name = "size_or_rows", .type = .int },
    .{ .name = "cols", .type = .int, .optional = true },
};

// === Public Function Definitions ===

pub const eye = DefineFunction(
    "eye",
    "matrix",
    "Create an identity matrix of the specified size",
    SizeOrTwoSizeParams,
    .object,
    &[_][]const u8{ "eye(3) -> 3x3 identity matrix", "eye(2, 3) -> 2x3 identity matrix" },
    eye_impl,
);

pub const ones = DefineFunction(
    "ones",
    "matrix",
    "Create a matrix filled with ones",
    SizeOrTwoSizeParams,
    .object,
    &[_][]const u8{ "ones(2) -> 2x2 matrix of ones", "ones(3, 2) -> 3x2 matrix of ones" },
    ones_impl,
);

pub const zeros = DefineFunction(
    "zeros",
    "matrix",
    "Create a matrix filled with zeros",
    SizeOrTwoSizeParams,
    .object,
    &[_][]const u8{ "zeros(2) -> 2x2 matrix of zeros", "zeros(3, 2) -> 3x2 matrix of zeros" },
    zeros_impl,
);

pub const rand = DefineFunction(
    "rand",
    "matrix",
    "Create a matrix filled with random values between 0 and 1",
    SizeOrTwoSizeParams,
    .object,
    &[_][]const u8{ "rand(2) -> 2x2 matrix of random values", "rand(3, 2) -> 3x2 matrix of random values" },
    rand_impl,
);

pub const randn = DefineFunction(
    "randn",
    "matrix",
    "Create a matrix filled with normally distributed random values",
    SizeOrTwoSizeParams,
    .object,
    &[_][]const u8{ "randn(2) -> 2x2 matrix of normal random values", "randn(3, 2) -> 3x2 matrix of normal random values" },
    randn_impl,
);

pub const transpose = DefineFunction(
    "transpose",
    "matrix",
    "Calculate the transpose of a matrix",
    MatrixParam,
    .object,
    &[_][]const u8{ "transpose([[1, 2], [3, 4]]) -> [[1, 3], [2, 4]]", "transpose(A) -> A'" },
    transpose_impl,
);

pub const det = DefineFunction(
    "det",
    "matrix",
    "Calculate the determinant of a square matrix",
    MatrixParam,
    .double,
    &[_][]const u8{ "det([[1, 2], [3, 4]]) -> -2.0", "det(eye(3)) -> 1.0" },
    det_impl,
);

pub const inv = DefineFunction(
    "inv",
    "matrix",
    "Calculate the inverse of a square matrix",
    MatrixParam,
    .object,
    &[_][]const u8{ "inv([[1, 2], [3, 4]]) -> inverse matrix", "inv(eye(3)) -> eye(3)" },
    inv_impl,
);

pub const trace = DefineFunction(
    "trace",
    "matrix",
    "Calculate the trace (sum of diagonal elements) of a matrix",
    MatrixParam,
    .double,
    &[_][]const u8{ "trace([[1, 2], [3, 4]]) -> 5.0", "trace(eye(3)) -> 3.0" },
    trace_impl,
);

pub const size = DefineFunction(
    "size",
    "matrix",
    "Get the dimensions of a matrix",
    MatrixParam,
    .object,
    &[_][]const u8{ "size([[1, 2, 3], [4, 5, 6]]) -> [2, 3]", "size(eye(4)) -> [4, 4]" },
    size_impl,
);

pub const norm = DefineFunction(
    "norm",
    "matrix",
    "Calculate the Frobenius norm of a matrix",
    MatrixParam,
    .double,
    &[_][]const u8{ "norm([[3, 4]]) -> 5.0", "norm(eye(2)) -> sqrt(2)" },
    norm_impl,
);

pub const matrix_get = DefineFunction(
    "matrix_get",
    "matrix",
    "Get the value at a specific position in a matrix",
    MatrixIndexParams,
    .double,
    &[_][]const u8{ "matrix_get(A, 0, 1) -> value at row 0, column 1", "matrix_get(eye(3), 1, 1) -> 1.0" },
    matrix_get_impl,
);

pub const matrix_set = DefineFunction(
    "matrix_set",
    "matrix",
    "Set the value at a specific position in a matrix",
    MatrixSetParams,
    .object,
    &[_][]const u8{ "matrix_set(A, 0, 1, 5.0) -> modified matrix", "matrix_set(zeros(2), 1, 0, 3.14) -> matrix with value set" },
    matrix_set_impl,
);

pub const flatten = DefineFunction(
    "flatten",
    "matrix",
    "Flatten a matrix into a vector",
    MatrixParam,
    .object,
    &[_][]const u8{ "flatten([[1, 2], [3, 4]]) -> [1, 3, 2, 4] (column-major)", "flatten(eye(2)) -> [1, 0, 0, 1]" },
    flatten_impl,
);

pub const horzcat = DefineFunction(
    "horzcat",
    "matrix",
    "Horizontally concatenate two matrices",
    TwoMatrixParams,
    .object,
    &[_][]const u8{ "horzcat([1; 2], [3; 4]) -> [1, 3; 2, 4]", "horzcat(A, B) -> [A B]" },
    horzcat_impl,
);

pub const vertcat = DefineFunction(
    "vertcat",
    "matrix",
    "Vertically concatenate two matrices",
    TwoMatrixParams,
    .object,
    &[_][]const u8{ "vertcat([1, 2], [3, 4]) -> [1, 2; 3, 4]", "vertcat(A, B) -> [A; B]" },
    vertcat_impl,
);

pub const matrix_create = DefineFunction(
    "matrix_create",
    "matrix",
    "Create a matrix from vector data with specified dimensions",
    MatrixCreateParams,
    .object,
    &[_][]const u8{ "matrix_create([1, 2, 3, 4], 2, 2) -> 2x2 matrix", "matrix_create(data_vec, m, n) -> m×n matrix" },
    matrix_create_impl,
);

pub const reshape = DefineFunction(
    "reshape",
    "matrix",
    "Reshape a matrix to new dimensions",
    MatrixReshapeParams,
    .object,
    &[_][]const u8{ "reshape(A, 2, 3) -> reshape A to 2x3", "reshape([1, 2, 3, 4], 2, 2) -> 2x2 matrix" },
    reshape_impl,
);

pub const rref = DefineFunction(
    "rref",
    "matrix",
    "Calculate the reduced row echelon form of a matrix",
    MatrixParam,
    .object,
    &[_][]const u8{ "rref([[1, 2], [2, 4]]) -> row echelon form", "rref(A) -> reduced form of A" },
    rref_impl,
);

pub const rank = DefineFunction(
    "rank",
    "matrix",
    "Calculate the rank of a matrix",
    MatrixParam,
    .int,
    &[_][]const u8{ "rank([[1, 2], [2, 4]]) -> 1", "rank(eye(3)) -> 3" },
    rank_impl,
);

pub const lu = DefineFunction(
    "lu",
    "matrix",
    "Calculate the LU decomposition of a square matrix",
    MatrixParam,
    .object,
    &[_][]const u8{"lu(A) -> #{ \"L\": L, \"U\": U, \"P\": P }"},
    lu_impl,
);

pub const solve = DefineFunction(
    "solve",
    "matrix",
    "Solve a linear system Ax = b using LU decomposition",
    TwoMatrixParams,
    .object,
    &[_][]const u8{"solve(A, b) -> solution vector/matrix x"},
    solve_impl,
);

pub const qr = DefineFunction(
    "qr",
    "matrix",
    "Calculate the QR decomposition using Gram-Schmidt orthogonalization",
    MatrixParam,
    .object,
    &[_][]const u8{ "qr(A) -> #{\"Q\": Q_matrix, \"R\": R_matrix}", "q, r = qr(A); // Access as hash table" },
    qr_impl,
);

pub const eig = DefineFunction(
    "eig",
    "matrix",
    "Calculate eigenvalues and eigenvectors using QR algorithm (for symmetric matrices)",
    MatrixParam,
    .object,
    &[_][]const u8{ "eig(A) -> #{\"eigenvalues\": vals_vector, \"eigenvectors\": vecs_matrix}", "result = eig(A); vals = result[\"eigenvalues\"];" },
    eig_impl,
);

pub const svd = DefineFunction(
    "svd",
    "matrix",
    "Calculate Singular Value Decomposition (U, S, V^T) via power iteration",
    MatrixParam,
    .object,
    &[_][]const u8{ "svd(A) -> #{\"U\": U_matrix, \"S\": singular_values, \"V\": V_matrix}", "result = svd(A); u = result[\"U\"]; s = result[\"S\"]; v = result[\"V\"];" },
    svd_impl,
);

pub const condNumber = DefineFunction(
    "condNumber",
    "matrix",
    "Calculate the condition number κ(A) = σ_max / σ_min for numerical stability assessment",
    MatrixParam,
    .double,
    &[_][]const u8{ "condNumber(A) -> condition number (double)", "if (condNumber(A) > 1e10) print(\"ill-conditioned matrix\")" },
    condNumber_impl,
);

pub const cholesky = DefineFunction(
    "cholesky",
    "matrix",
    "Calculate Cholesky decomposition A = L*L^T for symmetric positive definite matrices",
    MatrixParam,
    .object,
    &[_][]const u8{ "cholesky(A) -> #{\"L\": lower_triangular_matrix}", "result = cholesky(A); if (result != null) L = result[\"L\"];" },
    cholesky_impl,
);

pub fn register() !void {
    try @import("../stdlib_core.zig").getGlobalRegistry().registerExports("matrix", .{
        eye,
        ones,
        zeros,
        rand,
        randn,
        transpose,
        det,
        inv,
        trace,
        size,
        norm,
        matrix_get,
        matrix_set,
        flatten,
        horzcat,
        vertcat,
        matrix_create,
        reshape,
        rref,
        rank,
        lu,
        solve,
        qr,
        eig,
        svd,
        cholesky,
        condNumber,
    });
}
