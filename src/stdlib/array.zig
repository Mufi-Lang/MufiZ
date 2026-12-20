const std = @import("std");
const core = @import("../stdlib_core.zig");
const objects = @import("../object.zig");
const Value = @import("../value.zig").Value;
const allocator = @import("../mem_utils.zig").getAllocator;
const Tensor = objects.Tensor;
const FloatVector = objects.FloatVector;
const ParamSpec = core.ParamSpec;

const dimensions = ParamSpec{ .name = "shape", .type = .float_vector };
const array = ParamSpec{ .name = "array", .type = .array };
const numeric_array = ParamSpec{ .name = "array", .type = .tensor };
const indices = ParamSpec{ .name = "indices", .type = .float_vector };

fn failure(err: anyerror) Value {
    return switch (err) {
        error.OutOfMemory => core.diagnosticError(error.OutOfMemory, "OUT_OF_MEMORY", "Could not allocate an array or its shape.", .{}),
        error.NumberOutOfRange => core.diagnosticError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Array dimensions exceed the addressable range.", .{}),
        error.DimensionMismatch => core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Reshape must preserve the number of array elements.", .{}),
        error.InvalidArgument => core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Array shape requires at least one dimension and every dimension must be a nonnegative integer.", .{}),
        else => unreachable,
    };
}

fn readShape(vector: *FloatVector) ![]usize {
    if (vector.count == 0) return error.InvalidArgument;
    const shape = try allocator().alloc(usize, vector.count);
    errdefer allocator().free(shape);
    for (shape, vector.data[0..vector.count]) |*dimension, value| {
        if (!std.math.isFinite(value) or value < 0 or @trunc(value) != value) return error.InvalidArgument;
        if (value > @as(f64, @floatFromInt(std.math.maxInt(i32)))) return error.NumberOutOfRange;
        dimension.* = @intFromFloat(value);
    }
    return shape;
}

fn elementIndex(value: *Tensor, coordinates: *FloatVector) ?usize {
    if (coordinates.count != value.rank) {
        _ = core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "A rank-{d} array requires {d} indices, got {d}.", .{ value.rank, value.rank, coordinates.count });
        return null;
    }
    var offset: usize = 0;
    for (coordinates.data[0..coordinates.count], value.shape, value.stride, 0..) |index, length, stride, axis| {
        if (!std.math.isFinite(index) or @trunc(index) != index) {
            _ = core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "Array index for axis {d} must be an integer.", .{axis});
            return null;
        }
        const extent: f64 = @floatFromInt(length);
        const resolved = if (index < 0) extent + index else index;
        if (resolved < 0 or resolved >= extent) {
            _ = core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Array index {d} is out of bounds for axis {d} of length {d}.", .{ index, axis, length });
            return null;
        }
        offset += @as(usize, @intFromFloat(resolved)) * stride;
    }
    return offset;
}

fn zerosImpl(_: i32, args: [*]Value) Value {
    const shape = readShape(args[0].as_fvec()) catch |err| return failure(err);
    defer allocator().free(shape);
    const result = Tensor.initChecked(shape) catch |err| return failure(err);
    return Value.init_obj(@ptrCast(result));
}

fn fromVectorImpl(_: i32, args: [*]Value) Value {
    const vector = args[0].as_fvec();
    const result = Tensor.initChecked(&.{vector.count}) catch |err| return failure(err);
    @memcpy(result.data, vector.data[0..vector.count]);
    return Value.init_obj(@ptrCast(result));
}

fn fromMatrixImpl(_: i32, args: [*]Value) Value {
    const matrix = args[0].as_matrix();
    const result = Tensor.initChecked(&.{ matrix.rows, matrix.cols }) catch |err| return failure(err);
    for (0..matrix.rows) |row| {
        for (0..matrix.cols) |col| result.data[row * matrix.cols + col] = matrix.get(row, col);
    }
    return Value.init_obj(@ptrCast(result));
}

fn shapeImpl(_: i32, args: [*]Value) Value {
    const source = args[0].as_tensor();
    const result = FloatVector.initChecked(source.rank) catch |err| return failure(err);
    for (source.shape) |length| result.push(@floatFromInt(length));
    return Value.init_obj(@ptrCast(result));
}

fn getImpl(_: i32, args: [*]Value) Value {
    const value = args[0].as_tensor();
    const index = elementIndex(value, args[1].as_fvec()) orelse return Value.init_nil();
    return switch (value.dtype) {
        .float => Value.init_double(value.data[index]),
        .boolean => Value.init_bool(value.mask_data[index]),
    };
}

fn setImpl(_: i32, args: [*]Value) Value {
    const value = args[0].as_tensor();
    const index = elementIndex(value, args[1].as_fvec()) orelse return Value.init_nil();
    const element = args[2];
    switch (value.dtype) {
        .float => {
            if (!element.is_prim_num())
                return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "A numeric array requires a real number.", .{});
            value.data[index] = element.as_num_double();
        },
        .boolean => {
            if (!element.is_bool())
                return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "A Boolean array requires true or false.", .{});
            value.mask_data[index] = element.as_bool();
        },
    }
    return Value.init_nil();
}

