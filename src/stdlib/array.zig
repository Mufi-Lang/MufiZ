const std = @import("std");
const core = @import("../stdlib_core.zig");
const vm = @import("../vm.zig");
const array_json = @import("array_json.zig");
const array_qr = @import("../objects/array_qr.zig");
const array_svd = @import("../objects/array_svd.zig");
const array_eigh = @import("../objects/array_eigh.zig");
const matrix_ops = @import("../objects/array_matrix_ops.zig");
const objects = @import("../object.zig");
const Value = @import("../value.zig").Value;
const allocator = @import("../mem_utils.zig").getAllocator;
const Tensor = objects.Tensor;
const ParamSpec = core.ParamSpec;

const dimensions = ParamSpec{ .name = "shape", .type = .numeric_sequence };
const array = ParamSpec{ .name = "array", .type = .array };
const numeric_array = ParamSpec{ .name = "array", .type = .tensor };
const indices = ParamSpec{ .name = "indices", .type = .numeric_sequence };

fn failure(err: anyerror) Value {
    return switch (err) {
        error.OutOfMemory => core.diagnosticError(error.OutOfMemory, "OUT_OF_MEMORY", "Could not allocate an array or its shape.", .{}),
        error.NumberOutOfRange => core.diagnosticError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Array dimensions exceed the addressable range.", .{}),
        error.DimensionMismatch => core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Reshape must preserve the number of array elements.", .{}),
        error.InvalidArgument => core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Array shape requires at least one dimension and every dimension must be a nonnegative integer.", .{}),
        else => unreachable,
    };
}

fn readShape(values: []const f64) ![]usize {
    if (values.len == 0) return error.InvalidArgument;
    const shape = try allocator().alloc(usize, values.len);
    errdefer allocator().free(shape);
    for (shape, values) |*dimension, value| {
        if (!std.math.isFinite(value) or value < 0 or @trunc(value) != value) return error.InvalidArgument;
        if (value > @as(f64, @floatFromInt(std.math.maxInt(i32)))) return error.NumberOutOfRange;
        dimension.* = @intFromFloat(value);
    }
    return shape;
}

fn elementIndex(value: *Tensor, coordinates: []const f64) ?usize {
    if (coordinates.len != value.rank) {
        _ = core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "A rank-{d} array requires {d} indices, got {d}.", .{ value.rank, value.rank, coordinates.len });
        return null;
    }
    var offset: usize = 0;
    for (coordinates, 0..) |index, axis| {
        offset += value.coordinateOffset(axis, index) catch |err| {
            switch (err) {
                error.InvalidArgument => _ = core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Array index for axis {d} must be an integer.", .{axis}),
                error.IndexOutOfBounds => _ = core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Array index {d} is out of bounds for axis {d} of length {d}.", .{ index, axis, value.shape[axis] }),
            }
            return null;
        };
    }
    return offset;
}

fn rowViewImpl(_: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const coordinate = args[1].as_int();
    vm.push(args[0]);
    defer _ = vm.pop();
    const view = source.rowViewChecked(@floatFromInt(coordinate)) catch |err| return switch (err) {
        error.DimensionMismatch => core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "A row view requires a rank-2 array.", .{}),
        error.IndexOutOfBounds => core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Row {d} is out of bounds for an array with {d} rows.", .{ coordinate, source.shape[0] }),
        else => failure(err),
    };
    return Value.init_obj(@ptrCast(view));
}

const row_view = core.DefineFunction("row_view", "array", "Return a writable rank-1 view of a row in a rank-2 array.", &.{ array, .{ .name = "row", .type = .int } }, .array, &.{"array.row_view(a, -1)"}, rowViewImpl);

fn growableImpl(argc: i32, args: [*]Value) Value {
    const capacity = if (argc == 0) 0 else args[0].as_int();
    if (capacity < 0) return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Array capacity must be nonnegative.", .{});
    const result = Tensor.growableChecked(@intCast(capacity)) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

const growable = core.DefineFunction("growable", "array", "Create an empty rank-1 numeric array with optional reserved capacity.", &.{.{ .name = "capacity", .type = .int, .optional = true }}, .tensor, &.{"array.growable(8)"}, growableImpl);

fn zerosImpl(_: i32, args: [*]Value) Value {
    const shape = readShape(args[0].numericSequence().?) catch |err| return failure(err);
    defer allocator().free(shape);
    const result = Tensor.initChecked(shape) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

fn fromVectorImpl(_: i32, args: [*]Value) Value {
    const values = args[0].numericSequence().?;
    const result = Tensor.initChecked(&.{values.len}) catch |err| return failure(err);
    @memcpy(result.data, values);
    return Value.init_obj(@ptrCast(result));
}

fn fromMatrixImpl(_: i32, args: [*]Value) Value {
    if (args[0].is_obj_type(.OBJ_TENSOR)) {
        const source = args[0].as_tensor();
        if (source.rank != 2 or source.dtype != .float)
            return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "from_matrix() requires a rank-2 numeric array or matrix.", .{});
        const result = source.reshapeChecked(source.shape) catch |err| return failure(err);
        return Value.init_obj(@ptrCast(result));
    }
    if (!args[0].is_matrix())
        return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "from_matrix() requires a rank-2 numeric array or matrix.", .{});
    const matrix = args[0].as_matrix();
    const result = Tensor.initChecked(&.{ matrix.rows, matrix.cols }) catch |err| return failure(err);
    for (0..matrix.rows) |row| {
        for (0..matrix.cols) |col| result.data[row * matrix.cols + col] = matrix.get(row, col);
    }
    return Value.init_obj(@ptrCast(result));
}

fn toVectorImpl(_: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    if (source.rank != 1)
        return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "to_vector() requires a rank-1 numeric array.", .{});
    const result = Tensor.growableChecked(source.size()) catch |err| return failure(err);
    for (source.data) |element| result.appendReserved(element);
    return Value.init_obj(@ptrCast(result));
}

fn shapeImpl(_: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const result = Tensor.initChecked(&.{source.rank}) catch |err| return failure(err);
    for (result.data, source.shape) |*element, length| element.* = @floatFromInt(length);
    return Value.init_obj(@ptrCast(result));
}

fn getImpl(_: i32, args: [*]Value) Value {
    const value = args[0].as_tensor();
    const index = elementIndex(value, args[1].numericSequence().?) orelse return Value.init_nil();
    return Value.arrayElement(value, index);
}

fn setImpl(_: i32, args: [*]Value) Value {
    const value = args[0].as_tensor();
    const index = elementIndex(value, args[1].numericSequence().?) orelse return Value.init_nil();
    args[2].setArrayElement(value, index) catch
        return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Array assignment needs a value matching the array's element type.", .{});
    return Value.init_nil();
}

fn reshapeImpl(_: i32, args: [*]Value) Value {
    const shape = readShape(args[1].numericSequence().?) catch |err| return failure(err);
    defer allocator().free(shape);
    const result = args[0].as_tensor().reshapeChecked(shape) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

fn normalizeAxis(axis: f64, rank: usize) ?usize {
    const length: f64 = @floatFromInt(rank);
    const resolved = if (axis < 0) axis + length else axis;
    if (!std.math.isFinite(resolved) or @trunc(resolved) != resolved or resolved < 0 or resolved >= length) return null;
    return @intFromFloat(resolved);
}

fn sliceImpl(_: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const axis_value = args[1].as_int();
    const axis = normalizeAxis(@floatFromInt(axis_value), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ axis_value, source.rank });
    if (!args[2].is_obj_type(.OBJ_RANGE))
        return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Array slice expects a range such as 0..2.", .{});
    const range = args[2].as_range();
    const span = Tensor.resolveSlice(source.shape[axis], range.start, range.end, range.inclusive) catch |err| switch (err) {
        error.IndexOutOfBounds => return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Slice bounds are out of bounds for axis {d} of length {d}.", .{ axis, source.shape[axis] }),
        else => return failure(err),
    };
    const result = source.sliceAxisChecked(axis, span.start, span.end) catch |err| switch (err) {
        error.IndexOutOfBounds => return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Invalid array slice bounds.", .{}),
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

fn transposeImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    var order: ?[]usize = null;
    defer if (order) |axes| allocator().free(axes);
    if (argc == 2) {
        const permutation = args[1].numericSequence().?;
        if (permutation.len != source.rank) return invalidPermutation(source.rank);
        const axes = allocator().alloc(usize, permutation.len) catch |err| return failure(err);
        order = axes;
        for (axes, permutation) |*axis, value| {
            axis.* = normalizeAxis(value, source.rank) orelse return invalidPermutation(source.rank);
        }
    }
    const result = source.transposeAxesChecked(order) catch |err| switch (err) {
        error.InvalidPermutation => return invalidPermutation(source.rank),
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

fn invalidPermutation(rank: usize) Value {
    return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Transpose order must list each of the {d} axes exactly once.", .{rank});
}

fn arithmetic(comptime operation: Tensor.Arithmetic) type {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            const left = args[0].numericArrayOperand();
            const right = args[1].numericArrayOperand();
            if (left == null or right == null or (left.? == .scalar and right.? == .scalar))
                return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Array arithmetic requires two arrays or an array and a real number.", .{});
            const result = Tensor.broadcastArithmeticChecked(operation, left.?, right.?) catch |err| switch (err) {
                error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Array operand shapes cannot be broadcast together.", .{}),
                error.DivisionByZero => return core.diagnosticError(error.DivisionByZero, "DIVISION_BY_ZERO", "Array division requires nonzero divisors.", .{}),
                else => return failure(err),
            };
            return Value.init_obj(@ptrCast(result));
        }
    };
}

fn clipImpl(_: i32, args: [*]Value) Value {
    const lower = args[1].numericArrayOperand();
    const upper = args[2].numericArrayOperand();
    if (lower == null or upper == null)
        return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Clip bounds must be numeric arrays or real scalars.", .{});

    const result = args[0].as_tensor().clipChecked(lower.?, upper.?) catch |err| switch (err) {
        error.InvalidBounds => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Clip lower bounds must be less than or equal to upper bounds.", .{}),
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "The array and clip bounds cannot broadcast together.", .{}),
        error.TypeMismatch => return numericReductionFailure(err),
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

const clip = core.DefineFunction("clip", "array", "Clamp values between broadcast-compatible lower and upper bounds.", &.{ numeric_array, .{ .name = "lower", .type = .any }, .{ .name = "upper", .type = .any } }, .tensor, &.{"array.clip(a, 0, 1)"}, clipImpl);

fn lerpImpl(_: i32, args: [*]Value) Value {
    const start = args[0].numericArrayOperand() orelse return lerpTypeError();
    const stop = args[1].numericArrayOperand() orelse return lerpTypeError();
    const weight = args[2].numericArrayOperand() orelse return lerpTypeError();
    const result = Tensor.lerpChecked(start, stop, weight) catch |err| switch (err) {
        error.TypeMismatch => return lerpTypeError(),
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Interpolation operands cannot broadcast together.", .{}),
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

fn lerpTypeError() Value {
    return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Interpolation requires real numbers or numeric arrays, including at least one array.", .{});
}

const lerp = core.DefineFunction("lerp", "array", "Linearly interpolate or extrapolate between start and stop using a broadcast weight.", &.{ .{ .name = "start", .type = .any }, .{ .name = "stop", .type = .any }, .{ .name = "weight", .type = .any } }, .tensor, &.{"array.lerp(a, b, 0.5)"}, lerpImpl);

fn unaryMath(comptime operation: Tensor.UnaryMath) type {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            const result = args[0].as_tensor().unaryMathChecked(operation) catch |err| return numericReductionFailure(err);
            return Value.init_obj(@ptrCast(result));
        }
    };
}

fn numericPredicate(comptime predicate: Tensor.NumericPredicate) type {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            const result = args[0].as_tensor().numericPredicateChecked(predicate) catch |err| return numericReductionFailure(err);
            return Value.init_obj(@ptrCast(result));
        }
    };
}

fn comparison(comptime operation: Tensor.Comparison) type {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            const left = args[0].numericArrayOperand();
            const right = args[1].numericArrayOperand();
            if (left == null or right == null or (left.? == .scalar and right.? == .scalar))
                return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Array comparison requires two numeric arrays or a numeric array and a real number.", .{});
            const result = Tensor.compareChecked(operation, left.?, right.?) catch |err| return maskFailure(err);
            return Value.init_obj(@ptrCast(result));
        }
    };
}

fn maskFailure(err: anyerror) Value {
    return switch (err) {
        error.DimensionMismatch => core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Array operand shapes cannot be broadcast together.", .{}),
        error.TypeMismatch => core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "This operation requires a Boolean array.", .{}),
        else => failure(err),
    };
}

fn selectImpl(_: i32, args: [*]Value) Value {
    const result = args[0].as_tensor().selectChecked(args[1].as_tensor()) catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "A selection mask must have the same shape as the source array.", .{}),
        else => return maskFailure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

fn valueChoice(value: Value) ?Tensor.Choice {
    if (value.is_bool()) return .{ .boolean = value.as_bool() };
    if (value.is_obj_type(.OBJ_TENSOR)) return .{ .array = value.as_tensor() };
    if (value.numericArrayOperand()) |operand| return .{ .number = operand.scalar };
    return null;
}

fn whereImpl(_: i32, args: [*]Value) Value {
    const condition = args[0].as_tensor();
    if (condition.dtype != .boolean) return maskFailure(error.TypeMismatch);

    const when_true = valueChoice(args[1]);
    const when_false = valueChoice(args[2]);
    const result = if (when_true != null and when_false != null)
        condition.whereChecked(when_true.?, when_false.?)
    else
        error.TypeMismatch;
    const selected = result catch |err| switch (err) {
        error.TypeMismatch => return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Both choices must be numeric or both must be Boolean.", .{}),
        else => return maskFailure(err),
    };
    return Value.init_obj(@ptrCast(selected));
}

fn logical(comptime conjunction: bool) type {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            const result = args[0].as_tensor().logicalChecked(args[1].as_tensor(), conjunction) catch |err| return maskFailure(err);
            return Value.init_obj(@ptrCast(result));
        }
    };
}

fn logicalNotImpl(_: i32, args: [*]Value) Value {
    const result = args[0].as_tensor().logicalNotChecked() catch |err| return maskFailure(err);
    return Value.init_obj(@ptrCast(result));
}

fn reduction(comptime operation: Tensor.ArithmeticReduction) type {
    return struct {
        fn call(argc: i32, args: [*]Value) Value {
            const source = args[0].as_tensor();
            if (argc == 1) return scalar(source);
            const requested = args[1].as_int();
            const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
                return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
            if (source.rank == 1) return scalar(source);

            const result = source.reduceAxisChecked(axis, operation) catch |err| switch (err) {
                error.EmptyCollection => return emptyMean(),
                else => return failure(err),
            };
            return Value.init_obj(@ptrCast(result));
        }

        fn scalar(source: *Tensor) Value {
            if (operation == .mean and source.size() == 0) return emptyMean();
            if (operation == .prod) {
                var product: f64 = 1;
                for (source.data) |value| product *= value;
                return Value.init_double(product);
            }
            return Value.init_double(if (operation == .mean) source.mean() else source.sum());
        }
    };
}

fn matmulImpl(argc: i32, args: [*]Value) Value {
    const left = args[0].as_tensor();
    const right = args[1].as_tensor();
    if (left.rank == 1 and right.rank == 1) return vectorOperation(.dot).call(argc, args);
    const result = left.batchedMatmulChecked(right) catch |err| switch (err) {
        error.TypeMismatch => return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Matrix multiplication requires numeric arrays.", .{}),
        error.DimensionMismatch => {
            const left_inner = left.shape[left.rank - 1];
            const right_inner = right.shape[right.rank -| 2];
            if (left_inner != right_inner)
                return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Matrix multiplication inner dimensions must match, got {d} and {d}.", .{ left_inner, right_inner });
            return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Matrix batch dimensions cannot be broadcast together.", .{});
        },
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

fn solveImpl(_: i32, args: [*]Value) Value {
    const result = args[0].as_tensor().solveChecked(args[1].as_tensor()) catch |err| switch (err) {
        error.TypeMismatch => return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "A linear solve requires numeric arrays.", .{}),
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "solve() requires a square rank-2 coefficient array and a rank-1 or rank-2 right-hand side with matching rows.", .{}),
        error.SingularMatrix => return core.diagnosticError(error.SingularMatrix, "SINGULAR_MATRIX", "The coefficient array is singular. Elimination found a zero pivot.", .{}),
        error.InvalidArgument => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "A linear solve requires finite coefficients and right-hand values.", .{}),
        error.NumericalFailure => return core.diagnosticError(error.NumericalFailure, "NUMERICAL_FAILURE", "A linear solve produced a non-finite intermediate or result.", .{}),
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

fn solveTriangularImpl(argc: i32, args: [*]Value) Value {
    const lower = argc >= 3 and args[2].as_bool();
    const unit_diagonal = argc >= 4 and args[3].as_bool();
    const result = args[0].as_tensor().solveTriangularChecked(args[1].as_tensor(), lower, unit_diagonal) catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Triangular solve needs a square coefficient matrix and a vector or matrix right-hand side with matching rows.", .{}),
        error.SingularMatrix => return core.diagnosticError(error.SingularMatrix, "SINGULAR_MATRIX", "Triangular solve encountered a zero diagonal.", .{}),
        else => return squareFailure(err, "solve_triangular"),
    };
    return Value.init_obj(@ptrCast(result));
}

fn choSolveImpl(_: i32, args: [*]Value) Value {
    const result = args[0].as_tensor().choSolveChecked(args[1].as_tensor()) catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Cholesky solve needs a square lower factor and a vector or matrix right-hand side with matching rows.", .{}),
        error.SingularMatrix => return core.diagnosticError(error.SingularMatrix, "SINGULAR_MATRIX", "The Cholesky factor has a zero diagonal.", .{}),
        else => return squareFailure(err, "cho_solve"),
    };
    return Value.init_obj(@ptrCast(result));
}

