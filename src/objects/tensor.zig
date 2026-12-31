const output = @import("../output.zig");
const std = @import("std");
const mem_utils = @import("../mem_utils.zig");
const allocateObjectChecked = @import("../object.zig").allocateObjectChecked;
const obj_h = @import("obj.zig");
const Obj = obj_h.Obj;

/// Unified n-dimensional tensor type that subsumes both FVec (1D) and Matrix (2D)
/// Stored in row-major order for compatibility and efficiency
/// Can represent any dimensional array (1D, 2D, 3D, etc.)
pub const Tensor = struct {
    obj: Obj,
    rank: usize,                    // Number of dimensions (1 for vector, 2 for matrix, etc.)
    shape: []usize,                 // Dimensions: shape[i] = size of dimension i
    stride: []usize,                // Strides for efficient indexing
    data: []f64,                    // Flat data storage (row-major order)
    offset: usize = 0,              // For views/slices (not yet implemented)

    dtype: DType,
    mask_data: []bool,
    growable_buffer: ?[]f64,
    view_owner: ?*Tensor,
    matrix_compat: bool = false,
    rows: usize = 0,
    cols: usize = 0,

    vector_compat: bool = false,
    count: usize = 0,
    pos: usize = 0,
    sorted: bool = false,

    const VectorOps = @import("fvec.zig").VectorOps;
    pub const vectorInit = VectorOps.init;
    pub const vectorInitChecked = VectorOps.initChecked;
    pub const vectorNew = VectorOps.new;
    pub const vectorPrint = VectorOps.print;
    pub const sort = VectorOps.sort;
    pub const vectorClone = VectorOps.clone;
    pub const clear = VectorOps.clear;
    pub const clearAndShrink = VectorOps.clearAndShrink;
    pub const ensureCapacity = VectorOps.ensureCapacity;
    pub const resizeCapacity = VectorOps.resizeCapacity;
    pub const reserve = VectorOps.reserve;
    pub const shrinkToFit = VectorOps.shrinkToFit;
    pub const push = VectorOps.push;
    pub const pushMany = VectorOps.pushMany;
    pub const insert = VectorOps.insert;
    pub const vectorGet = VectorOps.get;
    pub const vectorSet = VectorOps.set;
    pub const pop = VectorOps.pop;
    pub const vectorRemove = VectorOps.remove;
    pub const merge = VectorOps.merge;
    pub const vectorSlice = VectorOps.slice;
    pub const splice = VectorOps.splice;
    pub const elements = VectorOps.elements;
    pub const vectorSum = VectorOps.sum;
    pub const vectorMean = VectorOps.mean;
    pub const variance = VectorOps.variance;
    pub const std_dev = VectorOps.std_dev;
    pub const max = VectorOps.max;
    pub const min = VectorOps.min;
    pub const vectorAdd = VectorOps.add;
    pub const vectorSub = VectorOps.sub;
    pub const vectorMul = VectorOps.mul;
    pub const vectorDiv = VectorOps.div;
    pub const vectorEqual = VectorOps.equal;
    pub const scalarMath = VectorOps.scalarMath;
    pub const vectorScale = VectorOps.scale;
    pub const single_add = VectorOps.single_add;
    pub const single_sub = VectorOps.single_sub;
    pub const single_div = VectorOps.single_div;
    pub const reverse = VectorOps.reverse;
    pub const next = VectorOps.next;
    pub const has_next = VectorOps.has_next;
    pub const peek = VectorOps.peek;
    pub const reset = VectorOps.reset;
    pub const skip = VectorOps.skip;
    pub const search = VectorOps.search;
    pub const linspace = VectorOps.linspace;
    pub const interp1 = VectorOps.interp1;
    pub const dot = VectorOps.dot;
    pub const cross = VectorOps.cross;
    pub const magnitude = VectorOps.magnitude;
    pub const normalize = VectorOps.normalize;
    pub const vectorProjection = VectorOps.projection;
    pub const rejection = VectorOps.rejection;
    pub const reflection = VectorOps.reflection;
    pub const refraction = VectorOps.refraction;
    pub const angle = VectorOps.angle;
    pub const binary_search = VectorOps.binary_search;
    pub const vectorUnaryMath = VectorOps.vectorUnaryMath;
    pub const sin_vec = VectorOps.sin_vec;
    pub const cos_vec = VectorOps.cos_vec;
    pub const sqrt_vec = VectorOps.sqrt_vec;
    pub const abs_vec = VectorOps.abs_vec;
    pub const pow_vec = VectorOps.pow_vec;
    pub const exp_vec = VectorOps.exp_vec;
    pub const log_vec = VectorOps.log_vec;
    pub const greater_than = VectorOps.greater_than;
    pub const less_than = VectorOps.less_than;

    const MatrixOps = @import("matrix.zig").MatrixOps;
    pub const get = MatrixOps.get;
    pub const set = MatrixOps.set;
    pub const rowColToIndex = MatrixOps.rowColToIndex;
    pub const indexToRowCol = MatrixOps.indexToRowCol;
    pub const getFlat = MatrixOps.getFlat;
    pub const toFlat = MatrixOps.toFlat;
    pub const clone = MatrixOps.clone;
    pub const matrixAdd = MatrixOps.add;
    pub const sub = MatrixOps.sub;
    pub const scalarMul = MatrixOps.scalarMul;
    pub const mul = MatrixOps.mul;
    pub const elemMul = MatrixOps.elemMul;
    pub const elemDiv = MatrixOps.elemDiv;
    pub const det = MatrixOps.det;
    pub const luDecomposition = MatrixOps.luDecomposition;
    pub const inv = MatrixOps.inv;
    pub const matrixSolve = MatrixOps.solve;
    pub const matrixSolveChecked = MatrixOps.solveChecked;
    pub const trace = MatrixOps.trace;
    pub const frobeniusNorm = MatrixOps.frobeniusNorm;
    pub const equal = MatrixOps.equal;
    pub const submatrix = MatrixOps.submatrix;
    pub const horzcat = MatrixOps.horzcat;
    pub const vertcat = MatrixOps.vertcat;
    pub const rref = MatrixOps.rref;
    pub const qrDecomposition = MatrixOps.qrDecomposition;
    pub const eigenDecomposition = MatrixOps.eigenDecomposition;
    pub const svdDecomposition = MatrixOps.svdDecomposition;
    pub const conditionNumber = MatrixOps.conditionNumber;
    pub const isSymmetric = MatrixOps.isSymmetric;
    pub const choleskyDecomposition = MatrixOps.choleskyDecomposition;
    pub const reorthogonalize = MatrixOps.reorthogonalize;
    pub const matrixTranspose = MatrixOps.transpose;
    pub const matrixRank = MatrixOps.rank;
    pub const matrixSize = MatrixOps.size;
    pub const printMatrix = MatrixOps.print;
    pub const initMatrix = MatrixOps.init;


    pub const DType = enum { float, boolean };
    const Self = *@This();

    /// Create a new tensor with specified dimensions
    /// Initializes all elements to zero
    pub fn init(shape_slice: []const usize) Self {
        return initChecked(shape_slice) catch |err| {
            std.debug.print("Failed to create tensor: {s}\n", .{@errorName(err)});
            std.process.exit(1);
        };
    }

    pub fn checkedSize(shape: []const usize) error{ InvalidArgument, NumberOutOfRange }!usize {
        return checkedSizeFor(shape, .float);
    }

    pub fn checkedSizeFor(shape: []const usize, dtype: DType) error{ InvalidArgument, NumberOutOfRange }!usize {
        if (shape.len == 0) return error.InvalidArgument;
        if (std.mem.indexOfScalar(usize, shape, 0) != null) return 0;

        var total: usize = 1;
        for (shape) |dimension| {
            total = std.math.mul(usize, total, dimension) catch return error.NumberOutOfRange;
        }
        const element_size: usize = if (dtype == .float) @sizeOf(f64) else @sizeOf(bool);
        if (total > std.math.maxInt(usize) / element_size) return error.NumberOutOfRange;
        return total;
    }

    pub fn initChecked(dimensions: []const usize) error{ InvalidArgument, NumberOutOfRange, OutOfMemory }!Self {
        return initTyped(dimensions, .float);
    }

    pub fn initTyped(dimensions: []const usize, dtype: DType) error{ InvalidArgument, NumberOutOfRange, OutOfMemory }!Self {
        return initStorage(dimensions, dtype, null);
    }

    /// Take ownership of the buffer only on success.
    pub fn takeFloatsChecked(dimensions: []const usize, data: []f64) error{ InvalidArgument, NumberOutOfRange, OutOfMemory }!Self {
        return initStorage(dimensions, .float, data);
    }

    fn initStorage(dimensions: []const usize, dtype: DType, owned: ?[]f64) error{ InvalidArgument, NumberOutOfRange, OutOfMemory }!Self {
        const total = try checkedSizeFor(dimensions, dtype);
        if (owned) |buffer| {
            if (buffer.len != total) return error.InvalidArgument;
        }
        const allocator = mem_utils.getAllocator();
        const shape = try allocator.dupe(usize, dimensions);
        errdefer allocator.free(shape);
        const stride = try allocator.alloc(usize, shape.len);
        errdefer allocator.free(stride);
        if (total == 0) {
            @memset(stride, 0);
        } else {
            var step: usize = 1;
            var axis = shape.len;
            while (axis > 0) {
                axis -= 1;
                stride[axis] = step;
                step *= shape[axis];
            }
        }
        const data: []f64 = if (dtype == .float) owned orelse try allocator.alloc(f64, total) else &.{};
        errdefer if (owned == null and data.len != 0) allocator.free(data);
        const mask: []bool = if (dtype == .boolean) try allocator.alloc(bool, total) else &.{};
        errdefer if (mask.len != 0) allocator.free(mask);
        if (owned == null) @memset(data, 0);
        @memset(mask, false);
        const tensor: Self = @ptrCast(@alignCast(try allocateObjectChecked(@sizeOf(Tensor), .OBJ_TENSOR)));
        tensor.rank = shape.len;
        if (shape.len == 2) {
            tensor.rows = shape[0];
            tensor.cols = shape[1];
        }
        tensor.shape = shape;
        tensor.stride = stride;
        tensor.data = data;
        tensor.dtype = dtype;
        tensor.mask_data = mask;
        tensor.growable_buffer = null;
        tensor.view_owner = null;
        @import("../memory.zig").noteAllocation((shape.len + stride.len) * @sizeOf(usize) +| (data.len *| @sizeOf(f64)) +| mask.len);
        return tensor;
    }

    pub fn rowViewChecked(self: Self, coordinate: f64) !Self {
        if (self.rank != 2) return error.DimensionMismatch;
        const start = try self.coordinateOffset(0, coordinate);
        const columns = self.shape[1];
        const allocator = mem_utils.getAllocator();
        const shape = try allocator.dupe(usize, &.{columns});
        errdefer allocator.free(shape);
        const stride = try allocator.dupe(usize, &.{@intFromBool(columns != 0)});
        errdefer allocator.free(stride);
        const view: Self = @ptrCast(@alignCast(try allocateObjectChecked(@sizeOf(Tensor), .OBJ_TENSOR)));
        view.rank = 1;
        view.shape = shape;
        view.stride = stride;
        view.dtype = self.dtype;
        view.data = if (self.dtype == .float) self.data[start..][0..columns] else &.{};
        view.mask_data = if (self.dtype == .boolean) self.mask_data[start..][0..columns] else &.{};
        view.growable_buffer = null;
        view.view_owner = self;
        @import("../memory.zig").noteAllocation((shape.len + stride.len) * @sizeOf(usize));
        return view;
    }

    pub fn growableChecked(capacity: usize) !Self {
        const result = try initChecked(&.{capacity});
        result.growable_buffer = result.data;
        result.setGrowableLength(0);
        return result;
    }

    pub fn setGrowableLength(self: Self, length: usize) void {
        self.data = self.growable_buffer.?[0..length];
        self.count = length;
        self.shape[0] = length;
        self.stride[0] = @intFromBool(length != 0);
    }

    pub fn reserveGrowable(self: Self, additional: usize) !void {
        const buffer = self.growable_buffer orelse return error.TypeMismatch;
        const needed = std.math.add(usize, self.data.len, additional) catch return error.NumberOutOfRange;
        if (needed <= buffer.len) return;
        _ = try checkedSize(&.{needed});
        const max_capacity = std.math.maxInt(usize) / @sizeOf(f64);
        const capacity = @max(needed, @min(max_capacity, @max(8, buffer.len +| (buffer.len / 2))));
        const length = self.data.len;
        self.growable_buffer = try mem_utils.getAllocator().realloc(buffer, capacity);
        @import("../memory.zig").noteAllocation((capacity - buffer.len) * @sizeOf(f64));
        self.setGrowableLength(length);
    }

    pub fn appendReserved(self: Self, value: f64) void {
        const length = self.data.len;
        self.growable_buffer.?[length] = value;
        self.setGrowableLength(length + 1);
    }

    pub fn popGrowable(self: Self) !f64 {
        if (self.growable_buffer == null) return error.TypeMismatch;
        if (self.data.len == 0) return error.EmptyCollection;
        const last = self.data[self.data.len - 1];
        self.setGrowableLength(self.data.len - 1);
        return last;
    }

    pub fn clearGrowable(self: Self) void {
        self.setGrowableLength(0);
    }

    /// Create 1D tensor (vector)
    pub fn vector(len: usize) Self {
        const shape = &[_]usize{len};
        return Tensor.init(shape);
    }

    /// Create 2D tensor (matrix)
    pub fn matrix(rows: usize, cols: usize) Self {
        const shape = &[_]usize{ rows, cols };
        return Tensor.init(shape);
    }

    /// Create 3D tensor
    pub fn tensor3D(d1: usize, d2: usize, d3: usize) Self {
        const shape = &[_]usize{ d1, d2, d3 };
        return Tensor.init(shape);
    }

    /// Total number of elements in tensor
    pub fn size(self: Self) usize {
        return if (self.dtype == .float) self.data.len else self.mask_data.len;
    }

    pub fn coordinateOffset(self: Self, axis: usize, coordinate: f64) error{ InvalidArgument, IndexOutOfBounds }!usize {
        if (!std.math.isFinite(coordinate) or @trunc(coordinate) != coordinate)
            return error.InvalidArgument;
        const extent: f64 = @floatFromInt(self.shape[axis]);
        const resolved = if (coordinate < 0) extent + coordinate else coordinate;
        if (resolved < 0 or resolved >= extent) return error.IndexOutOfBounds;
        return @as(usize, @intFromFloat(resolved)) * self.stride[axis];
    }

    /// Compute linear index from multi-dimensional indices
    fn computeIndex(self: Self, indices: []const usize) usize {
        if (indices.len != self.rank) {
            std.debug.print("Index dimension mismatch: expected {}, got {}\n", .{ self.rank, indices.len });
            std.process.exit(1);
        }

        var index: usize = 0;
        for (0..self.rank) |i| {
            if (indices[i] >= self.shape[i]) {
                std.debug.print("Index out of bounds at dimension {}: {} >= {}\n", .{ i, indices[i], self.shape[i] });
                std.process.exit(1);
            }
            index += indices[i] * self.stride[i];
        }
        return index;
    }

    /// Get value at multi-dimensional indices
    pub fn getND(self: Self, indices: []const usize) f64 {
        const idx = self.computeIndex(indices);
        return self.data[idx];
    }

    /// Set value at multi-dimensional indices
    pub fn setND(self: Self, indices: []const usize, value: f64) void {
        const idx = self.computeIndex(indices);
        self.data[idx] = value;
    }

    /// Get 1D element (for vectors)
    pub fn get1D(self: Self, i: usize) f64 {
        if (self.rank != 1) {
            std.debug.print("Expected 1D tensor, got {}D\n", .{self.rank});
            std.process.exit(1);
        }
        const indices = &[_]usize{i};
        return self.getND(indices);
    }

    /// Set 1D element
    pub fn set1D(self: Self, i: usize, value: f64) void {
        if (self.rank != 1) {
            std.debug.print("Expected 1D tensor, got {}D\n", .{self.rank});
            std.process.exit(1);
        }
        const indices = &[_]usize{i};
        self.setND(indices, value);
    }

    /// Get 2D element (for matrices)
    pub fn get2D(self: Self, i: usize, j: usize) f64 {
        if (self.rank != 2) {
            std.debug.print("Expected 2D tensor, got {}D\n", .{self.rank});
            std.process.exit(1);
        }
        const indices = &[_]usize{ i, j };
        return self.getND(indices);
    }

    /// Set 2D element
    pub fn set2D(self: Self, i: usize, j: usize, value: f64) void {
        if (self.rank != 2) {
            std.debug.print("Expected 2D tensor, got {}D\n", .{self.rank});
            std.process.exit(1);
        }
        const indices = &[_]usize{ i, j };
        self.setND(indices, value);
    }

    /// Get 3D element
    pub fn get3D(self: Self, i: usize, j: usize, k: usize) f64 {
        if (self.rank != 3) {
            std.debug.print("Expected 3D tensor, got {}D\n", .{self.rank});
            std.process.exit(1);
        }
        const indices = &[_]usize{ i, j, k };
        return self.getND(indices);
    }

    /// Set 3D element
    pub fn set3D(self: Self, i: usize, j: usize, k: usize, value: f64) void {
        if (self.rank != 3) {
            std.debug.print("Expected 3D tensor, got {}D\n", .{self.rank});
            std.process.exit(1);
        }
        const indices = &[_]usize{ i, j, k };
        self.setND(indices, value);
    }

    /// Create identity matrix (for 2D tensors)
    pub fn eye(n: usize) Self {
        return identityChecked(n) catch |err| legacyAllocationFailure(err);
    }

    /// Create tensor of zeros
    pub fn zeros(shape_slice: []const usize) Self {
        return Tensor.init(shape_slice);
    }

    /// Create tensor of ones
    pub fn ones(shape_slice: []const usize) Self {
        return filledFloatsChecked(shape_slice, 1) catch |err| legacyAllocationFailure(err);
    }

    pub fn filledFloatsChecked(shape: []const usize, value: f64) !Self {
        const result = try initChecked(shape);
        @memset(result.data, value);
        return result;
    }

    pub const Arithmetic = enum {
        add,
        subtract,
        multiply,
        divide,
        pow,
        minimum,
        maximum,

        fn apply(comptime operation: Arithmetic, left: anytype, right: @TypeOf(left)) @TypeOf(left) {
            return switch (operation) {
                .add => left + right,
                .subtract => left - right,
                .multiply => left * right,
                .divide => left / right,
                .pow => std.math.pow(f64, left, right),
                .minimum, .maximum => blk: {
                    const result = if (operation == .minimum) @min(left, right) else @max(left, right);
                    if (@TypeOf(left) == f64) {
                        break :blk if (std.math.isNan(left)) left else if (std.math.isNan(right)) right else result;
                    }
                    break :blk @select(f64, left != left, left, @select(f64, right != right, right, result));
                },
            };
        }
    };

    pub const UnaryMath = enum {
        abs, sqrt, exp, ln, log2, log10, sin, cos, tan, floor, ceil, round, sigmoid, softplus,

        fn apply(comptime operation: UnaryMath, value: anytype) @TypeOf(value) {
            return switch (operation) {
                .abs => @abs(value),
                .sqrt => @sqrt(value),
                .exp => @exp(value),
                .ln => @log(value),
                .log2 => @log2(value),
                .log10 => @log10(value),
                .sin => @sin(value),
                .cos => @cos(value),
                .tan => @tan(value),
                .floor => @floor(value),
                .ceil => @ceil(value),
                .round => @round(value),
                .sigmoid => blk: {
                    const exponential = @exp(-@abs(value));
                    const denominator = 1 + exponential;
                    break :blk if (value >= 0) 1 / denominator else exponential / denominator;
                },
                .softplus => @max(value, 0) + std.math.log1p(@exp(-@abs(value))),
            };
        }
    };

    pub fn unaryMathChecked(self: Self, comptime operation: UnaryMath) !Self {
        if (self.dtype != .float) return error.TypeMismatch;
        const result = try initChecked(self.shape);

        unaryMathInto(self.data, result.data, operation);
        return result;
    }

    pub fn unaryMathInto(source: []const f64, destination: []f64, comptime operation: UnaryMath) void {
        std.debug.assert(source.len == destination.len);
        var index: usize = 0;
        if (comptime switch (operation) {
            .abs, .sqrt, .floor, .ceil, .round => true,
            else => false,
        }) {
            const width = 4;
            const Batch = @Vector(width, f64);
            while (index + width <= source.len) : (index += width) {
                const values: Batch = source[index..][0..width].*;
                destination[index..][0..width].* = operation.apply(values);
            }
        }
        for (source[index..], destination[index..]) |value, *element| {
            element.* = operation.apply(value);
        }
    }

    pub const NumericPredicate = enum { isnan, isinf, isfinite };

    pub fn numericPredicateChecked(self: Self, comptime predicate: NumericPredicate) !Self {
        if (self.dtype != .float) return error.TypeMismatch;
        const result = try initTyped(self.shape, .boolean);
        for (self.data, result.mask_data) |value, *element| {
            element.* = switch (predicate) {
                .isnan => std.math.isNan(value),
                .isinf => std.math.isInf(value),
                .isfinite => std.math.isFinite(value),
            };
        }
        return result;
    }

    pub const Operand = union(enum) {
        array: Self,
        scalar: f64,

        fn shape(self: Operand) []const usize {
            return if (self == .array) self.array.shape else &.{};
        }
    };

    const ArithmeticError = error{ InvalidArgument, NumberOutOfRange, OutOfMemory, TypeMismatch, DimensionMismatch, DivisionByZero };

    pub fn arithmeticChecked(comptime operation: Arithmetic, left: Operand, right: Operand) ArithmeticError!Self {
        const shape = switch (left) {
            .array => |value| value.shape,
            .scalar => switch (right) {
                .array => |value| value.shape,
                .scalar => return error.TypeMismatch,
            },
        };
        if (right == .array and !std.mem.eql(usize, shape, right.array.shape)) return error.DimensionMismatch;
        if (operation == .divide) switch (right) {
            .array => |divisors| for (divisors.data) |divisor| {
                if (divisor == 0) return error.DivisionByZero;
            },
            .scalar => |divisor| if (divisor == 0) return error.DivisionByZero,
        };

        const result = try initChecked(shape);
        arithmeticInto(result.data, sliceOperand(left), sliceOperand(right), operation, false);
        return result;
    }

    pub const SliceOperand = union(enum) {
        values: []const f64,
        scalar: f64,
    };

    fn sliceOperand(operand: Operand) SliceOperand {
        return switch (operand) {
            .array => |value| .{ .values = value.data },
            .scalar => |value| .{ .scalar = value },
        };
    }

    pub fn arithmeticInto(destination: []f64, left: SliceOperand, right: SliceOperand, comptime operation: Arithmetic, comptime legacy_zero_tail: bool) void {
        const width = 4;
        const Batch = @Vector(width, f64);
        var index: usize = 0;
        if (operation != .pow) {
            while (index + width <= destination.len) : (index += width) {
                const a: Batch = switch (left) {
                    .values => |value| value[index..][0..width].*,
                    .scalar => |value| @splat(value),
                };
                const b: Batch = switch (right) {
                    .values => |value| value[index..][0..width].*,
                    .scalar => |value| @splat(value),
                };
                destination[index..][0..width].* = operation.apply(a, b);
            }
        }
        for (destination[index..], index..) |*element, offset| {
            const a = switch (left) {
                .values => |value| value[offset],
                .scalar => |value| value,
            };
            const b = switch (right) {
                .values => |value| value[offset],
                .scalar => |value| value,
            };
            element.* = if (operation == .divide and legacy_zero_tail and b == 0) 0 else operation.apply(a, b);
        }
    }

    fn broadcastShape(left: Operand, right: Operand) ![]usize {
        return broadcastShapes(&.{ left.shape(), right.shape() });
    }

    fn broadcastShapes(shapes: []const []const usize) ![]usize {
        var rank: usize = 0;
        for (shapes) |shape| rank = @max(rank, shape.len);
        if (rank == 0) return error.TypeMismatch;

        const allocator = mem_utils.getAllocator();
        const shape = try allocator.alloc(usize, rank);
        errdefer allocator.free(shape);
        @memset(shape, 1);
        for (shapes) |source| {
            for (shape[rank - source.len ..], source) |*dimension, extent| {
                dimension.* = try broadcastExtent(dimension.*, extent);
            }
        }
        return shape;
    }

    fn broadcastExtent(left: usize, right: usize) error{DimensionMismatch}!usize {
        if (left == 1) return right;
        if (right == 1 or left == right) return left;
        return error.DimensionMismatch;
    }

    fn broadcastValue(operand: Operand, result: Self, index: usize) f64 {
        return switch (operand) {
            .scalar => |value| value,
            .array => |array| array.data[broadcastOffset(array, result, index)],
        };
    }

    fn broadcastOffset(source: Self, result: Self, index: usize) usize {
        const leading = result.rank - source.rank;
        var offset: usize = 0;
        for (source.shape, source.stride, 0..) |dimension, stride, axis| {
            if (dimension == 1) continue;
            const coordinate = (index / result.stride[leading + axis]) % dimension;
            offset += coordinate * stride;
        }
        return offset;
    }

    pub fn broadcastArithmeticChecked(comptime operation: Arithmetic, left: Operand, right: Operand) ArithmeticError!Self {
        if (left == .scalar or right == .scalar or std.mem.eql(usize, left.array.shape, right.array.shape))
            return arithmeticChecked(operation, left, right);

        const shape = try broadcastShape(left, right);
        const allocator = mem_utils.getAllocator();
        defer allocator.free(shape);
        if (operation == .divide and try checkedSize(shape) != 0) {
            for (right.array.data) |divisor| {
                if (divisor == 0) return error.DivisionByZero;
            }
        }
        const result = try initChecked(shape);
        for (result.data, 0..) |*element, index|
            element.* = operation.apply(broadcastValue(left, result, index), broadcastValue(right, result, index));
        return result;
    }

    pub const Comparison = enum { equal, not_equal, less, less_equal, greater, greater_equal };

    pub fn weightedInterpolate(a: f64, b: f64, t: f64) f64 {
        return a * (1 - t) + b * t;
    }

    pub fn linearInterpolate(a: f64, b: f64, t: f64) f64 {
        if (t == 0) return a;
        if (t == 1) return b;
        if ((a < 0 and b > 0) or (a > 0 and b < 0)) return weightedInterpolate(a, b, t);
        return std.math.lerp(a, b, t);
    }

    pub fn fillLinearSpace(samples: []f64, start: f64, stop: f64, comptime sampling: enum { legacy_step, interpolate }, endpoint: bool) void {
        if (samples.len == 0) return;
        if (sampling == .legacy_step and samples.len > 1) {
            const step = (stop - start) / @as(f64, @floatFromInt(samples.len - 1));
            for (samples, 0..) |*value, index| value.* = start + @as(f64, @floatFromInt(index)) * step;
            return;
        }

        samples[0] = start;
        if (samples.len == 1) return;
        const intervals: f64 = @floatFromInt(samples.len - @intFromBool(endpoint));
        const limit = if (endpoint) samples.len - 1 else samples.len;
        for (samples[1..limit], 1..) |*value, index| {
            value.* = linearInterpolate(start, stop, @as(f64, @floatFromInt(index)) / intervals);
        }
        if (endpoint) samples[limit] = stop;
    }

    pub fn lerpChecked(start: Operand, stop: Operand, weight: Operand) !Self {
        const shape = try broadcastShapes(&.{ start.shape(), stop.shape(), weight.shape() });
        defer mem_utils.getAllocator().free(shape);
        const result = try initChecked(shape);
        for (result.data, 0..) |*element, index| {
            const a = broadcastValue(start, result, index);
            const b = broadcastValue(stop, result, index);
            const t = broadcastValue(weight, result, index);
            element.* = linearInterpolate(a, b, t);
        }
        return result;
    }

    pub fn clipChecked(self: Self, lower: Operand, upper: Operand) !Self {
        if (self.dtype != .float) return error.TypeMismatch;
        if (lower == .scalar and upper == .scalar and lower.scalar > upper.scalar) return error.InvalidBounds;

        const shape = try broadcastShapes(&.{ self.shape, lower.shape(), upper.shape() });
        defer mem_utils.getAllocator().free(shape);
        const result = try initChecked(shape);
        for (result.data, 0..) |*element, index| {
            const lo = broadcastValue(lower, result, index);
            const hi = broadcastValue(upper, result, index);
            if (lo > hi) return error.InvalidBounds;
            const value = self.data[broadcastOffset(self, result, index)];
            element.* = Arithmetic.maximum.apply(lo, Arithmetic.minimum.apply(value, hi));
        }
        return result;
    }

    pub fn compareChecked(comptime operation: Comparison, left: Operand, right: Operand) !Self {
        const shape = try broadcastShape(left, right);
        const allocator = mem_utils.getAllocator();
        defer allocator.free(shape);
        const result = try initTyped(shape, .boolean);
        for (result.mask_data, 0..) |*element, index| {
            const a = broadcastValue(left, result, index);
            const b = broadcastValue(right, result, index);
            element.* = switch (operation) {
                .equal => a == b,
                .not_equal => a != b,
                .less => a < b,
                .less_equal => a <= b,
                .greater => a > b,
                .greater_equal => a >= b,
            };
        }
        return result;
    }

    pub fn logicalChecked(self: Self, other: Self, comptime conjunction: bool) !Self {
        if (self.dtype != .boolean or other.dtype != .boolean) return error.TypeMismatch;
        const shape = try broadcastShape(.{ .array = self }, .{ .array = other });
        defer mem_utils.getAllocator().free(shape);
        const result = try initTyped(shape, .boolean);
        for (result.mask_data, 0..) |*element, index| {
            const a = self.mask_data[broadcastOffset(self, result, index)];
            const b = other.mask_data[broadcastOffset(other, result, index)];
            element.* = if (conjunction) a and b else a or b;
        }
        return result;
    }

    pub fn logicalNotChecked(self: Self) !Self {
        if (self.dtype != .boolean) return error.TypeMismatch;
        const result = try initTyped(self.shape, .boolean);
        for (result.mask_data, self.mask_data) |*out, value| out.* = !value;
        return result;
    }

    pub const Choice = union(enum) {
        array: Self,
        number: f64,
        boolean: bool,

        fn shape(self: Choice) []const usize {
            return if (self == .array) self.array.shape else &.{};
        }

        fn dtype(self: Choice) DType {
            return switch (self) {
                .array => |array| array.dtype,
                .number => .float,
                .boolean => .boolean,
            };
        }
    };

    pub fn whereChecked(mask: Self, when_true: Choice, when_false: Choice) !Self {
        if (mask.dtype != .boolean or when_true.dtype() != when_false.dtype()) return error.TypeMismatch;
        const shape = try broadcastShapes(&.{ mask.shape, when_true.shape(), when_false.shape() });
        defer mem_utils.getAllocator().free(shape);
        const result = try initTyped(shape, when_true.dtype());
        for (0..result.size()) |index| {
            const choice = if (mask.mask_data[broadcastOffset(mask, result, index)]) when_true else when_false;
            switch (choice) {
                .number => |value| result.data[index] = value,
                .boolean => |value| result.mask_data[index] = value,
                .array => |source| {
                    const offset = broadcastOffset(source, result, index);
                    switch (source.dtype) {
                        .float => result.data[index] = source.data[offset],
                        .boolean => result.mask_data[index] = source.mask_data[offset],
                    }
                },
            }
        }
        return result;
    }

    pub fn selectChecked(self: Self, mask: Self) !Self {
        const count = try self.maskCount(mask);
        const result = try initTyped(&.{count}, self.dtype);
        var index: usize = 0;
        for (mask.mask_data, 0..) |selected, offset| {
            if (!selected) continue;
            self.copyElements(result, index, offset, 1);
            index += 1;
        }
        return result;
    }

    const MaskError = error{ TypeMismatch, DimensionMismatch };

    fn maskCount(self: Self, mask: Self) MaskError!usize {
        if (mask.dtype != .boolean) return error.TypeMismatch;
        if (!std.mem.eql(usize, self.shape, mask.shape)) return error.DimensionMismatch;
        var count: usize = 0;
        for (mask.mask_data) |selected| count += @intFromBool(selected);
        return count;
    }

    pub const MaskAssignment = union(enum) { float: f64, boolean: bool, array: Self };

    pub fn assignMaskChecked(self: Self, mask: Self, assignment: MaskAssignment) (MaskError || error{AssignmentLengthMismatch})!void {
        const count = try self.maskCount(mask);
        switch (assignment) {
            .float => |value| {
                if (self.dtype != .float) return error.TypeMismatch;
                for (self.data, mask.mask_data) |*out, selected| {
                    if (selected) out.* = value;
                }
            },
            .boolean => |value| {
                if (self.dtype != .boolean) return error.TypeMismatch;
                for (self.mask_data, mask.mask_data) |*out, selected| {
                    if (selected) out.* = value;
                }
            },
            .array => |source| {
                if (source.dtype != self.dtype) return error.TypeMismatch;
                if (source.rank != 1 or source.size() != count) return error.AssignmentLengthMismatch;
                // When the source is this array, a valid assignment has
                // selected every element and would copy each value to itself.
                if (source == self) return;
                var index: usize = 0;
                for (mask.mask_data, 0..) |selected, offset| {
                    if (!selected) continue;
                    source.copyElements(self, offset, index, 1);
                    index += 1;
                }
            },
        }
    }

    fn copyElements(self: Self, result: Self, destination: usize, source: usize, count: usize) void {
        switch (self.dtype) {
            .float => @memcpy(result.data[destination..][0..count], self.data[source..][0..count]),
            .boolean => @memcpy(result.mask_data[destination..][0..count], self.mask_data[source..][0..count]),
        }
    }

    fn legacyArithmetic(self: Self, other: Self, comptime operation: Arithmetic) ?Self {
        return arithmeticChecked(operation, .{ .array = self }, .{ .array = other }) catch |err| {
            switch (err) {
                error.DimensionMismatch, error.DivisionByZero => return null,
                else => legacyAllocationFailure(err),
            }
        };
    }

    pub fn add(self: Self, other: Self) ?Self {
        return self.legacyArithmetic(other, .add);
    }

    pub fn subtract(self: Self, other: Self) ?Self {
        return self.legacyArithmetic(other, .subtract);
    }

    pub fn multiply(self: Self, other: Self) ?Self {
        return self.legacyArithmetic(other, .multiply);
    }

    pub fn divide(self: Self, other: Self) ?Self {
        return self.legacyArithmetic(other, .divide);
    }

    pub fn matmul(self: Self, other: Self) ?Self {
        return self.matmulChecked(other) catch null;
    }

    /// Matrix multiplication for 2D tensors (matrices)
    /// For self[m×n] @ other[n×p], returns result[m×p]
    /// Uses blocked algorithm for better cache locality
    pub fn matmulChecked(self: Self, other: Self) error{ TypeMismatch, DimensionMismatch, InvalidArgument, NumberOutOfRange, OutOfMemory }!Self {
        if (self.dtype != .float or other.dtype != .float) return error.TypeMismatch;
        if (self.rank != 2 or other.rank != 2 or self.shape[1] != other.shape[0])
            return error.DimensionMismatch;

        const m = self.shape[0];
        const n = self.shape[1];
        const p = other.shape[1];
        const result = try initChecked(&.{ m, p });
        if (n == 0 or result.size() == 0) return result;

        multiplyMatrices(self.data, other.data, result.data, m, n, p);
        return result;
    }

    const DiagonalLayout = struct {
        length: usize,
        start: usize = 0,
        stride: usize = 0,
        matrix_size: usize = 0,
    };

    fn diagonalLayout(self: Self, offset: i32) DiagonalLayout {
        const rows = self.shape[self.rank - 2];
        const columns = self.shape[self.rank - 1];
        const row: usize = if (offset < 0) @intCast(@abs(offset)) else 0;
        const column: usize = if (offset > 0) @intCast(offset) else 0;
        const length = @min(rows -| row, columns -| column);
        if (length == 0 or self.size() == 0) return .{ .length = length };
        return .{ .length = length, .start = row * columns + column, .stride = columns + 1, .matrix_size = rows * columns };
    }

    pub fn diagonalChecked(self: Self, offset: i32) !Self {
        if (self.rank < 2) return error.DimensionMismatch;
        const layout = self.diagonalLayout(offset);
        const allocator = mem_utils.getAllocator();
        const shape = try allocator.dupe(usize, self.shape[0 .. self.rank - 1]);
        defer allocator.free(shape);
        shape[shape.len - 1] = layout.length;
        const result = try initTyped(shape, self.dtype);
        if (result.size() == 0) return result;

        for (0..result.size() / layout.length) |batch| {
            const start = batch * layout.matrix_size + layout.start;
            for (0..layout.length) |index| {
                self.copyElements(result, batch * layout.length + index, start + index * layout.stride, 1);
            }
        }
        return result;
    }

    pub fn diagChecked(self: Self, offset: i32) !Self {
        if (self.rank != 1) return error.DimensionMismatch;
        const extent = std.math.add(usize, self.size(), @abs(offset)) catch return error.NumberOutOfRange;
        const result = try initTyped(&.{ extent, extent }, self.dtype);
        const layout = result.diagonalLayout(offset);
        for (0..layout.length) |index| {
            self.copyElements(result, layout.start + index * layout.stride, index, 1);
        }
        return result;
    }

    pub fn triangularChecked(self: Self, offset: i32, comptime upper: bool) !Self {
        if (self.rank < 2) return error.DimensionMismatch;
        const result = try initTyped(self.shape, self.dtype);
        if (result.size() == 0) return result;

        const rows = self.shape[self.rank - 2];
        const columns = self.shape[self.rank - 1];
        for (0..self.size() / columns) |row_index| {
            const row = row_index % rows;
            const boundary = @as(i128, row) + offset + @as(i128, @intFromBool(!upper));
            const split: usize = @intCast(std.math.clamp(boundary, 0, @as(i128, columns)));
            const start = row_index * columns + if (upper) split else 0;
            const count = if (upper) columns - split else split;
            if (count != 0) self.copyElements(result, start, start, count);
        }
        return result;
    }

    fn traceMatrix(self: Self, layout: DiagonalLayout, batch: usize) !f64 {
        var total: f64 = 0;
        const start = batch * layout.matrix_size + layout.start;
        for (0..layout.length) |index| {
            const value = self.data[start + index * layout.stride];
            if (!std.math.isFinite(value)) return error.InvalidArgument;
            total += value;
        }
        if (!std.math.isFinite(total)) return error.NumericalFailure;
        return total;
    }

    pub fn traceChecked(self: Self, offset: i32) !f64 {
        if (self.rank != 2) return error.DimensionMismatch;
        return self.traceMatrix(self.diagonalLayout(offset), 0);
    }

    pub fn batchTraceChecked(self: Self, offset: i32) !Self {
        if (self.rank < 3) return error.DimensionMismatch;
        const result = try initChecked(self.shape[0 .. self.rank - 2]);
        const layout = self.diagonalLayout(offset);
        if (layout.length == 0) return result;
        for (result.data, 0..) |*element, batch| element.* = try self.traceMatrix(layout, batch);
        return result;
    }

    fn matrixBatchOffset(source: Self, result: Self, index: usize, batch_rank: usize) usize {
        const source_batch_rank = source.rank -| 2;
        const leading = batch_rank - source_batch_rank;
        var offset: usize = 0;
        for (0..source_batch_rank) |axis| {
            const extent = source.shape[axis];
            if (extent == 1) continue;
            const coordinate = (index / result.stride[leading + axis]) % extent;
            offset += coordinate * source.stride[axis];
        }
        return offset;
    }

    pub fn batchedMatmulChecked(self: Self, other: Self) !Self {
        if (self.dtype != .float or other.dtype != .float) return error.TypeMismatch;
        if (self.rank == 1 and other.rank == 1) return error.DimensionMismatch;
        if (self.rank == 2 and other.rank == 2) return self.matmulChecked(other);

        const left_vector = self.rank == 1;
        const right_vector = other.rank == 1;
        const m = if (left_vector) 1 else self.shape[self.rank - 2];
        const n = self.shape[self.rank - 1];
        const p = if (right_vector) 1 else other.shape[other.rank - 1];
        if (n != other.shape[other.rank -| 2]) return error.DimensionMismatch;

        const left_batch_rank = self.rank -| 2;
        const right_batch_rank = other.rank -| 2;
        const batch_rank = @max(left_batch_rank, right_batch_rank);
        const matrix_rank = @as(usize, @intFromBool(!left_vector)) + @as(usize, @intFromBool(!right_vector));
        const allocator = mem_utils.getAllocator();
        const shape = try allocator.alloc(usize, batch_rank + matrix_rank);
        defer allocator.free(shape);
        const left_start = batch_rank - left_batch_rank;
        const right_start = batch_rank - right_batch_rank;
        for (shape[0..batch_rank], 0..) |*extent, axis| {
            const left = if (axis < left_start) 1 else self.shape[axis - left_start];
            const right = if (axis < right_start) 1 else other.shape[axis - right_start];
            extent.* = try broadcastExtent(left, right);
        }
        if (!left_vector) shape[batch_rank] = m;
        if (!right_vector) shape[shape.len - 1] = p;
        const result = try initChecked(shape);
        if (n == 0 or result.size() == 0) return result;

        var destination: usize = 0;
        while (destination < result.data.len) : (destination += m * p) {
            const a = matrixBatchOffset(self, result, destination, batch_rank);
            const b = matrixBatchOffset(other, result, destination, batch_rank);
            multiplyMatrices(self.data[a..][0 .. m * n], other.data[b..][0 .. n * p], result.data[destination..][0 .. m * p], m, n, p);
        }
        return result;
    }

    pub fn kronChecked(self: Self, other: Self) !Self {
        if (self.dtype != .float or other.dtype != .float) return error.TypeMismatch;

        const rank = @max(self.rank, other.rank);
        const allocator = mem_utils.getAllocator();
        const shape = try allocator.alloc(usize, rank);
        defer allocator.free(shape);
        const left_start = rank - self.rank;
        const right_start = rank - other.rank;
        for (shape, 0..) |*extent, axis| {
            const left = if (axis < left_start) 1 else self.shape[axis - left_start];
            const right = if (axis < right_start) 1 else other.shape[axis - right_start];
            extent.* = std.math.mul(usize, left, right) catch return error.NumberOutOfRange;
        }

        const result = try initChecked(shape);
        for (result.data, 0..) |*element, index| {
            var left_offset: usize = 0;
            var right_offset: usize = 0;
            for (shape, result.stride, 0..) |extent, stride, axis| {
                const coordinate = (index / stride) % extent;
                const right = if (axis < right_start) 1 else other.shape[axis - right_start];
                if (axis >= left_start) left_offset += (coordinate / right) * self.stride[axis - left_start];
                if (axis >= right_start) right_offset += (coordinate % right) * other.stride[axis - right_start];
            }
            element.* = self.data[left_offset] * other.data[right_offset];
        }
        return result;
    }

    pub const Contraction = union(enum) { array: Self, scalar: f64 };

    pub fn tensordotChecked(self: Self, other: Self, axes: usize) !Contraction {
        if (self.dtype != .float or other.dtype != .float) return error.TypeMismatch;
        if (axes > self.rank or axes > other.rank) return error.IndexOutOfBounds;
        const left_rank = self.rank - axes;
        const contracted = self.shape[left_rank..];
        if (!std.mem.eql(usize, contracted, other.shape[0..axes])) return error.DimensionMismatch;

        const left_shape = self.shape[0..left_rank];
        const right_shape = other.shape[axes..];
        const rank = left_shape.len + right_shape.len;
        if (rank == 0) return .{ .scalar = dotSlices(self.data, other.data) };

        const allocator = mem_utils.getAllocator();
        const shape = try allocator.alloc(usize, rank);
        defer allocator.free(shape);
        @memcpy(shape[0..left_rank], left_shape);
        @memcpy(shape[left_rank..], right_shape);
        const result = try initChecked(shape);
        if (result.data.len == 0 or self.data.len == 0 or other.data.len == 0) return .{ .array = result };

        const inner = if (contracted.len == 0) 1 else try checkedSize(contracted);
        multiplyMatrices(self.data, other.data, result.data, self.data.len / inner, inner, other.data.len / inner);
        return .{ .array = result };
    }

    pub fn flatDotChecked(self: Self, other: Self) !f64 {
        if (self.dtype != .float or other.dtype != .float) return error.TypeMismatch;
        if (self.data.len != other.data.len) return error.DimensionMismatch;
        return dotSlices(self.data, other.data);
    }

    pub fn dotSlices(left: []const f64, right: []const f64) f64 {
        var total: f64 = 0;
        for (left, right) |a, b| total += a * b;
        return total;
    }

    pub const VectorScale = struct {
        scale: f64,
        scaled_norm: f64,

        pub fn init(source: Self) !VectorScale {
            if (source.rank != 1) return error.DimensionMismatch;
            return fromSlice(source.data, source.data.len, 1);
        }

        pub fn fromSlice(values: []const f64, extent: usize, stride: usize) error{InvalidArgument}!VectorScale {
            var scale: f64 = 0;
            for (0..extent) |index| {
                const value = values[index * stride];
                if (!std.math.isFinite(value)) return error.InvalidArgument;
                scale = @max(scale, @abs(value));
            }
            if (scale == 0) return .{ .scale = 0, .scaled_norm = 0 };
            var squares: f64 = 0;
            for (0..extent) |index| {
                const scaled = values[index * stride] / scale;
                squares += scaled * scaled;
            }
            return .{ .scale = scale, .scaled_norm = @sqrt(squares) };
        }

        pub fn unit(scale: VectorScale, value: f64) f64 {
            return (value / scale.scale) / scale.scaled_norm;
        }
    };

    const Projection = union(enum) {
        ordinary: f64,
        scaled: [2]VectorScale,
    };

    pub fn projectionInto(destination: []f64, source: []const f64, direction: []const f64, projection: Projection, comptime reject: bool) error{NumberOutOfRange}!void {
        switch (projection) {
            .ordinary => |coefficient| for (destination, source, direction) |*element, value, axis_value| {
                const component = coefficient * axis_value;
                element.* = if (reject) value - component else component;
            },
            .scaled => |scales| {
                const source_scale = scales[0].scale;
                if (source_scale == 0) {
                    @memset(destination, 0);
                    return;
                }
                const direction_scale = scales[1];
                // Avoid overflowing a dot product when the result is representable.
                var coefficient: f64 = 0;
                for (source, direction) |value, axis_value| {
                    coefficient += (value / source_scale) * direction_scale.unit(axis_value);
                }
                for (destination, source, direction) |*element, value, axis_value| {
                    const unit = direction_scale.unit(axis_value);
                    const component = if (reject) @mulAdd(f64, -coefficient, unit, value / source_scale) else coefficient * unit;
                    element.* = component * source_scale;
                    if (!std.math.isFinite(element.*)) return error.NumberOutOfRange;
                }
            },
        }
    }

    pub fn distanceSlices(left: []const f64, right: []const f64, comptime accumulation: enum { squares, scaled }) f64 {
        var total: f64 = 0;
        for (left, right) |a, b| {
            const delta = a - b;
            total = switch (accumulation) {
                .squares => total + delta * delta,
                .scaled => std.math.hypot(total, delta),
            };
        }
        return if (accumulation == .squares) @sqrt(total) else total;
    }

    pub fn cross3(left: *const [3]f64, right: *const [3]f64) [3]f64 {
        return .{
            left[1] * right[2] - left[2] * right[1],
            left[2] * right[0] - left[0] * right[2],
            left[0] * right[1] - left[1] * right[0],
        };
    }

    pub fn innerChecked(self: Self, other: Self) !Contraction {
        if (self.dtype != .float or other.dtype != .float) return error.TypeMismatch;
        const width = self.shape[self.rank - 1];
        if (width != other.shape[other.rank - 1]) return error.DimensionMismatch;
        const left_shape = self.shape[0 .. self.rank - 1];
        const right_shape = other.shape[0 .. other.rank - 1];
        const rank = left_shape.len + right_shape.len;
        if (rank == 0) return .{ .scalar = dotSlices(self.data, other.data) };

        const allocator = mem_utils.getAllocator();
        const shape = try allocator.alloc(usize, rank);
        defer allocator.free(shape);
        @memcpy(shape[0..left_shape.len], left_shape);
        @memcpy(shape[left_shape.len..], right_shape);
        const result = try initChecked(shape);
        if (result.size() == 0 or width == 0) return .{ .array = result };

        const right_rows = other.data.len / width;
        for (result.data, 0..) |*element, index| {
            const a = (index / right_rows) * width;
            const b = (index % right_rows) * width;
            element.* = dotSlices(self.data[a..][0..width], other.data[b..][0..width]);
        }
        return .{ .array = result };
    }

    pub fn multiplyMatrices(left: []const f64, right: []const f64, result: []f64, m: usize, n: usize, p: usize) void {
        const block_size = 64;
        if (m < block_size or n < block_size or p < block_size) {
            for (0..m) |i| {
                for (0..p) |j| {
                    var accum: f64 = 0;
                    for (0..n) |k| accum += left[i * n + k] * right[k * p + j];
                    result[i * p + j] = accum;
                }
            }
            return;
        }

        var bi: usize = 0;
        while (bi < m) : (bi += block_size) {
            const i_end = @min(bi + block_size, m);
            var bj: usize = 0;
            while (bj < p) : (bj += block_size) {
                const j_end = @min(bj + block_size, p);
                var bk: usize = 0;
                while (bk < n) : (bk += block_size) {
                    const k_end = @min(bk + block_size, n);
                    for (bi..i_end) |i| {
                        for (bj..j_end) |j| {
                            var accum: f64 = 0;
                            for (bk..k_end) |k| accum += left[i * n + k] * right[k * p + j];
                            result[i * p + j] += accum;
                        }
                    }
                }
            }
        }
    }

    /// Solve a square system with one (rank-1) or several (rank-2) right-hand sides.
    pub fn solveChecked(self: Self, rhs: Self) !Self {
        if (self.dtype != .float or rhs.dtype != .float) return error.TypeMismatch;
        if (self.rank != 2 or self.shape[0] != self.shape[1] or rhs.rank > 2 or rhs.shape[0] != self.shape[0])
            return error.DimensionMismatch;

        const allocator = mem_utils.getAllocator();
        const coefficients = try allocator.dupe(f64, self.data);
        defer allocator.free(coefficients);
        const solution = try allocator.dupe(f64, rhs.data);
        defer allocator.free(solution);
        try @import("linear_solve.zig").solve(.row_major, coefficients, solution, self.shape[0], if (rhs.rank == 1) 1 else rhs.shape[1], 0);
        const result = try initChecked(rhs.shape);
        @memcpy(result.data, solution);
        return result;
    }

    pub fn solveTriangularChecked(self: Self, rhs: Self, lower: bool, unit_diagonal: bool) !Self {
        if (self.dtype != .float or rhs.dtype != .float) return error.TypeMismatch;
        if (self.rank != 2 or self.shape[0] != self.shape[1] or rhs.rank > 2 or rhs.shape[0] != self.shape[0])
            return error.DimensionMismatch;

        const result = try rhs.reshapeChecked(rhs.shape);
        const columns = if (rhs.rank == 1) 1 else rhs.shape[1];
        try @import("linear_solve.zig").solveTriangular(.row_major, self.data, result.data, self.shape[0], columns, lower, unit_diagonal);
        return result;
    }

    pub fn choSolveChecked(self: Self, rhs: Self) !Self {
        if (self.dtype != .float or rhs.dtype != .float) return error.TypeMismatch;
        if (self.rank != 2 or self.shape[0] != self.shape[1] or rhs.rank > 2 or rhs.shape[0] != self.shape[0])
            return error.DimensionMismatch;

        const result = try rhs.reshapeChecked(rhs.shape);
        const columns = if (rhs.rank == 1) 1 else rhs.shape[1];
        try @import("linear_solve.zig").solveCholesky(self.data, result.data, self.shape[0], columns);
        return result;
    }

    pub fn luChecked(self: Self) !struct { lower: Self, upper: Self, permutation: Self } {
        if (self.dtype != .float) return error.TypeMismatch;
        if (self.rank != 2 or self.shape[0] != self.shape[1]) return error.DimensionMismatch;

        const n = self.shape[0];
        const allocator = mem_utils.getAllocator();
        const packed_data = try allocator.dupe(f64, self.data);
        defer allocator.free(packed_data);
        const row_order = try allocator.alloc(usize, n);
        defer allocator.free(row_order);
        _ = try @import("linear_solve.zig").factorLU(.row_major, packed_data, row_order, 0);

        const lower = try initChecked(self.shape);
        const upper = try initChecked(self.shape);
        const permutation = try initChecked(self.shape);
        for (row_order, 0..) |original_row, row| {
            const start = row * n;
            const diagonal = start + row;
            @memcpy(lower.data[start..diagonal], packed_data[start..diagonal]);
            @memcpy(upper.data[diagonal..][0 .. n - row], packed_data[diagonal..][0 .. n - row]);
            lower.data[diagonal] = 1;
            permutation.data[start + original_row] = 1;
        }
        return .{ .lower = lower, .upper = upper, .permutation = permutation };
    }

    pub fn luSolveChecked(lower: Self, upper: Self, permutation: Self, rhs: Self) !Self {
        const rows = try lower.squareSize();
        if (try upper.squareSize() != rows or try permutation.squareSize() != rows or rhs.rank > 2 or rhs.shape[0] != rows)
            return error.DimensionMismatch;
        if (rhs.dtype != .float) return error.TypeMismatch;

        const allocator = mem_utils.getAllocator();
        const seen = try allocator.alloc(bool, rows);
        defer allocator.free(seen);
        @memset(seen, false);

        const columns = if (rhs.rank == 1) 1 else rhs.shape[1];
        const result = try initChecked(rhs.shape);
        for (0..rows) |row| {
            var original: ?usize = null;
            for (permutation.data[row * rows ..][0..rows], 0..) |entry, column| {
                if (entry == 0) continue;
                if (entry != 1 or original != null or seen[column]) return error.InvalidPermutation;
                original = column;
                seen[column] = true;
            }
            const source = original orelse return error.InvalidPermutation;
            @memcpy(result.data[row * columns ..][0..columns], rhs.data[source * columns ..][0..columns]);
        }

        const solve = @import("linear_solve.zig").solveTriangular;
        try solve(.row_major, lower.data, result.data, rows, columns, true, true);
        try solve(.row_major, upper.data, result.data, rows, columns, false, false);
        return result;
    }

    pub fn identityChecked(n: usize) !Self {
        const identity = try initChecked(&.{ n, n });
        for (0..n) |index| identity.data[index * n + index] = 1;
        return identity;
    }

    fn squareSize(self: Self) error{ TypeMismatch, DimensionMismatch }!usize {
        if (self.dtype != .float) return error.TypeMismatch;
        if (self.rank != 2 or self.shape[0] != self.shape[1]) return error.DimensionMismatch;
        return self.shape[0];
    }

    pub fn inverseChecked(self: Self) !Self {
        const n = try self.squareSize();
        const allocator = mem_utils.getAllocator();
        const coefficients = try allocator.dupe(f64, self.data);
        defer allocator.free(coefficients);
        const result = try identityChecked(n);
        try @import("linear_solve.zig").solve(.row_major, coefficients, result.data, n, n, 0);
        return result;
    }

    const ScaledDeterminant = struct { mantissa: f64, exponent: i64 };

    fn scaledDeterminant(self: Self) !ScaledDeterminant {
        const n = try self.squareSize();
        const allocator = mem_utils.getAllocator();
        const packed_data = try allocator.dupe(f64, self.data);
        defer allocator.free(packed_data);
        const permutation = try allocator.alloc(usize, n);
        defer allocator.free(permutation);
        const swaps = @import("linear_solve.zig").factorLU(.row_major, packed_data, permutation, 0) catch |err| switch (err) {
            error.SingularMatrix => return .{ .mantissa = 0, .exponent = 0 },
            else => return err,
        };
        var mantissa: f64 = if (swaps % 2 == 0) 1 else -1;
        var exponent: i64 = 0;
        // Accumulate exponents separately to avoid overflow or underflow
        // from intermediate products when the final determinant fits.
        for (0..n) |index| {
            const diagonal = std.math.frexp(packed_data[index * n + index]);
            const product = std.math.frexp(mantissa * diagonal.significand);
            mantissa = product.significand;
            exponent += @as(i64, diagonal.exponent) + product.exponent;
        }
        return .{ .mantissa = mantissa, .exponent = exponent };
    }

    pub fn determinantChecked(self: Self) !f64 {
        const scaled = try self.scaledDeterminant();
        const result = std.math.ldexp(scaled.mantissa, @intCast(std.math.clamp(scaled.exponent, -2048, 2048)));
        if (!std.math.isFinite(result)) return error.NumericalFailure;
        return result;
    }

    pub fn signedLogDeterminantChecked(self: Self) !struct { sign: i32, log_abs: f64 } {
        const scaled = try self.scaledDeterminant();
        if (scaled.mantissa == 0) return .{ .sign = 0, .log_abs = -std.math.inf(f64) };

        const absolute = @abs(scaled.mantissa);
        const log_abs = if (scaled.exponent == 0 or scaled.exponent == 1)
            @log(std.math.ldexp(absolute, @intCast(scaled.exponent)))
        else
            @mulAdd(f64, @floatFromInt(scaled.exponent), std.math.ln2, @log(absolute));
        return .{ .sign = if (scaled.mantissa < 0) -1 else 1, .log_abs = log_abs };
    }

    pub fn choleskyChecked(self: Self) !Self {
        if (self.dtype != .float) return error.TypeMismatch;
        if (self.rank != 2 or self.shape[0] != self.shape[1]) return error.DimensionMismatch;
        const lower = try initChecked(self.shape);
        try @import("linear_solve.zig").cholesky(.row_major, self.data, lower.data, self.shape[0], .{
            .relative_symmetry = 1e-12,
        });
        return lower;
    }

    fn legacyAllocationFailure(err: anyerror) noreturn {
        std.debug.print("Failed to calculate tensor result: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    }

    /// Scalar addition
    pub fn addScalar(self: Self, scalar: f64) Self {
        return arithmeticChecked(.add, .{ .array = self }, .{ .scalar = scalar }) catch |err| legacyAllocationFailure(err);
    }

    /// Scalar multiplication
    pub fn scalarMultiply(self: Self, scalar: f64) Self {
        return arithmeticChecked(.multiply, .{ .array = self }, .{ .scalar = scalar }) catch |err| legacyAllocationFailure(err);
    }

    /// Sum of all elements
    pub fn sum(self: Self) f64 {
        return sumValues(self.data[0..self.size()]);
    }

    /// Preserve the four-lane accumulation order of legacy vector reductions.
    pub fn laneSum(values: []const f64, center: ?f64) f64 {
        const Batch = @Vector(4, f64);
        var totals: Batch = @splat(0);
        var index: usize = 0;
        while (index + 4 <= values.len) : (index += 4) {
            const batch: Batch = values[index..][0..4].*;
            if (center) |center_value| {
                const offsets = batch - @as(Batch, @splat(center_value));
                totals += offsets * offsets;
            } else {
                totals += batch;
            }
        }
        var total = @reduce(.Add, totals);
        for (values[index..]) |value| {
            if (center) |center_value| {
                const offset = value - center_value;
                total += offset * offset;
            } else {
                total += value;
            }
        }
        return total;
    }

    pub fn vectorExtremum(values: []const f64, comptime operation: enum { min, max }) f64 {
        if (values.len == 0) return 0;
        return extremumInSlice(if (operation == .min) .min else .max, values, values.len, 1, false);
    }

    pub fn sumValues(values: []const f64) f64 {
        var total: f64 = 0;
        for (values) |value| total += value;
        return total;
    }

    /// Mean of all elements
    pub fn mean(self: Self) f64 {
        if (self.size() == 0) return 0;
        return self.sum() / @as(f64, @floatFromInt(self.size()));
    }

    fn reducedShape(self: Self, axis: usize) ![]usize {
        if (self.rank < 2 or axis >= self.rank) return error.InvalidArgument;
        const shape = try mem_utils.getAllocator().alloc(usize, self.rank - 1);
        @memcpy(shape[0..axis], self.shape[0..axis]);
        @memcpy(shape[axis..], self.shape[axis + 1 ..]);
        return shape;
    }

    inline fn isNonzeroAt(self: Self, index: usize) bool {
        return switch (self.dtype) {
            .float => self.data[index] != 0,
            .boolean => self.mask_data[index],
        };
    }

    pub fn countNonzero(self: Self) usize {
        var count: usize = 0;
        for (0..self.size()) |index| count += @intFromBool(self.isNonzeroAt(index));
        return count;
    }

    pub fn argwhereChecked(self: Self) !Self {
        const result = try initChecked(&.{ self.countNonzero(), self.rank });
        if (result.data.len == 0) return result;

        var output_index: usize = 0;
        for (0..self.size()) |index| {
            if (!self.isNonzeroAt(index)) continue;
            for (self.shape, self.stride) |extent, stride| {
                result.data[output_index] = @floatFromInt((index / stride) % extent);
                output_index += 1;
            }
        }
        return result;
    }

    fn coordinateRowCount(self: Self, coordinates: Self) !usize {
        if (coordinates.dtype != .float) return error.TypeMismatch;
        if (coordinates.rank != 2 or coordinates.shape[1] != self.rank) return error.DimensionMismatch;
        return coordinates.shape[0];
    }

    fn coordinateRowOffset(self: Self, coordinates: Self, row: usize) !usize {
        const start = row * self.rank;
        var offset: usize = 0;
        for (coordinates.data[start..][0..self.rank], 0..) |coordinate, axis| {
            offset += try self.coordinateOffset(axis, coordinate);
        }
        return offset;
    }

    pub fn gatherChecked(self: Self, coordinates: Self) !Self {
        const rows = try self.coordinateRowCount(coordinates);
        const result = try initTyped(&.{rows}, self.dtype);
        for (0..rows) |row| {
            const offset = try self.coordinateRowOffset(coordinates, row);
            self.copyElements(result, row, offset, 1);
        }
        return result;
    }

    fn initAxisSelection(self: Self, axis: usize, length: usize) !Self {
        if (axis >= self.rank) return error.IndexOutOfBounds;
        const allocator = mem_utils.getAllocator();
        const shape = try allocator.dupe(usize, self.shape);
        defer allocator.free(shape);
        shape[axis] = length;
        return initTyped(shape, self.dtype);
    }

    pub fn broadcastToChecked(self: Self, shape: []const usize) !Self {
        if (shape.len < self.rank) return error.DimensionMismatch;
        for (self.shape, shape[shape.len - self.rank ..]) |source, target| {
            if (source != 1 and source != target) return error.DimensionMismatch;
        }

        const result = try initTyped(shape, self.dtype);
        for (0..result.size()) |index| {
            self.copyElements(result, index, broadcastOffset(self, result, index), 1);
        }
        return result;
    }

    pub fn tileChecked(self: Self, repetitions: []const usize) !Self {
        const rank = @max(self.rank, repetitions.len);
        const allocator = mem_utils.getAllocator();
        const shape = try allocator.alloc(usize, rank);
        defer allocator.free(shape);

        const source_start = rank - self.rank;
        const repetitions_start = rank - repetitions.len;
        for (shape, 0..) |*extent, axis| {
            const source = if (axis < source_start) 1 else self.shape[axis - source_start];
            const count = if (axis < repetitions_start) 1 else repetitions[axis - repetitions_start];
            extent.* = std.math.mul(usize, source, count) catch return error.NumberOutOfRange;
        }
        const result = try initTyped(shape, self.dtype);
        if (result.size() == 0) return result;

        // The last source axis tiles in contiguous blocks.
        const width = self.shape[self.rank - 1];
        var destination: usize = 0;
        while (destination < result.size()) : (destination += width) {
            var source_offset: usize = 0;
            for (0..self.rank - 1) |axis| {
                const output_axis = source_start + axis;
                const coordinate = (destination / result.stride[output_axis]) % self.shape[axis];
                source_offset += coordinate * self.stride[axis];
            }
            self.copyElements(result, destination, source_offset, width);
        }
        return result;
    }

    pub fn repeatChecked(self: Self, count: usize, axis: ?usize) !Self {
        const selected = axis orelse 0;
        if (selected >= self.rank) return error.IndexOutOfBounds;
        const extent = if (axis == null) self.size() else self.shape[selected];
        const length = std.math.mul(usize, extent, count) catch return error.NumberOutOfRange;
        const result = if (axis == null)
            try initTyped(&.{length}, self.dtype)
        else
            try self.initAxisSelection(selected, length);
        if (result.size() == 0) return result;

        const width = if (axis == null) 1 else self.stride[selected];
        var destination: usize = 0;
        var source: usize = 0;
        while (source < self.size()) : (source += width) {
            for (0..count) |_| {
                self.copyElements(result, destination, source, width);
                destination += width;
            }
        }
        return result;
    }

    pub const PaddingValue = union(enum) { number: f64, boolean: bool };

    pub fn padAxisChecked(self: Self, axis: usize, before: usize, after: usize, fill: PaddingValue) !Self {
        if (axis >= self.rank) return error.IndexOutOfBounds;
        if ((self.dtype == .boolean) != (fill == .boolean)) return error.TypeMismatch;
        const extent = self.shape[axis];
        const left_padded = std.math.add(usize, extent, before) catch return error.NumberOutOfRange;
        const length = std.math.add(usize, left_padded, after) catch return error.NumberOutOfRange;
        const result = try self.initAxisSelection(axis, length);
        switch (fill) {
            .number => |value| @memset(result.data, value),
            .boolean => |value| @memset(result.mask_data, value),
        }
        if (self.size() == 0) return result;

        const inner = self.stride[axis];
        const input_block = extent * inner;
        const output_block = length * inner;
        for (0..self.size() / input_block) |block| {
            self.copyElements(result, block * output_block + before * inner, block * input_block, input_block);
        }
        return result;
    }

    pub fn rollAxisChecked(self: Self, axis: usize, shift: i32) !Self {
        if (axis >= self.rank) return error.IndexOutOfBounds;
        const result = try initTyped(self.shape, self.dtype);
        if (result.size() == 0) return result;

        const extent = self.shape[axis];
        const width = self.stride[axis];
        const block = extent * width;
        const tail = @as(usize, @intCast(@mod(@as(i128, shift), @as(i128, extent)))) * width;
        const head = block - tail;
        for (0..self.size() / block) |slice_index| {
            const start = slice_index * block;
            if (tail != 0) self.copyElements(result, start, start + head, tail);
            self.copyElements(result, start + tail, start, head);
        }
        return result;
    }

    pub fn flipAxisChecked(self: Self, axis: usize) !Self {
        if (axis >= self.rank) return error.IndexOutOfBounds;
        const result = try initTyped(self.shape, self.dtype);
        if (result.size() == 0) return result;

        const extent = self.shape[axis];
        const width = self.stride[axis];
        const block_width = extent * width;
        for (0..self.size() / block_width) |block| {
            const start = block * block_width;
            for (0..extent) |coordinate| {
                self.copyElements(result, start + coordinate * width, start + (extent - 1 - coordinate) * width, width);
            }
        }
        return result;
    }

    pub fn takeAxisChecked(self: Self, axis: usize, selection: []const f64) !Self {
        const result = try self.initAxisSelection(axis, selection.len);
        const inner = self.stride[axis];
        const source_block = self.shape[axis] * inner;
        const outer = if (source_block == 0) 0 else self.size() / source_block;
        for (selection, 0..) |coordinate, index| {
            const offset = try self.coordinateOffset(axis, coordinate);
            for (0..outer) |block| {
                const destination = (block * selection.len + index) * inner;
                self.copyElements(result, destination, block * source_block + offset, inner);
            }
        }
        return result;
    }

    pub fn takeAlongAxisChecked(self: Self, selections: Self, axis: usize) !Self {
        if (axis >= self.rank) return error.IndexOutOfBounds;
        if (selections.dtype != .float) return error.TypeMismatch;
        if (selections.rank != self.rank) return error.DimensionMismatch;

        const allocator = mem_utils.getAllocator();
        const shape = try allocator.dupe(usize, selections.shape);
        defer allocator.free(shape);
        for (shape, self.shape, 0..) |*extent, source_extent, dimension| {
            if (dimension != axis) extent.* = try broadcastExtent(source_extent, extent.*);
        }

        const result = try initTyped(shape, self.dtype);
        for (0..result.size()) |index| {
            var source_offset: usize = 0;
            var selection_offset: usize = 0;
            for (shape, result.stride, 0..) |extent, stride, dimension| {
                const coordinate = (index / stride) % extent;
                if (selections.shape[dimension] != 1) selection_offset += coordinate * selections.stride[dimension];
                if (dimension != axis and self.shape[dimension] != 1) source_offset += coordinate * self.stride[dimension];
            }
            source_offset += try self.coordinateOffset(axis, selections.data[selection_offset]);
            self.copyElements(result, index, source_offset, 1);
        }
        return result;
    }

    pub fn compressAxisChecked(self: Self, axis: usize, condition: Self) !Self {
        if (axis >= self.rank) return error.IndexOutOfBounds;
        if (condition.dtype != .boolean) return error.TypeMismatch;
        if (condition.rank != 1 or condition.size() != self.shape[axis]) return error.DimensionMismatch;

        const result = try self.initAxisSelection(axis, condition.countNonzero());
        if (result.size() == 0) return result;

        const inner = self.stride[axis];
        const source_block = self.shape[axis] * inner;
        var destination: usize = 0;
        for (0..self.size() / source_block) |block| {
            for (condition.mask_data, 0..) |selected, index| {
                if (!selected) continue;
                self.copyElements(result, destination, block * source_block + index * inner, inner);
                destination += inner;
            }
        }
        return result;
    }

    pub fn scatterChecked(self: Self, coordinates: Self, values: Choice) !Self {
        const rows = try self.coordinateRowCount(coordinates);
        if (values.dtype() != self.dtype) return error.ScatterValueTypeMismatch;
        if (values == .array and (values.array.rank != 1 or values.array.size() != rows))
            return error.ScatterValueShapeMismatch;

        const result = try self.reshapeChecked(self.shape);
        for (0..rows) |row| {
            const offset = try self.coordinateRowOffset(coordinates, row);
            switch (values) {
                .number => |value| result.data[offset] = value,
                .boolean => |value| result.mask_data[offset] = value,
                .array => |source| source.copyElements(result, offset, row, 1),
            }
        }
        return result;
    }

    const SortSlice = struct {
        data: []const f64,
        stride: usize,

        fn lessThan(slice: SortSlice, left: usize, right: usize) bool {
            const a = slice.data[left * slice.stride];
            const b = slice.data[right * slice.stride];
            if (std.math.isNan(a)) return std.math.isNan(b) and left < right;
            if (std.math.isNan(b)) return true;
            return if (a == b) left < right else a < b;
        }
    };

    pub fn sortAxisChecked(self: Self, axis: usize, comptime return_indices: bool) !Self {
        if (self.dtype != .float) return error.TypeMismatch;
        if (axis >= self.rank) return error.IndexOutOfBounds;

        const extent = self.shape[axis];
        const allocator = mem_utils.getAllocator();
        const order = try allocator.alloc(usize, if (self.size() == 0) 0 else extent);
        defer allocator.free(order);
        const result = try initChecked(self.shape);
        if (result.size() == 0) return result;

        const inner = self.stride[axis];
        for (0..self.size() / extent) |slice_index| {
            const start = (slice_index / inner) * extent * inner + slice_index % inner;
            for (order, 0..) |*coordinate, index| coordinate.* = index;
            std.mem.sort(usize, order, SortSlice{ .data = self.data[start..], .stride = inner }, SortSlice.lessThan);
            for (order, 0..) |coordinate, index| {
                result.data[start + index * inner] = if (return_indices)
                    @floatFromInt(coordinate)
                else
                    self.data[start + coordinate * inner];
            }
        }
        return result;
    }

    pub const NumericReduction = enum {
        min, max, argmin, argmax, variance, stddev, logsumexp,
        nansum, nanmean, nanmin, nanmax, nanvar, nanstd,

        ptp, sample_variance, sample_stddev, nanargmin, nanargmax,

        fn emptyValue(comptime operation: NumericReduction) ?f64 {
            return switch (operation) {
                .logsumexp => -std.math.inf(f64),
                .nansum => 0,
                .nanmean, .nanvar, .nanstd => std.math.nan(f64),
                else => null,
            };
        }
    };

    fn extremumInSlice(comptime operation: NumericReduction, values: []const f64, extent: usize, stride: usize, comptime propagate_nan: bool) f64 {
        var best = values[0];
        var best_index: usize = 0;
        if (!std.math.isNan(best)) {
            for (1..extent) |index| {
                const value = values[index * stride];
                const better = if (operation == .min or operation == .argmin) value < best else value > best;
                if (better or (propagate_nan and std.math.isNan(value))) {
                    best = value;
                    best_index = index;
                    if (std.math.isNan(value)) break;
                }
            }
        }
        return if (operation == .argmin or operation == .argmax) @floatFromInt(best_index) else best;
    }

    const CenteredScale = struct {
        origin: f64,
        scale: f64,

        fn init(values: []const f64, extent: usize, stride: usize, comptime skip_nan: bool) ?CenteredScale {
            var origin: ?f64 = if (skip_nan) null else values[0];
            var scale: f64 = 0;
            for (0..extent) |index| {
                const value = values[index * stride];
                if (skip_nan and std.math.isNan(value)) continue;
                if (!std.math.isFinite(value)) return null;
                if (origin == null) origin = value;
                scale = @max(scale, @abs(value - origin.?));
            }
            return if (std.math.isInf(scale))
                .{ .origin = 0, .scale = std.math.floatMax(f64) }
            else
                .{ .origin = origin orelse return null, .scale = scale };
        }

        fn apply(self: CenteredScale, value: f64) f64 {
            return if (self.scale == 0) 0 else (value - self.origin) / self.scale;
        }
    };

    /// Accumulate products around caller-supplied centers in input order.
    pub fn centeredProductSum(left: []const f64, right: []const f64, left_mean: f64, right_mean: f64) f64 {
        var total: f64 = 0;
        for (left, right) |a, b| total += (a - left_mean) * (b - right_mean);
        return total;
    }

    pub const PairedStatistic = enum { covariance, sample_covariance, correlation };

    pub fn pairedStatisticChecked(self: Self, other: Self, comptime statistic: PairedStatistic) error{ TypeMismatch, DimensionMismatch, EmptyCollection, InvalidArgument }!f64 {
        if (self.dtype != .float or other.dtype != .float) return error.TypeMismatch;
        if (self.rank != 1 or other.rank != 1 or self.data.len != other.data.len) return error.DimensionMismatch;
        return pairedStatisticSlices(self.data, other.data, self.data.len, 1, statistic);
    }

    fn pairedStatisticSlices(left_values: []const f64, right_values: []const f64, extent: usize, stride: usize, comptime statistic: PairedStatistic) error{ EmptyCollection, InvalidArgument }!f64 {
        if (extent == 0) return error.EmptyCollection;
        if (statistic == .sample_covariance and extent == 1) return std.math.nan(f64);
        const left = CenteredScale.init(left_values, extent, stride, false) orelse return std.math.nan(f64);
        const right = CenteredScale.init(right_values, extent, stride, false) orelse return std.math.nan(f64);
        if (left.scale == 0 or right.scale == 0) {
            if (statistic == .correlation) return error.InvalidArgument;
            return 0;
        }

        var mean_left: f64 = 0;
        var mean_right: f64 = 0;
        var cross_deviations: f64 = 0;
        var left_squares: f64 = 0;
        var right_squares: f64 = 0;
        for (0..extent) |index| {
            const a = left.apply(left_values[index * stride]);
            const b = right.apply(right_values[index * stride]);
            const samples: f64 = @floatFromInt(index + 1);
            const delta_a = a - mean_left;
            const delta_b = b - mean_right;
            mean_left += delta_a / samples;
            mean_right += delta_b / samples;
            cross_deviations += delta_a * (b - mean_right);
            if (statistic == .correlation) {
                left_squares += delta_a * (a - mean_left);
                right_squares += delta_b * (b - mean_right);
            }
        }
        if (statistic == .correlation) {
            const coefficient = (cross_deviations / @sqrt(left_squares)) / @sqrt(right_squares);
            return std.math.clamp(coefficient, -1, 1);
        }

        const scaled = std.math.frexp(cross_deviations / @as(f64, @floatFromInt(extent - @intFromBool(statistic == .sample_covariance))));
        const a_scale = std.math.frexp(left.scale);
        const b_scale = std.math.frexp(right.scale);
        return std.math.ldexp(scaled.significand * a_scale.significand * b_scale.significand, scaled.exponent + a_scale.exponent + b_scale.exponent);
    }

    pub fn pairedMatrixChecked(self: Self, comptime statistic: PairedStatistic) !Self {
        if (self.dtype != .float) return error.TypeMismatch;
        if (self.rank != 2) return error.DimensionMismatch;
        const rows = self.shape[0];
        const columns = self.shape[1];
        if (rows == 0) return error.EmptyCollection;
        const result = try initChecked(&.{ columns, columns });
        for (0..columns) |i| {
            for (i..columns) |j| {
                const value = pairedStatisticSlices(self.data[i..], self.data[j..], rows, columns, statistic) catch |err| switch (err) {
                    error.InvalidArgument => std.math.nan(f64),
                    error.EmptyCollection => return err,
                };
                result.data[i * columns + j] = value;
                result.data[j * columns + i] = value;
            }
        }
        return result;
    }

    const ExponentialSlice = struct {
        peak: f64 = -std.math.inf(f64),
        tail: f64 = 0,
        positive_infinities: usize = 0,

        fn init(values: []const f64, extent: usize, stride: usize) ExponentialSlice {
            var stats: ExponentialSlice = .{};
            var peak_index: usize = 0;
            for (0..extent) |index| {
                const value = values[index * stride];
                if (std.math.isNan(value)) return .{ .peak = value };
                if (value == std.math.inf(f64)) stats.positive_infinities += 1;
                if (value > stats.peak) {
                    stats.peak = value;
                    peak_index = index;
                }
            }
            if (std.math.isFinite(stats.peak)) {
                for (0..extent) |index| {
                    if (index != peak_index) stats.tail += @exp(values[index * stride] - stats.peak);
                }
            }
            return stats;
        }

        fn logSum(stats: ExponentialSlice) f64 {
            if (!std.math.isFinite(stats.peak)) return stats.peak;
            return stats.peak + std.math.log1p(stats.tail);
        }

        fn normalizer(stats: ExponentialSlice, comptime logarithmic: bool) f64 {
            if (stats.positive_infinities != 0) {
                const count: f64 = @floatFromInt(stats.positive_infinities);
                return if (logarithmic) @log(count) else count;
            }
            return if (logarithmic) std.math.log1p(stats.tail) else 1 + stats.tail;
        }

        fn normalized(stats: ExponentialSlice, value: f64, denominator: f64, comptime logarithmic: bool) f64 {
            if (stats.positive_infinities != 0) {
                if (value == std.math.inf(f64)) return if (logarithmic) -denominator else 1 / denominator;
                return if (logarithmic) -std.math.inf(f64) else 0;
            }
            if (!std.math.isFinite(stats.peak)) return std.math.nan(f64);
            const centered = value - stats.peak;
            return if (logarithmic) centered - denominator else @exp(centered) / denominator;
        }
    };

    pub fn softmaxChecked(self: Self, axis: usize, comptime logarithmic: bool) !Self {
        if (self.dtype != .float) return error.TypeMismatch;
        if (axis >= self.rank) return error.IndexOutOfBounds;
        const result = try initChecked(self.shape);
        if (result.data.len == 0) return result;

        const extent = self.shape[axis];
        const inner = self.stride[axis];
        for (0..self.data.len / extent) |slice_index| {
            const start = (slice_index / inner) * extent * inner + slice_index % inner;
            const values = self.data[start..];
            const stats = ExponentialSlice.init(values, extent, inner);
            const denominator = stats.normalizer(logarithmic);
            for (0..extent) |coordinate| {
                const offset = coordinate * inner;
                result.data[start + offset] = stats.normalized(values[offset], denominator, logarithmic);
            }
        }
        return result;
    }

    fn ignoreNanInSlice(comptime operation: NumericReduction, values: []const f64, extent: usize, stride: usize) f64 {
        var total: f64 = switch (operation) {
            .nanmin => std.math.inf(f64),
            .nanmax => -std.math.inf(f64),
            else => 0,
        };
        var count: usize = 0;
        for (0..extent) |index| {
            const value = values[index * stride];
            if (std.math.isNan(value)) continue;
            total = switch (operation) {
                .nanmin => @min(total, value),
                .nanmax => @max(total, value),
                .nansum, .nanmean => total + value,
                else => unreachable,
            };
            count += 1;
        }
        if (operation == .nansum) return total;
        if (count == 0) return std.math.nan(f64);
        return if (operation == .nanmean) total / @as(f64, @floatFromInt(count)) else total;
    }

    fn scaledMoments(values: []const f64, extent: usize, stride: usize, scale: CenteredScale, comptime skip_nan: bool, comptime correction: usize) struct { mean: f64, variance: f64 } {
        var running_mean: f64 = 0;
        var squared_deviations: f64 = 0;
        var count: usize = 0;
        for (0..extent) |index| {
            const raw = values[index * stride];
            if (skip_nan and std.math.isNan(raw)) continue;
            count += 1;
            const value = scale.apply(raw);
            const delta = value - running_mean;
            running_mean += delta / @as(f64, @floatFromInt(count));
            squared_deviations += delta * (value - running_mean);
        }
        const scaled_variance = squared_deviations / @as(f64, @floatFromInt(count - correction));
        return .{ .mean = running_mean, .variance = scaled_variance };
    }

    pub fn zscoreChecked(self: Self, axis: usize) !Self {
        if (self.dtype != .float) return error.TypeMismatch;
        if (axis >= self.rank) return error.IndexOutOfBounds;
        const result = try initChecked(self.shape);
        if (result.size() == 0) return result;

        const extent = self.shape[axis];
        const stride = self.stride[axis];
        for (0..self.size() / extent) |slice_index| {
            const start = (slice_index / stride) * extent * stride + slice_index % stride;
            const values = self.data[start..];
            const scale = CenteredScale.init(values, extent, stride, false);
            if (scale == null or scale.?.scale == 0) {
                for (0..extent) |index| result.data[start + index * stride] = std.math.nan(f64);
                continue;
            }
            const moments = scaledMoments(values, extent, stride, scale.?, false, 0);
            const deviation = @sqrt(moments.variance);
            for (0..extent) |index| {
                const offset = index * stride;
                result.data[start + offset] = (scale.?.apply(values[offset]) - moments.mean) / deviation;
            }
        }
        return result;
    }

    fn peakToPeak(values: []const f64, extent: usize, stride: usize) f64 {
        var lower = values[0];
        var upper = lower;
        for (0..extent) |index| {
            const value = values[index * stride];
            if (std.math.isNan(value)) return value;
            lower = @min(lower, value);
            upper = @max(upper, value);
        }
        return upper - lower;
    }

    fn nonNanExtremumIndex(values: []const f64, extent: usize, stride: usize, comptime minimum: bool) error{EmptyCollection}!f64 {
        var best_index: ?usize = null;
        var best_value: f64 = undefined;
        for (0..extent) |index| {
            const value = values[index * stride];
            if (std.math.isNan(value)) continue;
            if (best_index == null or (if (minimum) value < best_value else value > best_value)) {
                best_index = index;
                best_value = value;
            }
        }
        return @floatFromInt(best_index orelse return error.EmptyCollection);
    }

    fn numericReductionInSlice(comptime operation: NumericReduction, values: []const f64, extent: usize, stride: usize) error{EmptyCollection}!f64 {
        switch (operation) {
            .nanargmin, .nanargmax => return nonNanExtremumIndex(values, extent, stride, operation == .nanargmin),
            .ptp => return peakToPeak(values, extent, stride),
            .logsumexp => return ExponentialSlice.init(values, extent, stride).logSum(),
            .nansum, .nanmean, .nanmin, .nanmax => return ignoreNanInSlice(operation, values, extent, stride),
            .min, .max, .argmin, .argmax => return extremumInSlice(operation, values, extent, stride, true),
            .variance, .stddev, .nanvar, .nanstd, .sample_variance, .sample_stddev => {},
        }

        // Center and scale before accumulating squared deviations to preserve
        // small differences and keep intermediate products representable.
        const sample = operation == .sample_variance or operation == .sample_stddev;
        if (sample and extent < 2) return std.math.nan(f64);
        const skip_nan = operation == .nanvar or operation == .nanstd;
        const scale = CenteredScale.init(values, extent, stride, skip_nan) orelse return std.math.nan(f64);
        if (scale.scale == 0) return 0;

        const scaled_variance = scaledMoments(values, extent, stride, scale, skip_nan, if (sample) 1 else 0).variance;
        return if (operation == .variance or operation == .nanvar or operation == .sample_variance)
            (scaled_variance * scale.scale) * scale.scale
        else
            @sqrt(scaled_variance) * scale.scale;
    }

    pub fn numericReductionChecked(self: Self, comptime operation: NumericReduction) !f64 {
        if (self.dtype != .float) return error.TypeMismatch;
        if (self.data.len == 0) return operation.emptyValue() orelse error.EmptyCollection;
        return numericReductionInSlice(operation, self.data, self.data.len, 1);
    }

    pub fn numericReductionAxisChecked(self: Self, axis: usize, comptime operation: NumericReduction) !Self {
        if (self.dtype != .float) return error.TypeMismatch;
        const shape = try self.reducedShape(axis);
        defer mem_utils.getAllocator().free(shape);

        const extent = self.shape[axis];
        if (extent == 0) {
            if (try checkedSize(shape) == 0) return initChecked(shape);
            const empty = operation.emptyValue() orelse return error.EmptyCollection;
            const result = try initChecked(shape);
            @memset(result.data, empty);
            return result;
        }
        const result = try initChecked(shape);
        if (result.data.len == 0) return result;

        const inner = self.stride[axis];
        for (result.data, 0..) |*element, index| {
            const start = (index / inner) * extent * inner + index % inner;
            element.* = try numericReductionInSlice(operation, self.data[start..], extent, inner);
        }
        return result;
    }

    pub const OrderedStatistic = union(enum) { quantile: f64, nanquantile: f64, median, mode, iqr, median_abs_deviation };

    fn orderedStatisticInSlice(values: []const f64, stride: usize, buffer: []f64, statistic: OrderedStatistic) f64 {
        var count: usize = 0;
        for (0..buffer.len) |index| {
            const value = values[index * stride];
            if (std.math.isNan(value)) {
                if (statistic == .nanquantile) continue;
                return value;
            }
            buffer[count] = value;
            count += 1;
        }
        if (count == 0) return std.math.nan(f64);
        const scratch = buffer[0..count];
        std.mem.sort(f64, scratch, {}, std.sort.asc(f64));
        return switch (statistic) {
            .iqr => sortedQuantile(scratch, 0.75, false) - sortedQuantile(scratch, 0.25, false),
            .median_abs_deviation => blk: {
                const median = sortedMedian(scratch, false);
                for (scratch) |*value| {
                    value.* = @abs(value.* - median);
                    if (std.math.isNan(value.*)) break :blk value.*;
                }
                std.mem.sort(f64, scratch, {}, std.sort.asc(f64));
                break :blk sortedMedian(scratch, false);
            },
            .quantile, .nanquantile => |q| sortedQuantile(scratch, q, false),
            .mode => sortedMode(scratch),
            .median => sortedMedian(scratch, false),
        };
    }

    pub fn sortedMode(scratch: []const f64) f64 {
        var best = scratch[0];
        var best_count: usize = 1;
        var run: usize = 1;
        for (scratch[1..], scratch[0 .. scratch.len - 1]) |value, previous| {
            run = if (value == previous) run + 1 else 1;
            if (run > best_count) {
                best = value;
                best_count = run;
            }
        }
        return best;
    }

    pub fn sortedMedian(values: []const f64, comptime legacy_average: bool) f64 {
        const middle = values.len / 2;
        if (values.len % 2 != 0) return values[middle];
        if (legacy_average) return (values[middle - 1] + values[middle]) / 2;
        return sortedQuantile(values, 0.5, false);
    }

    pub fn sortedQuantile(scratch: []const f64, q: f64, comptime legacy_weights: bool) f64 {
        const position = q * @as(f64, @floatFromInt(scratch.len - 1));
        const lower: usize = @intFromFloat(position);
        const fraction = position - @as(f64, @floatFromInt(lower));
        const left = scratch[lower];
        if (legacy_weights) {
            const right = scratch[@min(lower + 1, scratch.len - 1)];
            return weightedInterpolate(left, right, fraction);
        }
        if (fraction == 0) return left;
        const right = scratch[lower + 1];
        if (left == right) return left;
        if (left < 0 and right > 0 or !std.math.isFinite(left) or !std.math.isFinite(right))
            return weightedInterpolate(left, right, fraction);
        return left + (right - left) * fraction;
    }

    pub fn orderedStatisticChecked(self: Self, statistic: OrderedStatistic) !f64 {
        if (self.dtype != .float) return error.TypeMismatch;
        switch (statistic) {
            .quantile, .nanquantile => |q| {
                if (!std.math.isFinite(q) or q < 0 or q > 1) return error.InvalidArgument;
            },
            else => {},
        }
        if (self.data.len == 0) return if (statistic == .nanquantile) std.math.nan(f64) else error.EmptyCollection;
        const allocator = mem_utils.getAllocator();
        const scratch = try allocator.alloc(f64, self.data.len);
        defer allocator.free(scratch);
        return orderedStatisticInSlice(self.data, 1, scratch, statistic);
    }

    pub fn orderedStatisticAxisChecked(self: Self, axis: usize, statistic: OrderedStatistic) !Self {
        if (self.dtype != .float) return error.TypeMismatch;
        switch (statistic) {
            .quantile, .nanquantile => |q| {
                if (!std.math.isFinite(q) or q < 0 or q > 1) return error.InvalidArgument;
            },
            else => {},
        }

        const allocator = mem_utils.getAllocator();
        const shape = try self.reducedShape(axis);
        defer allocator.free(shape);
        const extent = self.shape[axis];
        const result_size = try checkedSize(shape);
        if (result_size == 0) return initChecked(shape);
        if (extent == 0) {
            if (statistic != .nanquantile) return error.EmptyCollection;
            const result = try initChecked(shape);
            @memset(result.data, std.math.nan(f64));
            return result;
        }

        const scratch = try allocator.alloc(f64, extent);
        defer allocator.free(scratch);
        const result = try initChecked(shape);
        const inner = self.stride[axis];
        for (result.data, 0..) |*element, index| {
            const start = (index / inner) * extent * inner + index % inner;
            element.* = orderedStatisticInSlice(self.data[start..], inner, scratch, statistic);
        }
        return result;
    }

    pub const SampleGrid = union(enum) { spacing: f64, coordinates: Self };

    fn checkSampleGrid(self: Self, axis: usize, grid: SampleGrid) !void {
        if (self.dtype != .float) return error.TypeMismatch;
        if (axis >= self.rank) return error.IndexOutOfBounds;
        switch (grid) {
            .spacing => |step| if (!std.math.isFinite(step)) return error.InvalidArgument,
            .coordinates => |points| {
                if (points.dtype != .float) return error.TypeMismatch;
                if (points.rank != 1 or points.size() != self.shape[axis]) return error.DimensionMismatch;
                for (points.data) |point| {
                    if (!std.math.isFinite(point)) return error.InvalidArgument;
                }
            },
        }
    }

    fn trapezoidSlice(samples: []const f64, extent: usize, stride: usize, grid: SampleGrid, cumulative: ?[]f64) f64 {
        if (extent < 2) return 0;
        var area: f64 = 0;
        var previous = samples[0];
        for (1..extent) |index| {
            const current = samples[index * stride];
            const sum_value = previous + current;
            const midpoint = if (std.math.isInf(sum_value)) previous * 0.5 + current * 0.5 else sum_value * 0.5;
            const contribution = switch (grid) {
                .spacing => |step| midpoint * step,
                .coordinates => |points| blk: {
                    const start = points.data[index - 1];
                    const stop = points.data[index];
                    const width = stop - start;
                    break :blk if (std.math.isInf(width))
                        (midpoint * (stop * 0.5 - start * 0.5)) * 2
                    else
                        midpoint * width;
                },
            };
            area += contribution;
            if (cumulative) |integrals| integrals[(index - 1) * stride] = area;
            previous = current;
        }
        return area;
    }

    pub fn trapezoidChecked(self: Self, grid: SampleGrid) !f64 {
        if (self.rank != 1) return error.DimensionMismatch;
        try self.checkSampleGrid(0, grid);
        return trapezoidSlice(self.data, self.data.len, 1, grid, null);
    }

    pub fn trapezoidAxisChecked(self: Self, axis: usize, grid: SampleGrid, comptime cumulative: bool) !Self {
        try self.checkSampleGrid(axis, grid);
        const extent = self.shape[axis];
        const result = if (cumulative)
            try self.initAxisSelection(axis, extent -| 1)
        else blk: {
            const shape = try self.reducedShape(axis);
            defer mem_utils.getAllocator().free(shape);
            break :blk try initChecked(shape);
        };
        if (extent < 2 or result.data.len == 0) return result;

        const inner = self.stride[axis];
        for (0..self.data.len / extent) |slice_index| {
            const block = slice_index / inner;
            const lane = slice_index % inner;
            const input_start = block * extent * inner + lane;
            if (cumulative) {
                const output_start = block * (extent - 1) * inner + lane;
                _ = trapezoidSlice(self.data[input_start..], extent, inner, grid, result.data[output_start..]);
            } else {
                result.data[slice_index] = trapezoidSlice(self.data[input_start..], extent, inner, grid, null);
            }
        }
        return result;
    }

    fn differenceQuotient(left: f64, right: f64, width: f64, half_width: f64) f64 {
        const delta = right - left;
        if (std.math.isInf(width)) return (right * 0.5 - left * 0.5) / half_width;
        if (std.math.isInf(delta)) return ((right * 0.5 - left * 0.5) / width) * 2;
        return delta / width;
    }

    fn gradientSlope(values: []const f64, inner: usize, left: usize, right: usize, grid: SampleGrid) f64 {
        const a = values[left * inner];
        const b = values[right * inner];
        return switch (grid) {
            .spacing => |step| differenceQuotient(a, b, step, step * 0.5),
            .coordinates => |points| differenceQuotient(a, b, points.data[right] - points.data[left], points.data[right] * 0.5 - points.data[left] * 0.5),
        };
    }

    pub fn gradientChecked(self: Self, grid: SampleGrid, axis: usize) !Self {
        try self.checkSampleGrid(axis, grid);
        const extent = self.shape[axis];
        if (extent < 2) return error.TooFewSamples;
        switch (grid) {
            .spacing => |step| if (step == 0) return error.InvalidGridOrder,
            .coordinates => |points| {
                const ascending = points.data[1] > points.data[0];
                for (points.data[0 .. extent - 1], points.data[1..]) |left, right| {
                    if (left == right or (right > left) != ascending) return error.InvalidGridOrder;
                }
            },
        }

        const result = try initChecked(self.shape);
        if (result.data.len == 0) return result;

        const inner = self.stride[axis];
        for (0..self.data.len / extent) |slice_index| {
            const start = (slice_index / inner) * extent * inner + slice_index % inner;
            const values = self.data[start..];
            const target = result.data[start..];
            target[0] = gradientSlope(values, inner, 0, 1, grid);
            target[(extent - 1) * inner] = gradientSlope(values, inner, extent - 2, extent - 1, grid);
            switch (grid) {
                .spacing => |step| for (1..extent - 1) |index| {
                    target[index * inner] = differenceQuotient(values[(index - 1) * inner], values[(index + 1) * inner], 2 * step, step);
                },
                .coordinates => |points| for (1..extent - 1) |index| {
                    const left = points.data[index - 1];
                    const center = points.data[index];
                    const right = points.data[index + 1];
                    const scale: f64 = if (std.math.isInf(right - left)) 0.5 else 1;
                    const weight = (center * scale - left * scale) / (right * scale - left * scale);
                    const before = gradientSlope(values, inner, index - 1, index, grid);
                    const after = gradientSlope(values, inner, index, index + 1, grid);
                    target[index * inner] = linearInterpolate(before, after, weight);
                },
            }
        }
        return result;
    }

    pub fn subtractSlices(destination: []f64, before: []const f64, after: []const f64) void {
        for (destination, before, after) |*difference, left, right| difference.* = right - left;
    }

    pub fn diffAxisChecked(self: Self, axis: usize) !Self {
        if (self.dtype != .float) return error.TypeMismatch;
        if (axis >= self.rank) return error.IndexOutOfBounds;

        const extent = self.shape[axis];
        const result = try self.initAxisSelection(axis, extent -| 1);
        if (result.data.len == 0) return result;

        const inner = self.stride[axis];
        const source_block = extent * inner;
        const result_block = source_block - inner;
        for (0..self.data.len / source_block) |block| {
            const source_start = block * source_block;
            const result_start = block * result_block;
            const before = self.data[source_start..][0..result_block];
            const after = self.data[source_start + inner ..][0..result_block];
            subtractSlices(result.data[result_start..][0..result_block], before, after);
        }
        return result;
    }

    pub fn slidingWindowChecked(self: Self, window: usize, axis: usize) !Self {
        if (axis >= self.rank) return error.IndexOutOfBounds;
        const extent = self.shape[axis];
        if (window == 0 or window > extent) return error.InvalidArgument;

        const shape = try self.shapeWithAxis(self.rank, window);
        defer mem_utils.getAllocator().free(shape);
        const positions = extent - window + 1;
        shape[axis] = positions;
        const result = try initTyped(shape, self.dtype);
        if (result.size() == 0) return result;

        const inner = self.stride[axis];
        for (0..result.size() / window) |index| {
            const block = index / (positions * inner);
            const within_block = index % (positions * inner);
            const source = block * extent * inner + within_block;
            const destination = index * window;
            if (inner == 1) {
                self.copyElements(result, destination, source, window);
            } else {
                for (0..window) |step| {
                    self.copyElements(result, destination + step, source + step * inner, 1);
                }
            }
        }
        return result;
    }

    const CompensatedSum = struct {
        sum: f64 = 0,
        correction: f64 = 0,

        fn add(self: *CompensatedSum, value: f64) void {
            const total = self.sum + value;
            self.correction += if (@abs(self.sum) >= @abs(value))
                (self.sum - total) + value
            else
                (value - total) + self.sum;
            self.sum = total;
        }
    };

    pub const Histogram = struct {
        origin: f64,
        span: f64,
        scale: f64,

        pub fn init(values: []const f64, bins: usize, comptime legacy: bool) error{NonFiniteValue, NumberOutOfRange}!Histogram {
            var lower = values[0];
            var upper = lower;
            for (values) |value| {
                if (!std.math.isFinite(value)) return error.NonFiniteValue;
                lower = @min(lower, value);
                upper = @max(upper, value);
            }

            if (legacy) {
                const width = (upper - lower) / @as(f64, @floatFromInt(bins));
                if (!std.math.isFinite(width)) return error.NumberOutOfRange;
                return .{ .origin = lower, .span = width, .scale = 1 };
            }

            // Keep the span finite for inputs near both floating-point limits.
            const scale: f64 = if (std.math.isInf(upper - lower)) 0.5 else 1;
            const origin = lower * scale;
            return .{ .origin = origin, .span = upper * scale - origin, .scale = scale };
        }

        pub fn count(self: Histogram, values: []const f64, result: []f64, comptime legacy: bool) void {
            @memset(result, 0);
            if (self.span == 0) {
                result[0] = @floatFromInt(values.len);
                return;
            }
            const bins: f64 = @floatFromInt(result.len);
            for (values) |value| {
                const position = (value * self.scale - self.origin) / self.span;
                const index = @min(@as(usize, @intFromFloat(if (legacy) position else position * bins)), result.len - 1);
                result[index] += 1;
            }
        }
    };

    pub fn movingAverageChecked(self: Self, window: usize, axis: usize) !Self {
        if (self.dtype != .float) return error.TypeMismatch;
        if (axis >= self.rank) return error.IndexOutOfBounds;
        const extent = self.shape[axis];
        if (window == 0 or window > extent) return error.InvalidArgument;

        const output_extent = extent - window + 1;
        const result = try self.initAxisSelection(axis, output_extent);
        if (result.data.len == 0) return result;

        const width = self.stride[axis];
        const divisor: f64 = @floatFromInt(window);
        for (0..self.data.len / extent) |slice_index| {
            const block = slice_index / width;
            const lane = slice_index % width;
            const source = self.data[(block * extent * width + lane)..];
            const destination = result.data[(block * output_extent * width + lane)..];
            var largest: f64 = 0;
            for (0..extent) |coordinate| {
                const value = source[coordinate * width];
                if (!std.math.isFinite(value)) return error.NonFiniteValue;
                largest = @max(largest, @abs(value));
            }
            // Scale only when a rolling sum could overflow. Unscaled
            // accumulation preserves small values in ordinary windows.
            const scaled = window > 1 and largest >= std.math.floatMax(f64) / (2 * divisor);
            const scale = if (scaled) largest else 1;
            var total: CompensatedSum = .{};
            for (0..output_extent) |start| {
                // Rebuild periodically to bound accumulated rounding error.
                if (start % window == 0) {
                    total = .{};
                    for (start..start + window) |coordinate| {
                        total.add(source[coordinate * width] / scale);
                    }
                } else {
                    total.add(-source[(start - 1) * width] / scale);
                    total.add(source[(start + window - 1) * width] / scale);
                }
                const average = (total.sum + total.correction) / divisor;
                destination[start * width] = if (scaled) std.math.clamp(average, -1, 1) * scale else average;
            }
        }
        return result;
    }

    pub const CumulativeOperation = enum { sum, product, minimum, maximum };

    pub fn cumulativeChecked(self: Self, axis: ?usize, comptime operation: CumulativeOperation, comptime skip_nan: bool) !Self {
        if (self.dtype != .float) return error.TypeMismatch;
        if (axis) |selected| {
            if (selected >= self.rank) return error.IndexOutOfBounds;
        }

        const flat_shape = [_]usize{self.data.len};
        const result = try initChecked(if (axis == null) &flat_shape else self.shape);
        if (result.data.len == 0) return result;

        const extent = if (axis) |selected| self.shape[selected] else self.data.len;
        const inner = if (axis) |selected| self.stride[selected] else 1;
        for (0..self.data.len / extent) |slice_index| {
            const start = (slice_index / inner) * extent * inner + slice_index % inner;
            cumulativeSlice(result.data[start..], self.data[start..], extent, inner, operation, skip_nan, false);
        }
        return result;
    }

    pub fn cumulativeSlice(result: []f64, values: []const f64, extent: usize, stride: usize, comptime operation: CumulativeOperation, comptime skip_nan: bool, comptime seed_with_identity: bool) void {
        if (extent == 0) return;
        const identity: f64 = if (operation == .product) 1 else 0;
        const first = values[0];
        var running = if (seed_with_identity or (skip_nan and std.math.isNan(first))) identity else first;
        if (!seed_with_identity) result[0] = running;
        for ((if (seed_with_identity) @as(usize, 0) else 1)..extent) |coordinate| {
            const index = coordinate * stride;
            const value = values[index];
            if (!skip_nan or !std.math.isNan(value))
                running = switch (operation) {
                    .sum => running + value,
                    .product => running * value,
                    .minimum => Arithmetic.minimum.apply(running, value),
                    .maximum => Arithmetic.maximum.apply(running, value),
                };
            result[index] = running;
        }
    }

    fn euclideanNorm(values: []const f64, extent: usize, stride: usize) error{ InvalidArgument, NumericalFailure }!f64 {
        var total: f64 = 0;
        for (0..extent) |index| {
            const value = values[index * stride];
            if (!std.math.isFinite(value)) return error.InvalidArgument;
            total = std.math.hypot(total, value);
        }
        if (!std.math.isFinite(total)) return error.NumericalFailure;
        return total;
    }

    fn weightedMeanSlice(values: []const f64, stride: usize, weights: []const f64, weight_scale: f64, weight_sum: f64) !f64 {
        var scale: f64 = 0;
        for (weights, 0..) |weight, index| {
            if (weight == 0) continue;
            const value = values[index * stride];
            if (!std.math.isFinite(value)) return error.InvalidArgument;
            scale = @max(scale, @abs(value));
        }
        if (scale == 0) return 0;
        var total: CompensatedSum = .{};
        for (weights, 0..) |weight, index| {
            if (weight != 0) total.add((weight / weight_scale) * (values[index * stride] / scale));
        }
        return scale * std.math.clamp((total.sum + total.correction) / weight_sum, -1, 1);
    }

    pub fn weightedMeanChecked(self: Self, weights: Self, axis: usize) !Contraction {
        if (self.dtype != .float or weights.dtype != .float) return error.TypeMismatch;
        if (axis >= self.rank) return error.IndexOutOfBounds;
        const extent = self.shape[axis];
        if (weights.rank != 1 or weights.size() != extent) return error.DimensionMismatch;

        var weight_scale: f64 = 0;
        for (weights.data) |weight| {
            if (!std.math.isFinite(weight) or weight < 0) return error.InvalidWeights;
            weight_scale = @max(weight_scale, weight);
        }
        if (weight_scale == 0) return error.InvalidWeights;
        var weight_sum: CompensatedSum = .{};
        for (weights.data) |weight| weight_sum.add(weight / weight_scale);
        const denominator = weight_sum.sum + weight_sum.correction;

        if (self.rank == 1)
            return .{ .scalar = try weightedMeanSlice(self.data, 1, weights.data, weight_scale, denominator) };
        const shape = try self.reducedShape(axis);
        defer mem_utils.getAllocator().free(shape);
        const result = try initChecked(shape);
        if (result.size() == 0) return .{ .array = result };
        const inner = self.stride[axis];
        for (result.data, 0..) |*element, index| {
            const start = (index / inner) * extent * inner + index % inner;
            element.* = try weightedMeanSlice(self.data[start..], inner, weights.data, weight_scale, denominator);
        }
        return .{ .array = result };
    }

    fn rootMeanSquare(values: []const f64, extent: usize, stride: usize) !f64 {
        if (extent == 0) return error.EmptyCollection;
        var scale: f64 = 0;
        for (0..extent) |index| {
            const value = values[index * stride];
            if (!std.math.isFinite(value)) return error.InvalidArgument;
            scale = @max(scale, @abs(value));
        }
        if (scale == 0) return 0;
        var squares: f64 = 0;
        for (0..extent) |index| {
            const value = values[index * stride] / scale;
            squares += value * value;
        }
        return scale * @sqrt(squares / @as(f64, @floatFromInt(extent)));
    }

    pub fn normChecked(self: Self, comptime rms: bool) !f64 {
        if (self.dtype != .float) return error.TypeMismatch;
        return if (rms) rootMeanSquare(self.data, self.data.len, 1) else euclideanNorm(self.data, self.data.len, 1);
    }

    pub fn normAxisChecked(self: Self, axis: usize, comptime rms: bool) !Self {
        if (self.dtype != .float) return error.TypeMismatch;
        const shape = try self.reducedShape(axis);
        defer mem_utils.getAllocator().free(shape);
        const extent = self.shape[axis];
        if (rms and extent == 0 and try checkedSize(shape) != 0) return error.EmptyCollection;
        const result = try initChecked(shape);
        if (extent == 0 or result.data.len == 0) return result;

        const inner = self.stride[axis];
        for (result.data, 0..) |*element, index| {
            const start = (index / inner) * extent * inner + index % inner;
            element.* = if (rms) try rootMeanSquare(self.data[start..], extent, inner) else try euclideanNorm(self.data[start..], extent, inner);
        }
        return result;
    }

    fn validateClassLabels(labels: []const f64, classes: usize) !void {
        if (classes == 0) return error.InvalidArgument;
        const limit: f64 = @floatFromInt(classes);
        for (labels) |label| {
            if (!std.math.isFinite(label) or @trunc(label) != label) return error.InvalidArgument;
            if (label < 0 or label >= limit) return error.IndexOutOfBounds;
        }
    }

    pub fn confusionMatrixChecked(actual: Self, predicted: Self, classes: usize) !Self {
        if (actual.dtype != .float or predicted.dtype != .float) return error.TypeMismatch;
        if (!std.mem.eql(usize, actual.shape, predicted.shape)) return error.DimensionMismatch;
        try validateClassLabels(actual.data, classes);
        try validateClassLabels(predicted.data, classes);
        const result = try initChecked(&.{ classes, classes });
        for (actual.data, predicted.data) |expected, observed| {
            const row: usize = @intFromFloat(expected);
            const column: usize = @intFromFloat(observed);
            result.data[row * classes + column] += 1;
        }
        return result;
    }

    pub fn oneHotChecked(self: Self, classes: usize) !Self {
        if (self.dtype != .float) return error.TypeMismatch;
        try validateClassLabels(self.data, classes);
        const shape = try self.shapeWithAxis(self.rank, classes);
        defer mem_utils.getAllocator().free(shape);
        const result = try initChecked(shape);
        for (self.data, 0..) |label, index| {
            result.data[index * classes + @as(usize, @intFromFloat(label))] = 1;
        }
        return result;
    }

    pub fn countNonzeroAxisChecked(self: Self, axis: usize) !Self {
        const shape = try self.reducedShape(axis);
        defer mem_utils.getAllocator().free(shape);
        const result = try initChecked(shape);
        const extent = self.shape[axis];
        if (extent == 0 or result.data.len == 0) return result;

        const inner = self.stride[axis];
        for (result.data, 0..) |*element, index| {
            const start = (index / inner) * extent * inner + index % inner;
            var count: usize = 0;
            for (0..extent) |coordinate| {
                count += @intFromBool(self.isNonzeroAt(start + coordinate * inner));
            }
            element.* = @floatFromInt(count);
        }
        return result;
    }

    pub const ArithmeticReduction = enum { sum, mean, prod };

    /// Reduce one dimension and return the remaining dimensions in their original order.
    pub fn reduceAxisChecked(self: Self, axis: usize, comptime operation: ArithmeticReduction) error{ InvalidArgument, NumberOutOfRange, OutOfMemory, EmptyCollection }!Self {
        const shape = try self.reducedShape(axis);
        defer mem_utils.getAllocator().free(shape);

        const count = self.shape[axis];
        if (operation == .mean and count == 0 and try checkedSize(shape) != 0) return error.EmptyCollection;
        const result = try initChecked(shape);
        if (count == 0) {
            if (operation == .prod) @memset(result.data, 1);
            return result;
        }
        if (result.data.len == 0) return result;

        const inner = self.stride[axis];
        for (result.data, 0..) |*element, index| {
            const start = (index / inner) * count * inner + index % inner;
            var total: f64 = if (operation == .prod) 1 else 0;
            for (0..count) |coordinate| {
                const value = self.data[start + coordinate * inner];
                total = if (operation == .prod) total * value else total + value;
            }
            element.* = if (operation == .mean) total / @as(f64, @floatFromInt(count)) else total;
        }
        return result;
    }

    pub fn reduceMaskAxisChecked(self: Self, axis: usize, comptime want_all: bool) !Self {
        if (self.dtype != .boolean) return error.TypeMismatch;
        const shape = try self.reducedShape(axis);
        defer mem_utils.getAllocator().free(shape);

        const result = try initTyped(shape, .boolean);
        const count = self.shape[axis];
        if (count == 0) {
            @memset(result.mask_data, want_all);
            return result;
        }

        const inner = self.stride[axis];
        for (result.mask_data, 0..) |*element, index| {
            const start = (index / inner) * count * inner + index % inner;
            element.* = want_all;
            for (0..count) |coordinate| {
                if (self.mask_data[start + coordinate * inner] != want_all) {
                    element.* = !want_all;
                    break;
                }
            }
        }
        return result;
    }

    /// Reshape tensor to new shape (must have same total size)
    pub fn reshape(self: Self, new_shape_slice: []const usize) ?Self {
        return self.reshapeChecked(new_shape_slice) catch null;
    }

    pub fn reshapeChecked(self: Self, shape: []const usize) !Self {
        if (try checkedSizeFor(shape, self.dtype) != self.size()) return error.DimensionMismatch;
        const result = try initTyped(shape, self.dtype);
        self.copyElements(result, 0, 0, self.size());
        return result;
    }

    fn shapeWithAxis(self: Self, axis: usize, extent: usize) ![]usize {
        if (axis > self.rank) return error.IndexOutOfBounds;
        const shape = try mem_utils.getAllocator().alloc(usize, self.rank + 1);
        @memcpy(shape[0..axis], self.shape[0..axis]);
        shape[axis] = extent;
        @memcpy(shape[axis + 1 ..], self.shape[axis..]);
        return shape;
    }

    pub fn expandDimsChecked(self: Self, axis: usize) !Self {
        const shape = try self.shapeWithAxis(axis, 1);
        defer mem_utils.getAllocator().free(shape);
        return self.reshapeChecked(shape);
    }

    pub fn stackChecked(self: Self, other: Self, axis: usize) !Self {
        return stackAllChecked(&.{ self, other }, axis);
    }

    pub fn stackAllChecked(parts: []const Self, axis: usize) !Self {
        if (parts.len == 0) return error.EmptyCollection;
        const first = parts[0];
        for (parts[1..]) |part| {
            if (part.dtype != first.dtype) return error.TypeMismatch;
            if (!std.mem.eql(usize, first.shape, part.shape)) return error.DimensionMismatch;
        }

        const shape = try first.shapeWithAxis(axis, parts.len);
        defer mem_utils.getAllocator().free(shape);
        const result = try initTyped(shape, first.dtype);
        if (result.size() == 0) return result;

        const block_width = result.stride[axis];
        var destination: usize = 0;
        for (0..first.size() / block_width) |block| {
            const offset = block * block_width;
            for (parts) |part| {
                part.copyElements(result, destination, offset, block_width);
                destination += block_width;
            }
        }
        return result;
    }

    pub fn blockDiagonalChecked(parts: []const Self) !Self {
        if (parts.len == 0) return error.EmptyCollection;
        const dtype = parts[0].dtype;
        var rows: usize = 0;
        var columns: usize = 0;
        for (parts) |part| {
            if (part.rank != 2) return error.DimensionMismatch;
            if (part.dtype != dtype) return error.TypeMismatch;
            rows = std.math.add(usize, rows, part.shape[0]) catch return error.NumberOutOfRange;
            columns = std.math.add(usize, columns, part.shape[1]) catch return error.NumberOutOfRange;
        }

        const result = try initTyped(&.{ rows, columns }, dtype);
        if (result.size() == 0) return result;
        var row_offset: usize = 0;
        var column_offset: usize = 0;
        for (parts) |part| {
            const width = part.shape[1];
            if (width != 0) {
                for (0..part.shape[0]) |row| {
                    part.copyElements(result, (row_offset + row) * columns + column_offset, row * width, width);
                }
            }
            row_offset += part.shape[0];
            column_offset += width;
        }
        return result;
    }

    pub fn concatenateChecked(self: Self, other: Self, axis: usize) !Self {
        return concatenateAllChecked(&.{ self, other }, axis);
    }

    pub fn concatenateAllChecked(parts: []const Self, axis: usize) !Self {
        if (parts.len == 0) return error.EmptyCollection;
        const first = parts[0];
        if (axis >= first.rank) return error.DimensionMismatch;

        const allocator = mem_utils.getAllocator();
        const shape = try allocator.dupe(usize, first.shape);
        defer allocator.free(shape);
        for (parts[1..]) |part| {
            if (part.dtype != first.dtype) return error.TypeMismatch;
            if (part.rank != first.rank) return error.DimensionMismatch;
            for (first.shape, part.shape, 0..) |left, right, index| {
                if (index != axis and left != right) return error.DimensionMismatch;
            }
            shape[axis] = std.math.add(usize, shape[axis], part.shape[axis]) catch return error.NumberOutOfRange;
        }

        const result = try initTyped(shape, first.dtype);
        if (result.size() == 0) return result;

        const stride = result.stride[axis];
        var destination: usize = 0;
        var block: usize = 0;
        while (destination < result.size()) : (block += 1) {
            for (parts) |part| {
                const width = part.shape[axis] * stride;
                if (width == 0) continue;
                part.copyElements(result, destination, block * width, width);
                destination += width;
            }
        }
        return result;
    }

    pub const SliceSpan = struct { start: usize, end: usize };

    pub fn resolveSlice(length: usize, from: i32, to: i32, inclusive: bool) error{ IndexOutOfBounds, NumberOutOfRange }!SliceSpan {
        const extent = std.math.cast(i64, length) orelse return error.NumberOutOfRange;
        const start: i64 = if (from < 0) extent + from else from;
        const stop: i64 = if (to < 0) extent + to else to;
        if (start < 0 or start > extent or stop < 0 or stop > extent or (inclusive and stop == extent))
            return error.IndexOutOfBounds;
        return .{ .start = @intCast(start), .end = @intCast(@max(start, stop + @as(i64, @intFromBool(inclusive)))) };
    }

    /// Copy contiguous spans on the leading axes in one allocation.
    pub fn sliceLeadingChecked(self: Self, spans: []const SliceSpan) !Self {
        if (spans.len == 0 or spans.len > self.rank) return error.DimensionMismatch;
        const allocator = mem_utils.getAllocator();
        const shape = try allocator.dupe(usize, self.shape);
        defer allocator.free(shape);
        for (spans, shape[0..spans.len]) |span, *extent| {
            if (span.start > span.end or span.end > extent.*) return error.IndexOutOfBounds;
            extent.* = span.end - span.start;
        }

        const result = try initTyped(shape, self.dtype);
        if (result.size() == 0) return result;

        const last_axis = spans.len - 1;
        const block = result.shape[last_axis] * result.stride[last_axis];
        var destination: usize = 0;
        while (destination < result.size()) : (destination += block) {
            var source: usize = 0;
            for (spans, 0..) |span, axis| {
                const coordinate = (destination / result.stride[axis]) % result.shape[axis];
                source += (span.start + coordinate) * self.stride[axis];
            }
            self.copyElements(result, destination, source, block);
        }
        return result;
    }

    /// Copy a first-axis item with that axis removed.
    pub fn leadingItemChecked(self: Self, index: usize) !Self {
        return self.axisItemChecked(0, index);
    }

    pub fn axisItemChecked(self: Self, axis: usize, index: usize) !Self {
        if (self.rank < 2) return error.DimensionMismatch;
        if (axis >= self.rank or index >= self.shape[axis]) return error.IndexOutOfBounds;

        const result = if (axis == 0)
            try initTyped(self.shape[1..], self.dtype)
        else blk: {
            const shape = try self.reducedShape(axis);
            defer mem_utils.getAllocator().free(shape);
            break :blk try initTyped(shape, self.dtype);
        };
        if (result.size() == 0) return result;

        const width = self.stride[axis];
        const source_block = self.shape[axis] * width;
        for (0..result.size() / width) |block| {
            self.copyElements(result, block * width, block * source_block + index * width, width);
        }
        return result;
    }

    /// Copy a half-open span along one axis, preserving all other dimensions.
    pub fn sliceAxisChecked(self: Self, axis: usize, start: usize, end: usize) !Self {
        if (axis >= self.rank or start > end or end > self.shape[axis]) return error.IndexOutOfBounds;

        const allocator = mem_utils.getAllocator();
        const shape = try allocator.dupe(usize, self.shape);
        defer allocator.free(shape);
        shape[axis] = end - start;

        const result = try initTyped(shape, self.dtype);
        if (result.size() == 0) return result;

        const inner = self.stride[axis];
        const source_block = self.shape[axis] * inner;
        const result_block = shape[axis] * inner;
        var destination: usize = 0;
        var source = start * inner;
        while (destination < result.size()) : (destination += result_block) {
            self.copyElements(result, destination, source, result_block);
            source += source_block;
        }
        return result;
    }

    /// Copy and permute the dimensions. A null order reverses the axes.
    pub fn transposeAxesChecked(self: Self, order: ?[]const usize) !Self {
        const allocator = mem_utils.getAllocator();
        const shape = try allocator.alloc(usize, self.rank);
        defer allocator.free(shape);

        if (order) |axes| {
            if (axes.len != self.rank) return error.InvalidPermutation;
            @memset(shape, std.math.maxInt(usize));
            for (axes) |axis| {
                if (axis >= self.rank or shape[axis] != std.math.maxInt(usize)) return error.InvalidPermutation;
                shape[axis] = 0;
            }
        }

        for (shape, 0..) |*dimension, axis| {
            dimension.* = self.shape[if (order) |axes| axes[axis] else self.rank - 1 - axis];
        }
        const result = try initTyped(shape, self.dtype);
        for (0..result.size()) |index| {
            var remaining = index;
            var source: usize = 0;
            for (result.stride, 0..) |stride, axis| {
                const coordinate = remaining / stride;
                remaining %= stride;
                const source_axis = if (order) |axes| axes[axis] else self.rank - 1 - axis;
                source += coordinate * self.stride[source_axis];
            }
            self.copyElements(result, index, source, 1);
        }
        return result;
    }

    /// Squeeze out dimensions of size 1
    pub fn squeeze(self: Self) Self {
        return (self.squeezeChecked(null) catch |err| legacyAllocationFailure(err)) orelse
            (self.reshapeChecked(&.{1}) catch |err| legacyAllocationFailure(err));
    }

    /// A null result indicates that every axis was removed.
    pub fn squeezeChecked(self: Self, selected_axis: ?usize) !?Self {
        if (selected_axis) |axis| {
            if (axis >= self.rank) return error.IndexOutOfBounds;
            if (self.shape[axis] != 1) return error.InvalidArgument;
        }
        const allocator = mem_utils.getAllocator();
        const shape = try allocator.alloc(usize, self.rank);
        defer allocator.free(shape);
        var rank: usize = 0;
        for (self.shape, 0..) |extent, axis| {
            const remove = if (selected_axis) |selected| axis == selected else extent == 1;
            if (remove) continue;
            shape[rank] = extent;
            rank += 1;
        }
        if (rank == 0) return null;
        return try self.reshapeChecked(shape[0..rank]);
    }

    /// Flatten to 1D tensor
    pub fn flatten(self: Self) Self {
        return self.reshapeChecked(&.{self.size()}) catch |err| legacyAllocationFailure(err);
    }

    /// Transpose 2D tensor (swap rows and columns)
    pub fn transpose(self: Self) ?Self {
        if (self.rank != 2) return null;
        return self.transposeAxesChecked(null) catch |err| legacyAllocationFailure(err);
    }

    pub fn deinit(self: Self) void {
        const allocator = mem_utils.getAllocator();
        const buffer = self.growable_buffer orelse self.data;
        if (self.view_owner == null) {
            if (buffer.len > 0) mem_utils.free(allocator, buffer);
            if (self.mask_data.len > 0) mem_utils.free(allocator, self.mask_data);
        }
        if (self.shape.len > 0) {
            mem_utils.free(allocator, self.shape);
        }
        if (self.stride.len > 0) {
            mem_utils.free(allocator, self.stride);
        }
        const self_slice = @as([*]u8, @ptrCast(self))[0..@sizeOf(Tensor)];
        mem_utils.free(allocator, self_slice);
    }

    /// Print tensor (basic formatting)
    pub fn print(self: Self) void {
        if (self.matrix_compat) return self.printMatrix();
        if (self.dtype == .boolean) {
            output.print("BoolArray(shape={any}, values={any})", .{ self.shape, self.mask_data });
        } else if (self.rank == 1) {
            output.print("[", .{});
            for (0..self.shape[0]) |i| {
                if (i > 0) output.print(", ", .{});
                output.print("{d:.2}", .{self.get1D(i)});
            }
            output.print("]", .{});
        } else if (self.rank == 2) {
            output.print("[\n", .{});
            for (0..self.shape[0]) |i| {
                output.print("  [", .{});
                for (0..self.shape[1]) |j| {
                    if (j > 0) output.print(", ", .{});
                    output.print("{d:.2}", .{self.get2D(i, j)});
                }
                output.print("]\n", .{});
            }
            output.print("]", .{});
        } else {
            output.print("Tensor({}-D: shape=[", .{self.rank});
            for (0..self.rank) |i| {
                if (i > 0) output.print("×", .{});
                output.print("{}", .{self.shape[i]});
            }
            output.print("])", .{});
        }
    }
};
