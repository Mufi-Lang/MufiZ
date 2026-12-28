const std = @import("std");
const object = @import("../object.zig");
const Value = @import("../value.zig").Value;
const vm = @import("../vm.zig");
const SerdeError = @import("../serde.zig").SerdeError;

pub const ArrayRepresentation = enum { json, serde };

pub fn parse(
    bytes: []const u8,
    allocator: std.mem.Allocator,
    max_depth: u32,
    arrays: ArrayRepresentation,
) SerdeError!Value {
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, bytes, .{
        .duplicate_field_behavior = .use_last,
        .parse_numbers = false,
    }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidFormat;
    defer parsed.deinit();

    return convert(parsed.value, @min(max_depth, 256), arrays);
}

fn convert(value: std.json.Value, depth: u32, arrays: ArrayRepresentation) SerdeError!Value {
    if (depth == 0) return error.TooDeep;
    switch (value) {
        .null => return Value.nil_value,
        .bool => |boolean| return Value.init_bool(boolean),
        .string => |text| return Value.init_obj(@ptrCast(object.copyString(text.ptr, text.len))),
        .number_string => |number| {
            if (std.mem.indexOfAny(u8, number, ".eE") != null) {
                const double = std.fmt.parseFloat(f64, number) catch return error.InvalidNumber;
                if (!std.math.isFinite(double)) return error.NumberOutOfRange;
                return Value.init_double(double);
            }
            return Value.init_int(std.fmt.parseInt(i32, number, 10) catch |err|
                return if (err == error.Overflow) error.NumberOutOfRange else error.InvalidNumber);
        },
        .object => |map| {
            const table = object.ObjHashTable.init();
            const result = Value.init_obj(@ptrCast(table));
            vm.push(result);
            defer _ = vm.pop();

            var entries = map.iterator();
            while (entries.next()) |entry| {
                try put(table, entry.key_ptr.*, entry.value_ptr.*, depth - 1, arrays);
            }
            return result;
        },
        .array => |array| return convertArray(array.items, depth - 1, arrays),
        .integer, .float => unreachable, // parse_numbers is disabled
    }
}

fn convertArray(items: []const std.json.Value, depth: u32, arrays: ArrayRepresentation) SerdeError!Value {
    if (arrays == .serde) {
        const list = object.LinkedList.init();
        const result = Value.init_obj(@ptrCast(list));
        vm.push(result);
        defer _ = vm.pop();
        for (items) |item| {
            const child = try convert(item, depth, arrays);
            vm.push(child);
            list.push(child);
            _ = vm.pop();
        }
        return result;
    }

    for (items) |item| {
        if (item != .number_string) {
            const table = object.ObjHashTable.init();
            const result = Value.init_obj(@ptrCast(table));
            vm.push(result);
            defer _ = vm.pop();
            for (items, 0..) |child, index| {
                var buffer: [24]u8 = undefined;
                const key = std.fmt.bufPrint(&buffer, "{d}", .{index}) catch unreachable;
                try put(table, key, child, depth, arrays);
            }
            return result;
        }
    }

    const vector = object.Tensor.vectorInit(items.len);
    const result = Value.init_obj(@ptrCast(vector));
    vm.push(result);
    defer _ = vm.pop();
    for (items) |item| vector.push((try convert(item, depth, arrays)).as_num_double());
    return result;
}

fn put(
    table: *object.ObjHashTable,
    text: []const u8,
    input: std.json.Value,
    depth: u32,
    arrays: ArrayRepresentation,
) SerdeError!void {
    const key = object.copyString(text.ptr, text.len);
    vm.push(Value.init_obj(@ptrCast(key)));
    defer _ = vm.pop();
    const value = try convert(input, depth, arrays);
    if (!table.put(key, value) and table.get(key) == null) return error.OutOfMemory;
}
