const std = @import("std");
const Value = @import("../value.zig").Value;
const object_h = @import("../object.zig");
const Tensor = object_h.Tensor;
const stdlib_core = @import("../stdlib_core.zig");

fn checkTensorSize(rows: usize, cols: usize) bool {
    if (rows > std.math.maxInt(usize) / @sizeOf(f64) / cols) {
        _ = stdlib_core.diagnosticError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Tensor dimensions {d} by {d} exceed the addressable range.", .{ rows, cols });
        return false;
    }
    return true;
}

fn tensor_eye_impl(_: i32, args: [*]Value) Value {
    const size = args[0].as_int();
    if (size <= 0)
        return stdlib_core.diagnosticError(error.InvalidArgument, "INVALID_ARGUMENT", "tensor_eye() requires a positive size, got {d}.", .{size});
    const n: usize = @intCast(size);
    if (!checkTensorSize(n, n)) return Value.init_nil();
    return Value.init_obj(@ptrCast(Tensor.eye(n)));
}

fn tensor_rank_impl(_: i32, args: [*]Value) Value {
    const tensor = args[0].as_tensor();
    return Value.init_int(@intCast(tensor.rank));
}

fn tensor_total_size_impl(_: i32, args: [*]Value) Value {
    const tensor = args[0].as_tensor();
    const size = std.math.cast(i32, tensor.size()) orelse
        return stdlib_core.diagnosticError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Tensor element count exceeds the integer range.", .{});
    return Value.init_int(size);
}

fn checkedIndices(tensor: *Tensor, comptime rank: usize, args: [*]Value) ?[rank]usize {
    if (tensor.rank != rank) {
        _ = stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "This operation needs a rank-{d} tensor, got rank {d}.", .{ rank, tensor.rank });
        return null;
    }

    var indices: [rank]usize = undefined;
    for (&indices, 0..) |*index, axis| {
        const coordinate = args[axis].as_int();
        if (coordinate < 0 or coordinate >= tensor.shape[axis]) {
            _ = stdlib_core.diagnosticError(error.IndexOutOfBounds, "INDEX_OUT_OF_BOUNDS", "Tensor index {d} is out of bounds for axis {d} of length {d}.", .{ coordinate, axis, tensor.shape[axis] });
            return null;
        }
        index.* = @intCast(coordinate);
    }
    return indices;
}

fn tensor_get_1d_impl(_: i32, args: [*]Value) Value {
    const tensor = args[0].as_tensor();
    const indices = checkedIndices(tensor, 1, args + 1) orelse return Value.init_nil();
    return Value.init_double(tensor.getND(&indices));
}

fn tensor_set_1d_impl(_: i32, args: [*]Value) Value {
    const tensor = args[0].as_tensor();
    const indices = checkedIndices(tensor, 1, args + 1) orelse return Value.init_nil();
    tensor.setND(&indices, args[2].as_num_double());
    return Value.init_nil();
}

fn tensor_get_2d_impl(_: i32, args: [*]Value) Value {
    const tensor = args[0].as_tensor();
    const indices = checkedIndices(tensor, 2, args + 1) orelse return Value.init_nil();
    return Value.init_double(tensor.getND(&indices));
}

fn tensor_set_2d_impl(_: i32, args: [*]Value) Value {
    const tensor = args[0].as_tensor();
    const indices = checkedIndices(tensor, 2, args + 1) orelse return Value.init_nil();
    tensor.setND(&indices, args[3].as_num_double());
    return Value.init_nil();
}

fn tensor_sum_impl(_: i32, argv: [*]Value) Value {
    const t = argv[0].as_tensor();
    return Value.init_double(t.sum());
}

fn tensor_mean_impl(_: i32, argv: [*]Value) Value {
    const t = argv[0].as_tensor();
    return Value.init_double(t.mean());
}

fn tensor_flatten_impl(_: i32, argv: [*]Value) Value {
    const t = argv[0].as_tensor();
    const flattened = t.flatten();
    return Value.init_obj(@ptrCast(flattened));
}

