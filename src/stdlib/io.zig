const std = @import("std");
const builtin = @import("builtin");
const system = @import("../system.zig");
const output = @import("../output.zig");
const Value = @import("../value.zig").Value;
const stdlib_core = @import("../stdlib_core.zig");
const DefineFunction = stdlib_core.DefineFunction;
const ParamSpec = stdlib_core.ParamSpec;
const ParamType = stdlib_core.ParamType;
const NoParams = stdlib_core.NoParams;
const mem_utils = @import("../mem_utils.zig");

// Implementation functions

fn input_impl(argc: i32, args: [*]Value) Value {
    // Optional prompt message
    if (argc == 1) {
        const message = args[0].as_zstring();
        output.print("{s}", .{message});
    }

    var input_buffer: [256]u8 = undefined;
    var pos: usize = 0;

    const use_io = builtin.target.os.tag == .wasi or builtin.target.os.tag == .windows;
    var stdin = if (use_io) std.Io.File.stdin().readerStreaming(system.global_io, &.{}) else {};
    // Read characters until newline or buffer full
    while (pos < input_buffer.len - 1) {
        var byte_buffer: [1]u8 = undefined;
        const amt = if (use_io)
            stdin.interface.readSliceShort(&byte_buffer) catch |err| return stdlib_core.diagnosticError(error.InputReadFailed, "INPUT_READ_FAILED", "input() could not read stdin ({s}).", .{@errorName(err)})
        else
            std.posix.read(std.posix.STDIN_FILENO, &byte_buffer) catch |err| return stdlib_core.diagnosticError(error.InputReadFailed, "INPUT_READ_FAILED", "input() could not read stdin ({s}).", .{@errorName(err)});

        if (amt == 0) break; // EOF
        const byte = byte_buffer[0];

        if (byte == '\n' or byte == '\r') {
            break;
        } else {
            input_buffer[pos] = byte;
            pos += 1;
        }
    }

    // Null terminate and trim
    input_buffer[pos] = 0;
    const trimmed = std.mem.trim(u8, input_buffer[0..pos], " \t\r\n");

    // Allocate and copy the string
    const allocator = mem_utils.getAllocator();
    const result = allocator.dupe(u8, trimmed) catch
        return stdlib_core.diagnosticError(error.OutOfMemory, "OUT_OF_MEMORY", "input() could not allocate its result.", .{});
    defer allocator.free(result);
    return Value.init_string(result);
}

fn print_impl(argc: i32, args: [*]Value) Value {
    var i: usize = 0;
    while (i < @as(usize, @intCast(argc))) {
        if (i > 0) output.print(" ", .{});

        switch (args[i].type) {
            .VAL_INT => output.print("{d}", .{args[i].as_int()}),
            .VAL_DOUBLE => output.print("{d}", .{args[i].as_double()}),
            .VAL_BOOL => output.print("{any}", .{args[i].as_bool()}),
            .VAL_NIL => output.print("nil", .{}),
            .VAL_COMPLEX => {
                const c = args[i].as_complex();
                output.print("{d}+{d}i", .{ c.r, c.i });
            },
            .VAL_OBJ => {
                if (args[i].is_string()) {
                    output.print("{s}", .{args[i].as_zstring()});
                } else {
                    output.print("[object]", .{});
                }
            },
        }
        i += 1;
    }
    return Value.init_nil();
}

fn println_impl(argc: i32, args: [*]Value) Value {
    _ = print_impl(argc, args);
    output.print("\n", .{});
    return Value.init_nil();
}

fn printf_impl(argc: i32, args: [*]Value) Value {
    const format_str = args[0].as_zstring();

    // Simple printf implementation - just replace {} with arguments
    var arg_index: usize = 1;
    var i: usize = 0;

    while (i < format_str.len) {
        if (i < format_str.len - 1 and format_str[i] == '{' and format_str[i + 1] == '}') {
            // Found placeholder
            if (arg_index < @as(usize, @intCast(argc))) {
                switch (args[arg_index].type) {
                    .VAL_INT => output.print("{d}", .{args[arg_index].as_int()}),
                    .VAL_DOUBLE => output.print("{d}", .{args[arg_index].as_double()}),
                    .VAL_BOOL => output.print("{any}", .{args[arg_index].as_bool()}),
                    .VAL_NIL => output.print("nil", .{}),
                    .VAL_COMPLEX => {
                        const c = args[arg_index].as_complex();
                        output.print("{d}+{d}i", .{ c.r, c.i });
                    },
                    .VAL_OBJ => {
                        if (args[arg_index].is_string()) {
                            output.print("{s}", .{args[arg_index].as_zstring()});
                        } else {
                            output.print("[object]", .{});
                        }
                    },
                }
                arg_index += 1;
            }
            i += 2;
        } else {
            output.print("{c}", .{format_str[i]});
            i += 1;
        }
    }
    return Value.init_nil();
}

// Public function wrappers with metadata

pub const input = DefineFunction(
    "input",
    "io",
    "Read input from stdin with optional prompt",
    &[_]ParamSpec{
        .{ .name = "prompt", .type = .string, .optional = true },
    },
    .string,
    &[_][]const u8{
        "input() -> \"user typed this\"",
        "input(\"Enter name: \") -> \"John\"",
    },
    input_impl,
);

pub const print = DefineFunction(
    "print",
    "io",
    "Print values separated by spaces",
    &[_]ParamSpec{
        .{ .name = "values", .type = .any, .optional = true, .variadic = true },
    },
    .nil,
    &[_][]const u8{
        "print(\"Hello\", \"World\") -> Hello World",
        "print(42, 3.14, true) -> 42 3.14 true",
    },
    print_impl,
);

pub const println = DefineFunction(
    "println",
    "io",
    "Print values separated by spaces followed by newline",
    &[_]ParamSpec{
        .{ .name = "values", .type = .any, .optional = true, .variadic = true },
    },
    .nil,
    &[_][]const u8{
        "println(\"Hello World\") -> Hello World\\n",
        "println(1, 2, 3) -> 1 2 3\\n",
    },
    println_impl,
);

pub const printf = DefineFunction(
    "printf",
    "io",
    "Print formatted string with {} placeholders",
    &[_]ParamSpec{
        .{ .name = "format", .type = .string },
        .{ .name = "args", .type = .any, .optional = true, .variadic = true },
    },
    .nil,
    &[_][]const u8{
        "printf(\"Hello {}\", \"World\") -> Hello World",
        "printf(\"x={}, y={}\", 10, 20) -> x=10, y=20",
    },
    printf_impl,
);

pub fn register() !void {
    try @import("../stdlib_core.zig").getGlobalRegistry().registerExports("io", .{
        print,
        printf,
        println,
        input,
    });
}