fn qrFailure(err: anyerror, operation: []const u8) Value {
    return switch (err) {
        error.TypeMismatch => core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "{s}() requires numeric arrays.", .{operation}),
        error.DimensionMismatch => core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "{s}() needs a rank-2 coefficient array with at least as many rows as columns. A right-hand side must have matching rows.", .{operation}),
        error.RankDeficient => core.diagnosticError(error.RankDeficient, "RANK_DEFICIENT", "{s}() requires full numerical column rank.", .{operation}),
        error.InvalidArgument => core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "{s}() requires finite input values.", .{operation}),
        error.NumericalFailure => core.diagnosticError(error.NumericalFailure, "NUMERICAL_FAILURE", "{s}() produced a non-finite intermediate or result.", .{operation}),
        else => failure(err),
    };
}

fn qrImpl(_: i32, args: [*]Value) Value {
    const factors = array_qr.decompose(args[0].as_tensor()) catch |err| return qrFailure(err, "qr");
    const result = objects.ObjPair.createChecked(Value.init_obj(@ptrCast(factors.q)), Value.init_obj(@ptrCast(factors.r))) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

fn qrSolveImpl(_: i32, args: [*]Value) Value {
    if (!args[0].is_obj_type(.OBJ_PAIR))
        return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "QR solve requires the factor pair returned by array.qr().", .{});
    const factors = args[0].as_pair();
    const q = factors.first();
    const r = factors.second();
    if (!q.is_obj_type(.OBJ_TENSOR) or !r.is_obj_type(.OBJ_TENSOR))
        return qrFailure(error.TypeMismatch, "qr_solve");

    const result = array_qr.solveFactors(q.as_tensor(), r.as_tensor(), args[1].as_tensor()) catch |err| return qrFailure(err, "qr_solve");
    return Value.init_obj(@ptrCast(result));
}

fn leastSquaresImpl(_: i32, args: [*]Value) Value {
    const result = array_qr.leastSquares(args[0].as_tensor(), args[1].as_tensor()) catch |err| return qrFailure(err, "least_squares");
    return Value.init_obj(@ptrCast(result));
}

fn choleskyImpl(_: i32, args: [*]Value) Value {
    const result = args[0].as_tensor().choleskyChecked() catch |err| switch (err) {
        error.TypeMismatch => return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Cholesky factorization requires a numeric array.", .{}),
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Cholesky factorization requires a square rank-2 array.", .{}),
        error.MatrixNotPositiveDefinite => return core.diagnosticError(error.MatrixNotPositiveDefinite, "MATRIX_NOT_POSITIVE_DEFINITE", "Cholesky factorization requires a symmetric positive-definite array.", .{}),
        error.InvalidArgument => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Cholesky factorization requires finite entries.", .{}),
        error.NumericalFailure => return core.diagnosticError(error.NumericalFailure, "NUMERICAL_FAILURE", "Cholesky factorization produced a non-finite intermediate or result.", .{}),
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

fn luImpl(_: i32, args: [*]Value) Value {
    const factors = args[0].as_tensor().luChecked() catch |err| switch (err) {
        error.TypeMismatch => return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "LU factorization requires a numeric array.", .{}),
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "LU factorization requires a square rank-2 array.", .{}),
        error.SingularMatrix => return core.diagnosticError(error.SingularMatrix, "SINGULAR_MATRIX", "The coefficient array is singular. Elimination found a zero pivot.", .{}),
        error.InvalidArgument => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "LU factorization requires finite entries.", .{}),
        error.NumericalFailure => return core.diagnosticError(error.NumericalFailure, "NUMERICAL_FAILURE", "LU factorization produced a non-finite intermediate.", .{}),
        else => return failure(err),
    };
    return namedFactors(&.{
        .{ .key = "L", .value = factors.lower },
        .{ .key = "U", .value = factors.upper },
        .{ .key = "P", .value = factors.permutation },
    });
}

fn luSolveImpl(_: i32, args: [*]Value) Value {
    if (!args[0].is_obj_type(.OBJ_HASH_TABLE))
        return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "LU solve requires the factor table returned by array.lu().", .{});
    const factors = args[0].as_hash_table();
    const lower = numericLUFactor(factors, "L") orelse return invalidLUFactors();
    const upper = numericLUFactor(factors, "U") orelse return invalidLUFactors();
    const permutation = numericLUFactor(factors, "P") orelse return invalidLUFactors();
    const result = Tensor.luSolveChecked(lower, upper, permutation, args[1].as_tensor()) catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "LU solve needs equally sized square factors and a vector or matrix right-hand side with matching rows.", .{}),
        error.InvalidPermutation => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "LU solve needs a permutation matrix with exactly one 1 in each row and column, and zeros elsewhere.", .{}),
        error.SingularMatrix => return core.diagnosticError(error.SingularMatrix, "SINGULAR_MATRIX", "The upper LU factor has a zero diagonal.", .{}),
        else => return squareFailure(err, "lu_solve"),
    };
    return Value.init_obj(@ptrCast(result));
}

fn numericLUFactor(factors: *objects.ObjHashTable, key: []const u8) ?*Tensor {
    const value = factors.get(objects.copyString(key.ptr, key.len)) orelse return null;
    if (!value.is_obj_type(.OBJ_TENSOR) or value.as_tensor().dtype != .float) return null;
    return value.as_tensor();
}

fn invalidLUFactors() Value {
    return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "The LU table must contain numeric arrays under L, U, and P.", .{});
}

fn svdImpl(_: i32, args: [*]Value) Value {
    const factors = array_svd.decompose(args[0].as_tensor()) catch |err| return svdFailure(err, "svd");
    return namedFactors(&.{
        .{ .key = "U", .value = factors.u },
        .{ .key = "S", .value = factors.s },
        .{ .key = "Vt", .value = factors.vt },
    });
}

fn pinvImpl(argc: i32, args: [*]Value) Value {
    const cutoff = if (argc == 2) args[1].as_num_double() else 0;
    const result = array_svd.pseudoInverse(args[0].as_tensor(), cutoff) catch |err| return svdFailure(err, "pinv");
    return Value.init_obj(@ptrCast(result));
}

fn svdFailure(err: anyerror, operation: []const u8) Value {
    return switch (err) {
        error.TypeMismatch => core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "{s}() requires a numeric array.", .{operation}),
        error.DimensionMismatch => core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "{s}() requires a rank-2 array.", .{operation}),
        error.InvalidArgument => core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "{s}() requires finite entries.", .{operation}),
        error.InvalidCutoff => core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "{s}() requires a finite relative cutoff between 0 and 1.", .{operation}),
        error.NoConvergence => core.diagnosticError(error.NumericalFailure, "NUMERICAL_FAILURE", "{s}() could not complete SVD within 64 sweeps.", .{operation}),
        error.NumericalFailure => core.diagnosticError(error.NumericalFailure, "NUMERICAL_FAILURE", "{s}() could not produce a finite result.", .{operation}),
        else => failure(err),
    };
}

fn eighImpl(_: i32, args: [*]Value) Value {
    const factors = array_eigh.decompose(args[0].as_tensor()) catch |err| switch (err) {
        error.TypeMismatch => return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "eigh() requires a numeric array.", .{}),
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "eigh() requires a square rank-2 array.", .{}),
        error.NotSymmetric => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "eigh() requires a symmetric array.", .{}),
        error.InvalidArgument => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "eigh() requires finite entries.", .{}),
        error.NoConvergence => return core.diagnosticError(error.NumericalFailure, "NUMERICAL_FAILURE", "eigh() did not converge after 64 sweeps.", .{}),
        error.NumericalFailure => return core.diagnosticError(error.NumericalFailure, "NUMERICAL_FAILURE", "eigh() could not produce finite eigenvalues.", .{}),
        else => return failure(err),
    };
    return namedFactors(&.{
        .{ .key = "values", .value = factors.values },
        .{ .key = "vectors", .value = factors.vectors },
    });
}

fn eyeImpl(_: i32, args: [*]Value) Value {
    const size = args[0].as_int();
    if (size < 0)
        return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "eye() requires a nonnegative size.", .{});
    const result = Tensor.identityChecked(@intCast(size)) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

fn determinantImpl(_: i32, args: [*]Value) Value {
    const value = args[0].as_tensor().determinantChecked() catch |err| return squareFailure(err, "det");
    return Value.init_double(value);
}

fn slogdetImpl(_: i32, args: [*]Value) Value {
    const determinant = args[0].as_tensor().signedLogDeterminantChecked() catch |err| return squareFailure(err, "slogdet");
    const result = objects.ObjPair.createChecked(Value.init_int(determinant.sign), Value.init_double(determinant.log_abs)) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

fn inverseImpl(_: i32, args: [*]Value) Value {
    const result = args[0].as_tensor().inverseChecked() catch |err| return squareFailure(err, "inv");
    return Value.init_obj(@ptrCast(result));
}

fn vectorOperation(comptime operation: enum { dot, cross, distance }) type {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            const left = args[0].as_tensor();
            const right = args[1].as_tensor();
            if (left.rank != 1 or right.rank != 1 or left.size() != right.size())
                return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "This operation requires two rank-1 arrays of equal length.", .{});

            if (operation == .cross) {
                if (left.size() != 3)
                    return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Cross product requires two vectors of length 3.", .{});
                const a = left.data;
                const b = right.data;
                const result = Tensor.initChecked(&.{3}) catch |err| return failure(err);
                const values = Tensor.cross3(a[0..3], b[0..3]);
                @memcpy(result.data, &values);
                return Value.init_obj(@ptrCast(result));
            }

            if (operation == .dot) return Value.init_double(Tensor.dotSlices(left.data, right.data));
            return Value.init_double(Tensor.distanceSlices(left.data, right.data, .scaled));
        }
    };
}

fn multiplyPowerFactors(left: *Tensor, right: *Tensor) !*Tensor {
    vm.push(Value.init_obj(@ptrCast(left)));
    vm.push(Value.init_obj(@ptrCast(right)));
    defer {
        _ = vm.pop();
        _ = vm.pop();
    }
    return left.matmulChecked(right);
}

fn matrixPower(source: *Tensor, exponent: i32) !*Tensor {
    if (source.rank != 2 or source.shape[0] != source.shape[1]) return error.DimensionMismatch;
    if (exponent == 0) return Tensor.identityChecked(source.shape[0]);
    if (exponent == 1) return source.reshapeChecked(source.shape);

    var base = if (exponent < 0) try source.inverseChecked() else source;
    var remaining = @abs(exponent);
    var power: ?*Tensor = null;
    while (remaining != 0) {
        if (remaining & 1 != 0) {
            power = if (power) |previous| try multiplyPowerFactors(previous, base) else base;
        }
        remaining >>= 1;
        if (remaining != 0) {
            // The accumulator may not be one of the operands being squared.
            if (power) |previous| vm.push(Value.init_obj(@ptrCast(previous)));
            defer if (power != null) {
                _ = vm.pop();
            };
            base = try multiplyPowerFactors(base, base);
        }
    }
    return power.?;
}

fn matrixPowerImpl(_: i32, args: [*]Value) Value {
    const result = matrixPower(args[0].as_tensor(), args[1].as_int()) catch |err| return squareFailure(err, "matrix_power");
    return Value.init_obj(@ptrCast(result));
}

fn meshgridImpl(argc: i32, args: [*]Value) Value {
    const x = args[0].as_tensor();
    const y = args[1].as_tensor();
    if (x.rank != 1 or y.rank != 1)
        return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Meshgrid requires two rank-1 coordinate arrays.", .{});

    const indexing = if (argc == 3) args[2].as_zstring() else "xy";
    const cartesian = std.mem.eql(u8, indexing, "xy");
    if (!cartesian and !std.mem.eql(u8, indexing, "ij"))
        return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Meshgrid indexing must be xy or ij.", .{});

    const rows = if (cartesian) y.data else x.data;
    const columns = if (cartesian) x.data else y.data;
    const shape = [_]usize{ rows.len, columns.len };
    const x_grid = Tensor.initChecked(&shape) catch |err| return failure(err);
    const x_value = Value.init_obj(@ptrCast(x_grid));
    vm.push(x_value);
    defer _ = vm.pop();
    const y_grid = Tensor.initChecked(&shape) catch |err| return failure(err);
    const y_value = Value.init_obj(@ptrCast(y_grid));
    vm.push(y_value);
    defer _ = vm.pop();

    if (x_grid.size() != 0) {
        const row_grid = if (cartesian) y_grid else x_grid;
        const column_grid = if (cartesian) x_grid else y_grid;
        for (rows, 0..) |value, row| {
            const start = row * columns.len;
            @memset(row_grid.data[start..][0..columns.len], value);
            @memcpy(column_grid.data[start..][0..columns.len], columns);
        }
    }
    const pair = objects.ObjPair.createChecked(x_value, y_value) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(pair));
}

fn outerImpl(_: i32, args: [*]Value) Value {
    const left = args[0].as_tensor();
    const right = args[1].as_tensor();
    if (left.rank != 1 or right.rank != 1)
        return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Outer product requires two rank-1 arrays.", .{});

    const result = Tensor.initChecked(&.{ left.size(), right.size() }) catch |err| return failure(err);
    if (result.size() == 0) return Value.init_obj(@ptrCast(result));
    for (left.data, 0..) |a, row| {
        for (right.data, result.data[row * right.size() ..][0..right.size()]) |b, *element| {
            element.* = a * b;
        }
    }
    return Value.init_obj(@ptrCast(result));
}

fn diagonalImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const offset = if (argc == 2) args[1].as_int() else 0;
    const result = source.diagonalChecked(offset) catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Diagonal requires an array of rank 2 or higher.", .{}),
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

fn diagImpl(argc: i32, args: [*]Value) Value {
    const offset = if (argc == 2) args[1].as_int() else 0;
    const result = args[0].as_tensor().diagChecked(offset) catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Diag requires a rank-1 array.", .{}),
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

fn triangular(comptime upper: bool) type {
    return struct {
        fn call(argc: i32, args: [*]Value) Value {
            const offset = if (argc == 2) args[1].as_int() else 0;
            const result = args[0].as_tensor().triangularChecked(offset, upper) catch |err| switch (err) {
                error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Triangular extraction requires an array of rank 2 or higher.", .{}),
                else => return failure(err),
            };
            return Value.init_obj(@ptrCast(result));
        }
    };
}

const triangular_params = &[_]ParamSpec{ array, .{ .name = "offset", .type = .int, .optional = true } };
const tril = core.DefineFunction("tril", "array", "Keep values on or below the selected diagonal over the last two axes.", triangular_params, .array, &.{"array.tril(a, -1)"}, triangular(false).call);
const triu = core.DefineFunction("triu", "array", "Keep values on or above the selected diagonal over the last two axes.", triangular_params, .array, &.{"array.triu(a, 1)"}, triangular(true).call);

fn contractionOrder(source: *Tensor, axes: []const f64, contracted_first: bool) ![]usize {
    if (axes.len > source.rank) return error.InvalidArgument;
    const order = try allocator().alloc(usize, source.rank);
    errdefer allocator().free(order);
    const free_count = source.rank - axes.len;
    const start = if (contracted_first) 0 else free_count;
    const contracted = order[start..][0..axes.len];
    for (axes, 0..) |requested, index| {
        const axis = normalizeAxis(requested, source.rank) orelse return error.InvalidArgument;
        if (std.mem.indexOfScalar(usize, contracted[0..index], axis) != null) return error.InvalidArgument;
        contracted[index] = axis;
    }

    var index = if (contracted_first) axes.len else 0;
    for (0..source.rank) |axis| {
        if (std.mem.indexOfScalar(usize, contracted, axis) != null) continue;
        order[index] = axis;
        index += 1;
    }
    return order;
}

fn contractionTranspose(source: *Tensor, order: []const usize) !*Tensor {
    for (order, 0..) |axis, index| {
        if (axis != index) return source.transposeAxesChecked(order);
    }
    return source;
}

fn tensordotAxes(left: *Tensor, right: *Tensor, left_axes: []const f64, right_axes: []const f64) !Tensor.Contraction {
    if (left_axes.len != right_axes.len) return error.DimensionMismatch;

    const left_order = try contractionOrder(left, left_axes, false);
    defer allocator().free(left_order);
    const right_order = try contractionOrder(right, right_axes, true);
    defer allocator().free(right_order);

    const count = left_axes.len;
    for (left_order[left.rank - count ..], right_order[0..count]) |a, b| {
        if (left.shape[a] != right.shape[b]) return error.DimensionMismatch;
    }

    const ordered_left = try contractionTranspose(left, left_order);
    vm.push(Value.init_obj(@ptrCast(ordered_left)));
    defer _ = vm.pop();
    const ordered_right = try contractionTranspose(right, right_order);
    vm.push(Value.init_obj(@ptrCast(ordered_right)));
    defer _ = vm.pop();
    return ordered_left.tensordotChecked(ordered_right, count);
}

fn tensordotImpl(argc: i32, args: [*]Value) Value {
    const left = args[0].as_tensor();
    const right = args[1].as_tensor();
    const contraction = if (argc == 4) blk: {
        const left_axes = args[2].numericSequence() orelse
            return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Explicit contraction requires two axis vectors.", .{});
        break :blk tensordotAxes(left, right, left_axes, args[3].numericSequence().?);
    } else blk: {
        if (argc == 3 and !args[2].is_int())
            return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Contraction requires an integer axis count or two axis vectors.", .{});
        const axes = if (argc == 3) args[2].as_int() else 2;
        if (axes < 0 or @as(usize, @intCast(axes)) > @min(left.rank, right.rank))
            return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "The number of contraction axes must be between zero and the smaller rank.", .{});
        break :blk left.tensordotChecked(right, @intCast(axes));
    };
    const result = contraction catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Contraction axis lists must have equal lengths, and each paired axis must have the same extent.", .{}),
        error.InvalidArgument => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Contraction axes must be distinct integers within the respective array ranks.", .{}),
        else => return squareFailure(err, "tensordot"),
    };
    return switch (result) {
        .scalar => |value| Value.init_double(value),
        .array => |value| Value.init_obj(@ptrCast(value)),
    };
}

fn innerImpl(_: i32, args: [*]Value) Value {
    const result = args[0].as_tensor().innerChecked(args[1].as_tensor()) catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Inner product requires matching lengths on the last axes.", .{}),
        else => return squareFailure(err, "inner"),
    };
    return switch (result) {
        .scalar => |value| Value.init_double(value),
        .array => |value| Value.init_obj(@ptrCast(value)),
    };
}

