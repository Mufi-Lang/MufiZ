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

    fn checkedSizeFor(shape: []const usize, dtype: DType) error{ InvalidArgument, NumberOutOfRange }!usize {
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

    fn initTyped(dimensions: []const usize, dtype: DType) error{ InvalidArgument, NumberOutOfRange, OutOfMemory }!Self {
        const total = try checkedSizeFor(dimensions, dtype);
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
        const data: []f64 = if (dtype == .float) try allocator.alloc(f64, total) else &.{};
        errdefer if (data.len != 0) allocator.free(data);
        const mask: []bool = if (dtype == .boolean) try allocator.alloc(bool, total) else &.{};
        errdefer if (mask.len != 0) allocator.free(mask);
        @memset(data, 0);
        @memset(mask, false);
        const tensor: Self = @ptrCast(@alignCast(try allocateObjectChecked(@sizeOf(Tensor), .OBJ_TENSOR)));
        tensor.rank = shape.len;
        tensor.shape = shape;
        tensor.stride = stride;
        tensor.data = data;
        tensor.dtype = dtype;
        tensor.mask_data = mask;
        return tensor;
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
        const t = Tensor.matrix(n, n);
        for (0..n) |i| {
            t.set2D(i, i, 1.0);
        }
        return t;
    }

    /// Create tensor of zeros
    pub fn zeros(shape_slice: []const usize) Self {
        return Tensor.init(shape_slice);
    }

    /// Create tensor of ones
    pub fn ones(shape_slice: []const usize) Self {
        const t = Tensor.init(shape_slice);
        for (0..t.size()) |i| {
            t.data[i] = 1.0;
        }
        return t;
    }

    pub const Arithmetic = enum {
        add,
        subtract,
        multiply,
        divide,

        fn apply(comptime operation: Arithmetic, left: anytype, right: @TypeOf(left)) @TypeOf(left) {
            return switch (operation) {
                .add => left + right,
                .subtract => left - right,
                .multiply => left * right,
                .divide => left / right,
            };
        }
    };

    pub const Operand = union(enum) { array: Self, scalar: f64 };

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
        const width = 4;
        const Batch = @Vector(width, f64);
        var index: usize = 0;
        while (index + width <= result.data.len) : (index += width) {
            const a: Batch = switch (left) {
                .array => |value| value.data[index..][0..width].*,
                .scalar => |value| @splat(value),
            };
            const b: Batch = switch (right) {
                .array => |value| value.data[index..][0..width].*,
                .scalar => |value| @splat(value),
            };
            result.data[index..][0..width].* = operation.apply(a, b);
        }
        for (result.data[index..], index..) |*element, offset| {
            const a = switch (left) {
                .array => |value| value.data[offset],
                .scalar => |value| value,
            };
            const b = switch (right) {
                .array => |value| value.data[offset],
                .scalar => |value| value,
            };
            element.* = operation.apply(a, b);
        }
        return result;
    }

    fn broadcastShape(left: Operand, right: Operand) ![]usize {
        const left_shape: []const usize = if (left == .array) left.array.shape else &.{};
        const right_shape: []const usize = if (right == .array) right.array.shape else &.{};
        const rank = @max(left_shape.len, right_shape.len);
        if (rank == 0) return error.TypeMismatch;
        const allocator = mem_utils.getAllocator();
        const shape = try allocator.alloc(usize, rank);
        errdefer allocator.free(shape);
        const left_start = rank - left_shape.len;
        const right_start = rank - right_shape.len;
        for (shape, 0..) |*dimension, axis| {
            const a = if (axis < left_start) 1 else left_shape[axis - left_start];
            const b = if (axis < right_start) 1 else right_shape[axis - right_start];
            dimension.* = if (a == 1) b else if (b == 1 or a == b) a else return error.DimensionMismatch;
        }
        return shape;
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

    pub fn selectChecked(self: Self, mask: Self) !Self {
        if (mask.dtype != .boolean) return error.TypeMismatch;
        if (!std.mem.eql(usize, self.shape, mask.shape)) return error.DimensionMismatch;
        var count: usize = 0;
        for (mask.mask_data) |selected| count += @intFromBool(selected);
        const result = try initTyped(&.{count}, self.dtype);
        var index: usize = 0;
        for (mask.mask_data, 0..) |selected, offset| {
            if (!selected) continue;
            self.copyElements(result, index, offset, 1);
            index += 1;
        }
        return result;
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
                else => {
                    std.debug.print("Failed to calculate tensor result: {s}\n", .{@errorName(err)});
                    std.process.exit(1);
                },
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

        const block_size = 64;
        
        if (m < block_size or n < block_size or p < block_size) {
            // Simple algorithm for small tensors
            for (0..m) |i| {
                for (0..p) |j| {
                    var accum: f64 = 0;
                    for (0..n) |k| {
                        const a_val = self.get2D(i, k);
                        const b_val = other.get2D(k, j);
                        accum += a_val * b_val;
                    }
                    result.set2D(i, j, accum);
                }
            }
        } else {
            // Blocked algorithm for large tensors
            var bi: usize = 0;
            while (bi < m) : (bi += block_size) {
                const bi_end = @min(bi + block_size, m);
                
                var bj: usize = 0;
                while (bj < p) : (bj += block_size) {
                    const bj_end = @min(bj + block_size, p);
                    
                    var bk: usize = 0;
                    while (bk < n) : (bk += block_size) {
                        const bk_end = @min(bk + block_size, n);
                        
                        // Compute block
                        var i = bi;
                        while (i < bi_end) : (i += 1) {
                            var j = bj;
                            while (j < bj_end) : (j += 1) {
                                var accum: f64 = 0;
                                var k = bk;
                                while (k < bk_end) : (k += 1) {
                                    accum += self.get2D(i, k) * other.get2D(k, j);
                                }
                                result.set2D(i, j, result.get2D(i, j) + accum);
                            }
                        }
                    }
                }
            }
        }
        return result;
    }

    /// Scalar addition
    pub fn addScalar(self: Self, scalar: f64) Self {
        const result = Tensor.init(self.shape);
        for (0..self.size()) |i| {
            result.data[i] = self.data[i] + scalar;
        }
        return result;
    }

    /// Scalar multiplication
    pub fn scalarMultiply(self: Self, scalar: f64) Self {
        const result = Tensor.init(self.shape);
        for (0..self.size()) |i| {
            result.data[i] = self.data[i] * scalar;
        }
        return result;
    }

    /// Sum of all elements
    pub fn sum(self: Self) f64 {
        var total: f64 = 0;
        for (0..self.size()) |i| {
            total += self.data[i];
        }
        return total;
    }

    /// Mean of all elements
    pub fn mean(self: Self) f64 {
        if (self.size() == 0) return 0;
        return self.sum() / @as(f64, @floatFromInt(self.size()));
    }

    /// Reduce one dimension and return the remaining dimensions in their original order.
    pub fn reduceAxisChecked(self: Self, axis: usize, comptime average: bool) error{ InvalidArgument, NumberOutOfRange, OutOfMemory, EmptyCollection }!Self {
        if (self.rank < 2 or axis >= self.rank) return error.InvalidArgument;
        const allocator = mem_utils.getAllocator();
        const shape = try allocator.alloc(usize, self.rank - 1);
        defer allocator.free(shape);
        @memcpy(shape[0..axis], self.shape[0..axis]);
        @memcpy(shape[axis..], self.shape[axis + 1 ..]);

        const count = self.shape[axis];
        if (average and count == 0 and try checkedSize(shape) != 0) return error.EmptyCollection;
        const result = try initChecked(shape);
        if (count == 0 or result.data.len == 0) return result;

        const inner = self.stride[axis];
        for (result.data, 0..) |*element, index| {
            const start = (index / inner) * count * inner + index % inner;
            var total: f64 = 0;
            for (0..count) |coordinate| total += self.data[start + coordinate * inner];
            element.* = if (average) total / @as(f64, @floatFromInt(count)) else total;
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
        var new_shape_list: [32]usize = undefined;
        var new_rank: usize = 0;

        for (0..self.rank) |i| {
            if (self.shape[i] != 1) {
                new_shape_list[new_rank] = self.shape[i];
                new_rank += 1;
            }
        }

        if (new_rank == 0) {
            // All dimensions are 1, result is scalar - create 1D tensor of size 1
            new_shape_list[0] = 1;
            new_rank = 1;
        }

        const result = Tensor.init(new_shape_list[0..new_rank]);
        for (0..self.size()) |i| {
            result.data[i] = self.data[i];
        }
        return result;
    }

    /// Flatten to 1D tensor
    pub fn flatten(self: Self) Self {
        const shape = &[_]usize{self.size()};
        const result = Tensor.init(shape);
        for (0..self.size()) |i| {
            result.data[i] = self.data[i];
        }
        return result;
    }

    /// Transpose 2D tensor (swap rows and columns)
    pub fn transpose(self: Self) ?Self {
        if (self.rank != 2) return null;

        const rows = self.shape[0];
        const cols = self.shape[1];
        const shape = &[_]usize{ cols, rows };
        const result = Tensor.init(shape);

        for (0..rows) |i| {
            for (0..cols) |j| {
                result.set2D(j, i, self.get2D(i, j));
            }
        }

        return result;
    }

    /// Deallocate tensor
    pub fn deinit(self: Self) void {
        const allocator = mem_utils.getAllocator();
        if (self.data.len > 0) {
            mem_utils.free(allocator, self.data);
        }
        if (self.mask_data.len > 0) mem_utils.free(allocator, self.mask_data);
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
