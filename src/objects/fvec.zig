const output = @import("../output.zig");
const std = @import("std");

const mem_utils = @import("../mem_utils.zig");
const Tensor = @import("tensor.zig").Tensor;
const allocateObjectChecked = @import("../object.zig").allocateObjectChecked;
const obj_h = @import("obj.zig");
const Obj = obj_h.Obj;

/// Compatibility operations over growable rank-1 numeric ND-arrays.
pub const VectorOps = struct {
    const Self = *Tensor;

    pub fn init(capacity: usize) Self {
        return initChecked(capacity) catch @panic("Failed to allocate a vector.");
    }

    pub fn initChecked(capacity: usize) error{OutOfMemory}!Self {
        const result = Tensor.growableChecked(if (capacity == 0) 8 else capacity) catch return error.OutOfMemory;
        result.vector_compat = true;
        return result;
    }

    pub fn new() Self {
        return init(8);
    }

    pub fn initEmpty() Self {
        return init(0);
    }

    pub fn print(self: Self) void {
        output.print("[", .{});
        for (self.elements(), 0..) |value, index| {
            if (index != 0) output.print(", ", .{});
            output.print("{d:.2}", .{value});
        }
        output.print("]", .{});
    }

    pub fn sort(self: Self) void {
        if (self.count <= 1) return;
        quickSort(self.data, 0, @intCast(self.count - 1));
        self.sorted = true;
    }

    pub fn clone(self: Self) Self {
        // Allocate exactly what we need
        const capacity = if (self.count > 0) self.count else 8;
        const result = VectorOps.init(capacity);
        result.setGrowableLength(self.count);
        if (self.count > 0) {
            @memcpy(result.data[0..self.count], self.data[0..self.count]);
        }
        result.sorted = self.sorted;
        return result;
    }

    pub fn clear(self: Self) void {
        self.setGrowableLength(0);
        self.pos = 0;
        self.sorted = false;
    }

    /// Clears the vector and optionally shrinks its capacity.
    /// @param shrink If true, capacity will be reduced to match count
    pub fn clearAndShrink(self: Self, shrink: bool) void {
        self.clear();
        if (shrink) {
            self.shrinkToFit(0);
        }
    }

    /// Ensures the vector has at least the needed capacity.
    /// This is called automatically by methods that add elements.
    pub fn ensureCapacity(self: Self, needed_capacity: usize) void {
        if (self.growable_buffer.?.len >= needed_capacity) return;

        self.resizeCapacity(@max(needed_capacity, self.growable_buffer.?.len *| 2));
    }

    pub fn resizeCapacity(self: Self, capacity: usize) void {
        const buffer = self.growable_buffer.?;
        self.growable_buffer = mem_utils.getAllocator().realloc(buffer, capacity) catch {
            std.debug.print("Failed to reallocate memory for numeric vector data\n", .{});
            std.process.exit(1);
        };
        self.setGrowableLength(self.count);
    }

    /// Explicitly reserves capacity for the vector.
    /// Use this to avoid multiple reallocations when you know how many elements you'll add.
    /// @param new_capacity The minimum capacity to ensure
    pub fn reserve(self: Self, new_capacity: usize) void {
        if (new_capacity <= self.growable_buffer.?.len) return;

        self.ensureCapacity(new_capacity);
    }

    /// Shrinks the capacity to match the count plus an optional extra buffer.
    /// Use this to reduce memory usage when the vector won't grow much.
    /// @param extra_buffer Additional capacity to reserve beyond current count
    pub fn shrinkToFit(self: Self, extra_buffer: usize) void {
        const capacity = if (self.count == 0) 0 else self.count +| extra_buffer;
        if (capacity < self.growable_buffer.?.len) self.resizeCapacity(capacity);
    }

    pub fn push(self: Self, value: f64) void {
        if (self.count >= self.growable_buffer.?.len) {
            self.ensureCapacity(self.count + 1);
        }
        self.growable_buffer.?[self.count] = value;
        self.setGrowableLength(self.count + 1);
        self.sorted = false;
    }

    /// Adds multiple values to the vector in a single operation.
    /// This is more efficient than calling push() multiple times.
    /// @param values Slice of values to add to the vector
    pub fn pushMany(self: Self, values: []const f64) void {
        if (values.len == 0) return;

        // Ensure we have enough space for all values
        if (self.count + values.len > self.growable_buffer.?.len) {
            self.ensureCapacity(self.count + values.len);
        }

        // Copy all values at once
        @memcpy(self.growable_buffer.?[self.count .. self.count + values.len], values);
        self.setGrowableLength(self.count + values.len);
        self.sorted = false;
    }

    pub fn insert(self: Self, index: usize, value: f64) void {
        if (index > self.count) return;

        if (self.count >= self.growable_buffer.?.len) {
            self.ensureCapacity(self.count + 1);
        }

        var i = self.count;
        while (i > index) {
            self.growable_buffer.?[i] = self.data[i - 1];
            i -= 1;
        }
        self.growable_buffer.?[index] = value;
        self.setGrowableLength(self.count + 1);
        self.sorted = false;
    }

    pub fn get(self: Self, index: usize) f64 {
        if (index >= self.count) return 0.0;
        return self.data[index];
    }

    pub fn set(self: Self, index: usize, value: f64) void {
        if (index >= self.count) return;
        self.data[index] = value;
    }

    pub fn pop(self: Self) f64 {
        if (self.count == 0) return 0.0;
        return self.popGrowable() catch 0;
    }

    pub fn remove(self: Self, index: usize) f64 {
        if (index >= self.count) return 0.0;

        const removedValue = self.data[index];

        for (index..self.count - 1) |i| {
            self.data[i] = self.data[i + 1];
        }

        self.setGrowableLength(self.count - 1);
        return removedValue;
    }

    pub fn merge(self: Self, other: Self) Self {
        const total_count = self.count + other.count;
        // Start with a small capacity if both are empty
        const initial_capacity = if (total_count > 0) total_count else 8;
        const result = VectorOps.init(initial_capacity);

        // Pre-reserve the capacity to avoid multiple resizes
        result.ensureCapacity(total_count);

        for (0..self.count) |i| {
            result.push(self.data[i]);
        }
        for (0..other.count) |i| {
            result.push(other.data[i]);
        }
        return result;
    }

    pub fn slice(self: Self, start: usize, end: usize) Self {
        if (start >= self.count or end >= self.count or start > end) {
            std.debug.print("Index out of bounds\n", .{});
            return VectorOps.new();
        }

        const slice_size = end - start + 1;
        const result = VectorOps.init(slice_size);
        result.setGrowableLength(slice_size);

        @memcpy(result.data[0..slice_size], self.data[start .. end + 1]);
        return result;
    }

    pub fn splice(self: Self, start: usize, end: usize) Self {
        if (start >= self.count or end >= self.count or start > end) {
            std.debug.print("Index out of bounds\n", .{});
            return VectorOps.new();
        }

        const splice_size = self.count - (end - start + 1);
        const result = VectorOps.init(splice_size);
        result.setGrowableLength(splice_size);

        if (start > 0) {
            @memcpy(result.data[0..start], self.data[0..start]);
        }

        if (end + 1 < self.count) {
            @memcpy(result.data[start..splice_size], self.data[end + 1 .. self.count]);
        }

        return result;
    }

    pub fn elements(self: Self) []const f64 {
        return self.data[0..self.count];
    }

    pub fn sum(self: Self) f64 {
        return Tensor.laneSum(self.elements(), null);
    }

    pub fn mean(self: Self) f64 {
        return VectorOps.sum(self) / @as(f64, @floatFromInt(self.count));
    }

    pub fn variance(self: Self) f64 {
        if (self.count == 0) return 0;
        return Tensor.laneSum(self.elements(), self.vectorMean()) / @as(f64, @floatFromInt(self.count - 1));
    }

    pub fn std_dev(self: Self) f64 {
        return @sqrt(VectorOps.variance(self));
    }

    pub fn max(self: Self) f64 {
        return Tensor.vectorExtremum(self.elements(), .max);
    }

    pub fn min(self: Self) f64 {
        return Tensor.vectorExtremum(self.elements(), .min);
    }

    fn binaryMath(a: Self, b: Self, comptime operation: Tensor.Arithmetic) Self {
        const count = @min(a.count, b.count);
        const result = VectorOps.init(count);
        result.setGrowableLength(count);
        // Legacy vector division uses zero for zero divisors in the scalar tail.
        Tensor.arithmeticInto(result.data[0..count], .{ .values = a.elements()[0..count] }, .{ .values = b.elements()[0..count] }, operation, operation == .divide);
        return result;
    }

    pub fn add(a: Self, b: Self) Self {
        return binaryMath(a, b, .add);
    }

    pub fn sub(a: Self, b: Self) Self {
        return binaryMath(a, b, .subtract);
    }

    pub fn mul(a: Self, b: Self) Self {
        return binaryMath(a, b, .multiply);
    }

    pub fn div(a: Self, b: Self) Self {
        return binaryMath(a, b, .divide);
    }

    pub fn equal(a: Self, b: Self) bool {
        if (a.count != b.count) return false;

        for (0..a.count) |i| {
            if (a.data[i] != b.data[i]) return false;
        }
        return true;
    }

    pub fn scalarMath(self: Self, scalar: f64, comptime operation: Tensor.Arithmetic) Self {
        const result = VectorOps.init(self.count);
        result.setGrowableLength(self.count);
        Tensor.arithmeticInto(result.data[0..self.count], .{ .values = self.elements() }, .{ .scalar = scalar }, operation, false);
        return result;
    }

    pub fn scale(self: Self, scalar: f64) Self {
        return self.scalarMath(scalar, .multiply);
    }

    pub fn single_add(self: Self, scalar: f64) Self {
        return self.scalarMath(scalar, .add);
    }

    pub fn single_sub(self: Self, scalar: f64) Self {
        return self.single_add(-scalar);
    }

    pub fn single_div(self: Self, scalar: f64) Self {
        return self.vectorScale(1.0 / scalar);
    }

    pub fn reverse(self: Self) void {
        if (self.count <= 1) return;

        var i: usize = 0;
        var j: usize = self.count - 1;
        while (i < j) {
            const temp = self.data[i];
            self.data[i] = self.data[j];
            self.data[j] = temp;
            i += 1;
            j -= 1;
        }
    }

    pub fn next(self: Self) f64 {
        if (self.pos >= self.count) return 0.0;
        const value = self.data[self.pos];
        self.pos += 1;
        return value;
    }

    pub fn has_next(self: Self) bool {
        return self.pos < self.count;
    }

    pub fn peek(self: Self) f64 {
        if (self.pos >= self.count) return 0.0;
        return self.data[self.pos];
    }

    pub fn reset(self: Self) void {
        self.pos = 0;
    }

    pub fn skip(self: Self, amt: usize) void {
        if (self.pos < self.count) self.pos += amt;
    }

    pub fn search(v: Self, value: f64) i32 {
        if (v.sorted) {
            return binary_search(v, value);
        } else {
            for (0..v.count) |i| {
                if (v.data[i] == value) {
                    return @intCast(i);
                }
            }
        }
        return -1;
    }

    pub fn linspace(start: f64, end: f64, n: i32) Self {
        const count: usize = @intCast(@max(n, 0));
        const result: Self = VectorOps.init(count);
        result.setGrowableLength(count);
        Tensor.fillLinearSpace(result.data[0..count], start, end, .legacy_step, true);
        if (count != 0) result.sorted = false;
        return result;
    }

    pub fn interp1(x: Self, y: Self, x0: f64) f64 {
        if (x.count != y.count or x.count == 0) return 0.0;
        if (x.count == 1) return y.data[0];

        // Find the interpolation interval
        for (0..x.count - 1) |i| {
            if (x0 >= x.data[i] and x0 <= x.data[i + 1]) {
                const t = (x0 - x.data[i]) / (x.data[i + 1] - x.data[i]);
                return y.data[i] + t * (y.data[i + 1] - y.data[i]);
            }
        }

        // Extrapolation
        if (x0 < x.data[0]) {
            return y.data[0];
        } else {
            return y.data[x.count - 1];
        }
    }

    pub fn dot(a: Self, b: Self) f64 {
        const min_count = @min(a.count, b.count);
        return Tensor.dotSlices(a.elements()[0..min_count], b.elements()[0..min_count]);
    }

    pub fn cross(a: Self, b: Self) Self {
        if (a.count != 3 or b.count != 3) {
            return VectorOps.init(0);
        }

        const result = VectorOps.init(3);
        const values = Tensor.cross3(a.elements()[0..3], b.elements()[0..3]);
        result.pushMany(&values);
        return result;
    }

    pub fn magnitude(self: Self) f64 {
        return @sqrt(VectorOps.dot(self, self));
    }

    pub fn normalize(self: Self) Self {
        const mag = VectorOps.magnitude(self);
        if (mag == 0.0) return VectorOps.clone(self);
        return VectorOps.single_div(self, mag);
    }

    pub fn projection(a: Self, b: Self) Self {
        const dot_ab = VectorOps.dot(a, b);
        const dot_bb = VectorOps.dot(b, b);
        if (dot_bb == 0.0) return VectorOps.init(0);
        return VectorOps.scale(b, dot_ab / dot_bb);
    }

    pub fn rejection(a: Self, b: Self) Self {
        const proj = VectorOps.projection(a, b);
        return VectorOps.sub(a, proj);
    }

    pub fn reflection(incident: Self, normal: Self) Self {
        const dot_product = VectorOps.dot(incident, normal);
        const scaled_normal = VectorOps.scale(normal, 2.0 * dot_product);
        return VectorOps.sub(incident, scaled_normal);
    }

    pub fn refraction(incident: Self, normal: Self, eta: f64) Self {
        const dot_product = VectorOps.dot(incident, normal);
        const k = 1.0 - eta * eta * (1.0 - dot_product * dot_product);

        if (k < 0.0) {
            return VectorOps.init(0); // Total internal reflection
        }

        const eta_incident = VectorOps.scale(incident, eta);
        const term = eta * dot_product + @sqrt(k);
        const eta_normal = VectorOps.scale(normal, term);

        return VectorOps.sub(eta_incident, eta_normal);
    }

    pub fn angle(a: Self, b: Self) f64 {
        const dot_product = VectorOps.dot(a, b);
        const mag_a = VectorOps.magnitude(a);
        const mag_b = VectorOps.magnitude(b);

        if (mag_a == 0.0 or mag_b == 0.0) return 0.0;

        const cos_theta = dot_product / (mag_a * mag_b);
        return std.math.acos(@max(-1.0, @min(1.0, cos_theta)));
    }

    pub fn binary_search(vector: Self, value: f64) i32 {
        var left: i32 = 0;
        var right: i32 = @intCast(vector.count - 1);

        while (left <= right) {
            const mid = left + @divTrunc((right - left), 2);
            const mid_value = vector.data[@intCast(mid)];

            if (compare_double(mid_value, value) == 0) {
                return mid;
            } else if (compare_double(mid_value, value) < 0) {
                left = mid + 1;
            } else {
                right = mid - 1;
            }
        }
        return -1;
    }
    // SIMD-optimized mathematical functions
    pub fn vectorUnaryMath(self: Self, comptime operation: Tensor.UnaryMath) Self {
        const result = VectorOps.init(self.count);
        result.setGrowableLength(self.count);
        Tensor.unaryMathInto(self.elements(), result.data[0..self.count], operation);
        return result;
    }

    pub fn sin_vec(self: Self) Self {
        return self.vectorUnaryMath(.sin);
    }

    pub fn cos_vec(self: Self) Self {
        return self.vectorUnaryMath(.cos);
    }

    pub fn sqrt_vec(self: Self) Self {
        return self.vectorUnaryMath(.sqrt);
    }

    pub fn abs_vec(self: Self) Self {
        return self.vectorUnaryMath(.abs);
    }

    pub fn pow_vec(self: Self, exponent: f64) Self {
        return self.scalarMath(exponent, .pow);
    }

    pub fn exp_vec(self: Self) Self {
        return self.vectorUnaryMath(.exp);
    }

    pub fn log_vec(self: Self) Self {
        return self.vectorUnaryMath(.ln);
    }

    // SIMD-optimized element-wise comparison functions
    pub fn greater_than(self: Self, other: Self) Self {
        const min_count = @min(self.count, other.count);
        const result = VectorOps.init(min_count);
        result.setGrowableLength(min_count);
        const Vec4 = @Vector(4, f64);
        const vec_iterations = @divTrunc(min_count, 4);

        var i: usize = 0;
        while (i < vec_iterations) : (i += 1) {
            const offset = i * 4;
            const vec1 = Vec4{
                self.data[offset],
                self.data[offset + 1],
                self.data[offset + 2],
                self.data[offset + 3],
            };
            const vec2 = Vec4{
                other.data[offset],
                other.data[offset + 1],
                other.data[offset + 2],
                other.data[offset + 3],
            };

            const comparison = vec1 > vec2;
            result.data[offset] = if (comparison[0]) 1.0 else 0.0;
            result.data[offset + 1] = if (comparison[1]) 1.0 else 0.0;
            result.data[offset + 2] = if (comparison[2]) 1.0 else 0.0;
            result.data[offset + 3] = if (comparison[3]) 1.0 else 0.0;
        }

        // Handle remaining elements
        const remaining = @mod(min_count, 4);
        if (remaining > 0) {
            const start = min_count - remaining;
            for (start..min_count) |j| {
                result.data[j] = if (self.data[j] > other.data[j]) 1.0 else 0.0;
            }
        }

        return result;
    }

    pub fn less_than(self: Self, other: Self) Self {
        const min_count = @min(self.count, other.count);
        const result = VectorOps.init(min_count);
        result.setGrowableLength(min_count);
        const Vec4 = @Vector(4, f64);
        const vec_iterations = @divTrunc(min_count, 4);

        var i: usize = 0;
        while (i < vec_iterations) : (i += 1) {
            const offset = i * 4;
            const vec1 = Vec4{
                self.data[offset],
                self.data[offset + 1],
                self.data[offset + 2],
                self.data[offset + 3],
            };
            const vec2 = Vec4{
                other.data[offset],
                other.data[offset + 1],
                other.data[offset + 2],
                other.data[offset + 3],
            };

            const comparison = vec1 < vec2;
            result.data[offset] = if (comparison[0]) 1.0 else 0.0;
            result.data[offset + 1] = if (comparison[1]) 1.0 else 0.0;
            result.data[offset + 2] = if (comparison[2]) 1.0 else 0.0;
            result.data[offset + 3] = if (comparison[3]) 1.0 else 0.0;
        }

        // Handle remaining elements
        const remaining = @mod(min_count, 4);
        if (remaining > 0) {
            const start = min_count - remaining;
            for (start..min_count) |j| {
                result.data[j] = if (self.data[j] < other.data[j]) 1.0 else 0.0;
            }
        }

        return result;
    }
};