fn vdotImpl(_: i32, args: [*]Value) Value {
    const value = args[0].as_tensor().flatDotChecked(args[1].as_tensor()) catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Vdot requires the same number of elements in each array.", .{}),
        else => return squareFailure(err, "vdot"),
    };
    return Value.init_double(value);
}

fn kronImpl(_: i32, args: [*]Value) Value {
    const result = args[0].as_tensor().kronChecked(args[1].as_tensor()) catch |err| return squareFailure(err, "kron");
    return Value.init_obj(@ptrCast(result));
}

const vector_operands = &[_]ParamSpec{ .{ .name = "left", .type = .tensor }, .{ .name = "right", .type = .tensor } };
const meshgrid = core.DefineFunction("meshgrid", "array", "Return X and Y coordinate grids as a pair using xy or ij indexing.", &.{ .{ .name = "x", .type = .tensor }, .{ .name = "y", .type = .tensor }, .{ .name = "indexing", .type = .string, .optional = true } }, .object, &.{"array.meshgrid(x, y)"}, meshgridImpl);
const outer = core.DefineFunction("outer", "array", "Return the outer product of two numeric vectors.", vector_operands, .tensor, &.{"array.outer(a, b)"}, outerImpl);
const diag = core.DefineFunction("diag", "array", "Build a square matrix with a vector on the selected diagonal.", &.{ array, .{ .name = "offset", .type = .int, .optional = true } }, .array, &.{"array.diag(a, -1)"}, diagImpl);
const tensordot = core.DefineFunction("tensordot", "array", "Contract two arrays using an axis count or two explicit axis vectors.", &.{ .{ .name = "left", .type = .tensor }, .{ .name = "right", .type = .tensor }, .{ .name = "axes", .type = .any, .optional = true }, .{ .name = "right_axes", .type = .numeric_sequence, .optional = true } }, .any, &.{ "array.tensordot(a, b, 1)", "array.tensordot(a, b, {2, 0}, {1, 0})" }, tensordotImpl);
const inner = core.DefineFunction("inner", "array", "Pair slices from both arrays and take their dot products along the last axes.", vector_operands, .any, &.{"array.inner(a, b)"}, innerImpl);
const vdot = core.DefineFunction("vdot", "array", "Return the dot product of two numeric arrays flattened in row-major order.", vector_operands, .double, &.{"array.vdot(a, b)"}, vdotImpl);
const kron = core.DefineFunction("kron", "array", "Compute a Kronecker product, aligning axes from the end for operands of different ranks.", vector_operands, .tensor, &.{"array.kron(a, b)"}, kronImpl);
const diagonal = core.DefineFunction("diagonal", "array", "Copy a diagonal from the last two axes, preserving leading batch axes.", &.{ array, .{ .name = "offset", .type = .int, .optional = true } }, .array, &.{"array.diagonal(a, 1)"}, diagonalImpl);
const dot = core.DefineFunction("dot", "array", "Compute the dot product of two rank-1 arrays of equal length.", vector_operands, .double, &.{"array.dot(a, b)"}, vectorOperation(.dot).call);
const cross = core.DefineFunction("cross", "array", "Compute the cross product of two rank-1 arrays of length 3.", vector_operands, .tensor, &.{"array.cross(a, b)"}, vectorOperation(.cross).call);
const distance = core.DefineFunction("distance", "array", "Compute Euclidean distance between two rank-1 arrays of equal length.", vector_operands, .double, &.{"array.distance(a, b)"}, vectorOperation(.distance).call);

const VectorScale = Tensor.VectorScale;

fn vectorScaleFailure(err: anyerror) Value {
    return switch (err) {
        error.DimensionMismatch => core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "This operation requires a rank-1 array.", .{}),
        error.InvalidArgument => core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Vector components must be finite.", .{}),
        else => unreachable,
    };
}

fn magnitudeImpl(_: i32, args: [*]Value) Value {
    const scale = VectorScale.init(args[0].as_tensor()) catch |err| return vectorScaleFailure(err);
    const length = scale.scale * scale.scaled_norm;
    if (!std.math.isFinite(length))
        return core.diagnosticError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "The vector magnitude exceeds the numeric range.", .{});
    return Value.init_double(length);
}

fn normalizeImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    if (argc == 1 and source.rank != 1)
        return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Normalize requires an explicit axis for arrays with more than one dimension.", .{});
    const requested = if (argc == 2) args[1].as_int() else 0;
    const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });

    const result = Tensor.initChecked(source.shape) catch |err| return failure(err);
    if (result.size() == 0) return Value.init_obj(@ptrCast(result));
    const extent = source.shape[axis];
    const stride = source.stride[axis];
    for (0..source.size() / extent) |slice_index| {
        const start = (slice_index / stride) * extent * stride + slice_index % stride;
        const values = source.data[start..];
        const scale = VectorScale.fromSlice(values, extent, stride) catch |err| return vectorScaleFailure(err);
        for (0..extent) |index| {
            const offset = index * stride;
            const value = values[offset];
            result.data[start + offset] = if (scale.scale == 0) value else scale.unit(value);
        }
    }
    return Value.init_obj(@ptrCast(result));
}

fn cosineSimilarityImpl(_: i32, args: [*]Value) Value {
    const left = args[0].as_tensor();
    const right = args[1].as_tensor();
    if (left.size() != right.size())
        return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Cosine similarity requires two vectors of equal length.", .{});
    const left_scale = VectorScale.init(left) catch |err| return vectorScaleFailure(err);
    const right_scale = VectorScale.init(right) catch |err| return vectorScaleFailure(err);
    if (left_scale.scale == 0 or right_scale.scale == 0)
        return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Cosine similarity is undefined for a zero vector.", .{});

    var similarity: f64 = 0;
    for (left.data, right.data) |a, b| {
        similarity += left_scale.unit(a) * right_scale.unit(b);
    }
    return Value.init_double(std.math.clamp(similarity, -1, 1));
}

fn angleBetweenImpl(_: i32, args: [*]Value) Value {
    const left = args[0].as_tensor();
    const right = args[1].as_tensor();
    if (left.size() != right.size())
        return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Angle requires two vectors of equal length.", .{});
    const left_scale = VectorScale.init(left) catch |err| return vectorScaleFailure(err);
    const right_scale = VectorScale.init(right) catch |err| return vectorScaleFailure(err);
    if (left_scale.scale == 0 or right_scale.scale == 0)
        return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Angle is undefined for a zero vector.", .{});

    var difference_norm: f64 = 0;
    var sum_norm: f64 = 0;
    for (left.data, right.data) |a, b| {
        const u = left_scale.unit(a);
        const v = right_scale.unit(b);
        difference_norm = std.math.hypot(difference_norm, u - v);
        sum_norm = std.math.hypot(sum_norm, u + v);
    }
    return Value.init_double(2 * std.math.atan2(difference_norm, sum_norm));
}

fn vectorProjection(comptime return_rejection: bool) type {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            const source = args[0].as_tensor();
            const direction = args[1].as_tensor();
            if (source.size() != direction.size())
                return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Projection requires two vectors of equal length.", .{});

            const source_scale = VectorScale.init(source) catch |err| return vectorScaleFailure(err);
            const direction_scale = VectorScale.init(direction) catch |err| return vectorScaleFailure(err);
            if (direction_scale.scale == 0)
                return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Projection onto a zero vector is undefined.", .{});

            const result = Tensor.initChecked(source.shape) catch |err| return failure(err);
            Tensor.projectionInto(result.data, source.data, direction.data, .{ .scaled = .{ source_scale, direction_scale } }, return_rejection) catch
                return core.diagnosticError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "A projection or rejection component exceeds the numeric range.", .{});
            return Value.init_obj(@ptrCast(result));
        }
    };
}

const projection_operands = &[_]ParamSpec{ .{ .name = "source", .type = .tensor }, .{ .name = "direction", .type = .tensor } };
const project = core.DefineFunction("project", "array", "Return the component of a finite vector parallel to a nonzero direction vector.", projection_operands, .tensor, &.{"array.project(a, b)"}, vectorProjection(false).call);
const reject = core.DefineFunction("reject", "array", "Return the component of a finite vector perpendicular to a nonzero direction vector.", projection_operands, .tensor, &.{"array.reject(a, b)"}, vectorProjection(true).call);

fn pairedStatistic(comptime statistic: Tensor.PairedStatistic) type {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            const result = args[0].as_tensor().pairedStatisticChecked(args[1].as_tensor(), statistic) catch |err| switch (err) {
                error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Paired statistics require two rank-1 arrays of equal length.", .{}),
                error.EmptyCollection => return core.diagnosticError(error.EmptyCollection, "EMPTY_COLLECTION", "Paired statistics require at least one pair of values.", .{}),
                error.InvalidArgument => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Correlation is undefined for a constant vector.", .{}),
                else => return numericReductionFailure(err),
            };
            return Value.init_double(result);
        }
    };
}

const covariance = core.DefineFunction("covariance", "array", "Return the population covariance of two rank-1 arrays of equal length.", vector_operands, .double, &.{"array.covariance(a, b)"}, pairedStatistic(.covariance).call);
fn covarianceMatrixImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const sample = argc == 2 and args[1].as_bool();
    const result = (if (sample) source.pairedMatrixChecked(.sample_covariance) else source.pairedMatrixChecked(.covariance)) catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Covariance matrix requires a rank-2 array.", .{}),
        error.EmptyCollection => return core.diagnosticError(error.EmptyCollection, "EMPTY_COLLECTION", "Covariance matrix requires at least one observation row.", .{}),
        else => return numericReductionFailure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

fn correlationMatrixImpl(_: i32, args: [*]Value) Value {
    const result = args[0].as_tensor().pairedMatrixChecked(.correlation) catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Correlation matrix requires a rank-2 array.", .{}),
        error.EmptyCollection => return core.diagnosticError(error.EmptyCollection, "EMPTY_COLLECTION", "Correlation matrix requires at least one observation row.", .{}),
        else => return numericReductionFailure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

const correlation_matrix = core.DefineFunction("correlation_matrix", "array", "Compute pairwise Pearson correlations between columns of an observation matrix.", &.{numeric_array}, .tensor, &.{"array.correlation_matrix(a)"}, correlationMatrixImpl);
const covariance_matrix = core.DefineFunction("covariance_matrix", "array", "Compute pairwise column covariances from observations in rows.", &.{ numeric_array, .{ .name = "sample", .type = .bool, .optional = true } }, .tensor, &.{"array.covariance_matrix(a, true)"}, covarianceMatrixImpl);
const sample_covariance = core.DefineFunction("sample_covariance", "array", "Return sample covariance of two numeric vectors of equal length.", vector_operands, .double, &.{"array.sample_covariance(a, b)"}, pairedStatistic(.sample_covariance).call);
const correlation = core.DefineFunction("correlation", "array", "Return Pearson correlation of two nonconstant rank-1 arrays of equal length.", vector_operands, .double, &.{"array.correlation(a, b)"}, pairedStatistic(.correlation).call);

const magnitude = core.DefineFunction("magnitude", "array", "Compute the Euclidean norm of a finite rank-1 array.", &.{numeric_array}, .double, &.{"array.magnitude(a)"}, magnitudeImpl);
const normalize = core.DefineFunction("normalize", "array", "Return unit-length copies of nonzero slices. Zero slices remain zero. An axis is required for rank 2 or higher.", reduction_params, .tensor, &.{"array.normalize(a, -1)"}, normalizeImpl);
const cosine_similarity = core.DefineFunction("cosine_similarity", "array", "Return the cosine similarity of two nonzero finite vectors of equal length.", vector_operands, .double, &.{"array.cosine_similarity(a, b)"}, cosineSimilarityImpl);
const angle_between = core.DefineFunction("angle_between", "array", "Return the angle in radians between two nonzero finite vectors.", vector_operands, .double, &.{"array.angle_between(a, b)"}, angleBetweenImpl);

fn squareFailure(err: anyerror, operation: []const u8) Value {
    return switch (err) {
        error.TypeMismatch => core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "{s}() requires a numeric array.", .{operation}),
        error.DimensionMismatch => core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "{s}() requires a square rank-2 array.", .{operation}),
        error.SingularMatrix => core.diagnosticError(error.SingularMatrix, "SINGULAR_MATRIX", "The coefficient array is singular. Elimination found a zero pivot.", .{}),
        error.InvalidArgument => core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "{s}() requires finite entries.", .{operation}),
        error.NumericalFailure => core.diagnosticError(error.NumericalFailure, "NUMERICAL_FAILURE", "{s}() could not produce a finite result.", .{operation}),
        else => failure(err),
    };
}

fn fill(comptime random: enum { constant, uniform, normal }) type {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            const shape = readShape(args[0].numericSequence().?) catch |err| return failure(err);
            defer allocator().free(shape);
            const result = (if (random == .constant) Tensor.filledFloatsChecked(shape, 1) else Tensor.initChecked(shape)) catch |err| return failure(err);
            if (random != .constant) {
                const seed: u32 = @bitCast(args[1].as_int());
                var generator = std.Random.DefaultPrng.init(seed);
                const rng = generator.random();
                for (result.data) |*value| value.* = if (random == .uniform) rng.float(f64) else rng.floatNorm(f64);
            }
            return Value.init_obj(@ptrCast(result));
        }
    };
}

fn fullImpl(_: i32, args: [*]Value) Value {
    const value = args[1];
    if (!value.is_bool() and !value.is_prim_num())
        return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Full requires a real number or Boolean fill value.", .{});

    const shape = readShape(args[0].numericSequence().?) catch |err| return failure(err);
    defer allocator().free(shape);
    if (!value.is_bool()) {
        const result = Tensor.filledFloatsChecked(shape, value.as_num_double()) catch |err| return failure(err);
        return Value.init_obj(@ptrCast(result));
    }
    const result = Tensor.initTyped(shape, .boolean) catch |err| return failure(err);
    @memset(result.mask_data, value.as_bool());
    return Value.init_obj(@ptrCast(result));
}

fn linspaceImpl(argc: i32, args: [*]Value) Value {
    const start = args[0].as_num_double();
    const stop = args[1].as_num_double();
    const count = args[2].as_int();
    const endpoint = argc < 4 or args[3].as_bool();
    if (!std.math.isFinite(start) or !std.math.isFinite(stop) or count < 0)
        return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Linspace requires finite bounds and a nonnegative sample count.", .{});

    const result = Tensor.initChecked(&.{@intCast(count)}) catch |err| return failure(err);
    Tensor.fillLinearSpace(result.data, start, stop, .interpolate, endpoint);
    return Value.init_obj(@ptrCast(result));
}

const StepGrid = struct {
    start: f64,
    stop: f64,
    step: f64,

    fn sample(grid: StepGrid, index: usize) f64 {
        return @mulAdd(f64, @floatFromInt(index), grid.step, grid.start);
    }

    fn includes(grid: StepGrid, index: usize) bool {
        const value = grid.sample(index);
        return if (grid.step > 0) value < grid.stop else value > grid.stop;
    }

    fn count(grid: StepGrid) error{NumberOutOfRange}!usize {
        if (!grid.includes(0)) return 0;
        const limit = std.math.maxInt(i32);
        if (grid.includes(limit)) return error.NumberOutOfRange;

        // Search for the first excluded sample using the same arithmetic
        // used to fill the result, including at rounded stop boundaries.
        var low: usize = 1;
        var high: usize = limit;
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (grid.includes(middle)) {
                low = middle + 1;
            } else {
                high = middle;
            }
        }
        return low;
    }
};

fn arangeImpl(argc: i32, args: [*]Value) Value {
    const first = args[0].as_num_double();
    const grid = StepGrid{
        .start = if (argc == 1) 0 else first,
        .stop = if (argc == 1) first else args[1].as_num_double(),
        .step = if (argc == 3) args[2].as_num_double() else 1,
    };
    if (!std.math.isFinite(grid.start) or !std.math.isFinite(grid.stop) or !std.math.isFinite(grid.step) or grid.step == 0)
        return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Arange requires finite bounds and a finite, nonzero step.", .{});

    const count = grid.count() catch |err| return failure(err);
    const result = Tensor.initChecked(&.{count}) catch |err| return failure(err);
    for (result.data, 0..) |*element, index| element.* = grid.sample(index);
    return Value.init_obj(@ptrCast(result));
}

fn flattenImpl(_: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const result = source.reshapeChecked(&.{source.size()}) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

fn insertedAxis(source: *Tensor, requested: i32) ?usize {
    return normalizeAxis(@floatFromInt(requested), source.rank + 1) orelse {
        _ = core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Cannot insert axis {d} into a rank-{d} array.", .{ requested, source.rank });
        return null;
    };
}

fn expandDimsImpl(_: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const axis = insertedAxis(source, args[1].as_int()) orelse return Value.init_nil();
    const result = source.expandDimsChecked(axis) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

fn stackImpl(argc: i32, args: [*]Value) Value {
    const left = args[0].as_tensor();
    const requested = if (argc == 3) args[2].as_int() else 0;
    const axis = insertedAxis(left, requested) orelse return Value.init_nil();
    const result = left.stackChecked(args[1].as_tensor(), axis) catch |err| return stackFailure(err);
    return Value.init_obj(@ptrCast(result));
}

fn stackFailure(err: anyerror) Value {
    return switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Stack requires arrays with identical shapes.", .{}),
        error.TypeMismatch => return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Stack requires arrays with matching element types.", .{}),
        else => return failure(err),
    };
}

fn squeezeImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    var selected_axis: ?usize = null;
    if (argc == 2) {
        const requested = args[1].as_int();
        const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
            return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
        if (source.shape[axis] != 1)
            return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Cannot squeeze axis {d} of length {d}. Squeeze requires a length-one axis.", .{ requested, source.shape[axis] });
        selected_axis = axis;
    }

    const result = (source.squeezeChecked(selected_axis) catch |err| return failure(err)) orelse
        return Value.arrayElement(source, 0);
    return Value.init_obj(@ptrCast(result));
}

