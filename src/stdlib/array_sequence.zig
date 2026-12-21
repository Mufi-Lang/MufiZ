const std = @import("std");
const Tensor = @import("../objects/tensor.zig").Tensor;
const SerdeError = @import("../serde.zig").SerdeError;

pub const Options = struct {
    nonfinite: enum { reject, json_null, yaml } = .reject,
    spaced: bool = false,
    indent: ?[]const u8 = null,
    depth: usize = 0,
    max_depth: usize = 100,
};

pub fn append(
    output: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    array: *const Tensor,
    options: Options,
) SerdeError!void {
    const limit = @min(options.max_depth, 256);
    if (options.depth >= limit or array.rank > limit - options.depth) return error.TooDeep;
    try appendAxis(output, allocator, array, options, 0, 0);
}

fn appendAxis(
    output: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    array: *const Tensor,
    options: Options,
    axis: usize,
    offset: usize,
) SerdeError!void {
    try output.append(allocator, '[');
    for (0..array.shape[axis]) |index| {
        if (index != 0) {
            try output.append(allocator, ',');
            if (options.spaced and options.indent == null) try output.append(allocator, ' ');
        }
        if (options.indent) |indent| try newline(output, allocator, indent, options.depth + axis + 1);

        const position = offset + index * array.stride[axis];
        if (axis + 1 != array.rank) {
            try appendAxis(output, allocator, array, options, axis + 1, position);
        } else if (array.dtype == .boolean) {
            try output.appendSlice(allocator, if (array.mask_data[position]) "true" else "false");
        } else {
            const value = array.data[position];
            if (std.math.isFinite(value)) {
                try output.print(allocator, "{d}", .{value});
            } else switch (options.nonfinite) {
                .reject => return error.UnsupportedType,
                .json_null => try output.appendSlice(allocator, "null"),
                .yaml => try output.appendSlice(allocator, if (std.math.isNan(value)) ".nan" else if (value < 0) "-.inf" else ".inf"),
            }
        }
    }
    if (array.shape[axis] != 0) {
        if (options.indent) |indent| try newline(output, allocator, indent, options.depth + axis);
    }
    try output.append(allocator, ']');
}

fn newline(output: *std.ArrayList(u8), allocator: std.mem.Allocator, indent: []const u8, depth: usize) !void {
    try output.append(allocator, '\n');
    for (0..depth) |_| try output.appendSlice(allocator, indent);
}