fn quickSort(arr: []f64, low: i32, high: i32) void {
    if (low < high) {
        const pivot = partition(arr, low, high);
        quickSort(arr, low, pivot - 1);
        quickSort(arr, pivot + 1, high);
    }
}

fn partition(arr: []f64, low: i32, high: i32) i32 {
    const pivot = arr[@intCast(high)];
    var i = low - 1;

    for (@intCast(low)..@intCast(high)) |j| {
        if (arr[j] <= pivot) {
            i += 1;
            swap(arr, @intCast(i), @intCast(j));
        }
    }
    swap(arr, @intCast(i + 1), @intCast(high));
    return i + 1;
}

fn swap(arr: []f64, i: usize, j: usize) void {
    const temp = arr[i];
    arr[i] = arr[j];
    arr[j] = temp;
}

pub inline fn compare_double(a: f64, b: f64) i32 {
    if (a < b) return -1;
    if (a > b) return 1;
    return 0;
}

test "vector capacity changes keep the backing array in sync" {
    const lib = @import("../lib.zig");
    try lib.init(.{});
    defer lib.deinit();

    const vector = try VectorOps.initChecked(1);
    vector.push(10);
    vector.push(20);
    vector.reserve(17);
    try std.testing.expectEqual(@as(usize, 17), vector.growable_buffer.?.len);
    try std.testing.expectEqual(@as(usize, 2), vector.shape[0]);
    try std.testing.expectEqualSlices(f64, &.{ 10, 20 }, vector.data);
    vector.clearAndShrink(true);
    try std.testing.expectEqual(@as(usize, 0), vector.size());
    vector.push(30);
    try std.testing.expectEqual(@as(usize, 1), vector.shape[0]);
    try std.testing.expectEqual(@as(f64, 30), vector.data[0]);
}