fn swapAxesImpl(_: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const axis_a = args[1].as_int();
    const axis_b = args[2].as_int();
    const first = normalizeAxis(@floatFromInt(axis_a), source.rank);
    const second = normalizeAxis(@floatFromInt(axis_b), source.rank);
    if (first == null or second == null)
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ if (first == null) axis_a else axis_b, source.rank });

    const order = allocator().alloc(usize, source.rank) catch |err| return failure(err);
    defer allocator().free(order);
    for (order, 0..) |*entry, axis| entry.* = axis;
    order[first.?] = second.?;
    order[second.?] = first.?;
    const result = source.transposeAxesChecked(order) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

fn moveAxisImpl(_: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const from = args[1].as_int();
    const to = args[2].as_int();
    const origin = normalizeAxis(@floatFromInt(from), source.rank);
    const destination = normalizeAxis(@floatFromInt(to), source.rank);
    if (origin == null or destination == null)
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ if (origin == null) from else to, source.rank });

    const order = allocator().alloc(usize, source.rank) catch |err| return failure(err);
    defer allocator().free(order);
    var next: usize = 0;
    for (order, 0..) |*entry, axis| {
        if (axis == destination.?) {
            entry.* = origin.?;
        } else {
            if (next == origin.?) next += 1;
            entry.* = next;
            next += 1;
        }
    }
    const result = source.transposeAxesChecked(order) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

fn rollImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const requested = if (argc == 3) args[2].as_int() else -1;
    const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
    const result = source.rollAxisChecked(axis, args[1].as_int()) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

fn padImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const before = args[1].as_int();
    const after = args[2].as_int();
    if (before < 0 or after < 0)
        return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Padding sizes must be nonnegative.", .{});
    const requested = if (argc >= 4) args[3].as_int() else -1;
    const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });

    const value = if (argc == 5) args[4] else if (source.dtype == .boolean) Value.init_bool(false) else Value.init_double(0);
    const padding: Tensor.PaddingValue = if (value.is_bool())
        .{ .boolean = value.as_bool() }
    else if (value.is_prim_num())
        .{ .number = value.as_num_double() }
    else
        return paddingTypeError();
    const result = source.padAxisChecked(axis, @intCast(before), @intCast(after), padding) catch |err| switch (err) {
        error.TypeMismatch => return paddingTypeError(),
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

fn paddingTypeError() Value {
    return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Padding value must match the array element type.", .{});
}

const pad = core.DefineFunction("pad", "array", "Pad one axis with a constant, defaulting to zero or false along the last axis.", &.{ array, .{ .name = "before", .type = .int }, .{ .name = "after", .type = .int }, .{ .name = "axis", .type = .int, .optional = true }, .{ .name = "value", .type = .any, .optional = true } }, .array, &.{"array.pad(a, 1, 2, 0, -1)"}, padImpl);

const moveaxis = core.DefineFunction("moveaxis", "array", "Move one axis to a new position while keeping other axes in order.", &.{ array, .{ .name = "from", .type = .int }, .{ .name = "to", .type = .int } }, .array, &.{"array.moveaxis(a, 0, -1)"}, moveAxisImpl);
const roll = core.DefineFunction("roll", "array", "Shift values cyclically along one axis, defaulting to the last axis.", &.{ array, .{ .name = "shift", .type = .int }, .{ .name = "axis", .type = .int, .optional = true } }, .array, &.{"array.roll(a, 1, 0)"}, rollImpl);

fn broadcastToImpl(_: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const shape = readShape(args[1].numericSequence().?) catch |err| return failure(err);
    defer allocator().free(shape);
    const result = source.broadcastToChecked(shape) catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "The array cannot broadcast to the requested shape.", .{}),
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

fn tileImpl(_: i32, args: [*]Value) Value {
    const repetitions = readShape(args[1].numericSequence().?) catch |err| switch (err) {
        error.InvalidArgument => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Tile requires a nonempty vector of nonnegative integer repetition counts.", .{}),
        else => return failure(err),
    };
    defer allocator().free(repetitions);
    const result = args[0].as_tensor().tileChecked(repetitions) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

const tile = core.DefineFunction("tile", "array", "Repeat an array pattern using repetition counts aligned from the last axis.", &.{ array, .{ .name = "repetitions", .type = .numeric_sequence } }, .array, &.{"array.tile(a, {2, 3})"}, tileImpl);

fn appendArrayPart(list: *objects.LinkedList, part: *Tensor) !void {
    const value = Value.init_obj(@ptrCast(part));
    vm.push(value);
    defer _ = vm.pop();
    try list.pushChecked(value);
}

fn unstackImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    if (source.rank < 2)
        return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Unstack requires an array of rank 2 or higher.", .{});
    const requested = if (argc == 2) args[1].as_int() else 0;
    const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
    const extent = source.shape[axis];
    if (extent > std.math.maxInt(i32))
        return core.diagnosticError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Too many slices to return in an unstack list.", .{});

    const list = objects.LinkedList.initChecked() catch |err| return failure(err);
    const result = Value.init_obj(@ptrCast(list));
    vm.push(result);
    defer _ = vm.pop();
    for (0..extent) |index| {
        const part = source.axisItemChecked(axis, index) catch |err| return failure(err);
        appendArrayPart(list, part) catch |err| return failure(err);
    }
    return result;
}

const unstack = core.DefineFunction("unstack", "array", "Return one array copy per position along an axis, removing that axis from each copy.", &.{ array, .{ .name = "axis", .type = .int, .optional = true } }, .object, &.{"array.unstack(a, -1)"}, unstackImpl);

fn splitAtImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const boundaries = args[1].numericSequence().?;
    const requested = if (argc == 3) args[2].as_int() else 0;
    const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
    if (boundaries.len >= std.math.maxInt(i32)) return failure(error.NumberOutOfRange);

    const stops = allocator().alloc(usize, boundaries.len) catch |err| return failure(err);
    defer allocator().free(stops);
    const extent = source.shape[axis];
    var previous: usize = 0;
    for (boundaries, stops) |boundary, *stop| {
        if (!std.math.isFinite(boundary) or @trunc(boundary) != boundary)
            return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Split boundaries must be finite integers.", .{});
        const absolute_position = @abs(boundary);
        const limit: f64 = @floatFromInt(@as(u128, 1) << @bitSizeOf(usize));
        if (absolute_position >= limit)
            return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Split boundary is out of bounds for axis length {d}.", .{extent});
        const position: usize = @intFromFloat(absolute_position);
        if (position > extent)
            return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Split boundary is out of bounds for axis length {d}.", .{extent});
        stop.* = if (boundary < 0) extent - position else position;
        if (stop.* < previous)
            return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Split boundaries must be in nondecreasing order after resolving negative positions.", .{});
        previous = stop.*;
    }

    const list = objects.LinkedList.initChecked() catch |err| return failure(err);
    const result = Value.init_obj(@ptrCast(list));
    vm.push(result);
    defer _ = vm.pop();
    var start: usize = 0;
    for (0..stops.len + 1) |index| {
        const end = if (index == stops.len) extent else stops[index];
        const part = source.sliceAxisChecked(axis, start, end) catch |err| return failure(err);
        appendArrayPart(list, part) catch |err| return failure(err);
        start = end;
    }
    return result;
}

const split_at = core.DefineFunction("split_at", "array", "Split an array at explicit axis boundaries into a list of independent copies.", &.{ array, .{ .name = "boundaries", .type = .numeric_sequence }, .{ .name = "axis", .type = .int, .optional = true } }, .object, &.{"array.split_at(a, {2, -1})"}, splitAtImpl);

fn splitArray(comptime even_only: bool) type {
    return struct {
        fn call(argc: i32, args: [*]Value) Value {
            const source = args[0].as_tensor();
            const requested = if (argc == 3) args[2].as_int() else 0;
            const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
                return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
            const sections = args[1].as_int();
            if (sections <= 0)
                return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "The number of sections must be positive.", .{});
            const count: usize = @intCast(sections);
            const extent = source.shape[axis];
            const length = extent / count;
            const remainder = extent % count;
            if (even_only and remainder != 0)
                return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "The axis length {d} is not divisible into {d} equal sections.", .{ extent, count });

            const list = objects.LinkedList.initChecked() catch |err| return failure(err);
            const result = Value.init_obj(@ptrCast(list));
            vm.push(result);
            defer _ = vm.pop();
            var start: usize = 0;
            for (0..count) |index| {
                const end = start + length + @intFromBool(index < remainder);
                const chunk = source.sliceAxisChecked(axis, start, end) catch |err| return failure(err);
                appendArrayPart(list, chunk) catch |err| return failure(err);
                start = end;
            }
            return result;
        }
    };
}

const split_params = &[_]ParamSpec{ array, .{ .name = "sections", .type = .int }, .{ .name = "axis", .type = .int, .optional = true } };
const split = core.DefineFunction("split", "array", "Return a list of equally sized array copies along one axis.", split_params, .object, &.{"array.split(a, 2, 0)"}, splitArray(true).call);
const array_split = core.DefineFunction("array_split", "array", "Return a list of array copies split as evenly as possible along one axis.", split_params, .object, &.{"array.array_split(a, 3)"}, splitArray(false).call);

fn repeatImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const count = args[1].as_int();
    if (count < 0) return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Repeat count must be nonnegative.", .{});

    var axis: ?usize = null;
    if (argc == 3) {
        const requested = args[2].as_int();
        axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
            return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
    }
    const result = source.repeatChecked(@intCast(count), axis) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

fn flipImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const requested = if (argc == 2) args[1].as_int() else -1;
    const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
    const result = source.flipAxisChecked(axis) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

fn concatenateImpl(argc: i32, args: [*]Value) Value {
    const left = args[0].as_tensor();
    const requested = if (argc == 3) args[2].as_int() else 0;
    const axis = normalizeAxis(@floatFromInt(requested), left.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, left.rank });
    const result = left.concatenateChecked(args[1].as_tensor(), axis) catch |err| return concatenationFailure(err);
    return Value.init_obj(@ptrCast(result));
}

fn arrayList(value: Value) ![]*Tensor {
    if (!value.is_obj_type(.OBJ_LINKED_LIST)) return error.TypeMismatch;
    const list = value.as_linked_list();
    if (list.count == 0) return error.EmptyCollection;
    const parts = try allocator().alloc(*Tensor, @intCast(list.count));
    errdefer allocator().free(parts);
    var node = list.head;
    for (parts) |*part| {
        const entry = node.?;
        if (!entry.data.is_obj_type(.OBJ_TENSOR)) return error.TypeMismatch;
        part.* = entry.data.as_tensor();
        node = entry.next;
    }
    return parts;
}

fn arrayListFailure(err: anyerror) Value {
    return switch (err) {
        error.EmptyCollection => core.diagnosticError(error.EmptyCollection, "EMPTY_COLLECTION", "Expected at least one array in the list.", .{}),
        error.TypeMismatch => core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Expected a linked list containing only arrays.", .{}),
        else => failure(err),
    };
}

fn concatenateAllImpl(argc: i32, args: [*]Value) Value {
    const parts = arrayList(args[0]) catch |err| return arrayListFailure(err);
    defer allocator().free(parts);
    const requested = if (argc == 2) args[1].as_int() else 0;
    const axis = normalizeAxis(@floatFromInt(requested), parts[0].rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, parts[0].rank });

    const result = Tensor.concatenateAllChecked(parts, axis) catch |err| return concatenationFailure(err);
    return Value.init_obj(@ptrCast(result));
}

fn blockDiagImpl(_: i32, args: [*]Value) Value {
    const parts = arrayList(args[0]) catch |err| return arrayListFailure(err);
    defer allocator().free(parts);
    const result = Tensor.blockDiagonalChecked(parts) catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Block diagonal requires rank-2 arrays.", .{}),
        error.TypeMismatch => return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Block diagonal requires arrays with the same element type.", .{}),
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

const block_diag = core.DefineFunction("block_diag", "array", "Place a nonempty list of matrices along the diagonal of one array.", &.{.{ .name = "parts", .type = .object }}, .array, &.{"array.block_diag(parts)"}, blockDiagImpl);

fn stackAllImpl(argc: i32, args: [*]Value) Value {
    const parts = arrayList(args[0]) catch |err| return arrayListFailure(err);
    defer allocator().free(parts);
    const requested = if (argc == 2) args[1].as_int() else 0;
    const axis = insertedAxis(parts[0], requested) orelse return Value.init_nil();
    const result = Tensor.stackAllChecked(parts, axis) catch |err| return stackFailure(err);
    return Value.init_obj(@ptrCast(result));
}

fn concatenationFailure(err: anyerror) Value {
    return switch (err) {
        error.EmptyCollection => core.diagnosticError(error.EmptyCollection, "EMPTY_COLLECTION", "Concatenation requires at least one array.", .{}),
        error.TypeMismatch => core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Concatenation requires arrays of the same element type.", .{}),
        error.DimensionMismatch => core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Concatenation requires matching dimensions outside the selected axis.", .{}),
        else => failure(err),
    };
}

fn rankImpl(argc: i32, args: [*]Value) Value {
    const cutoff = if (argc == 2) args[1].as_num_double() else 0;
    array_svd.validateCutoff(cutoff) catch |err| return svdFailure(err, "rank");
    const values = array_svd.singularValues(args[0].as_tensor()) catch |err| return svdFailure(err, "rank");
    const rank_value = array_svd.retainedCount(values.data, cutoff);
    return Value.init_int(std.math.cast(i32, rank_value) orelse return failure(error.NumberOutOfRange));
}

fn conditionImpl(_: i32, args: [*]Value) Value {
    const singular_values = array_svd.singularValues(args[0].as_tensor()) catch |err| return svdFailure(err, "cond");
    const values = singular_values.data;
    if (values.len == 0)
        return core.diagnosticError(error.EmptyCollection, "EMPTY_COLLECTION", "cond() requires at least one singular value.", .{});
    const smallest = values[values.len - 1];
    return Value.init_double(if (smallest == 0) std.math.inf(f64) else values[0] / smallest);
}

fn normReduction(comptime mean_square: bool) type {
    return struct {
        fn call(argc: i32, args: [*]Value) Value {
            const source = args[0].as_tensor();
            if (argc == 2) {
                const requested = args[1].as_int();
                const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
                    return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
                if (source.rank > 1) {
                    const result = source.normAxisChecked(axis, mean_square) catch |err| return normFailure(err, mean_square);
                    return Value.init_obj(@ptrCast(result));
                }
            }
            const value = source.normChecked(mean_square) catch |err| return normFailure(err, mean_square);
            return Value.init_double(value);
        }
    };
}

fn normFailure(err: anyerror, comptime mean_square: bool) Value {
    if (err == error.EmptyCollection)
        return core.diagnosticError(error.EmptyCollection, "EMPTY_COLLECTION", "RMS requires at least one value per reduced slice.", .{});
    return squareFailure(err, if (mean_square) "rms" else "norm");
}

fn weightedMeanImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const requested = if (argc == 3) args[2].as_int() else -1;
    const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
    const result = source.weightedMeanChecked(args[1].as_tensor(), axis) catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Weights must be a rank-1 array matching the selected axis length.", .{}),
        error.InvalidWeights => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Weights must be finite and nonnegative, with at least one positive weight.", .{}),
        error.InvalidArgument => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Samples with positive weights must be finite.", .{}),
        else => return squareFailure(err, "weighted_mean"),
    };
    return switch (result) {
        .scalar => |value| Value.init_double(value),
        .array => |value| Value.init_obj(@ptrCast(value)),
    };
}

const weighted_mean = core.DefineFunction("weighted_mean", "array", "Average slices using a rank-1 array of nonnegative weights. Defaults to the last axis.", &.{ numeric_array, .{ .name = "weights", .type = .tensor }, .{ .name = "axis", .type = .int, .optional = true } }, .any, &.{"array.weighted_mean(a, weights, 0)"}, weightedMeanImpl);

fn frobeniusImpl(_: i32, args: [*]Value) Value {
    const value = args[0].as_tensor().normChecked(false) catch |err| return squareFailure(err, "norm_fro");
    return Value.init_double(value);
}

fn traceImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const offset = if (argc == 2) args[1].as_int() else 0;
    if (source.rank < 2)
        return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Trace requires an array of rank 2 or higher.", .{});
    if (source.rank == 2) {
        const value = source.traceChecked(offset) catch |err| return squareFailure(err, "trace");
        return Value.init_double(value);
    }
    const result = source.batchTraceChecked(offset) catch |err| return squareFailure(err, "trace");
    return Value.init_obj(@ptrCast(result));
}

fn rrefImpl(_: i32, args: [*]Value) Value {
    const result = matrix_ops.rref(args[0].as_tensor()) catch |err| {
        if (err == error.DimensionMismatch)
            return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "rref() requires a rank-2 array.", .{});
        return squareFailure(err, "rref");
    };
    return namedFactors(&.{
        .{ .key = "matrix", .value = result.matrix },
        .{ .key = "pivots", .value = result.pivots },
    });
}

const NamedFactor = struct { key: []const u8, value: *Tensor };

fn namedFactors(entries: []const NamedFactor) Value {
    const result = objects.HashTable.initChecked() catch |err| return failure(err);
    const result_value = Value.init_obj(@ptrCast(result));
    vm.push(result_value);
    for (entries) |entry| vm.push(Value.init_obj(@ptrCast(entry.value)));
    defer for (0..entries.len + 1) |_| {
        _ = vm.pop();
    };
    for (entries) |entry| {
        if (!result.put(objects.copyString(entry.key.ptr, entry.key.len), Value.init_obj(@ptrCast(entry.value))))
            return failure(error.OutOfMemory);
    }
    return result_value;
}

fn sortedNumericLess(_: void, a: f64, b: f64) bool {
    if (std.math.isNan(b)) return !std.math.isNan(a);
    return a < b;
}

fn sameSortedValue(a: f64, b: f64) bool {
    return a == b or (std.math.isNan(a) and std.math.isNan(b));
}

fn endOfValueRun(sorted: []const f64, start: usize) usize {
    var end = start + 1;
    while (end < sorted.len and sameSortedValue(sorted[start], sorted[end])) : (end += 1) {}
    return end;
}

