const std = @import("std");
const Tensor = @import("../objects/tensor.zig").Tensor;

const version = 1;
const Envelope = struct {
    version: std.json.Value,
    dtype: std.json.Value,
    shape: []std.json.Value,
    data: []std.json.Value,
};

pub fn encode(allocator: std.mem.Allocator, source: *const Tensor) ![]u8 {
    switch (source.dtype) {
        .float => {
            for (source.data) |value| {
                if (!std.math.isFinite(value)) return error.UnsupportedSerializationValue;
            }
            return std.json.Stringify.valueAlloc(allocator, .{
                .version = version,
                .dtype = "float64",
                .shape = source.shape,
                .data = source.data,
            }, .{});
        },
        .boolean => return std.json.Stringify.valueAlloc(allocator, .{
            .version = version,
            .dtype = "bool",
            .shape = source.shape,
            .data = source.mask_data,
        }, .{}),
    }
}

pub fn decode(allocator: std.mem.Allocator, text: []const u8) !*Tensor {
    const parsed = std.json.parseFromSlice(Envelope, allocator, text, .{ .parse_numbers = false }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidSerializedData,
    };
    defer parsed.deinit();

    const document = parsed.value;
    if (document.version != .number_string or !std.mem.eql(u8, document.version.number_string, "1")) return error.UnsupportedVersion;
    if (document.dtype != .string) return error.InvalidSerializedData;
    const dtype: Tensor.DType = if (std.mem.eql(u8, document.dtype.string, "float64"))
        .float
    else if (std.mem.eql(u8, document.dtype.string, "bool"))
        .boolean
    else
        return error.InvalidSerializedData;

    if (document.shape.len == 0) return error.InvalidSerializedData;
    const shape = try allocator.alloc(usize, document.shape.len);
    defer allocator.free(shape);
    for (shape, document.shape) |*dimension, item| {
        if (item != .number_string or item.number_string[0] == '-') return error.InvalidSerializedData;
        dimension.* = std.fmt.parseInt(usize, item.number_string, 10) catch |err| switch (err) {
            error.Overflow => return error.NumberOutOfRange,
            error.InvalidCharacter => return error.InvalidSerializedData,
        };
    }
    const total = try Tensor.checkedSizeFor(shape, dtype);
    if (document.data.len != total) return error.DimensionMismatch;

    switch (dtype) {
        .float => for (document.data) |item| {
            _ = try readFloat(item);
        },
        .boolean => for (document.data) |item| {
            if (item != .bool) return error.InvalidSerializedData;
        },
    }
    const result = try Tensor.initTyped(shape, dtype);
    switch (dtype) {
        .float => for (result.data, document.data) |*out, item| {
            out.* = readFloat(item) catch unreachable;
        },
        .boolean => for (result.mask_data, document.data) |*out, item| {
            out.* = item.bool;
        },
    }
    return result;
}

fn readFloat(item: std.json.Value) !f64 {
    if (item != .number_string) return error.InvalidSerializedData;
    const value = std.fmt.parseFloat(f64, item.number_string) catch return error.NumberOutOfRange;
    if (!std.math.isFinite(value)) return error.NumberOutOfRange;
    return value;
}