fn tensor_transpose_impl(_: i32, argv: [*]Value) Value {
    const t = argv[0].as_tensor();
    const result = t.transpose();
    if (result == null) {
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Transpose only works on 2D tensors", .{});
    }
    return Value.init_obj(@ptrCast(result.?));
}

fn tensor_matmul_impl(_: i32, argv: [*]Value) Value {
    const t1 = argv[0].as_tensor();
    const t2 = argv[1].as_tensor();
    const result = t1.matmulChecked(t2) catch |err| switch (err) {
        error.DimensionMismatch => return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "tensor_matmul() requires two rank-2 tensors with matching inner dimensions.", .{}),
        error.NumberOutOfRange => return stdlib_core.diagnosticError(error.NumberOutOfRange, "NUMBER_OUT_OF_RANGE", "Tensor dimensions {d} by {d} exceed the addressable range.", .{ t1.shape[0], t2.shape[1] }),
        error.OutOfMemory => return stdlib_core.diagnosticError(error.OutOfMemory, "OUT_OF_MEMORY", "Could not allocate the tensor product.", .{}),
        error.TypeMismatch, error.InvalidArgument => unreachable,
    };
    return Value.init_obj(@ptrCast(result));
}

fn tensor_add_scalar_impl(_: i32, argv: [*]Value) Value {
    const t = argv[0].as_tensor();
    const scalar = argv[1].as_num_double();
    const result = t.addScalar(scalar);
    return Value.init_obj(@ptrCast(result));
}

fn tensor_scalar_multiply_impl(_: i32, argv: [*]Value) Value {
    const t = argv[0].as_tensor();
    const scalar = argv[1].as_num_double();
    const result = t.scalarMultiply(scalar);
    return Value.init_obj(@ptrCast(result));
}

fn tensor_add_impl(_: i32, argv: [*]Value) Value {
    const t1 = argv[0].as_tensor();
    const t2 = argv[1].as_tensor();
    if (t1.add(t2)) |result| {
        return Value.init_obj(@ptrCast(result));
    } else {
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Tensors must have the same shape", .{});
    }
}

fn tensor_subtract_impl(_: i32, argv: [*]Value) Value {
    const t1 = argv[0].as_tensor();
    const t2 = argv[1].as_tensor();
    if (t1.subtract(t2)) |result| {
        return Value.init_obj(@ptrCast(result));
    } else {
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Tensors must have the same shape", .{});
    }
}

fn tensor_elem_multiply_impl(_: i32, argv: [*]Value) Value {
    const t1 = argv[0].as_tensor();
    const t2 = argv[1].as_tensor();
    if (t1.multiply(t2)) |result| {
        return Value.init_obj(@ptrCast(result));
    } else {
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Tensors must have the same shape", .{});
    }
}

fn tensor_elem_divide_impl(_: i32, argv: [*]Value) Value {
    const t1 = argv[0].as_tensor();
    const t2 = argv[1].as_tensor();
    if (!std.mem.eql(usize, t1.shape, t2.shape))
        return stdlib_core.diagnosticError(error.DimensionMismatch, "DIMENSION_MISMATCH", "Tensors must have the same shape.", .{});
    const result = t1.divide(t2) orelse
        return stdlib_core.diagnosticError(error.DivisionByZero, "DIVISION_BY_ZERO", "Tensor division requires every divisor element to be nonzero.", .{});
    return Value.init_obj(@ptrCast(result));
}

// Function definitions
pub const tensor_eye = stdlib_core.DefineFunction(
    "tensor_eye",
    "tensor",
    "Create an identity matrix (2D tensor)",
    &[_]stdlib_core.ParamSpec{.{ .name = "n", .type = .int }},
    .object,
    &[_][]const u8{"tensor_eye(3) -> 3×3 identity matrix"},
    tensor_eye_impl,
);