fn uniqueOperation(comptime count_values: bool) type {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            const source = args[0].as_tensor();
            const scratch = if (source.dtype == .float)
                allocator().dupe(f64, source.data) catch |err| return failure(err)
            else
                @as([]f64, &.{});
            defer allocator().free(scratch);

            var distinct: usize = 0;
            var true_count: usize = 0;
            if (source.dtype == .boolean) {
                true_count = source.countNonzero();
                distinct = @as(usize, @intFromBool(true_count > 0)) +
                    @as(usize, @intFromBool(true_count < source.size()));
            } else {
                std.mem.sort(f64, scratch, {}, sortedNumericLess);
                for (scratch, 0..) |value, index| {
                    if (index == 0 or !sameSortedValue(value, scratch[index - 1])) distinct += 1;
                }
            }

            const values = Tensor.initTyped(&.{distinct}, source.dtype) catch |err| return failure(err);
            const values_value = Value.init_obj(@ptrCast(values));
            vm.push(values_value);
            defer _ = vm.pop();
            const counts: ?*Tensor = if (count_values) Tensor.initChecked(&.{distinct}) catch |err| return failure(err) else null;
            if (counts) |result| vm.push(Value.init_obj(@ptrCast(result)));
            defer if (counts != null) {
                _ = vm.pop();
            };

            if (source.dtype == .boolean) {
                const false_count = source.size() - true_count;
                var next: usize = 0;
                if (false_count != 0) {
                    values.mask_data[next] = false;
                    if (counts) |result| result.data[next] = @floatFromInt(false_count);
                    next += 1;
                }
                if (true_count != 0) {
                    values.mask_data[next] = true;
                    if (counts) |result| result.data[next] = @floatFromInt(true_count);
                }
            } else {
                var start: usize = 0;
                var group: usize = 0;
                while (start < scratch.len) : (group += 1) {
                    const value = scratch[start];
                    const end = endOfValueRun(scratch, start);
                    values.data[group] = if (value == 0) 0 else value;
                    if (counts) |result| result.data[group] = @floatFromInt(end - start);
                    start = end;
                }
            }
            if (counts) |result| return namedFactors(&.{
                .{ .key = "values", .value = values },
                .{ .key = "counts", .value = result },
            });
            return values_value;
        }
    };
}

const unique = core.DefineFunction("unique", "array", "Return sorted distinct values from a numeric array or Boolean mask.", &.{array}, .array, &.{"array.unique(a)"}, uniqueOperation(false).call);
const unique_counts = core.DefineFunction("unique_counts", "array", "Return sorted distinct values and their frequencies as named values and counts arrays.", &.{array}, .object, &.{"array.unique_counts(a)"}, uniqueOperation(true).call);

fn insertionIndex(values: []const f64, needle: f64, right: bool) usize {
    var low: usize = 0;
    var high = values.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        const before = if (right)
            !sortedNumericLess({}, needle, values[middle])
        else
            sortedNumericLess({}, values[middle], needle);
        if (before) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    return low;
}

fn isinImpl(_: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const candidates = args[1].as_tensor();
    if (source.dtype != candidates.dtype)
        return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Membership requires arrays with matching element types.", .{});

    const result = Tensor.initTyped(source.shape, .boolean) catch |err| return failure(err);
    if (result.size() == 0 or candidates.size() == 0) return Value.init_obj(@ptrCast(result));

    if (source.dtype == .boolean) {
        const true_count = candidates.countNonzero();
        const has_true = true_count > 0;
        const has_false = true_count < candidates.size();
        for (source.mask_data, result.mask_data) |value, *found| {
            found.* = if (value) has_true else has_false;
        }
    } else {
        const sorted = allocator().dupe(f64, candidates.data) catch |err| return failure(err);
        defer allocator().free(sorted);
        std.mem.sort(f64, sorted, {}, sortedNumericLess);
        for (source.data, result.mask_data) |value, *found| {
            const position = insertionIndex(sorted, value, false);
            found.* = position < sorted.len and sameSortedValue(sorted[position], value);
        }
    }
    return Value.init_obj(@ptrCast(result));
}

fn searchsortedImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    if (source.rank != 1)
        return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Searchsorted requires a rank-1 sorted array.", .{});

    const needles = args[1].numericArrayOperand() orelse
        return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Search values must be numeric arrays or real scalars.", .{});
    const side = if (argc == 3) args[2].as_zstring() else "left";
    const right = std.mem.eql(u8, side, "right");
    if (!right and !std.mem.eql(u8, side, "left"))
        return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Searchsorted side must be left or right.", .{});

    for (source.data[0..source.data.len -| 1], source.data[@min(1, source.data.len)..]) |before, after| {
        if (sortedNumericLess({}, after, before))
            return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Searchsorted requires ascending values with NaNs last.", .{});
    }

    switch (needles) {
        .scalar => |value| return Value.init_double(@floatFromInt(insertionIndex(source.data, value, right))),
        .array => |values| {
            const result = Tensor.initChecked(values.shape) catch |err| return failure(err);
            for (values.data, result.data) |value, *position| {
                position.* = @floatFromInt(insertionIndex(source.data, value, right));
            }
            return Value.init_obj(@ptrCast(result));
        },
    }
}

const isin = core.DefineFunction("isin", "array", "Return a same-shape Boolean mask of values found anywhere in the candidate array.", &.{ array, .{ .name = "candidates", .type = .array } }, .array, &.{"array.isin(a, b)"}, isinImpl);
fn digitizeImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const bins = args[1].as_tensor();
    if (bins.rank != 1)
        return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Digitize requires a rank-1 boundary array.", .{});

    const descending = bins.data.len > 1 and bins.data[0] > bins.data[bins.data.len - 1];
    for (bins.data, 0..) |value, index| {
        if (std.math.isNan(value)) return digitizeBoundaryError();
        if (index == 0) continue;
        const previous = bins.data[index - 1];
        if (if (descending) previous <= value else previous >= value) return digitizeBoundaryError();
    }
    const reversed = if (descending) allocator().dupe(f64, bins.data) catch |err| return failure(err) else null;
    defer if (reversed) |values| allocator().free(values);
    if (reversed) |values| std.mem.reverse(f64, values);
    const boundaries: []const f64 = reversed orelse bins.data;

    const include_right_edge = argc == 3 and args[2].as_bool();
    const result = Tensor.initChecked(source.shape) catch |err| return failure(err);
    for (source.data, result.data) |value, *element| {
        const position = insertionIndex(boundaries, value, !include_right_edge);
        element.* = @floatFromInt(if (descending) boundaries.len - position else position);
    }
    return Value.init_obj(@ptrCast(result));
}

fn digitizeBoundaryError() Value {
    return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Digitize boundaries must be strictly increasing or strictly decreasing and cannot contain NaN.", .{});
}

const digitize = core.DefineFunction("digitize", "array", "Assign values to bins using ascending or descending boundaries.", &.{ numeric_array, .{ .name = "boundaries", .type = .tensor }, .{ .name = "right", .type = .bool, .optional = true } }, .tensor, &.{"array.digitize(a, edges)"}, digitizeImpl);

const searchsorted = core.DefineFunction("searchsorted", "array", "Find zero-based insertion positions in an ascending array. The default side is left.", &.{ numeric_array, .{ .name = "values", .type = .any }, .{ .name = "side", .type = .string, .optional = true } }, .any, &.{ "array.searchsorted(a, 3)", "array.searchsorted(a, b, \"right\")" }, searchsortedImpl);

fn interpolateSample(query: f64, knots: []const f64, samples: []const f64) f64 {
    if (std.math.isNan(query)) return query;
    const upper = insertionIndex(knots, query, false);
    if (upper == knots.len) return samples[samples.len - 1];
    if (upper == 0 or query == knots[upper]) return samples[upper];

    const left = knots[upper - 1];
    const right = knots[upper];
    const scale: f64 = if (std.math.isInf(right - left)) 0.5 else 1;
    const origin = left * scale;
    const weight = (query * scale - origin) / (right * scale - origin);
    return Tensor.linearInterpolate(samples[upper - 1], samples[upper], weight);
}

fn interpImpl(_: i32, args: [*]Value) Value {
    const queries = args[0].numericArrayOperand() orelse
        return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Interpolation queries must be numeric arrays or real scalars.", .{});
    const knots = args[1].as_tensor();
    const samples = args[2].as_tensor();
    if (knots.rank != 1 or samples.rank != 1 or knots.size() != samples.size())
        return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Interpolation requires rank-1 knots and samples of equal length.", .{});
    if (knots.size() == 0)
        return core.diagnosticError(error.EmptyCollection, "EMPTY_COLLECTION", "Interpolation requires at least one sample.", .{});
    for (knots.data, samples.data, 0..) |knot, sample, index| {
        if (!std.math.isFinite(knot) or (index != 0 and knot <= knots.data[index - 1]))
            return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Interpolation knots must be finite and strictly increasing.", .{});
        if (!std.math.isFinite(sample))
            return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Interpolation samples must be finite.", .{});
    }

    switch (queries) {
        .scalar => |query| return Value.init_double(interpolateSample(query, knots.data, samples.data)),
        .array => |values| {
            const result = Tensor.initChecked(values.shape) catch |err| return failure(err);
            for (values.data, result.data) |query, *element| {
                element.* = interpolateSample(query, knots.data, samples.data);
            }
            return Value.init_obj(@ptrCast(result));
        },
    }
}

const interp = core.DefineFunction("interp", "array", "Linearly interpolate sampled values at a scalar or array of queries, clamping outside the knot range.", &.{ .{ .name = "queries", .type = .any }, .{ .name = "knots", .type = .tensor }, .{ .name = "samples", .type = .tensor } }, .any, &.{"array.interp(x, knots, samples)"}, interpImpl);

const SetOperation = enum { join, intersection, difference, symmetric_difference };

fn mergeSet(comptime operation: SetOperation, left: []const f64, right: []const f64, output: ?[]f64) usize {
    var a: usize = 0;
    var b: usize = 0;
    var count: usize = 0;
    while (a < left.len or b < right.len) {
        const order: std.math.Order = if (b == right.len or (a < left.len and sortedNumericLess({}, left[a], right[b])))
            .lt
        else if (a == left.len or sortedNumericLess({}, right[b], left[a]))
            .gt
        else
            .eq;

        const include = switch (operation) {
            .join => true,
            .intersection => order == .eq,
            .difference => order == .lt,
            .symmetric_difference => order != .eq,
        };
        if (include) {
            const value = if (order == .gt) right[b] else left[a];
            if (output) |values| values[count] = if (value == 0) 0 else value;
            count += 1;
        }
        if (order != .gt) a = endOfValueRun(left, a);
        if (order != .lt) b = endOfValueRun(right, b);
    }
    return count;
}

fn booleanSet(source: *Tensor, buffer: *[2]f64) []const f64 {
    const true_count = source.countNonzero();
    var length: usize = 0;
    if (true_count < source.size()) {
        buffer[length] = 0;
        length += 1;
    }
    if (true_count > 0) {
        buffer[length] = 1;
        length += 1;
    }
    return buffer[0..length];
}

fn setOperation(comptime operation: SetOperation) type {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            const left = args[0].as_tensor();
            const right = args[1].as_tensor();
            if (left.dtype != right.dtype)
                return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Set operations require arrays with matching element types.", .{});

            if (left.dtype == .boolean) {
                var a: [2]f64 = undefined;
                var b: [2]f64 = undefined;
                var values: [2]f64 = undefined;
                const count = mergeSet(operation, booleanSet(left, &a), booleanSet(right, &b), &values);
                const result = Tensor.initTyped(&.{count}, .boolean) catch |err| return failure(err);
                for (result.mask_data, values[0..count]) |*element, value| element.* = value != 0;
                return Value.init_obj(@ptrCast(result));
            }

            const a = allocator().dupe(f64, left.data) catch |err| return failure(err);
            defer allocator().free(a);
            const b = allocator().dupe(f64, right.data) catch |err| return failure(err);
            defer allocator().free(b);
            std.mem.sort(f64, a, {}, sortedNumericLess);
            std.mem.sort(f64, b, {}, sortedNumericLess);

            const count = mergeSet(operation, a, b, null);
            const result = Tensor.initChecked(&.{count}) catch |err| return failure(err);
            _ = mergeSet(operation, a, b, result.data);
            return Value.init_obj(@ptrCast(result));
        }
    };
}

const union1d = core.DefineFunction("union1d", "array", "Return the sorted distinct values in either input.", array_pair, .array, &.{"array.union1d(a, b)"}, setOperation(.join).call);
const intersect1d = core.DefineFunction("intersect1d", "array", "Return the sorted distinct values common to both inputs.", array_pair, .array, &.{"array.intersect1d(a, b)"}, setOperation(.intersection).call);
const setdiff1d = core.DefineFunction("setdiff1d", "array", "Return the sorted distinct values present in the first input but absent in the second.", array_pair, .array, &.{"array.setdiff1d(a, b)"}, setOperation(.difference).call);
const setxor1d = core.DefineFunction("setxor1d", "array", "Return the sorted distinct values present in exactly one input.", array_pair, .array, &.{"array.setxor1d(a, b)"}, setOperation(.symmetric_difference).call);

fn emptyMean() Value {
    return core.diagnosticError(error.EmptyCollection, "EMPTY_COLLECTION", "Cannot compute the mean of an empty array or axis slice.", .{});
}

const zeros = core.DefineFunction("zeros", "array", "Create a zero-filled floating-point array.", &.{dimensions}, .tensor, &.{"array.zeros({2, 3})"}, zerosImpl);
const from_vector = core.DefineFunction("from_vector", "array", "Copy a vector into a rank-1 array.", &.{.{ .name = "vector", .type = .numeric_sequence }}, .tensor, &.{"array.from_vector({1, 2, 3})"}, fromVectorImpl);
const from_matrix = core.DefineFunction("from_matrix", "array", "Copy a matrix into a rank-2 array in row-major order.", &.{.{ .name = "matrix", .type = .object }}, .tensor, &.{}, fromMatrixImpl);
const shape_export = core.DefineFunction("shape", "array", "Return a rank-1 numeric array containing the dimensions.", &.{array}, .tensor, &.{}, shapeImpl);
const get = core.DefineFunction("get", "array", "Read a scalar using one zero-based index per axis. Negative indices count from the end.", &.{ array, indices }, .any, &.{"array.get(a, {0, -1})"}, getImpl);
const set = core.DefineFunction("set", "array", "Write a scalar using one index per axis.", &.{ array, indices, .{ .name = "value", .type = .any } }, .nil, &.{}, setImpl);
const reshape = core.DefineFunction("reshape", "array", "Copy an array into a new shape with the same number of elements.", &.{ array, dimensions }, .array, &.{"array.reshape(a, {2, 3})"}, reshapeImpl);

const slice = core.DefineFunction("slice", "array", "Copy a contiguous range along one axis.", &.{ array, .{ .name = "axis", .type = .int }, .{ .name = "range", .type = .any } }, .array, &.{"array.slice(a, 1, 0..2)"}, sliceImpl);
const transpose = core.DefineFunction("transpose", "array", "Copy an array with reordered axes. By default, reverse the axis order.", &.{ array, .{ .name = "order", .type = .numeric_sequence, .optional = true } }, .array, &.{"array.transpose(a, {1, 0})"}, transposeImpl);

const operands = &[_]ParamSpec{ .{ .name = "left", .type = .any }, .{ .name = "right", .type = .any } };
const reduction_params = &[_]ParamSpec{ numeric_array, .{ .name = "axis", .type = .int, .optional = true } };
const add = core.DefineFunction("add", "array", "Add broadcast-compatible arrays or an array and a scalar.", operands, .tensor, &.{"array.add(a, 2)"}, arithmetic(.add).call);
const subtract = core.DefineFunction("subtract", "array", "Subtract element by element, allowing a scalar on either side.", operands, .tensor, &.{"array.subtract(1, a)"}, arithmetic(.subtract).call);
const multiply = core.DefineFunction("multiply", "array", "Multiply element by element, allowing a scalar on either side.", operands, .tensor, &.{"array.multiply(a, b)"}, arithmetic(.multiply).call);
const divide = core.DefineFunction("divide", "array", "Divide element by element, allowing a scalar on either side.", operands, .tensor, &.{"array.divide(a, 2)"}, arithmetic(.divide).call);
const pow = core.DefineFunction("pow", "array", "Raise numeric bases to powers element by element, broadcasting both operands.", operands, .tensor, &.{"array.pow(a, 2)"}, arithmetic(.pow).call);
const minimum = core.DefineFunction("minimum", "array", "Choose the smaller of each pair of broadcast numeric values, propagating NaN.", operands, .tensor, &.{"array.minimum(a, b)"}, arithmetic(.minimum).call);
const maximum = core.DefineFunction("maximum", "array", "Choose the larger of each pair of broadcast numeric values, propagating NaN.", operands, .tensor, &.{"array.maximum(a, 0)"}, arithmetic(.maximum).call);
const abs = core.DefineFunction("abs", "array", "Return the absolute value of each element.", &.{numeric_array}, .tensor, &.{"array.abs(a)"}, unaryMath(.abs).call);
const sqrt = core.DefineFunction("sqrt", "array", "Return the square root of each element.", &.{numeric_array}, .tensor, &.{"array.sqrt(a)"}, unaryMath(.sqrt).call);
const exp = core.DefineFunction("exp", "array", "Return the exponential of each element.", &.{numeric_array}, .tensor, &.{"array.exp(a)"}, unaryMath(.exp).call);
const sigmoid = core.DefineFunction("sigmoid", "array", "Apply the logistic sigmoid to each element.", &.{numeric_array}, .tensor, &.{"array.sigmoid(a)"}, unaryMath(.sigmoid).call);
const softplus = core.DefineFunction("softplus", "array", "Compute log(1 + exp(x)) for each element without intermediate overflow.", &.{numeric_array}, .tensor, &.{"array.softplus(a)"}, unaryMath(.softplus).call);
const ln = core.DefineFunction("ln", "array", "Return the natural logarithm of each element.", &.{numeric_array}, .tensor, &.{"array.ln(a)"}, unaryMath(.ln).call);
const log2 = core.DefineFunction("log2", "array", "Return the base-2 logarithm of each element.", &.{numeric_array}, .tensor, &.{"array.log2(a)"}, unaryMath(.log2).call);
const log10 = core.DefineFunction("log10", "array", "Return the base-10 logarithm of each element.", &.{numeric_array}, .tensor, &.{"array.log10(a)"}, unaryMath(.log10).call);
const sin = core.DefineFunction("sin", "array", "Return the sine of each element in radians.", &.{numeric_array}, .tensor, &.{"array.sin(a)"}, unaryMath(.sin).call);
const cos = core.DefineFunction("cos", "array", "Return the cosine of each element in radians.", &.{numeric_array}, .tensor, &.{"array.cos(a)"}, unaryMath(.cos).call);
const tan = core.DefineFunction("tan", "array", "Return the tangent of each element in radians.", &.{numeric_array}, .tensor, &.{"array.tan(a)"}, unaryMath(.tan).call);
const floor = core.DefineFunction("floor", "array", "Round each element toward negative infinity.", &.{numeric_array}, .tensor, &.{"array.floor(a)"}, unaryMath(.floor).call);
const ceil = core.DefineFunction("ceil", "array", "Round each element toward positive infinity.", &.{numeric_array}, .tensor, &.{"array.ceil(a)"}, unaryMath(.ceil).call);
const round = core.DefineFunction("round", "array", "Round each element to the nearest integer value, with ties away from zero.", &.{numeric_array}, .tensor, &.{"array.round(a)"}, unaryMath(.round).call);
const isnan = core.DefineFunction("isnan", "array", "Return a Boolean mask of NaN elements.", &.{numeric_array}, .array, &.{"array.isnan(a)"}, numericPredicate(.isnan).call);
const isinf = core.DefineFunction("isinf", "array", "Return a Boolean mask of positive or negative infinity.", &.{numeric_array}, .array, &.{"array.isinf(a)"}, numericPredicate(.isinf).call);
const isfinite = core.DefineFunction("isfinite", "array", "Return a Boolean mask of finite elements.", &.{numeric_array}, .array, &.{"array.isfinite(a)"}, numericPredicate(.isfinite).call);
const sum = core.DefineFunction("sum", "array", "Sum all elements or reduce one axis.", reduction_params, .any, &.{"array.sum(a, 0)"}, reduction(.sum).call);
const prod = core.DefineFunction("prod", "array", "Multiply all elements or reduce one axis. An empty product is 1.", reduction_params, .any, &.{"array.prod(a, 0)"}, reduction(.prod).call);
const mean = core.DefineFunction("mean", "array", "Average all elements or reduce one axis.", reduction_params, .any, &.{"array.mean(a, -1)"}, reduction(.mean).call);

