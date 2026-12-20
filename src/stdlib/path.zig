const std = @import("std");
const core = @import("../stdlib_core.zig");
const object = @import("../object.zig");
const Value = @import("../value.zig").Value;

fn string(bytes: []const u8) Value {
    return Value.init_obj(@ptrCast(object.copyString(bytes.ptr, bytes.len)));
}

fn joinImpl(argc: i32, args: [*]Value) Value {
    const allocator = std.heap.page_allocator;
    const parts = allocator.alloc([]const u8, @intCast(argc)) catch return outOfMemory();
    defer allocator.free(parts);
    for (parts, 0..) |*part, index| {
        if (!args[index].is_string())
            return core.diagnosticError(error.TypeMismatch, "TYPE_MISMATCH", "path.join() expects string components.", .{});
        part.* = args[index].as_zstring();
    }
    const joined = std.fs.path.join(allocator, parts) catch return outOfMemory();
    defer allocator.free(joined);
    return string(joined);
}

fn outOfMemory() Value {
    return core.diagnosticError(error.OutOfMemory, "OUT_OF_MEMORY", "Could not allocate the joined path.", .{});
}

fn parentImpl(_: i32, args: [*]Value) Value {
    return if (std.fs.path.dirname(args[0].as_zstring())) |value| string(value) else Value.init_nil();
}

fn basenameImpl(_: i32, args: [*]Value) Value {
    return string(std.fs.path.basename(args[0].as_zstring()));
}

fn extensionImpl(_: i32, args: [*]Value) Value {
    return string(std.fs.path.extension(args[0].as_zstring()));
}

const Path = [_]core.ParamSpec{.{ .name = "path", .type = .string }};
const join = core.DefineFunction("join", "path", "Join path components using the target's path separator.", &.{
    .{ .name = "components", .type = .string, .variadic = true },
}, .string, &.{}, joinImpl);
const parent = core.DefineFunction("parent", "path", "Return the parent path or nil if there is none.", &Path, .any, &.{}, parentImpl);
const basename = core.DefineFunction("basename", "path", "Return the last path component.", &Path, .string, &.{}, basenameImpl);
const extension = core.DefineFunction("extension", "path", "Return the final extension including the dot, or an empty string.", &Path, .string, &.{}, extensionImpl);

pub fn register() !void {
    try core.getGlobalRegistry().registerExports("path", .{ join, parent, basename, extension });
}