pub const tensor_rank = stdlib_core.DefineFunction(
    "tensor_rank",
    "tensor",
    "Get the rank (number of dimensions) of a tensor",
    &[_]stdlib_core.ParamSpec{.{ .name = "tensor", .type = .tensor }},
    .int,
    &[_][]const u8{"tensor_rank(t) -> 2 for a matrix"},
    tensor_rank_impl,
);

pub const tensor_total_size = stdlib_core.DefineFunction(
    "tensor_total_size",
    "tensor",
    "Get total number of elements in tensor",
    &[_]stdlib_core.ParamSpec{.{ .name = "tensor", .type = .tensor }},
    .int,
    &[_][]const u8{"tensor_total_size(t) -> total elements"},
    tensor_total_size_impl,
);

pub const tensor_get_1d = stdlib_core.DefineFunction(
    "tensor_get_1d",
    "tensor",
    "Get element from 1D tensor (vector)",
    &[_]stdlib_core.ParamSpec{ .{ .name = "tensor", .type = .tensor }, .{ .name = "index", .type = .int } },
    .double,
    &[_][]const u8{"tensor_get_1d(v, 0)"},
    tensor_get_1d_impl,
);

pub const tensor_set_1d = stdlib_core.DefineFunction(
    "tensor_set_1d",
    "tensor",
    "Set element in 1D tensor (vector)",
    &[_]stdlib_core.ParamSpec{ .{ .name = "tensor", .type = .tensor }, .{ .name = "index", .type = .int }, .{ .name = "value", .type = .double } },
    .nil,
    &[_][]const u8{"tensor_set_1d(v, 0, 5.0)"},
    tensor_set_1d_impl,
);

pub const tensor_get_2d = stdlib_core.DefineFunction(
    "tensor_get_2d",
    "tensor",
    "Get element from 2D tensor (matrix)",
    &[_]stdlib_core.ParamSpec{ .{ .name = "tensor", .type = .tensor }, .{ .name = "row", .type = .int }, .{ .name = "col", .type = .int } },
    .double,
    &[_][]const u8{"tensor_get_2d(m, 0, 1)"},
    tensor_get_2d_impl,
);

pub const tensor_set_2d = stdlib_core.DefineFunction(
    "tensor_set_2d",
    "tensor",
    "Set element in 2D tensor (matrix)",
    &[_]stdlib_core.ParamSpec{ .{ .name = "tensor", .type = .tensor }, .{ .name = "row", .type = .int }, .{ .name = "col", .type = .int }, .{ .name = "value", .type = .double } },
    .nil,
    &[_][]const u8{"tensor_set_2d(m, 0, 1, 3.14)"},
    tensor_set_2d_impl,
);

pub const tensor_sum = stdlib_core.DefineFunction(
    "tensor_sum",
    "tensor",
    "Sum all elements in tensor",
    &[_]stdlib_core.ParamSpec{.{ .name = "tensor", .type = .tensor }},
    .double,
    &[_][]const u8{"tensor_sum(t)"},
    tensor_sum_impl,
);

pub const tensor_mean = stdlib_core.DefineFunction(
    "tensor_mean",
    "tensor",
    "Calculate mean of all elements",
    &[_]stdlib_core.ParamSpec{.{ .name = "tensor", .type = .tensor }},
    .double,
    &[_][]const u8{"tensor_mean(t)"},
    tensor_mean_impl,
);

pub const tensor_flatten = stdlib_core.DefineFunction(
    "tensor_flatten",
    "tensor",
    "Flatten tensor to 1D",
    &[_]stdlib_core.ParamSpec{.{ .name = "tensor", .type = .tensor }},
    .object,
    &[_][]const u8{"tensor_flatten(t) -> 1D tensor"},
    tensor_flatten_impl,
);