const equal = core.DefineFunction("equal", "array", "Compare numeric elements for equality.", operands, .array, &.{"array.equal(a, 0)"}, comparison(.equal).call);
const not_equal = core.DefineFunction("not_equal", "array", "Compare numeric elements for inequality.", operands, .array, &.{}, comparison(.not_equal).call);
const less = core.DefineFunction("less", "array", "Compare whether left numeric elements are smaller.", operands, .array, &.{}, comparison(.less).call);
const less_equal = core.DefineFunction("less_equal", "array", "Compare whether left numeric elements are smaller or equal.", operands, .array, &.{}, comparison(.less_equal).call);
const greater = core.DefineFunction("greater", "array", "Compare whether left numeric elements are larger.", operands, .array, &.{"array.greater(a, 3)"}, comparison(.greater).call);
const greater_equal = core.DefineFunction("greater_equal", "array", "Compare whether left numeric elements are larger or equal.", operands, .array, &.{}, comparison(.greater_equal).call);

const mask = ParamSpec{ .name = "mask", .type = .array };
const array_pair = &[_]ParamSpec{ .{ .name = "left", .type = .array }, .{ .name = "right", .type = .array } };
const select = core.DefineFunction("select", "array", "Copy elements selected by a same-shape Boolean mask into a rank-1 array.", &.{ array, mask }, .array, &.{"array.select(a, array.greater(a, 3))"}, selectImpl);
const where = core.DefineFunction("where", "array", "Choose values element by element from two broadcast-compatible branches using a Boolean mask.", &.{ mask, .{ .name = "when_true", .type = .any }, .{ .name = "when_false", .type = .any } }, .array, &.{"array.where(a > 0, a, 0)"}, whereImpl);
const logical_and = core.DefineFunction("logical_and", "array", "Combine two Boolean arrays using element-wise conjunction.", array_pair, .array, &.{}, logical(true).call);
const logical_or = core.DefineFunction("logical_or", "array", "Combine two Boolean arrays using element-wise disjunction.", array_pair, .array, &.{}, logical(false).call);
const logical_not = core.DefineFunction("logical_not", "array", "Invert the elements of a Boolean array.", &.{mask}, .array, &.{}, logicalNotImpl);

const matmul = core.DefineFunction("matmul", "array", "Multiply matrices and vectors, broadcasting leading batch dimensions.", vector_operands, .any, &.{"array.matmul(a, b)"}, matmulImpl);

const solve_triangular = core.DefineFunction("solve_triangular", "array", "Solve a triangular system with optional lower-triangle and unit-diagonal flags.", &.{ .{ .name = "coefficients", .type = .tensor }, .{ .name = "rhs", .type = .tensor }, .{ .name = "lower", .type = .bool, .optional = true }, .{ .name = "unit_diagonal", .type = .bool, .optional = true } }, .tensor, &.{"array.solve_triangular(a, b, true)"}, solveTriangularImpl);
const solve = core.DefineFunction("solve", "array", "Solve a square linear system with a vector or matrix right-hand side.", &.{ .{ .name = "coefficients", .type = .tensor }, .{ .name = "rhs", .type = .tensor } }, .tensor, &.{"array.solve(a, b)"}, solveImpl);

const qr_solve = core.DefineFunction("qr_solve", "array", "Solve a system or least-squares problem using the reduced factors returned by array.qr().", &.{ .{ .name = "factors", .type = .object }, .{ .name = "rhs", .type = .tensor } }, .tensor, &.{"array.qr_solve(array.qr(a), b)"}, qrSolveImpl);
const qr = core.DefineFunction("qr", "array", "Return the reduced QR factors as a pair (Q, R).", &.{numeric_array}, .object, &.{"array.qr(a)"}, qrImpl);
const least_squares = core.DefineFunction("least_squares", "array", "Fit a full-column-rank square or tall system using QR.", &.{ .{ .name = "coefficients", .type = .tensor }, .{ .name = "rhs", .type = .tensor } }, .tensor, &.{"array.least_squares(a, b)"}, leastSquaresImpl);

const cho_solve = core.DefineFunction("cho_solve", "array", "Solve a linear system using a previously computed lower Cholesky factor.", &.{ .{ .name = "lower", .type = .tensor }, .{ .name = "rhs", .type = .tensor } }, .tensor, &.{"array.cho_solve(array.cholesky(a), b)"}, choSolveImpl);
const cholesky = core.DefineFunction("cholesky", "array", "Return the lower Cholesky factor of a symmetric positive-definite array.", &.{numeric_array}, .tensor, &.{"array.cholesky(a)"}, choleskyImpl);

const lu = core.DefineFunction("lu", "array", "Return the named L, U, and P factors of a square array using partial pivoting.", &.{numeric_array}, .object, &.{"array.lu(a)"}, luImpl);

const lu_solve = core.DefineFunction("lu_solve", "array", "Solve a linear system using the L, U, and P factors returned by array.lu().", &.{ .{ .name = "factors", .type = .object }, .{ .name = "rhs", .type = .tensor } }, .tensor, &.{"array.lu_solve(array.lu(a), b)"}, luSolveImpl);
const svd = core.DefineFunction("svd", "array", "Return the reduced singular value decomposition as named U, S, and Vt factors.", &.{numeric_array}, .object, &.{"array.svd(a)"}, svdImpl);

const pinv = core.DefineFunction("pinv", "array", "Compute the Moore–Penrose pseudoinverse with an optional relative singular-value cutoff.", &.{ numeric_array, .{ .name = "rcond", .type = .number, .optional = true } }, .tensor, &.{"array.pinv(a)"}, pinvImpl);

const eigh = core.DefineFunction("eigh", "array", "Return the eigenvalues and orthonormal eigenvectors of a real symmetric array.", &.{numeric_array}, .object, &.{"array.eigh(a)"}, eighImpl);

const eye = core.DefineFunction("eye", "array", "Create a square identity array.", &.{.{ .name = "size", .type = .int }}, .tensor, &.{"array.eye(3)"}, eyeImpl);
const slogdet = core.DefineFunction("slogdet", "array", "Return the determinant sign and natural log of its absolute value as a pair.", &.{numeric_array}, .object, &.{"array.slogdet(a)"}, slogdetImpl);
const det = core.DefineFunction("det", "array", "Compute the determinant of a square numeric array.", &.{numeric_array}, .double, &.{"array.det(a)"}, determinantImpl);
const matrix_power = core.DefineFunction("matrix_power", "array", "Raise a square numeric matrix to an integer power using matrix multiplication.", &.{ numeric_array, .{ .name = "exponent", .type = .int } }, .tensor, &.{"array.matrix_power(a, -2)"}, matrixPowerImpl);
const inv = core.DefineFunction("inv", "array", "Invert a nonsingular square numeric array using partial pivoting.", &.{numeric_array}, .tensor, &.{"array.inv(a)"}, inverseImpl);

const full = core.DefineFunction("full", "array", "Create an array filled with a number or Boolean value, preserving its element type.", &.{ dimensions, .{ .name = "value", .type = .any } }, .array, &.{"array.full({2, 3}, false)"}, fullImpl);
const arange = core.DefineFunction("arange", "array", "Create a rank-1 grid with a fixed step and an exclusive stop. The one-argument form starts at zero.", &.{ .{ .name = "start_or_stop", .type = .number }, .{ .name = "stop", .type = .number, .optional = true }, .{ .name = "step", .type = .number, .optional = true } }, .tensor, &.{ "array.arange(5)", "array.arange(3, -1, -0.5)" }, arangeImpl);
const linspace = core.DefineFunction("linspace", "array", "Create equally spaced samples between finite bounds. Include the stop value by default.", &.{ .{ .name = "start", .type = .number }, .{ .name = "stop", .type = .number }, .{ .name = "count", .type = .int }, .{ .name = "endpoint", .type = .bool, .optional = true } }, .tensor, &.{"array.linspace(0, 1, 5)"}, linspaceImpl);
const ones = core.DefineFunction("ones", "array", "Create a numeric array filled with ones.", &.{dimensions}, .tensor, &.{"array.ones({2, 3})"}, fill(.constant).call);
const random_params = &[_]ParamSpec{ dimensions, .{ .name = "seed", .type = .int } };
const rand = core.DefineFunction("rand", "array", "Create an array of uniform random values with an explicit seed.", random_params, .tensor, &.{"array.rand({2, 3}, 42)"}, fill(.uniform).call);
const randn = core.DefineFunction("randn", "array", "Create an array of standard normal values with an explicit seed.", random_params, .tensor, &.{"array.randn({2, 3}, 42)"}, fill(.normal).call);
const flatten = core.DefineFunction("flatten", "array", "Copy an array into a rank-1 array in row-major order.", &.{array}, .array, &.{}, flattenImpl);
const expand_dims = core.DefineFunction("expand_dims", "array", "Copy an array with a new axis of length 1.", &.{ array, .{ .name = "axis", .type = .int } }, .array, &.{"array.expand_dims(a, -1)"}, expandDimsImpl);
const stack_all = core.DefineFunction("stack_all", "array", "Stack a nonempty linked list of equal-shaped arrays along a new axis.", &.{ .{ .name = "parts", .type = .object }, .{ .name = "axis", .type = .int, .optional = true } }, .array, &.{"array.stack_all(parts, -1)"}, stackAllImpl);
const stack = core.DefineFunction("stack", "array", "Join two equally shaped arrays along a new axis. The default axis is 0.", &.{ .{ .name = "left", .type = .array }, .{ .name = "right", .type = .array }, .{ .name = "axis", .type = .int, .optional = true } }, .array, &.{"array.stack(a, b, -1)"}, stackImpl);
const squeeze = core.DefineFunction("squeeze", "array", "Remove all length-one axes or one chosen axis. Return a scalar if none remain.", &.{ array, .{ .name = "axis", .type = .int, .optional = true } }, .any, &.{"array.squeeze(a, -1)"}, squeezeImpl);
const swapaxes = core.DefineFunction("swapaxes", "array", "Copy an array with two axes exchanged.", &.{ array, .{ .name = "axis_a", .type = .int }, .{ .name = "axis_b", .type = .int } }, .array, &.{"array.swapaxes(a, 0, -1)"}, swapAxesImpl);
const broadcast_to = core.DefineFunction("broadcast_to", "array", "Copy an array into a compatible shape using trailing-axis broadcasting.", &.{ array, dimensions }, .array, &.{"array.broadcast_to(a, {2, 3})"}, broadcastToImpl);
const repeat = core.DefineFunction("repeat", "array", "Repeat each element in flat order or each slice along one axis.", &.{ array, .{ .name = "count", .type = .int }, .{ .name = "axis", .type = .int, .optional = true } }, .array, &.{"array.repeat(a, 2, 0)"}, repeatImpl);
const flip = core.DefineFunction("flip", "array", "Reverse an axis. The default is the last axis.", &.{ array, .{ .name = "axis", .type = .int, .optional = true } }, .array, &.{"array.flip(a, 0)"}, flipImpl);
const concatenate_all = core.DefineFunction("concatenate_all", "array", "Join a nonempty linked list of arrays along one axis, defaulting to the first axis.", &.{ .{ .name = "parts", .type = .object }, .{ .name = "axis", .type = .int, .optional = true } }, .array, &.{"array.concatenate_all(parts, 1)"}, concatenateAllImpl);
const concatenate = core.DefineFunction("concatenate", "array", "Join two same-type arrays along one axis, defaulting to the first axis.", &.{ .{ .name = "left", .type = .array }, .{ .name = "right", .type = .array }, .{ .name = "axis", .type = .int, .optional = true } }, .array, &.{"array.concatenate(a, b, 1)"}, concatenateImpl);
const rank_export = core.DefineFunction("rank", "array", "Count singular values above the numerical floor and optional relative cutoff.", &.{ numeric_array, .{ .name = "rcond", .type = .number, .optional = true } }, .int, &.{}, rankImpl);
const cond = core.DefineFunction("cond", "array", "Return the 2-norm condition number of a numeric matrix.", &.{numeric_array}, .double, &.{}, conditionImpl);
const norm = core.DefineFunction("norm", "array", "Compute the Euclidean norm across an array or independently along one axis.", reduction_params, .any, &.{"array.norm(a, -1)"}, normReduction(false).call);
const rms = core.DefineFunction("rms", "array", "Compute root mean square across the array or along one axis.", reduction_params, .any, &.{"array.rms(a, -1)"}, normReduction(true).call);
const norm_fro = core.DefineFunction("norm_fro", "array", "Return the Frobenius norm of a numeric array.", &.{numeric_array}, .double, &.{}, frobeniusImpl);
const trace = core.DefineFunction("trace", "array", "Sum a diagonal over the last two axes, preserving any leading batch axes.", &.{ numeric_array, .{ .name = "offset", .type = .int, .optional = true } }, .any, &.{"array.trace(a, 1)"}, traceImpl);
const rref = core.DefineFunction("rref", "array", "Return the reduced row-echelon matrix and its zero-based pivot columns.", &.{numeric_array}, .object, &.{}, rrefImpl);

const to_vector = core.DefineFunction("to_vector", "array", "Copy a rank-1 numeric array into a growable rank-1 array.", &.{numeric_array}, .tensor, &.{"array.to_vector(a)"}, toVectorImpl);

fn toJsonImpl(_: i32, args: [*]Value) Value {
    const encoded = array_json.encode(allocator(), args[0].as_tensor()) catch |err| switch (err) {
        error.UnsupportedSerializationValue => return core.diagnosticError(error.UnsupportedSerializationValue, "UNSUPPORTED_SERIALIZATION_VALUE", "Array JSON requires finite numeric elements.", .{}),
        else => return failure(err),
    };
    defer allocator().free(encoded);
    return Value.init_obj(@ptrCast(objects.copyString(encoded.ptr, encoded.len)));
}

fn fromJsonImpl(_: i32, args: [*]Value) Value {
    const result = array_json.decode(allocator(), args[0].as_zstring()) catch |err| switch (err) {
        error.UnsupportedVersion => return core.diagnosticError(error.InvalidSerializedData, "INVALID_SERIALIZED_DATA", "Array JSON requires version 1.", .{}),
        error.InvalidSerializedData => return core.diagnosticError(error.InvalidSerializedData, "INVALID_SERIALIZED_DATA", "Invalid array JSON. Expected version, dtype, shape, and flat data matching the dtype.", .{}),
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "The number of JSON elements does not match the array shape.", .{}),
        error.NumberOutOfRange => return core.diagnosticError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Array JSON contains a number or shape outside the supported range.", .{}),
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

const to_json = core.DefineFunction("to_json", "array", "Encode a numeric or Boolean array as versioned JSON with its dtype and shape.", &.{array}, .string, &.{"array.to_json(a)"}, toJsonImpl);
const from_json = core.DefineFunction("from_json", "array", "Decode versioned array JSON, preserving the dtype and shape.", &.{.{ .name = "json", .type = .string }}, .array, &.{"array.from_json(text)"}, fromJsonImpl);

fn logicalReduction(comptime want_all: bool) type {
    return struct {
        fn call(argc: i32, args: [*]Value) Value {
            const source = args[0].as_tensor();
            if (source.dtype != .boolean) return maskFailure(error.TypeMismatch);
            if (argc == 2) {
                const requested = args[1].as_int();
                const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
                    return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
                if (source.rank > 1) {
                    const result = source.reduceMaskAxisChecked(axis, want_all) catch |err| return maskFailure(err);
                    return Value.init_obj(@ptrCast(result));
                }
            }
            for (source.mask_data) |selected| {
                if (selected != want_all) return Value.init_bool(!want_all);
            }
            return Value.init_bool(want_all);
        }
    };
}

fn countNonzeroImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    if (argc == 2) {
        const requested = args[1].as_int();
        const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
            return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
        if (source.rank > 1) {
            const result = source.countNonzeroAxisChecked(axis) catch |err| return failure(err);
            return Value.init_obj(@ptrCast(result));
        }
    }
    return Value.init_double(@floatFromInt(source.countNonzero()));
}

