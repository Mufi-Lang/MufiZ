const std = @import("std");
const mufiz = @import("lib.zig");
const output = @import("output.zig");
const execution = @import("execution.zig");

const allocator = std.heap.wasm_allocator;
var evaluation: u32 = 0;

export fn repl_init() u32 {
    mufiz.system.global_io = std.Io.Threaded.global_single_threaded.io();
    mufiz.init(.{}) catch return 1;
    mufiz.vm.setReplMode(true);
    return 0;
}

export fn repl_get_backend() u32 {
    return @backingInt(mufiz.execution_backend);
}

export fn repl_set_backend(value: u32) u32 {
    mufiz.execution_backend = std.enums.fromInt(mufiz.ExecutionBackend, value) orelse return 1;
    return 0;
}

export fn repl_alloc(length: usize) ?[*]u8 {
    const source = allocator.allocSentinel(u8, length, 0) catch return null;
    return source.ptr;
}

export fn repl_eval(pointer: [*]u8, length: usize) u32 {
    const source = pointer[0..length :0];
    defer allocator.free(source);

    const io = mufiz.system.global_io;
    const file = std.Io.Dir.cwd().createFile(io, "log.txt", .{ .truncate = false }) catch return 3;
    defer file.close(io);
    var writer = file.writer(io, &.{});
    const end = file.length(io) catch return 3;
    writer.seekTo(end) catch return 3;
    output.writer = &writer.interface;
    output.write_failed = false;
    defer output.writer = null;

    evaluation += 1;
    var path_buffer: [24]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "<repl:{d}>", .{evaluation}) catch unreachable;
    var context = execution.ExecutionContext.init(allocator);
    defer context.deinit();

    var failure: ?anyerror = null;
    mufiz.interpretWithContext(&context, .{ .path = path, .bytes = source }) catch |err| {
        failure = err;
    };

    writer.interface.flush() catch {
        output.write_failed = true;
    };
    if (output.write_failed) failure = error.OutputWriteFailed;
    var stderr = std.Io.File.stderr().writerStreaming(io, &.{});
    execution.writeJson(&stderr.interface, &context, failure) catch {};
    if (output.write_failed) return 3;

    return switch (context.status orelse .runtime_error) {
        .success => mufiz.OK,
        .compile_error => mufiz.COMPILE_ERROR,
        .runtime_error => mufiz.RUNTIME_ERROR,
    };
}