pub const tensor_transpose = stdlib_core.DefineFunction(
    "tensor_transpose",
    "tensor",
    "Transpose 2D tensor",
    &[_]stdlib_core.ParamSpec{.{ .name = "tensor", .type = .tensor }},
    .object,
    &[_][]const u8{"tensor_transpose(m)"},
    tensor_transpose_impl,
);

pub const tensor_add_scalar = stdlib_core.DefineFunction(
    "tensor_add_scalar",
    "tensor",
    "Add scalar to all elements",
    &[_]stdlib_core.ParamSpec{ .{ .name = "tensor", .type = .tensor }, .{ .name = "scalar", .type = .double } },
    .object,
    &[_][]const u8{"tensor_add_scalar(t, 5.0)"},
    tensor_add_scalar_impl,
);

pub const tensor_scalar_multiply = stdlib_core.DefineFunction(
    "tensor_scalar_multiply",
    "tensor",
    "Multiply all elements by scalar",
    &[_]stdlib_core.ParamSpec{ .{ .name = "tensor", .type = .tensor }, .{ .name = "scalar", .type = .double } },
    .object,
    &[_][]const u8{"tensor_scalar_multiply(t, 2.0)"},
    tensor_scalar_multiply_impl,
);

pub const tensor_add = stdlib_core.DefineFunction(
    "tensor_add",
    "tensor",
    "Add two tensors element-wise",
    &[_]stdlib_core.ParamSpec{ .{ .name = "tensor1", .type = .tensor }, .{ .name = "tensor2", .type = .tensor } },
    .object,
    &[_][]const u8{"tensor_add(t1, t2)"},
    tensor_add_impl,
);

pub const tensor_subtract = stdlib_core.DefineFunction(
    "tensor_subtract",
    "tensor",
    "Subtract two tensors element-wise",
    &[_]stdlib_core.ParamSpec{ .{ .name = "tensor1", .type = .tensor }, .{ .name = "tensor2", .type = .tensor } },
    .object,
    &[_][]const u8{"tensor_subtract(t1, t2)"},
    tensor_subtract_impl,
);

pub const tensor_elem_multiply = stdlib_core.DefineFunction(
    "tensor_elem_multiply",
    "tensor",
    "Multiply two tensors element-wise (Hadamard product)",
    &[_]stdlib_core.ParamSpec{ .{ .name = "tensor1", .type = .tensor }, .{ .name = "tensor2", .type = .tensor } },
    .object,
    &[_][]const u8{"tensor_elem_multiply(t1, t2)"},
    tensor_elem_multiply_impl,
);

pub const tensor_elem_divide = stdlib_core.DefineFunction(
    "tensor_elem_divide",
    "tensor",
    "Divide two tensors element-wise",
    &[_]stdlib_core.ParamSpec{ .{ .name = "tensor1", .type = .tensor }, .{ .name = "tensor2", .type = .tensor } },
    .object,
    &[_][]const u8{"tensor_elem_divide(t1, t2)"},
    tensor_elem_divide_impl,
);

pub const tensor_matmul = stdlib_core.DefineFunction(
    "tensor_matmul",
    "tensor",
    "Matrix multiplication for 2D tensors",
    &[_]stdlib_core.ParamSpec{ .{ .name = "tensor1", .type = .tensor }, .{ .name = "tensor2", .type = .tensor } },
    .object,
    &[_][]const u8{"tensor_matmul(m1, m2)"},
    tensor_matmul_impl,
);

pub fn register() !void {
    try @import("../stdlib_core.zig").getGlobalRegistry().registerExports("tensor", .{
        tensor_eye,
        tensor_rank,
        tensor_total_size,
        tensor_get_1d,
        tensor_set_1d,
        tensor_get_2d,
        tensor_set_2d,
        tensor_sum,
        tensor_mean,
        tensor_flatten,
        tensor_transpose,
        tensor_matmul,
        tensor_add_scalar,
        tensor_scalar_multiply,
        tensor_add,
        tensor_subtract,
        tensor_elem_multiply,
        tensor_elem_divide,
    });
}