fn argwhereImpl(_: i32, args: [*]Value) Value {
    const result = args[0].as_tensor().argwhereChecked() catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

fn coordinateFailure(err: anyerror, rank: usize) Value {
    return switch (err) {
        error.TypeMismatch => core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Coordinate rows must be numeric.", .{}),
        error.DimensionMismatch => core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Expected a rank-2 coordinate array with {d} columns.", .{rank}),
        error.InvalidArgument => core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Coordinates must be finite integers.", .{}),
        error.IndexOutOfBounds => core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "A coordinate is outside its axis.", .{}),
        else => failure(err),
    };
}

fn gatherImpl(_: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const result = source.gatherChecked(args[1].as_tensor()) catch |err| return coordinateFailure(err, source.rank);
    return Value.init_obj(@ptrCast(result));
}

fn scatterImpl(_: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const values = valueChoice(args[2]) orelse return scatterValueTypeError();
    const result = source.scatterChecked(args[1].as_tensor(), values) catch |err| switch (err) {
        error.ScatterValueTypeMismatch => return scatterValueTypeError(),
        error.ScatterValueShapeMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Scatter values must be a rank-1 array with one element per coordinate row.", .{}),
        else => return coordinateFailure(err, source.rank),
    };
    return Value.init_obj(@ptrCast(result));
}

fn scatterValueTypeError() Value {
    return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Scatter values must match the source element type.", .{});
}

fn takeImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const requested = if (argc == 3) args[2].as_int() else 0;
    const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });

    const selection = args[1].numericSequence() orelse {
        if (args[1].is_obj_type(.OBJ_TENSOR) and args[1].as_tensor().dtype == .float)
            return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Take needs a rank-1 array of indices.", .{});
        return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Take indices must be a numeric vector or array.", .{});
    };

    const result = source.takeAxisChecked(axis, selection) catch |err| return coordinateFailure(err, source.rank);
    return Value.init_obj(@ptrCast(result));
}

fn takeAlongAxisImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const requested = if (argc == 3) args[2].as_int() else -1;
    const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });

    const result = source.takeAlongAxisChecked(args[1].as_tensor(), axis) catch |err| switch (err) {
        error.TypeMismatch => return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Take-along-axis indices must be numeric.", .{}),
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "The source and indices must have the same rank and broadcast outside the selected axis.", .{}),
        else => return coordinateFailure(err, source.rank),
    };
    return Value.init_obj(@ptrCast(result));
}

const take_along_axis = core.DefineFunction("take_along_axis", "array", "Copy elements using per-slice indices. Dimensions outside the selected axis broadcast. The default is the last axis.", &.{ array, .{ .name = "indices", .type = .array }, .{ .name = "axis", .type = .int, .optional = true } }, .array, &.{"array.take_along_axis(a, array.argsort(a))"}, takeAlongAxisImpl);

fn compressImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const requested = if (argc == 3) args[2].as_int() else 0;
    const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
    const result = source.compressAxisChecked(axis, args[1].as_tensor()) catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Compress needs a rank-1 mask with {d} elements for axis {d}.", .{ source.shape[axis], requested }),
        else => return maskFailure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

fn numericReduction(comptime operation: Tensor.NumericReduction) type {
    return struct {
        fn call(argc: i32, args: [*]Value) Value {
            const source = args[0].as_tensor();
            if (argc == 2) {
                const requested = args[1].as_int();
                const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
                    return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
                if (source.rank > 1) {
                    const result = source.numericReductionAxisChecked(axis, operation) catch |err| return reductionFailure(err, operation);
                    return Value.init_obj(@ptrCast(result));
                }
            }
            const result = source.numericReductionChecked(operation) catch |err| return reductionFailure(err, operation);
            return Value.init_double(result);
        }
    };
}

fn reductionFailure(err: anyerror, comptime operation: Tensor.NumericReduction) Value {
    if ((operation == .nanargmin or operation == .nanargmax) and err == error.EmptyCollection)
        return core.diagnosticError(error.EmptyCollection, "EMPTY_COLLECTION", "A NaN-aware index reduction requires at least one non-NaN value per slice.", .{});
    return numericReductionFailure(err);
}

fn numericReductionFailure(err: anyerror) Value {
    return switch (err) {
        error.EmptyCollection => core.diagnosticError(error.EmptyCollection, "EMPTY_COLLECTION", "This reduction requires at least one element in each reduced slice.", .{}),
        error.TypeMismatch => core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "This reduction requires a numeric array.", .{}),
        else => failure(err),
    };
}

const min_export = core.DefineFunction("min", "array", "Find the minimum numeric value across the array or along one axis.", reduction_params, .any, &.{"array.min(a, 0)"}, numericReduction(.min).call);
const max_export = core.DefineFunction("max", "array", "Find the maximum numeric value across the array or along one axis.", reduction_params, .any, &.{"array.max(a)"}, numericReduction(.max).call);
const argmin = core.DefineFunction("argmin", "array", "Find the zero-based index of the first minimum, in flattened order or along one axis.", reduction_params, .any, &.{"array.argmin(a, -1)"}, numericReduction(.argmin).call);
const argmax = core.DefineFunction("argmax", "array", "Find the zero-based index of the first maximum, in flattened order or along one axis.", reduction_params, .any, &.{"array.argmax(a, 0)"}, numericReduction(.argmax).call);

const nansum = core.DefineFunction("nansum", "array", "Sum numeric values while skipping NaN, across the array or along an axis.", reduction_params, .any, &.{"array.nansum(a, 0)"}, numericReduction(.nansum).call);
const nanmean = core.DefineFunction("nanmean", "array", "Average non-NaN values across the array or along an axis.", reduction_params, .any, &.{"array.nanmean(a, -1)"}, numericReduction(.nanmean).call);
const nanargmin = core.DefineFunction("nanargmin", "array", "Find the zero-based index of the first minimum while skipping NaNs.", reduction_params, .any, &.{"array.nanargmin(a, -1)"}, numericReduction(.nanargmin).call);
const nanargmax = core.DefineFunction("nanargmax", "array", "Find the zero-based index of the first maximum while skipping NaNs.", reduction_params, .any, &.{"array.nanargmax(a, -1)"}, numericReduction(.nanargmax).call);
const nanmin = core.DefineFunction("nanmin", "array", "Find the minimum while skipping NaN, across the array or along an axis.", reduction_params, .any, &.{"array.nanmin(a, 0)"}, numericReduction(.nanmin).call);
const nanmax = core.DefineFunction("nanmax", "array", "Find the maximum while skipping NaN, across the array or along an axis.", reduction_params, .any, &.{"array.nanmax(a, 0)"}, numericReduction(.nanmax).call);

const nanvar = core.DefineFunction("nanvar", "array", "Compute population variance while skipping NaN, across the array or along an axis.", reduction_params, .any, &.{"array.nanvar(a, 0)"}, numericReduction(.nanvar).call);
const nanstd = core.DefineFunction("nanstd", "array", "Compute population standard deviation while skipping NaN, across the array or along an axis.", reduction_params, .any, &.{"array.nanstd(a, -1)"}, numericReduction(.nanstd).call);

fn nanToNumImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const nan = if (argc >= 2) args[1].as_num_double() else 0;
    const positive = if (argc >= 3) args[2].as_num_double() else std.math.floatMax(f64);
    const negative = if (argc >= 4) args[3].as_num_double() else -std.math.floatMax(f64);
    const result = Tensor.initChecked(source.shape) catch |err| return failure(err);
    for (source.data, result.data) |value, *element| {
        element.* = if (std.math.isNan(value))
            nan
        else if (value == std.math.inf(f64))
            positive
        else if (value == -std.math.inf(f64))
            negative
        else
            value;
    }
    return Value.init_obj(@ptrCast(result));
}

const nan_to_num = core.DefineFunction("nan_to_num", "array", "Copy an array, substituting NaN and signed infinities. Defaults to 0 and the largest finite magnitudes.", &.{ numeric_array, .{ .name = "nan", .type = .number, .optional = true }, .{ .name = "posinf", .type = .number, .optional = true }, .{ .name = "neginf", .type = .number, .optional = true } }, .tensor, &.{"array.nan_to_num(a, 0, 1, -1)"}, nanToNumImpl);

const variance = core.DefineFunction("variance", "array", "Compute population variance across the array or along one axis.", reduction_params, .any, &.{"array.variance(a, 0)"}, numericReduction(.variance).call);
const sample_variance = core.DefineFunction("sample_variance", "array", "Compute sample variance using n minus one, across the array or along an axis.", reduction_params, .any, &.{"array.sample_variance(a, 0)"}, numericReduction(.sample_variance).call);
const sample_stddev = core.DefineFunction("sample_stddev", "array", "Compute sample standard deviation using n minus one, across the array or along an axis.", reduction_params, .any, &.{"array.sample_stddev(a, -1)"}, numericReduction(.sample_stddev).call);
const stddev = core.DefineFunction("stddev", "array", "Compute population standard deviation across the array or along one axis.", reduction_params, .any, &.{"array.stddev(a, -1)"}, numericReduction(.stddev).call);

const logsumexp = core.DefineFunction("logsumexp", "array", "Compute the natural logarithm of the sum of exponentials across the array or along one axis.", reduction_params, .any, &.{"array.logsumexp(a, -1)"}, numericReduction(.logsumexp).call);

fn zscoreImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const requested = if (argc == 2) args[1].as_int() else -1;
    const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
    const result = source.zscoreChecked(axis) catch |err| return numericReductionFailure(err);
    return Value.init_obj(@ptrCast(result));
}

const zscore = core.DefineFunction("zscore", "array", "Standardize each slice using its mean and population standard deviation. Defaults to the last axis.", reduction_params, .tensor, &.{"array.zscore(a, -1)"}, zscoreImpl);

fn softmaxOperation(comptime logarithmic: bool) type {
    return struct {
        fn call(argc: i32, args: [*]Value) Value {
            const source = args[0].as_tensor();
            const requested = if (argc == 2) args[1].as_int() else -1;
            const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
                return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
            const result = source.softmaxChecked(axis, logarithmic) catch |err| return numericReductionFailure(err);
            return Value.init_obj(@ptrCast(result));
        }
    };
}

const softmax = core.DefineFunction("softmax", "array", "Normalize exponentials along an axis, defaulting to the last axis.", reduction_params, .tensor, &.{"array.softmax(a, 1)"}, softmaxOperation(false).call);
const log_softmax = core.DefineFunction("log_softmax", "array", "Compute log probabilities along an axis directly in log space. Defaults to the last axis.", reduction_params, .tensor, &.{"array.log_softmax(a, 1)"}, softmaxOperation(true).call);

fn orderedReduction(comptime statistic: enum { median, quantile, percentile, mode, iqr, median_abs_deviation, nanmedian, nanquantile }) type {
    return struct {
        fn call(argc: i32, args: [*]Value) Value {
            const source = args[0].as_tensor();
            const has_fraction = statistic == .quantile or statistic == .percentile or statistic == .nanquantile;
            const fraction = if (has_fraction) args[1].as_num_double() else 0.5;
            if (statistic == .percentile and (!std.math.isFinite(fraction) or fraction < 0 or fraction > 100))
                return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Percentile must be a finite number from 0 to 100.", .{});
            const q = if (statistic == .percentile) fraction / 100 else fraction;
            const selection: Tensor.OrderedStatistic = switch (statistic) {
                .mode => .mode,
                .median => .median,
                .iqr => .iqr,
                .nanmedian, .nanquantile => .{ .nanquantile = q },
                .median_abs_deviation => .median_abs_deviation,
                else => .{ .quantile = q },
            };
            const axis_arg = if (has_fraction) 2 else 1;
            if (argc > axis_arg) {
                const requested = args[axis_arg].as_int();
                const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
                    return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
                if (source.rank > 1) {
                    const result = source.orderedStatisticAxisChecked(axis, selection) catch |err| return quantileFailure(err);
                    return Value.init_obj(@ptrCast(result));
                }
            }
            const result = source.orderedStatisticChecked(selection) catch |err| return quantileFailure(err);
            return Value.init_double(result);
        }
    };
}

fn quantileFailure(err: anyerror) Value {
    return switch (err) {
        error.InvalidArgument => core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Quantile must be a finite number from 0 to 1.", .{}),
        else => numericReductionFailure(err),
    };
}

const mode = core.DefineFunction("mode", "array", "Return the most frequent value across the array or along one axis. Ties choose the smallest value.", reduction_params, .any, &.{"array.mode(a, 0)"}, orderedReduction(.mode).call);
const ptp = core.DefineFunction("ptp", "array", "Return maximum minus minimum across an array or along one axis.", reduction_params, .any, &.{"array.ptp(a, -1)"}, numericReduction(.ptp).call);
const iqr = core.DefineFunction("iqr", "array", "Return the 75th percentile minus the 25th percentile across an array or along one axis.", reduction_params, .any, &.{"array.iqr(a, -1)"}, orderedReduction(.iqr).call);
const median_abs_deviation = core.DefineFunction("median_abs_deviation", "array", "Return the median absolute distance from the median, across the array or along an axis.", reduction_params, .any, &.{"array.median_abs_deviation(a, -1)"}, orderedReduction(.median_abs_deviation).call);
const nanmedian = core.DefineFunction("nanmedian", "array", "Compute the median while skipping NaN values.", reduction_params, .any, &.{"array.nanmedian(a, -1)"}, orderedReduction(.nanmedian).call);
const nanquantile = core.DefineFunction("nanquantile", "array", "Compute a linearly interpolated quantile while skipping NaN values.", &.{ numeric_array, .{ .name = "q", .type = .number }, .{ .name = "axis", .type = .int, .optional = true } }, .any, &.{"array.nanquantile(a, 0.25, -1)"}, orderedReduction(.nanquantile).call);
const median = core.DefineFunction("median", "array", "Compute the median across the array or along one axis.", reduction_params, .any, &.{"array.median(a, 0)"}, orderedReduction(.median).call);
const quantile = core.DefineFunction("quantile", "array", "Compute a quantile from 0 to 1 with linear interpolation, across the array or along one axis.", &.{ numeric_array, .{ .name = "q", .type = .number }, .{ .name = "axis", .type = .int, .optional = true } }, .any, &.{"array.quantile(a, 0.25, -1)"}, orderedReduction(.quantile).call);

const percentile = core.DefineFunction("percentile", "array", "Compute a percentile from 0 to 100 with linear interpolation, across the array or along one axis.", &.{ numeric_array, .{ .name = "p", .type = .number }, .{ .name = "axis", .type = .int, .optional = true } }, .any, &.{"array.percentile(a, 90, -1)"}, orderedReduction(.percentile).call);

fn histogramImpl(_: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const bins = args[1].as_int();
    if (bins <= 0)
        return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Histogram requires a positive number of bins.", .{});
    if (source.data.len == 0)
        return core.diagnosticError(error.EmptyCollection, "EMPTY_COLLECTION", "Histogram requires at least one value.", .{});

    const count: usize = @intCast(bins);
    const histogram_plan = Tensor.Histogram.init(source.data, count, false) catch |err| switch (err) {
        error.NonFiniteValue => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Histogram requires finite values.", .{}),
        error.NumberOutOfRange => unreachable,
    };
    const result = Tensor.initChecked(&.{count}) catch |err| return failure(err);
    histogram_plan.count(source.data, result.data, false);
    return Value.init_obj(@ptrCast(result));
}

const histogram = core.DefineFunction("histogram", "array", "Count all values in equal-width bins spanning the finite minimum and maximum.", &.{ numeric_array, .{ .name = "bins", .type = .int } }, .tensor, &.{"array.histogram(a, 10)"}, histogramImpl);

fn bincountImpl(argc: i32, args: [*]Value) Value {
    const labels = args[0].as_tensor();
    if (labels.rank != 1)
        return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Bincount requires a rank-1 label array.", .{});

    const requested = if (argc >= 2) args[1].as_int() else 0;
    if (requested < 0)
        return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Bincount minimum length must be nonnegative.", .{});
    const weights = if (argc == 3) args[2].as_tensor() else null;
    if (weights) |values| {
        if (values.rank != 1 or values.size() != labels.size())
            return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Bincount weights must be a rank-1 array matching the number of labels.", .{});
        for (values.data) |value| {
            if (!std.math.isFinite(value))
                return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Bincount weights must be finite.", .{});
        }
    }
    var count: usize = @intCast(requested);
    for (labels.data) |label| {
        if (!std.math.isFinite(label) or label < 0 or @trunc(label) != label)
            return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Bincount labels must be finite nonnegative integers.", .{});
        if (label >= @as(f64, @floatFromInt(std.math.maxInt(i32))))
            return core.diagnosticError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Bincount label exceeds the supported bin range.", .{});
        count = @max(count, @as(usize, @intFromFloat(label)) + 1);
    }
    const result = Tensor.initChecked(&.{count}) catch |err| return failure(err);
    if (weights) |values| {
        for (labels.data, values.data) |label, weight| result.data[@intFromFloat(label)] += weight;
    } else {
        for (labels.data) |label| result.data[@intFromFloat(label)] += 1;
    }
    return Value.init_obj(@ptrCast(result));
}

fn histogramEdgesImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const edges = args[1].as_tensor();
    if (edges.rank != 1)
        return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Histogram edges must be a rank-1 array.", .{});
    if (edges.size() < 2)
        return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Histogram requires at least two bin edges.", .{});
    for (edges.data, 0..) |edge, index| {
        if (!std.math.isFinite(edge) or (index != 0 and edge <= edges.data[index - 1]))
            return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Histogram edges must be finite and strictly increasing.", .{});
    }

    const weights = if (argc == 3) args[2].as_tensor() else null;
    if (weights) |values| {
        if (!std.mem.eql(usize, source.shape, values.shape))
            return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Histogram weights must match the input shape.", .{});
        for (values.data) |weight| {
            if (!std.math.isFinite(weight))
                return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Histogram weights must be finite.", .{});
        }
    }

    const result = Tensor.initChecked(&.{edges.size() - 1}) catch |err| return failure(err);
    for (source.data, 0..) |value, index| {
        if (!std.math.isFinite(value))
            return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Histogram requires finite values.", .{});
        if (value < edges.data[0] or value > edges.data[edges.size() - 1]) continue;
        const insertion = insertionIndex(edges.data, value, true);
        result.data[@min(insertion - 1, result.size() - 1)] += if (weights) |values| values.data[index] else 1;
    }
    return Value.init_obj(@ptrCast(result));
}