fn reshapeImpl(_: i32, args: [*]Value) Value {
    const shape = readShape(args[1].as_fvec()) catch |err| return failure(err);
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
    const length = std.math.cast(i64, source.shape[axis]) orelse return failure(error.NumberOutOfRange);
    const start: i64 = if (range.start < 0) length + range.start else range.start;
    const stop: i64 = if (range.end < 0) length + range.end else range.end;
    if (start < 0 or start > length or stop < 0 or stop > length or (range.inclusive and stop == length))
        return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Slice bounds are out of bounds for axis {d} of length {d}.", .{ axis, length });
    const end = @max(start, stop + @as(i64, @intFromBool(range.inclusive)));
    const result = source.sliceAxisChecked(axis, @intCast(start), @intCast(end)) catch |err| switch (err) {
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
        const vector = args[1].as_fvec();
        if (vector.count != source.rank) return invalidPermutation(source.rank);
        const axes = allocator().alloc(usize, vector.count) catch |err| return failure(err);
        order = axes;
        for (axes, vector.data[0..vector.count]) |*axis, value| {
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

fn operand(value: Value) ?Tensor.Operand {
    if (value.is_obj_type(.OBJ_TENSOR) and value.as_tensor().dtype == .float) return .{ .array = value.as_tensor() };
    if (value.is_prim_num()) return .{ .scalar = value.as_num_double() };
    return null;
}

fn arithmetic(comptime operation: Tensor.Arithmetic) type {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            const left = operand(args[0]);
            const right = operand(args[1]);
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

fn comparison(comptime operation: Tensor.Comparison) type {
    return struct {
        fn call(_: i32, args: [*]Value) Value {
            const left = operand(args[0]);
            const right = operand(args[1]);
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

fn reduction(comptime average: bool) type {
    return struct {
        fn call(argc: i32, args: [*]Value) Value {
            const source = args[0].as_tensor();
            if (argc == 1) return scalar(source);
            const requested = args[1].as_int();
            const axis = normalizeAxis(@floatFromInt(requested), source.rank) orelse
                return core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Axis {d} is out of bounds for a rank-{d} array.", .{ requested, source.rank });
            if (source.rank == 1) return scalar(source);

            const result = source.reduceAxisChecked(axis, average) catch |err| switch (err) {
                error.EmptyCollection => return emptyMean(),
                else => return failure(err),
            };
            return Value.init_obj(@ptrCast(result));
        }

        fn scalar(source: *Tensor) Value {
            if (average and source.size() == 0) return emptyMean();
            return Value.init_double(if (average) source.mean() else source.sum());
        }
    };
}

fn matmulImpl(_: i32, args: [*]Value) Value {
    const left = args[0].as_tensor();
    const right = args[1].as_tensor();
    const result = left.matmulChecked(right) catch |err| switch (err) {
        error.TypeMismatch => return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "Matrix multiplication requires numeric arrays.", .{}),
        error.DimensionMismatch => {
            if (left.rank != 2 or right.rank != 2)
                return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Matrix multiplication needs two rank-2 arrays, got ranks {d} and {d}.", .{ left.rank, right.rank });
            return core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Cannot multiply a {d} by {d} array with a {d} by {d} array. The inner dimensions must match.", .{ left.shape[0], left.shape[1], right.shape[0], right.shape[1] });
        },
        else => return failure(err),
    };
    return Value.init_obj(@ptrCast(result));
}

fn emptyMean() Value {
    return core.diagnosticError(error.EmptyCollection, "EMPTY_COLLECTION", "Cannot compute the mean of an empty array or axis slice.", .{});
}

const zeros = core.DefineFunction("zeros", "array", "Create a zero-filled floating-point array.", &.{dimensions}, .tensor, &.{"array.zeros({2, 3})"}, zerosImpl);
const from_vector = core.DefineFunction("from_vector", "array", "Copy a vector into a rank-1 array.", &.{.{ .name = "vector", .type = .float_vector }}, .tensor, &.{"array.from_vector({1, 2, 3})"}, fromVectorImpl);
const from_matrix = core.DefineFunction("from_matrix", "array", "Copy a matrix into a rank-2 array in row-major order.", &.{.{ .name = "matrix", .type = .matrix }}, .tensor, &.{}, fromMatrixImpl);
const shape_export = core.DefineFunction("shape", "array", "Return a copy of the array dimensions.", &.{array}, .float_vector, &.{}, shapeImpl);
const get = core.DefineFunction("get", "array", "Read a scalar using one zero-based index per axis. Negative indices count from the end.", &.{ array, indices }, .any, &.{"array.get(a, {0, -1})"}, getImpl);
const set = core.DefineFunction("set", "array", "Write a scalar using one index per axis.", &.{ array, indices, .{ .name = "value", .type = .any } }, .nil, &.{}, setImpl);
const reshape = core.DefineFunction("reshape", "array", "Copy an array into a new shape with the same number of elements.", &.{ array, dimensions }, .array, &.{"array.reshape(a, {2, 3})"}, reshapeImpl);

const slice = core.DefineFunction("slice", "array", "Copy a contiguous range along one axis.", &.{ array, .{ .name = "axis", .type = .int }, .{ .name = "range", .type = .any } }, .array, &.{"array.slice(a, 1, 0..2)"}, sliceImpl);
const transpose = core.DefineFunction("transpose", "array", "Copy an array with reordered axes. By default, reverse the axis order.", &.{ array, .{ .name = "order", .type = .float_vector, .optional = true } }, .array, &.{"array.transpose(a, {1, 0})"}, transposeImpl);

const operands = &[_]ParamSpec{ .{ .name = "left", .type = .any }, .{ .name = "right", .type = .any } };
const reduction_params = &[_]ParamSpec{ numeric_array, .{ .name = "axis", .type = .int, .optional = true } };
const add = core.DefineFunction("add", "array", "Add broadcast-compatible arrays or an array and a scalar.", operands, .tensor, &.{"array.add(a, 2)"}, arithmetic(.add).call);
const subtract = core.DefineFunction("subtract", "array", "Subtract element by element, allowing a scalar on either side.", operands, .tensor, &.{"array.subtract(1, a)"}, arithmetic(.subtract).call);
const multiply = core.DefineFunction("multiply", "array", "Multiply element by element, allowing a scalar on either side.", operands, .tensor, &.{"array.multiply(a, b)"}, arithmetic(.multiply).call);
const divide = core.DefineFunction("divide", "array", "Divide element by element, allowing a scalar on either side.", operands, .tensor, &.{"array.divide(a, 2)"}, arithmetic(.divide).call);
const sum = core.DefineFunction("sum", "array", "Sum all elements or reduce one axis.", reduction_params, .any, &.{"array.sum(a, 0)"}, reduction(false).call);
const mean = core.DefineFunction("mean", "array", "Average all elements or reduce one axis.", reduction_params, .any, &.{"array.mean(a, -1)"}, reduction(true).call);

const equal = core.DefineFunction("equal", "array", "Compare numeric elements for equality.", operands, .array, &.{"array.equal(a, 0)"}, comparison(.equal).call);
const not_equal = core.DefineFunction("not_equal", "array", "Compare numeric elements for inequality.", operands, .array, &.{}, comparison(.not_equal).call);
const less = core.DefineFunction("less", "array", "Compare whether left numeric elements are smaller.", operands, .array, &.{}, comparison(.less).call);
const less_equal = core.DefineFunction("less_equal", "array", "Compare whether left numeric elements are smaller or equal.", operands, .array, &.{}, comparison(.less_equal).call);
const greater = core.DefineFunction("greater", "array", "Compare whether left numeric elements are larger.", operands, .array, &.{"array.greater(a, 3)"}, comparison(.greater).call);
const greater_equal = core.DefineFunction("greater_equal", "array", "Compare whether left numeric elements are larger or equal.", operands, .array, &.{}, comparison(.greater_equal).call);

const mask = ParamSpec{ .name = "mask", .type = .array };
const masks = &[_]ParamSpec{ .{ .name = "left", .type = .array }, .{ .name = "right", .type = .array } };
const select = core.DefineFunction("select", "array", "Copy elements selected by a same-shape Boolean mask into a rank-1 array.", &.{ array, mask }, .array, &.{"array.select(a, array.greater(a, 3))"}, selectImpl);
const logical_and = core.DefineFunction("logical_and", "array", "Combine two Boolean arrays using element-wise conjunction.", masks, .array, &.{}, logical(true).call);
const logical_or = core.DefineFunction("logical_or", "array", "Combine two Boolean arrays using element-wise disjunction.", masks, .array, &.{}, logical(false).call);
const logical_not = core.DefineFunction("logical_not", "array", "Invert the elements of a Boolean array.", &.{mask}, .array, &.{}, logicalNotImpl);

const matmul = core.DefineFunction("matmul", "array", "Multiply two rank-2 numeric arrays with matching inner dimensions.", &.{ .{ .name = "left", .type = .tensor }, .{ .name = "right", .type = .tensor } }, .tensor, &.{"array.matmul(a, b)"}, matmulImpl);

pub fn register() !void {
    try core.getGlobalRegistry().registerExports("array", .{ zeros, from_vector, from_matrix, shape_export, get, set, reshape, slice, transpose, add, subtract, multiply, divide, sum, mean, equal, not_equal, less, less_equal, greater, greater_equal, select, logical_and, logical_or, logical_not, matmul });
}