fn oneHotImpl(_: i32, args: [*]Value) Value {
    const count = args[1].as_int();
    if (count <= 0)
        return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "One-hot encoding requires a positive class count.", .{});
    const source = args[0].as_tensor();
    const result = source.oneHotChecked(@intCast(count)) catch |err| switch (err) {
        error.IndexOutOfBounds => return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "One-hot labels must be between 0 and {d}.", .{count - 1}),
        error.InvalidArgument => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "One-hot labels must be finite integers.", .{}),
        else => return numericReductionFailure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

fn confusionMatrixImpl(_: i32, args: [*]Value) Value {
    const classes = args[2].as_int();
    if (classes <= 0)
        return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Confusion matrix requires a positive class count.", .{});

    const result = Tensor.confusionMatrixChecked(args[0].as_tensor(), args[1].as_tensor(), @intCast(classes)) catch |err| switch (err) {
        error.DimensionMismatch => return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Actual and predicted label arrays must have the same shape.", .{}),
        error.IndexOutOfBounds => return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Class labels must be between 0 and {d}.", .{classes - 1}),
        error.InvalidArgument => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Class labels must be finite integers.", .{}),
        else => return numericReductionFailure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

const confusion_matrix = core.DefineFunction("confusion_matrix", "array", "Count paired labels with actual classes on rows and predicted classes on columns.", &.{ .{ .name = "actual", .type = .tensor }, .{ .name = "predicted", .type = .tensor }, .{ .name = "classes", .type = .int } }, .tensor, &.{"array.confusion_matrix(actual, predicted, 3)"}, confusionMatrixImpl);
const one_hot = core.DefineFunction("one_hot", "array", "Encode integer labels on a new trailing class axis.", &.{ numeric_array, .{ .name = "classes", .type = .int } }, .tensor, &.{"array.one_hot(labels, 3)"}, oneHotImpl);
const bincount = core.DefineFunction("bincount", "array", "Count labels or sum their weights, with an optional minimum output length.", &.{ numeric_array, .{ .name = "minlength", .type = .int, .optional = true }, .{ .name = "weights", .type = .tensor, .optional = true } }, .tensor, &.{ "array.bincount(a, 5)", "array.bincount(a, 0, weights)" }, bincountImpl);
const histogram_edges = core.DefineFunction("histogram_edges", "array", "Count values or sum their weights in bins defined by strictly increasing edges.", &.{ numeric_array, .{ .name = "edges", .type = .tensor }, .{ .name = "weights", .type = .tensor, .optional = true } }, .tensor, &.{"array.histogram_edges(a, array.from_vector({0, 1, 3, 10}))"}, histogramEdgesImpl);

fn signalOverlap(comptime cross_correlation: bool) type {
    return struct {
        fn call(argc: i32, args: [*]Value) Value {
            const left = args[0].as_tensor();
            const right = args[1].as_tensor();
            const operation = if (cross_correlation) "Cross-correlation" else "Convolution";
            if (left.rank != 1 or right.rank != 1)
                return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "{s} requires two rank-1 arrays.", .{operation});
            if (left.size() == 0 or right.size() == 0)
                return core.diagnosticError(error.EmptyCollection, "EMPTY_COLLECTION", "{s} requires two nonempty arrays.", .{operation});

            const output_mode = if (argc == 3) args[2].as_zstring() else "full";
            const keep_order = cross_correlation or left.size() >= right.size();
            const signal = if (keep_order) left.data else right.data;
            const kernel = if (keep_order) right.data else left.data;
            const tail = kernel.len - 1;
            const shorter = @min(signal.len, kernel.len);
            const longer = @max(signal.len, kernel.len);
            const start, const length = if (std.mem.eql(u8, output_mode, "full"))
                .{ @as(usize, 0), std.math.add(usize, signal.len, tail) catch return failure(error.NumberOutOfRange) }
            else if (std.mem.eql(u8, output_mode, "same"))
                .{ tail / 2, signal.len }
            else if (std.mem.eql(u8, output_mode, "valid"))
                .{ shorter - 1, longer - shorter + 1 }
            else
                return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "{s} mode must be full, same, or valid.", .{operation});

            const result = Tensor.initChecked(&.{length}) catch |err| return failure(err);
            for (result.data, start..) |*element, index| {
                const begin = index -| (signal.len - 1);
                const end = @min(index, tail) + 1;
                var total: f64 = 0;
                for (begin..end) |k| total += signal[index - k] * kernel[if (cross_correlation) tail - k else k];
                element.* = total;
            }
            return Value.init_obj(@ptrCast(result));
        }
    };
}

const signal_params = &[_]ParamSpec{ .{ .name = "signal", .type = .tensor }, .{ .name = "kernel", .type = .tensor }, .{ .name = "mode", .type = .string, .optional = true } };
const convolve = core.DefineFunction("convolve", "array", "Compute discrete linear convolution of two numeric vectors in full, same, or valid mode.", signal_params, .tensor, &.{"array.convolve(a, b)"}, signalOverlap(false).call);
const correlate = core.DefineFunction("correlate", "array", "Compute lagged cross-correlation of two numeric vectors in full, same, or valid mode.", signal_params, .tensor, &.{"array.correlate(a, b)"}, signalOverlap(true).call);

fn slidingWindowImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const requested = if (argc == 3) args[2].as_int() else -1;
    const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
    const window = args[1].as_int();
    if (window <= 0 or @as(usize, @intCast(window)) > source.shape[axis])
        return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Window length must be between 1 and the axis length {d}.", .{source.shape[axis]});

    const result = source.slidingWindowChecked(@intCast(window), axis) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

const sliding_window = core.DefineFunction("sliding_window", "array", "Copy overlapping windows along an axis, storing window contents on a new last axis.", &.{ array, .{ .name = "window", .type = .int }, .{ .name = "axis", .type = .int, .optional = true } }, .array, &.{"array.sliding_window(a, 3)"}, slidingWindowImpl);

fn movingAverageImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const requested = if (argc == 3) args[2].as_int() else -1;
    const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
    const window = args[1].as_int();
    if (window <= 0 or @as(usize, @intCast(window)) > source.shape[axis])
        return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "The moving average window must be between 1 and the axis length {d}.", .{source.shape[axis]});

    const result = source.movingAverageChecked(@intCast(window), axis) catch |err| switch (err) {
        error.NonFiniteValue => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Moving averages require finite values.", .{}),
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

const moving_average = core.DefineFunction("moving_average", "array", "Return the averages of each complete sliding window along an axis. The default is the last axis.", &.{ numeric_array, .{ .name = "window", .type = .int }, .{ .name = "axis", .type = .int, .optional = true } }, .tensor, &.{"array.moving_average(a, 3, -1)"}, movingAverageImpl);

fn sampleGrid(argc: i32, args: [*]Value) ?Tensor.SampleGrid {
    if (argc == 1) return .{ .spacing = 1 };
    const operand = args[1].numericArrayOperand() orelse return null;
    return switch (operand) {
        .scalar => |step| .{ .spacing = step },
        .array => |points| .{ .coordinates = points },
    };
}

fn integrateTrapezoids(comptime running_integral: bool) type {
    return struct {
        fn call(argc: i32, args: [*]Value) Value {
            const source = args[0].as_tensor();
            const requested = if (argc == 3) args[2].as_int() else -1;
            const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
                return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
            const grid = sampleGrid(argc, args) orelse return integrationFailure(error.TypeMismatch);
            if (!running_integral and source.rank == 1) {
                const result = source.trapezoidChecked(grid) catch |err| return integrationFailure(err);
                return Value.init_double(result);
            }
            const result = source.trapezoidAxisChecked(axis, grid, running_integral) catch |err| return integrationFailure(err);
            return Value.init_obj(@ptrCast(result));
        }
    };
}

fn integrationFailure(err: anyerror) Value {
    return switch (err) {
        error.TypeMismatch => core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "This operation requires numeric samples and a numeric spacing or coordinate array.", .{}),
        error.DimensionMismatch => core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Coordinates must be rank 1 and match the selected axis length.", .{}),
        error.InvalidArgument => core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Spacing and coordinates must be finite.", .{}),
        else => return failure(err),
    };
}

const integration_params = &[_]ParamSpec{ numeric_array, .{ .name = "grid", .type = .any, .optional = true }, .{ .name = "axis", .type = .int, .optional = true } };
const trapezoid = core.DefineFunction("trapezoid", "array", "Integrate samples with the trapezoidal rule, reducing the selected axis.", integration_params, .any, &.{"array.trapezoid(y, x, -1)"}, integrateTrapezoids(false).call);
const cumulative_trapezoid = core.DefineFunction("cumulative_trapezoid", "array", "Integrate samples cumulatively with one output per interval along the selected axis.", integration_params, .tensor, &.{"array.cumulative_trapezoid(y, x, -1)"}, integrateTrapezoids(true).call);

fn gradientImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const requested = if (argc == 3) args[2].as_int() else -1;
    const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
    const grid = sampleGrid(argc, args) orelse return integrationFailure(error.TypeMismatch);
    const result = source.gradientChecked(grid, axis) catch |err| switch (err) {
        error.TooFewSamples => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Gradient requires at least two samples on the selected axis.", .{}),
        error.InvalidGridOrder => return core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Gradient requires a nonzero spacing or strictly monotonic coordinates.", .{}),
        else => return integrationFailure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

const gradient = core.DefineFunction("gradient", "array", "Estimate derivatives along an axis using central differences and one-sided endpoint differences.", integration_params, .tensor, &.{"array.gradient(y, x, -1)"}, gradientImpl);

fn diffImpl(argc: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const requested = if (argc == 2) args[1].as_int() else -1;
    const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
    const result = source.diffAxisChecked(axis) catch |err| switch (err) {
        error.TypeMismatch => return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Differences require a numeric array.", .{}),
        error.IndexOutOfBounds => return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "The difference axis is out of bounds.", .{}),
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

const diff = core.DefineFunction("diff", "array", "Subtract consecutive elements along an axis. The default is the last axis.", reduction_params, .tensor, &.{"array.diff(a, 0)"}, diffImpl);

fn cumulative(comptime operation: Tensor.CumulativeOperation, comptime skip_nan: bool) type {
    return struct {
        fn call(argc: i32, args: [*]Value) Value {
            const source = args[0].as_tensor();
            var axis: ?usize = null;
            if (argc == 2) {
                const requested = args[1].as_int();
                axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
                    return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
            }
            const result = source.cumulativeChecked(axis, operation, skip_nan) catch |err| switch (err) {
                error.TypeMismatch => return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Cumulative operations require a numeric array.", .{}),
                error.IndexOutOfBounds => return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "The cumulative axis is out of bounds.", .{}),
                else => return failure(err),
            };
            return Value.init_obj(@ptrCast(result));
        }
    };
}

const cumsum = core.DefineFunction("cumsum", "array", "Return running sums in flattened row-major order or independently along one axis.", reduction_params, .tensor, &.{"array.cumsum(a, 0)"}, cumulative(.sum, false).call);
const cummin = core.DefineFunction("cummin", "array", "Return running minima in flat order or independently along an axis.", reduction_params, .tensor, &.{"array.cummin(a, -1)"}, cumulative(.minimum, false).call);
const cummax = core.DefineFunction("cummax", "array", "Return running maxima in flat order or independently along an axis.", reduction_params, .tensor, &.{"array.cummax(a, -1)"}, cumulative(.maximum, false).call);
const nancumsum = core.DefineFunction("nancumsum", "array", "Return running sums while skipping NaN values.", reduction_params, .tensor, &.{"array.nancumsum(a, -1)"}, cumulative(.sum, true).call);
const nancumprod = core.DefineFunction("nancumprod", "array", "Return running products while skipping NaN values.", reduction_params, .tensor, &.{"array.nancumprod(a, -1)"}, cumulative(.product, true).call);
const cumprod = core.DefineFunction("cumprod", "array", "Return running products in flattened row-major order or independently along one axis.", reduction_params, .tensor, &.{"array.cumprod(a, -1)"}, cumulative(.product, false).call);

fn sortAlongAxis(comptime return_indices: bool) type {
    return struct {
        fn call(argc: i32, args: [*]Value) Value {
            const source = args[0].as_tensor();
            const requested = if (argc == 2) args[1].as_int() else -1;
            const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
                return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
            const result = source.sortAxisChecked(axis, return_indices) catch |err| switch (err) {
                error.TypeMismatch => return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Sorting requires a numeric array.", .{}),
                else => return failure(err),
            };
            return Value.init_obj(@ptrCast(result));
        }
    };
}

const sort_params = &[_]ParamSpec{ numeric_array, .{ .name = "axis", .type = .int, .optional = true } };
const sort = core.DefineFunction("sort", "array", "Return a stable ascending copy along one axis. The default is the last axis, and NaNs come last.", sort_params, .tensor, &.{"array.sort(a)"}, sortAlongAxis(false).call);
const argsort = core.DefineFunction("argsort", "array", "Return zero-based indices for stable ascending order along one axis. The default is the last axis.", sort_params, .tensor, &.{"array.argsort(a, 0)"}, sortAlongAxis(true).call);
const compress = core.DefineFunction("compress", "array", "Copy slices along an axis where a rank-1 Boolean mask is true. The default axis is 0.", &.{ array, mask, .{ .name = "axis", .type = .int, .optional = true } }, .array, &.{"array.compress(a, array.any(a > 10, 1))"}, compressImpl);
const take = core.DefineFunction("take", "array", "Copy slices at the given indices along an axis, preserving index order. The default axis is 0.", &.{ array, .{ .name = "indices", .type = .any }, .{ .name = "axis", .type = .int, .optional = true } }, .array, &.{"array.take(a, {2, 0}, 1)"}, takeImpl);
const scatter = core.DefineFunction("scatter", "array", "Return a copy with values written in coordinate row order. Repeated coordinates keep the last value.", &.{ array, .{ .name = "coordinates", .type = .array }, .{ .name = "values", .type = .any } }, .array, &.{"array.scatter(a, array.argwhere(a > 10), 10)"}, scatterImpl);
const gather = core.DefineFunction("gather", "array", "Copy one element per coordinate row into a rank-1 array, preserving the source dtype.", &.{ array, .{ .name = "coordinates", .type = .array } }, .array, &.{"array.gather(a, array.argwhere(a > 10))"}, gatherImpl);
const argwhere = core.DefineFunction("argwhere", "array", "Return one row of zero-based coordinates per nonzero number or true mask element, in row-major order.", &.{array}, .tensor, &.{"array.argwhere(a > 10)"}, argwhereImpl);
const count_nonzero = core.DefineFunction("count_nonzero", "array", "Count nonzero numbers or true mask elements, across the whole array or along one axis.", &.{ array, .{ .name = "axis", .type = .int, .optional = true } }, .any, &.{"array.count_nonzero(a > 10, 1)"}, countNonzeroImpl);

const mask_reduction_params = &[_]ParamSpec{ mask, .{ .name = "axis", .type = .int, .optional = true } };
const any = core.DefineFunction("any", "array", "Check whether any Boolean element is true, across the whole array or along one axis.", mask_reduction_params, .any, &.{"array.any(a > 10, 0)"}, logicalReduction(false).call);
const all = core.DefineFunction("all", "array", "Check whether all Boolean elements are true, across the whole array or along one axis.", mask_reduction_params, .any, &.{"array.all(a > 0, -1)"}, logicalReduction(true).call);

pub fn register() !void {
    try core.getGlobalRegistry().registerExports("array", .{ growable, row_view, zeros, from_vector, from_matrix, shape_export, get, set, reshape, slice, transpose, add, subtract, multiply, divide, pow, minimum, maximum, clip, lerp, abs, sqrt, exp, sigmoid, softplus, ln, log2, log10, sin, cos, tan, floor, ceil, round, isnan, isinf, isfinite, sum, prod, mean, weighted_mean, equal, not_equal, less, less_equal, greater, greater_equal, select, where, logical_and, logical_or, logical_not, outer, inner, vdot, kron, tensordot, diagonal, diag, tril, triu, dot, cross, distance, magnitude, normalize, angle_between, cosine_similarity, project, reject, covariance, sample_covariance, covariance_matrix, correlation, correlation_matrix, matmul, solve, solve_triangular, qr, qr_solve, least_squares, cholesky, cho_solve, lu, lu_solve, svd, pinv, eigh, eye, det, slogdet, inv, matrix_power, full, arange, linspace, meshgrid, ones, rand, randn, flatten, concatenate, concatenate_all, expand_dims, stack, stack_all, unstack, block_diag, squeeze, swapaxes, moveaxis, roll, pad, broadcast_to, tile, split, array_split, split_at, repeat, flip, rank_export, cond, norm, rms, norm_fro, trace, rref, to_vector, to_json, from_json, any, all, count_nonzero, argwhere, gather, scatter, take, compress, sort, argsort, take_along_axis, min_export, max_export, argmin, argmax, nansum, nanmean, nanmin, nanmax, nanargmin, nanargmax, nanvar, nanstd, nan_to_num, unique, unique_counts, isin, searchsorted, digitize, interp, union1d, intersect1d, setdiff1d, setxor1d, variance, stddev, sample_variance, sample_stddev, zscore, logsumexp, softmax, log_softmax, mode, median, quantile, nanmedian, nanquantile, percentile, ptp, iqr, median_abs_deviation, histogram, histogram_edges, bincount, one_hot, confusion_matrix, convolve, correlate, sliding_window, moving_average, cumsum, cumprod, cummin, cummax, nancumsum, nancumprod, diff, trapezoid, cumulative_trapezoid, gradient });
}
